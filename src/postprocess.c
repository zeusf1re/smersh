/*
 * Post-processing providers and the conservative rule-based text cleaner.
 *
 * Pure C, no third-party dependencies. The helper owns post-processing; the
 * daemon only runs the helper as a separate process.
 */
#define _DARWIN_C_SOURCE
#include "postprocess.h"

#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <mach-o/dyld.h>
#include <pwd.h>
#include <signal.h>
#include <spawn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

extern char **environ;

const char *post_provider_name(PostProvider provider) {
    switch (provider) {
    case POST_PROVIDER_LLAMA:
        return "llama";
    case POST_PROVIDER_OLLAMA:
        return "ollama";
    case POST_PROVIDER_RULES:
    default:
        return "rules";
    }
}

const char *post_model_name(PostModel model) {
    switch (model) {
    case POST_MODEL_SMART:
        return "smart";
    case POST_MODEL_LIGHT:
    default:
        return "light";
    }
}

bool post_provider_is_valid(const char *name) {
    return name != NULL && (strcmp(name, "rules") == 0 || strcmp(name, "llama") == 0 ||
                            strcmp(name, "ollama") == 0);
}

bool post_model_is_valid(const char *name) {
    return name != NULL && (strcmp(name, "light") == 0 || strcmp(name, "smart") == 0);
}

PostProvider post_provider_parse(const char *name) {
    if (name == NULL) {
        return POST_PROVIDER_RULES;
    }
    if (strcmp(name, "llama") == 0) {
        return POST_PROVIDER_LLAMA;
    }
    if (strcmp(name, "ollama") == 0) {
        return POST_PROVIDER_OLLAMA;
    }
    return POST_PROVIDER_RULES;
}

PostModel post_model_parse(const char *name) {
    if (name != NULL && strcmp(name, "smart") == 0) {
        return POST_MODEL_SMART;
    }
    return POST_MODEL_LIGHT;
}

/* ------------------------------------------------------------------------- */
/* UTF-8 helpers                                                             */
/* ------------------------------------------------------------------------- */

/* Decodes one UTF-8 code point. Returns bytes consumed, or 0 on invalid input.
   Keep validation rules in sync with utf8_sequence_valid()/
   text_is_valid_utf8() in src/smersh.c; the helper and daemon are separate
   binaries, so each validates independently. */
static size_t utf8_decode(const unsigned char *s, size_t len, uint32_t *out) {
    if (len == 0) {
        return 0;
    }
    unsigned char c = s[0];
    if (c < 0x80) {
        *out = c;
        return 1;
    }
    uint32_t value = 0;
    int extra = 0;
    if ((c & 0xE0) == 0xC0) {
        value = c & 0x1F;
        extra = 1;
        if (value < 2) {
            return 0;
        }
    } else if ((c & 0xF0) == 0xE0) {
        value = c & 0x0F;
        extra = 2;
    } else if ((c & 0xF8) == 0xF0) {
        value = c & 0x07;
        extra = 3;
        if (value > 4) {
            return 0;
        }
    } else {
        return 0;
    }
    if (len < (size_t)extra + 1) {
        return 0;
    }
    for (int i = 1; i <= extra; i++) {
        if ((s[i] & 0xC0) != 0x80) {
            return 0;
        }
        value = (value << 6) | (uint32_t)(s[i] & 0x3F);
    }
    if ((extra == 1 && value < 0x80) || (extra == 2 && value < 0x800) ||
        (extra == 3 && value < 0x10000)) {
        return 0;
    }
    if (value > 0x10FFFF || (value >= 0xD800 && value <= 0xDFFF)) {
        return 0;
    }
    *out = value;
    return (size_t)extra + 1;
}

static bool utf8_valid(const char *s, size_t len) {
    size_t i = 0;
    while (i < len) {
        uint32_t cp = 0;
        size_t n = utf8_decode((const unsigned char *)s + i, len - i, &cp);
        if (n == 0) {
            return false;
        }
        i += n;
    }
    return true;
}

/* Token character predicate used by the rule-based filler scanner. Underscore
   is treated as a word character so "__эээ__" is not split into tokens. */
static bool cp_is_word(uint32_t cp) {
    if (cp < 0x80) {
        return isalnum((int)cp) != 0 || cp == '_';
    }
    /* Cyrillic, Latin extended and Greek letters. Other scripts are kept
       byte-for-byte and act as delimiters for filler detection. */
    if (cp >= 0x0400 && cp <= 0x04FF) {
        return true;
    }
    if (cp >= 0x00C0 && cp <= 0x024F) {
        return true;
    }
    if (cp >= 0x0370 && cp <= 0x03FF) {
        return true;
    }
    return false;
}

/* Output-validation predicate: requires an ASCII alphanumeric or a
   Latin/Greek/Cyrillic letter. Underscore is punctuation and must not make an
   otherwise contentless model output ("___") look valid. */
static bool cp_is_letter_or_digit(uint32_t cp) {
    if (cp < 0x80) {
        return isalnum((int)cp) != 0;
    }
    if (cp >= 0x0400 && cp <= 0x04FF) {
        return true;
    }
    if (cp >= 0x00C0 && cp <= 0x024F) {
        return true;
    }
    if (cp >= 0x0370 && cp <= 0x03FF) {
        return true;
    }
    return false;
}

static uint32_t cp_lower(uint32_t cp) {
    if (cp >= 'A' && cp <= 'Z') {
        return cp + 32;
    }
    if (cp >= 0x0410 && cp <= 0x042F) {
        return cp + 32;
    }
    if (cp == 0x0401) { /* Ё -> ё */
        return 0x0451;
    }
    return cp;
}

static bool is_ascii_space(unsigned char c) {
    return c == ' ' || c == '\t' || c == '\r' || c == '\n' || c == '\v' || c == '\f';
}

static bool is_all_ascii_space(const char *s, size_t len) {
    for (size_t i = 0; i < len; i++) {
        if (!is_ascii_space((unsigned char)s[i])) {
            return false;
        }
    }
    return true;
}

/* Decodes the last code point of `s[0..len)` and its byte length. Returns
   false on empty/invalid input. */
static bool utf8_last_info(const char *s, size_t len, uint32_t *out_cp,
                           size_t *out_len) {
    if (len == 0) {
        return false;
    }
    size_t p = len;
    do {
        p--;
    } while (p > 0 && ((unsigned char)s[p] & 0xC0) == 0x80);
    uint32_t cp = 0;
    size_t n = utf8_decode((const unsigned char *)s + p, len - p, &cp);
    if (n == 0 || p + n != len) {
        return false;
    }
    if (out_cp != NULL) {
        *out_cp = cp;
    }
    if (out_len != NULL) {
        *out_len = n;
    }
    return true;
}

/* Decodes the last code point of `s[0..len)`. Returns false on empty/invalid
   input. */
static bool utf8_decode_last(const char *s, size_t len, uint32_t *out) {
    return utf8_last_info(s, len, out, NULL);
}

/* Hyphen/dash and apostrophe variants that join words (uh-huh, uh’uh). */
static bool cp_is_word_joiner(uint32_t cp) {
    switch (cp) {
    case 0x002D: /* - */
    case 0x2010: /* ‐ */
    case 0x2011: /* ‑ */
    case 0x0027: /* ' */
    case 0x2018: /* ‘ */
    case 0x2019: /* ’ */
        return true;
    default:
        return false;
    }
}

/* True when the code point at `s[pos..len)` is a word joiner. */
static bool joiner_at(const char *s, size_t len, size_t pos) {
    if (pos >= len) {
        return false;
    }
    uint32_t cp = 0;
    size_t n = utf8_decode((const unsigned char *)s + pos, len - pos, &cp);
    if (n == 0) {
        return false;
    }
    return cp_is_word_joiner(cp);
}

/* True when the code point ending just before `pos` is a word joiner. */
static bool joiner_before(const char *s, size_t pos) {
    uint32_t cp = 0;
    if (!utf8_decode_last(s, pos, &cp)) {
        return false;
    }
    return cp_is_word_joiner(cp);
}

static bool cp_is_terminal(uint32_t cp) {
    return cp == '.' || cp == '!' || cp == '?' || cp == 0x2026;
}

static bool cp_is_clause(uint32_t cp) {
    return cp == ':' || cp == ';';
}

static bool cp_is_dash(uint32_t cp) {
    return cp == '-' || cp == 0x2010 || cp == 0x2011 || cp == 0x2013 || cp == 0x2014;
}

/* Opening quote/bracket delimiters. A comma/clause punctuation immediately
   after one is dropped, and a matching pair is removed when a deleted filler
   was its only content. */
static bool cp_is_open_quote_or_bracket(uint32_t cp) {
    switch (cp) {
    case '(':
    case '[':
    case '{':
    case '"':
    case '\'':
    case 0x00AB: /* « */
    case 0x2039: /* ‹ */
    case 0x201C: /* “ */
    case 0x201E: /* „ */
    case 0x2018: /* ‘ */
        return true;
    default:
        return false;
    }
}

static bool cp_matching_close(uint32_t open, uint32_t *close) {
    switch (open) {
    case '(':
        *close = ')';
        return true;
    case '[':
        *close = ']';
        return true;
    case '{':
        *close = '}';
        return true;
    case '"':
        *close = '"';
        return true;
    case '\'':
        *close = '\'';
        return true;
    case 0x00AB: /* « » */
        *close = 0x00BB;
        return true;
    case 0x2039: /* ‹ › */
        *close = 0x203A;
        return true;
    case 0x201C: /* “ ” */
        *close = 0x201D;
        return true;
    case 0x201E: /* „ ” */
        *close = 0x201D;
        return true;
    case 0x2018: /* ‘ ’ */
        *close = 0x2019;
        return true;
    default:
        return false;
    }
}

/* True when a code point is closing/trailing punctuation that should not be
   preceded by an inserted separating space. */
static bool cp_is_closing_or_punct(uint32_t cp) {
    switch (cp) {
    case ')':
    case ']':
    case '}':
    case '"':
    case '\'':
    case 0x00BB: /* » */
    case 0x203A: /* › */
    case 0x201D: /* ” */
    case 0x2019: /* ’ */
    case ',':
    case '.':
    case '!':
    case '?':
    case ':':
    case ';':
    case 0x2026: /* … */
    case '-':
    case 0x2010:
    case 0x2011:
    case 0x2013:
    case 0x2014:
        return true;
    default:
        return false;
    }
}

/* Skip ASCII spaces/tabs/newlines in input. */
static size_t skip_ascii_space(const char *s, size_t len, size_t pos) {
    while (pos < len && is_ascii_space((unsigned char)s[pos])) {
        pos++;
    }
    return pos;
}

/* Ensure one separating space after dropped punctuation when the next
   remaining character is not trailing punctuation/closing delimiter. */
static void append_separating_space(char *out, size_t *t, const char *input,
                                    size_t len, size_t *next) {
    size_t pos = skip_ascii_space(input, len, *next);
    if (pos < len) {
        uint32_t cp = 0;
        size_t n = utf8_decode((const unsigned char *)input + pos, len - pos, &cp);
        if (n > 0 && !cp_is_closing_or_punct(cp) && *t > 0 && out[*t - 1] != ' ') {
            out[(*t)++] = ' ';
        }
    }
    *next = pos;
}

/* True when `s[0..len)` contains at least one ASCII alphanumeric or
   Latin/Greek/Cyrillic letter (underscore does not count). */
static bool has_word_char(const char *s, size_t len) {
    size_t i = 0;
    while (i < len) {
        uint32_t cp = 0;
        size_t n = utf8_decode((const unsigned char *)s + i, len - i, &cp);
        if (n == 0) {
            i++;
            continue;
        }
        if (cp_is_letter_or_digit(cp)) {
            return true;
        }
        i += n;
    }
    return false;
}

/* ------------------------------------------------------------------------- */
/* Filler detection                                                          */
/* ------------------------------------------------------------------------- */

/* Filler patterns are intentionally restricted to unambiguous standalone
   interjections. Ambiguous words such as "ну", "как бы", "вот", "это",
   single Russian vowels and normal English words are never removed. */
static bool match_filler(const char *token, size_t len) {
    enum { MAX_CP = 32 };
    uint32_t cp[MAX_CP];
    size_t n = 0;
    size_t i = 0;
    while (i < len) {
        uint32_t c = 0;
        size_t k = utf8_decode((const unsigned char *)token + i, len - i, &c);
        if (k == 0 || n >= MAX_CP) {
            return false;
        }
        cp[n++] = cp_lower(c);
        i += k;
    }
    if (n < 2) {
        return false;
    }

    const uint32_t cyr_e = 0x044D; /* э */
    const uint32_t cyr_m = 0x043C; /* м */
    const uint32_t cyr_h = 0x0445; /* х */
    const uint32_t cyr_g = 0x0433; /* г */

    /* RU: э{2,} */
    bool all_e = true;
    for (size_t j = 0; j < n; j++) {
        if (cp[j] != cyr_e) {
            all_e = false;
            break;
        }
    }
    if (all_e) {
        return true;
    }

    /* RU: эм+ (dictation filler "эм"/"эмм"). Rare ambiguity: the letter
       name in "буква эм" ("the letter M") also matches; accepted trade-off. */
    if (cp[0] == cyr_e) {
        bool ok = true;
        for (size_t j = 1; j < n; j++) {
            if (cp[j] != cyr_m) {
                ok = false;
                break;
            }
        }
        if (ok) {
            return true;
        }
    }

    /* RU: м{3,}; two м's is the unit "мм" (5 мм) and must be preserved. */
    bool all_m = true;
    for (size_t j = 0; j < n; j++) {
        if (cp[j] != cyr_m) {
            all_m = false;
            break;
        }
    }
    if (all_m && n >= 3) {
        return true;
    }

    /* RU: хм+, гм+ */
    if (cp[0] == cyr_h || cp[0] == cyr_g) {
        bool ok = true;
        for (size_t j = 1; j < n; j++) {
            if (cp[j] != cyr_m) {
                ok = false;
                break;
            }
        }
        if (ok) {
            return true;
        }
    }

    /* EN: uh+ */
    if (cp[0] == 'u') {
        bool all_h = true;
        bool all_m_en = true;
        for (size_t j = 1; j < n; j++) {
            if (cp[j] != 'h') {
                all_h = false;
            }
            if (cp[j] != 'm') {
                all_m_en = false;
            }
        }
        if (all_h || all_m_en) {
            return true;
        }
    }

    /* EN: hmm+ (at least two m's after h) */
    if (cp[0] == 'h' && n >= 3) {
        bool ok = true;
        for (size_t j = 1; j < n; j++) {
            if (cp[j] != 'm') {
                ok = false;
                break;
            }
        }
        if (ok) {
            return true;
        }
    }

    /* EN: erm / ermm... */
    if (n >= 3 && cp[0] == 'e' && cp[1] == 'r') {
        bool ok = true;
        for (size_t j = 2; j < n; j++) {
            if (cp[j] != 'm') {
                ok = false;
                break;
            }
        }
        if (ok) {
            return true;
        }
    }

    return false;
}

/* ------------------------------------------------------------------------- */
/* Rule-based cleaner                                                        */
/* ------------------------------------------------------------------------- */

char *postprocess_rules_clean(const char *input) {
    if (input == NULL) {
        return NULL;
    }
    size_t len = strlen(input);
    if (is_all_ascii_space(input, len)) {
        return strdup(input);
    }
    /* Never rewrite malformed UTF-8: preserve the original bytes. */
    if (!utf8_valid(input, len)) {
        return strdup(input);
    }

    char *out = malloc(len + 1);
    if (out == NULL) {
        return NULL;
    }
    size_t o = 0;
    size_t i = 0;

    while (i < len) {
        uint32_t cp = 0;
        size_t n = utf8_decode((const unsigned char *)input + i, len - i, &cp);
        if (n == 0) {
            out[o++] = input[i++];
            continue;
        }
        if (!cp_is_word(cp)) {
            out[o++] = input[i++];
            continue;
        }

        /* Maximal word token: only standalone tokens can be fillers. */
        size_t j = i;
        while (j < len) {
            uint32_t c2 = 0;
            size_t k = utf8_decode((const unsigned char *)input + j, len - j, &c2);
            if (k == 0 || !cp_is_word(c2)) {
                break;
            }
            j += k;
        }
        size_t token_len = j - i;
        bool joined_left = joiner_before(input, i);
        bool joined_right = joiner_at(input, len, j);
        if (!match_filler(input + i, token_len) || joined_left || joined_right) {
            memcpy(out + o, input + i, token_len);
            o += token_len;
            i = j;
            continue;
        }

        /* Delete the filler token. Trim trailing spaces and a dangling
           preceding comma from the output, then reconcile adjacent
           punctuation. Decisions use the last emitted code point of
           out[0..t) and a matching opening delimiter, not just whether any
           word exists: collapse duplicate sentence terminators ("Домой.
           эээ." -> "Домой."), drop clause punctuation after terminal
           punctuation ("Привет. Эээ, как дела?" -> "Привет. как дела?"),
           keep legitimate clause breaks ("Вот: эээ, тест." -> "Вот: тест."),
           suppress a comma right after an opening quote/bracket/dash
           ("Он сказал: «эээ, привет»" -> "Он сказал: «привет»"), remove a
           quote/bracket pair vacated by a filler ("(эээ) привет" ->
           "привет"), and keep one comma when the filler was between comma
           breaks ("Ну, эээ, давай" -> "Ну, давай"). */
        size_t t = o;
        while (t > 0 && is_ascii_space((unsigned char)out[t - 1])) {
            t--;
        }
        bool dropped_comma = false;
        if (t > 0 && out[t - 1] == ',') {
            t--;
            dropped_comma = true;
            while (t > 0 && is_ascii_space((unsigned char)out[t - 1])) {
                t--;
            }
        }

        uint32_t last_cp = 0;
        size_t last_cp_len = 0;
        bool have_last = utf8_last_info(out, t, &last_cp, &last_cp_len);
        bool last_is_terminal = have_last && cp_is_terminal(last_cp);
        bool last_is_clause = have_last && cp_is_clause(last_cp);
        bool last_is_comma = have_last && last_cp == ',';
        bool last_is_dash = have_last && cp_is_dash(last_cp);
        bool last_is_open = have_last && cp_is_open_quote_or_bracket(last_cp);
        bool last_blocks_punct = last_is_terminal || last_is_clause || last_is_comma ||
                                 last_is_dash || last_is_open;
        bool out_has_word = has_word_char(out, t);

        size_t probe = skip_ascii_space(input, len, j);
        uint32_t next_cp = 0;
        size_t next_cp_len = 0;
        if (probe < len) {
            next_cp_len = utf8_decode((const unsigned char *)input + probe, len - probe, &next_cp);
        }
        bool next_is_terminal = next_cp_len > 0 && cp_is_terminal(next_cp);
        bool next_is_comma = next_cp_len > 0 && next_cp == ',';
        bool next_is_clause = next_cp_len > 0 && cp_is_clause(next_cp);
        bool next_is_dash = next_cp_len > 0 && cp_is_dash(next_cp);

        size_t next = j;

        /* A filler that was the only content of a matched quote/bracket pair
           vacates the pair too; consume the matching closing delimiter. */
        uint32_t close_cp = 0;
        if (last_is_open && next_cp_len > 0 &&
            cp_matching_close(last_cp, &close_cp) && next_cp == close_cp) {
            t -= last_cp_len;
            next = probe + next_cp_len;
            o = t;
            i = next;
            continue;
        }

        if (next_is_terminal) {
            if (last_is_terminal || !out_has_word) {
                /* Drop the duplicate/leading terminator run (including a
                   filler-separated ellipsis) but keep surrounding spaces for
                   the normalization passes. */
                next = probe;
                while (next < len) {
                    uint32_t c = 0;
                    size_t k = utf8_decode((const unsigned char *)input + next, len - next, &c);
                    if (k == 0) {
                        break;
                    }
                    if (cp_is_terminal(c)) {
                        next += k;
                        continue;
                    }
                    break;
                }
            } else {
                /* Keep the terminator, dropping spaces between the filler and
                   the punctuation. */
                next = probe;
            }
        } else if (next_is_comma) {
            if (out_has_word && !last_blocks_punct) {
                out[t++] = ',';
                next = probe + next_cp_len;
            } else {
                next = probe + next_cp_len;
                if (last_is_open) {
                    /* Do not leave a space right after an opening delimiter. */
                    next = skip_ascii_space(input, len, next);
                } else if (out_has_word) {
                    append_separating_space(out, &t, input, len, &next);
                }
            }
        } else if (next_is_clause) {
            if (!out_has_word || last_blocks_punct) {
                next = probe + next_cp_len;
                if (last_is_open) {
                    next = skip_ascii_space(input, len, next);
                } else if (out_has_word) {
                    append_separating_space(out, &t, input, len, &next);
                }
            } else {
                next = j;
            }
        } else if (next_is_dash) {
            if (!out_has_word || last_blocks_punct) {
                next = probe + next_cp_len;
                if (last_is_open) {
                    next = skip_ascii_space(input, len, next);
                } else if (out_has_word) {
                    append_separating_space(out, &t, input, len, &next);
                }
            } else {
                next = j;
            }
        } else if (dropped_comma && out_has_word && probe < len && !last_blocks_punct) {
            /* Filler sat between a comma and the next word: keep the comma. */
            out[t++] = ',';
        }
        o = t;
        i = next;
    }

    /* 1. Collapse ASCII whitespace runs to one space and trim. */
    size_t w = 0;
    bool pending_space = false;
    for (size_t r = 0; r < o; r++) {
        unsigned char c = (unsigned char)out[r];
        if (is_ascii_space(c)) {
            if (w > 0) {
                pending_space = true;
            }
            continue;
        }
        if (pending_space) {
            out[w++] = ' ';
            pending_space = false;
        }
        out[w++] = (char)c;
    }
    out[w] = '\0';

    /* 2. Remove spaces before basic ASCII punctuation. */
    size_t w2 = 0;
    for (size_t r = 0; r < w; r++) {
        if (out[r] == ' ' && r + 1 < w && strchr(",.;:!?", out[r + 1]) != NULL) {
            continue;
        }
        out[w2++] = out[r];
    }
    w = w2;
    out[w] = '\0';

    /* 3. Collapse duplicated commas. Other punctuation (including "...") is
       preserved as-is; no capitalization or text is added. */
    w2 = 0;
    for (size_t r = 0; r < w; r++) {
        if (out[r] == ',') {
            out[w2++] = ',';
            while (r + 1 < w && out[r + 1] == ',') {
                r++;
            }
        } else {
            out[w2++] = out[r];
        }
    }
    w = w2;
    out[w] = '\0';

    /* Empty/whitespace or punctuation-only result (for example, only fillers
       or fillers plus punctuation were present): return the original input
       rather than dropping all word content. */
    if (w == 0 || is_all_ascii_space(out, w) || !has_word_char(out, w)) {
        free(out);
        return strdup(input);
    }
    return out;
}

/* ------------------------------------------------------------------------- */
/* llama.cpp provider                                                        */
/* ------------------------------------------------------------------------- */

#define POST_PATH_MAX 4096
#define LLAMA_MAX_INPUT_BYTES 8000u
#define LLAMA_N_PREDICT_MIN 256u
#define LLAMA_N_PREDICT_MAX 4096u
#define LLAMA_MIN_GUARD_INPUT_BYTES 64u

/* Prompts verified against the official light model: they enumerate concrete
   filler words and forbid paraphrasing/shortening, which the weaker generic
   "fix obvious fillers" wording failed to act on (the model returned input
   unchanged). */
static const char *const LLAMA_SYSTEM_PROMPT_RU =
    "Ты редактор устной речи. Убери слова-паразиты (эээ, эм, ну, короче, как бы, вот, "
    "типа, значит) и повторы слов. Исправь пунктуацию. Не пересказывай и не сокращай "
    "остальной текст. Верни только исправленный текст без кавычек и пояснений.";
static const char *const LLAMA_SYSTEM_PROMPT_EN =
    "You are an editor of spoken text. Remove filler words (uh, um, like, you know, so, "
    "actually, basically) and repeated words. Fix punctuation. Do not paraphrase or shorten "
    "the rest. Return ONLY the cleaned text without quotes or explanations.";

static bool contains_cyrillic(const char *s, size_t len) {
    size_t i = 0;
    while (i < len) {
        uint32_t cp = 0;
        size_t n = utf8_decode((const unsigned char *)s + i, len - i, &cp);
        if (n == 0) {
            i++;
            continue;
        }
        if (cp >= 0x0400 && cp <= 0x04FF) {
            return true;
        }
        i += n;
    }
    return false;
}

static bool contains_ascii_ci(const char *hay, size_t hay_len, const char *needle) {
    size_t nlen = strlen(needle);
    if (nlen == 0) {
        return true;
    }
    if (nlen > hay_len) {
        return false;
    }
    for (size_t i = 0; i + nlen <= hay_len; i++) {
        size_t j = 0;
        while (j < nlen) {
            unsigned char a = (unsigned char)hay[i + j];
            unsigned char b = (unsigned char)needle[j];
            if (a >= 'A' && a <= 'Z') {
                a = (unsigned char)(a + 32);
            }
            if (b >= 'A' && b <= 'Z') {
                b = (unsigned char)(b + 32);
            }
            if (a != b) {
                break;
            }
            j++;
        }
        if (j == nlen) {
            return true;
        }
    }
    return false;
}

/* Reject Qwen/ChatML markers, thinking tags and Markdown fences. */
static bool contains_llama_artifact(const char *s, size_t len) {
    static const char *const bad[] = {
        "<|", "|>", "```", "<think", "</think", "<thinking", "</thinking",
    };
    for (size_t i = 0; i < sizeof(bad) / sizeof(bad[0]); i++) {
        if (contains_ascii_ci(s, len, bad[i])) {
            return true;
        }
    }
    return false;
}

static bool get_self_dir(char *dst, size_t cap) {
    char exe[POST_PATH_MAX];
    uint32_t size = (uint32_t)sizeof(exe);
    if (_NSGetExecutablePath(exe, &size) != 0) {
        return false;
    }
    char resolved[POST_PATH_MAX];
    if (realpath(exe, resolved) == NULL) {
        snprintf(resolved, sizeof(resolved), "%s", exe);
    }
    char *slash = strrchr(resolved, '/');
    if (slash == NULL) {
        return false;
    }
    *slash = '\0';
    int n = snprintf(dst, cap, "%s", resolved);
    return n >= 0 && (size_t)n < cap;
}

/* Helper resolves SMERSH_LLAMA_BIN first, otherwise llama-completion beside
   the smersh-llm executable. */
static bool resolve_llama_bin(char *dst, size_t cap) {
    const char *env = getenv("SMERSH_LLAMA_BIN");
    const char *path = NULL;
    char sibling[POST_PATH_MAX];
    if (env != NULL && env[0] != '\0') {
        path = env;
    } else {
        char dir[POST_PATH_MAX];
        if (!get_self_dir(dir, sizeof(dir))) {
            return false;
        }
        int n = snprintf(sibling, sizeof(sibling), "%s/llama-completion", dir);
        if (n < 0 || (size_t)n >= sizeof(sibling)) {
            return false;
        }
        path = sibling;
    }
    struct stat st;
    if (stat(path, &st) != 0 || !S_ISREG(st.st_mode) || access(path, X_OK) != 0) {
        return false;
    }
    int n = snprintf(dst, cap, "%s", path);
    return n >= 0 && (size_t)n < cap;
}

static bool get_home_dir(char *dst, size_t cap) {
    const char *home = getenv("HOME");
    if (home == NULL || home[0] == '\0') {
        struct passwd *pw = getpwuid(getuid());
        if (pw != NULL) {
            home = pw->pw_dir;
        }
    }
    if (home == NULL || home[0] == '\0') {
        return false;
    }
    int n = snprintf(dst, cap, "%s", home);
    return n >= 0 && (size_t)n < cap;
}

/* Presets live outside the bundle: $SMERSH_LLM_MODEL_DIR or
   ~/.local/share/smersh/models/llm/. */
static bool resolve_llama_model(const char *model, char *dst, size_t cap) {
    char base[POST_PATH_MAX];
    const char *override = getenv("SMERSH_LLM_MODEL_DIR");
    if (override != NULL && override[0] != '\0') {
        int n = snprintf(base, sizeof(base), "%s", override);
        if (n < 0 || (size_t)n >= sizeof(base)) {
            return false;
        }
    } else {
        char home[POST_PATH_MAX];
        if (!get_home_dir(home, sizeof(home))) {
            return false;
        }
        int n = snprintf(base, sizeof(base), "%s/.local/share/smersh/models/llm", home);
        if (n < 0 || (size_t)n >= sizeof(base)) {
            return false;
        }
    }
    const char *name = (model != NULL && strcmp(model, "smart") == 0)
                           ? "Qwen3.5-9B-Q4_K_M.gguf"
                           : "Qwen3.5-2B-Q4_K_M.gguf";
    size_t blen = strlen(base);
    bool has_slash = blen > 0 && base[blen - 1] == '/';
    int n = snprintf(dst, cap, "%s%s%s", base, has_slash ? "" : "/", name);
    if (n < 0 || (size_t)n >= cap) {
        return false;
    }
    struct stat st;
    return stat(dst, &st) == 0 && S_ISREG(st.st_mode) && access(dst, R_OK) == 0;
}

static bool append_suffix(const char *base, const char *suffix, char *dst, size_t cap) {
    int n = snprintf(dst, cap, "%s%s", base, suffix);
    return n >= 0 && (size_t)n < cap;
}

static const char *select_system_prompt(const char *input, size_t input_len,
                                        const char *lang) {
    bool use_en;
    if (lang != NULL && strcmp(lang, "en") == 0) {
        use_en = true;
    } else if (lang != NULL && strcmp(lang, "ru") == 0) {
        use_en = false;
    } else {
        use_en = !contains_cyrillic(input, input_len);
    }
    return use_en ? LLAMA_SYSTEM_PROMPT_EN : LLAMA_SYSTEM_PROMPT_RU;
}

static char *build_llama_prompt(const char *input, size_t input_len, const char *lang) {
    const char *sys = select_system_prompt(input, input_len, lang);
    size_t sys_len = strlen(sys);
    static const char p0[] = "<|im_start|>system\n";
    static const char p1[] = "<|im_end|>\n<|im_start|>user\n";
    /* Qwen3.5 official chat_template, add_generation_prompt branch with
       enable_thinking not true:
           <|im_start|>assistant\n<think>\n\n</think>\n\n
       The explicit empty think block disables reasoning output. llama.cpp's
       -f pops one trailing newline when reading the prompt file, so keep one
       extra newline here to preserve the template's final blank line. */
    static const char p2[] =
        "<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n\n";
    size_t cap = (sizeof(p0) - 1) + sys_len + (sizeof(p1) - 1) + input_len +
                 (sizeof(p2) - 1) + 1;
    char *prompt = malloc(cap);
    if (prompt == NULL) {
        return NULL;
    }
    size_t o = 0;
    memcpy(prompt + o, p0, sizeof(p0) - 1);
    o += sizeof(p0) - 1;
    memcpy(prompt + o, sys, sys_len);
    o += sys_len;
    memcpy(prompt + o, p1, sizeof(p1) - 1);
    o += sizeof(p1) - 1;
    memcpy(prompt + o, input, input_len);
    o += input_len;
    memcpy(prompt + o, p2, sizeof(p2) - 1);
    o += sizeof(p2) - 1;
    prompt[o] = '\0';
    return prompt;
}

static bool write_private_temp_file(const char *path, const char *data, size_t len) {
    unlink(path);
    int fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0600);
    if (fd < 0) {
        return false;
    }
    if (fchmod(fd, 0600) != 0) {
        close(fd);
        unlink(path);
        return false;
    }
    FILE *f = fdopen(fd, "wb");
    if (f == NULL) {
        close(fd);
        unlink(path);
        return false;
    }
    bool ok = (len == 0) || (fwrite(data, 1, len, f) == len);
    if (fclose(f) != 0) {
        ok = false;
    }
    if (!ok) {
        unlink(path);
    }
    return ok;
}

static bool create_private_temp_file(const char *path) {
    unlink(path);
    int fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0600);
    if (fd < 0) {
        return false;
    }
    if (fchmod(fd, 0600) != 0) {
        close(fd);
        unlink(path);
        return false;
    }
    if (close(fd) != 0) {
        unlink(path);
        return false;
    }
    return true;
}

static void unlink_temp_files(const char *first_path, const char *second_path) {
    if (first_path != NULL && first_path[0] != '\0') {
        unlink(first_path);
    }
    if (second_path != NULL && second_path[0] != '\0') {
        unlink(second_path);
    }
}

static char *post_fail(const char **reason_out, const char *reason) {
    if (reason_out != NULL) {
        *reason_out = reason;
    }
    return NULL;
}

static long long post_child_budget_ms(int timeout_seconds) {
    /* The helper's own child budget is 75% of the daemon's outer
       post_timeout so the helper can kill the child, write the rules fallback
       and metadata sidecar, and exit 0 before the daemon's timer kills it.
       This matters for post_timeout=1 (750 ms vs the daemon's 1 s). */
    long long budget_ms = (long long)timeout_seconds * 750LL;
    if (budget_ms < 200) {
        budget_ms = 200;
    }
    return budget_ms;
}

static bool run_helper_child(const char *bin, const char *const argv[],
                             const char *stdout_path, int timeout_seconds,
                             const char *timeout_reason, int *out_status,
                             const char **reason_out, bool *killed_out) {
    if (killed_out != NULL) {
        *killed_out = false;
    }
    posix_spawn_file_actions_t actions;
    int rc = posix_spawn_file_actions_init(&actions);
    if (rc != 0) {
        post_fail(reason_out, "spawn_failed");
        return false;
    }
    rc = posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0);
    if (rc == 0) {
        rc = posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, stdout_path,
                                              O_WRONLY | O_TRUNC | O_NOFOLLOW, 0600);
    }
    if (rc == 0) {
        rc = posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0);
    }
    if (rc != 0) {
        posix_spawn_file_actions_destroy(&actions);
        post_fail(reason_out, "spawn_failed");
        return false;
    }

    pid_t pid = 0;
    rc = posix_spawn(&pid, bin, &actions, NULL, (char *const *)argv, environ);
    posix_spawn_file_actions_destroy(&actions);
    if (rc != 0) {
        post_fail(reason_out, "spawn_failed");
        return false;
    }

    long long budget_ms = post_child_budget_ms(timeout_seconds);

    struct timespec start;
    bool clock_ok = clock_gettime(CLOCK_MONOTONIC, &start) == 0;
    /* If the monotonic clock is unavailable (or fails mid-wait), fall back to
       a tick counter advanced on each 10 ms poll instead of pinning elapsed at
       zero, which would otherwise wait forever. */
    const long long tick_ms = 10;
    long long tick_elapsed_ms = 0;
    long long last_elapsed_ms = 0;

    int status = 0;
    bool timed_out = false;
    for (;;) {
        pid_t r = waitpid(pid, &status, WNOHANG);
        if (r == pid) {
            break;
        }
        if (r < 0) {
            if (errno == EINTR) {
                continue;
            }
            kill(pid, SIGKILL);
            while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {
            }
            post_fail(reason_out, "waitpid_failed");
            return false;
        }
        long long elapsed_ms;
        if (clock_ok) {
            struct timespec now;
            if (clock_gettime(CLOCK_MONOTONIC, &now) == 0) {
                elapsed_ms =
                    (long long)(now.tv_sec - start.tv_sec) * 1000LL +
                    (long long)(now.tv_nsec - start.tv_nsec) / 1000000LL;
                last_elapsed_ms = elapsed_ms;
            } else {
                clock_ok = false;
                tick_elapsed_ms = last_elapsed_ms;
                elapsed_ms = tick_elapsed_ms;
            }
        } else {
            elapsed_ms = tick_elapsed_ms;
        }
        if (elapsed_ms >= budget_ms) {
            timed_out = true;
            break;
        }
        struct timespec req;
        req.tv_sec = 0;
        req.tv_nsec = tick_ms * 1000 * 1000;
        nanosleep(&req, NULL);
        if (!clock_ok) {
            tick_elapsed_ms += tick_ms;
        }
    }

    if (timed_out) {
        kill(pid, SIGKILL);
        for (;;) {
            pid_t w = waitpid(pid, &status, 0);
            if (w == pid) {
                break;
            }
            if (w < 0 && errno == EINTR) {
                continue;
            }
            break;
        }
        if (killed_out != NULL) {
            *killed_out = true;
        }
        *out_status = -1;
        post_fail(reason_out, timeout_reason);
        return false;
    }

    *out_status = status;
    return true;
}

static char *validate_llama_output_file(const char *path, size_t input_len,
                                        const char **reason_out) {
    int fd = open(path, O_RDONLY | O_NOFOLLOW);
    if (fd < 0) {
        return post_fail(reason_out, "invalid_output");
    }
    struct stat st;
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode)) {
        close(fd);
        return post_fail(reason_out, "invalid_output");
    }
    if (st.st_size <= 0) {
        close(fd);
        return post_fail(reason_out, "empty_output");
    }
    size_t size = (size_t)st.st_size;
    if (size > input_len * 2 + 128) {
        close(fd);
        return post_fail(reason_out, "too_long");
    }
    char *raw = malloc(size);
    if (raw == NULL) {
        close(fd);
        return post_fail(reason_out, "out_of_memory");
    }
    size_t off = 0;
    while (off < size) {
        ssize_t r = read(fd, raw + off, size - off);
        if (r < 0) {
            if (errno == EINTR) {
                continue;
            }
            free(raw);
            close(fd);
            return post_fail(reason_out, "invalid_output");
        }
        if (r == 0) {
            break;
        }
        off += (size_t)r;
    }
    close(fd);
    if (off != size) {
        free(raw);
        return post_fail(reason_out, "invalid_output");
    }
    if (memchr(raw, '\0', size) != NULL || !utf8_valid(raw, size)) {
        free(raw);
        return post_fail(reason_out, "invalid_output");
    }

    size_t start = 0;
    size_t end = size;
    /* llama-completion in -no-cnv mode prints an EOG trailer token
       " [end of text]" on stdout when generation ends. Strip trailing exact
       trailer(s) BEFORE trimming leading whitespace, re-trimming trailing
       whitespace after each strip; unrelated bracket text elsewhere in the
       output is untouched. A trailer-only stub output therefore collapses to
       empty instead of passing validation with the literal trailer text. */
    static const char eog_trailer[] = " [end of text]";
    const size_t eog_trailer_len = sizeof(eog_trailer) - 1;
    while (end > 0 && is_ascii_space((unsigned char)raw[end - 1])) {
        end--;
    }
    for (;;) {
        if (end < eog_trailer_len ||
            memcmp(raw + end - eog_trailer_len, eog_trailer, eog_trailer_len) != 0) {
            break;
        }
        end -= eog_trailer_len;
        while (end > 0 && is_ascii_space((unsigned char)raw[end - 1])) {
            end--;
        }
    }
    while (start < end && is_ascii_space((unsigned char)raw[start])) {
        start++;
    }
    size_t tlen = end - start;
    if (tlen == 0) {
        free(raw);
        return post_fail(reason_out, "empty_output");
    }
    if (!has_word_char(raw + start, tlen)) {
        free(raw);
        return post_fail(reason_out, "invalid_output");
    }
    if (contains_llama_artifact(raw + start, tlen)) {
        free(raw);
        return post_fail(reason_out, "artifact");
    }
    /* Conservative truncation/refusal guard for longer inputs: an LLM edit
       of a >=64 byte transcript should not collapse to less than a quarter
       of the input size. */
    if (input_len >= LLAMA_MIN_GUARD_INPUT_BYTES && tlen < input_len / 4) {
        free(raw);
        return post_fail(reason_out, "too_short");
    }
    char *result = malloc(tlen + 1);
    if (result == NULL) {
        free(raw);
        return post_fail(reason_out, "out_of_memory");
    }
    memcpy(result, raw + start, tlen);
    result[tlen] = '\0';
    free(raw);
    return result;
}

static char *run_llama_provider(const char *input, const char *model, const char *lang,
                                int timeout_seconds, const char *output_path,
                                const char *ollama_model, const char **reason_out) {
    (void)ollama_model;
    if (input == NULL || output_path == NULL || output_path[0] == '\0') {
        return post_fail(reason_out, "invalid_input");
    }
    size_t input_len = strlen(input);
    if (input_len == 0) {
        return post_fail(reason_out, "invalid_input");
    }
    if (input_len > LLAMA_MAX_INPUT_BYTES) {
        return post_fail(reason_out, "input_too_long");
    }
    if (is_all_ascii_space(input, input_len) || !utf8_valid(input, input_len)) {
        return post_fail(reason_out, "invalid_input");
    }

    char bin[POST_PATH_MAX];
    if (!resolve_llama_bin(bin, sizeof(bin))) {
        return post_fail(reason_out, "bin_missing");
    }
    char model_path[POST_PATH_MAX];
    if (!resolve_llama_model(model, model_path, sizeof(model_path))) {
        return post_fail(reason_out, "model_missing");
    }
    char prompt_path[POST_PATH_MAX];
    char out_path[POST_PATH_MAX];
    if (!append_suffix(output_path, ".prompt", prompt_path, sizeof(prompt_path)) ||
        !append_suffix(output_path, ".llama-out", out_path, sizeof(out_path))) {
        return post_fail(reason_out, "path_too_long");
    }

    char *prompt = build_llama_prompt(input, input_len, lang);
    if (prompt == NULL) {
        return post_fail(reason_out, "out_of_memory");
    }
    bool prompt_ok = write_private_temp_file(prompt_path, prompt, strlen(prompt));
    free(prompt);
    if (!prompt_ok) {
        unlink_temp_files(prompt_path, out_path);
        return post_fail(reason_out, "prompt_write_failed");
    }
    if (!create_private_temp_file(out_path)) {
        unlink_temp_files(prompt_path, out_path);
        return post_fail(reason_out, "output_create_failed");
    }

    /* Keep output tokens bounded while giving allowed input enough room: a
       max-size allowed input (8000 bytes) can request up to 4096 tokens. */
    size_t n_predict = input_len;
    if (n_predict < LLAMA_N_PREDICT_MIN) {
        n_predict = LLAMA_N_PREDICT_MIN;
    }
    if (n_predict > LLAMA_N_PREDICT_MAX) {
        n_predict = LLAMA_N_PREDICT_MAX;
    }
    char n_predict_buf[16];
    snprintf(n_predict_buf, sizeof(n_predict_buf), "%zu", n_predict);

    const char *argv[32];
    int n = 0;
    argv[n++] = bin;
    argv[n++] = "-m";
    argv[n++] = model_path;
    argv[n++] = "-f";
    argv[n++] = prompt_path;
    argv[n++] = "-n";
    argv[n++] = n_predict_buf;
    argv[n++] = "-c";
    argv[n++] = "8192";
    argv[n++] = "--temp";
    argv[n++] = "0";
    argv[n++] = "--top-k";
    argv[n++] = "1";
    argv[n++] = "--top-p";
    argv[n++] = "1";
    argv[n++] = "--offline";
    argv[n++] = "--no-escape";
    argv[n++] = "-no-cnv";
    argv[n++] = "--no-display-prompt";
    argv[n++] = "-co";
    argv[n++] = "off";
    argv[n++] = "-lv";
    argv[n++] = "0";
    argv[n++] = "--no-perf";
    argv[n] = NULL;

    const char *run_reason = NULL;
    int status = 0;
    bool ran = run_helper_child(bin, argv, out_path, timeout_seconds, "timeout", &status,
                                &run_reason, NULL);
    char *result = NULL;
    const char *fail_reason = run_reason;
    if (ran) {
        if (WIFEXITED(status) && WEXITSTATUS(status) == 0) {
            const char *val_reason = NULL;
            result = validate_llama_output_file(out_path, input_len, &val_reason);
            if (result == NULL) {
                fail_reason = val_reason;
            }
        } else {
            fail_reason = "exit_nonzero";
        }
    } else if (fail_reason == NULL) {
        fail_reason = "spawn_failed";
    }
    unlink_temp_files(prompt_path, out_path);
    if (result == NULL) {
        return post_fail(reason_out, fail_reason != NULL ? fail_reason : "invalid_output");
    }
    return result;
}

/* ------------------------------------------------------------------------- */
/* Ollama provider (loopback HTTP via /usr/bin/curl)                         */
/* ------------------------------------------------------------------------- */
#define OLLAMA_DEFAULT_BASE_URL "http://127.0.0.1:11434"
#define OLLAMA_MODEL_MAX_BYTES 128u
#define OLLAMA_MAX_RESPONSE_BYTES (2u * 1024u * 1024u)
#define OLLAMA_JSON_MAX_DEPTH 32

static bool ascii_eq_ci_span(const char *s, size_t len, const char *lit) {
    size_t n = strlen(lit);
    if (len != n) {
        return false;
    }
    for (size_t i = 0; i < len; i++) {
        unsigned char a = (unsigned char)s[i];
        unsigned char b = (unsigned char)lit[i];
        if (a >= 'A' && a <= 'Z') {
            a = (unsigned char)(a + 32);
        }
        if (b >= 'A' && b <= 'Z') {
            b = (unsigned char)(b + 32);
        }
        if (a != b) {
            return false;
        }
    }
    return true;
}

static bool parse_port_span(const char *s, size_t len) {
    if (len == 0 || len > 5) {
        return false;
    }
    unsigned long value = 0;
    for (size_t i = 0; i < len; i++) {
        if (s[i] < '0' || s[i] > '9') {
            return false;
        }
        value = value * 10 + (unsigned long)(s[i] - '0');
    }
    return value >= 1 && value <= 65535;
}

/* Strict loopback-only http URL check: scheme `http://`, optional port, no
   path/query/fragment/userinfo and no surrounding whitespace/control bytes. */
static bool ollama_base_url_valid(const char *url) {
    if (url == NULL) {
        return false;
    }
    static const char prefix[] = "http://";
    const size_t plen = sizeof(prefix) - 1;
    size_t len = strlen(url);
    if (len <= plen || len > 512 || strncmp(url, prefix, plen) != 0) {
        return false;
    }
    const char *auth = url + plen;
    size_t alen = len - plen;
    for (size_t i = 0; i < alen; i++) {
        unsigned char c = (unsigned char)auth[i];
        if (c <= 0x20 || c == 0x7F || c == '/' || c == '?' || c == '#' || c == '@' ||
            c == '\\') {
            return false;
        }
    }
    if (auth[0] == '[') {
        const char *close = memchr(auth, ']', alen);
        if (close == NULL) {
            return false;
        }
        size_t host_len = (size_t)(close - auth - 1);
        if (host_len != 3 || memcmp(auth + 1, "::1", 3) != 0) {
            return false;
        }
        size_t rest = alen - (size_t)(close - auth) - 1;
        if (rest == 0) {
            return true;
        }
        if (rest < 2 || close[1] != ':') {
            return false;
        }
        return parse_port_span(close + 2, rest - 1);
    }
    /* Bare/unbracketed IPv6 (including `::1`) is rejected; the only accepted
       IPv6 loopback form is `[::1]` above. */
    const char *colon = NULL;
    for (size_t i = 0; i < alen; i++) {
        if (auth[i] == ':') {
            if (colon != NULL) {
                return false;
            }
            colon = auth + i;
        }
    }
    size_t host_len = (colon != NULL) ? (size_t)(colon - auth) : alen;
    bool host_ok = ascii_eq_ci_span(auth, host_len, "localhost") ||
                   (host_len == 9 && memcmp(auth, "127.0.0.1", 9) == 0);
    if (!host_ok) {
        return false;
    }
    if (colon == NULL) {
        return true;
    }
    return parse_port_span(colon + 1, alen - host_len - 1);
}

static bool resolve_curl_bin(char *dst, size_t cap) {
    const char *env = getenv("SMERSH_CURL_BIN");
    const char *path = (env != NULL && env[0] != '\0') ? env : "/usr/bin/curl";
    struct stat st;
    if (stat(path, &st) != 0 || !S_ISREG(st.st_mode) || access(path, X_OK) != 0) {
        return false;
    }
    int n = snprintf(dst, cap, "%s", path);
    return n >= 0 && (size_t)n < cap;
}

static bool validate_ollama_model(const char *raw, char *dst, size_t cap,
                                  const char **reason_out) {
    if (raw == NULL) {
        post_fail(reason_out, "ollama_model_missing");
        return false;
    }
    size_t len = strlen(raw);
    size_t start = 0;
    while (start < len && is_ascii_space((unsigned char)raw[start])) {
        start++;
    }
    size_t end = len;
    while (end > start && is_ascii_space((unsigned char)raw[end - 1])) {
        end--;
    }
    size_t tlen = end - start;
    if (tlen == 0) {
        post_fail(reason_out, "ollama_model_missing");
        return false;
    }
    if (tlen > OLLAMA_MODEL_MAX_BYTES || cap < tlen + 1) {
        post_fail(reason_out, "ollama_model_invalid");
        return false;
    }
    for (size_t i = start; i < end; i++) {
        unsigned char c = (unsigned char)raw[i];
        if (c < 0x20 || c == 0x7F) {
            post_fail(reason_out, "ollama_model_invalid");
            return false;
        }
    }
    if (!utf8_valid(raw + start, tlen)) {
        post_fail(reason_out, "ollama_model_invalid");
        return false;
    }
    memcpy(dst, raw + start, tlen);
    dst[tlen] = '\0';
    return true;
}

static size_t json_escaped_len(const char *s, size_t len) {
    size_t out = 0;
    for (size_t i = 0; i < len; i++) {
        unsigned char c = (unsigned char)s[i];
        if (c == '"' || c == '\\' || c == '\b' || c == '\f' || c == '\n' || c == '\r' ||
            c == '\t') {
            out += 2;
        } else if (c < 0x20) {
            out += 6;
        } else {
            out += 1;
        }
    }
    return out;
}

static char *json_escape_into(char *dst, const char *s, size_t len) {
    static const char hex[] = "0123456789abcdef";
    for (size_t i = 0; i < len; i++) {
        unsigned char c = (unsigned char)s[i];
        switch (c) {
        case '"':
            *dst++ = '\\';
            *dst++ = '"';
            break;
        case '\\':
            *dst++ = '\\';
            *dst++ = '\\';
            break;
        case '\b':
            *dst++ = '\\';
            *dst++ = 'b';
            break;
        case '\f':
            *dst++ = '\\';
            *dst++ = 'f';
            break;
        case '\n':
            *dst++ = '\\';
            *dst++ = 'n';
            break;
        case '\r':
            *dst++ = '\\';
            *dst++ = 'r';
            break;
        case '\t':
            *dst++ = '\\';
            *dst++ = 't';
            break;
        default:
            if (c < 0x20) {
                *dst++ = '\\';
                *dst++ = 'u';
                *dst++ = '0';
                *dst++ = '0';
                *dst++ = hex[(c >> 4) & 0x0F];
                *dst++ = hex[c & 0x0F];
            } else {
                *dst++ = (char)c;
            }
            break;
        }
    }
    return dst;
}

static size_t ollama_n_predict_for_input(size_t input_len) {
    size_t n_predict = input_len;
    if (n_predict < LLAMA_N_PREDICT_MIN) {
        n_predict = LLAMA_N_PREDICT_MIN;
    }
    if (n_predict > LLAMA_N_PREDICT_MAX) {
        n_predict = LLAMA_N_PREDICT_MAX;
    }
    return n_predict;
}

static char *build_ollama_request_json(const char *model, const char *sys,
                                       const char *input, size_t input_len,
                                       size_t n_predict, size_t *out_len) {
    size_t model_len = strlen(model);
    size_t sys_len = strlen(sys);
    size_t em = json_escaped_len(model, model_len);
    size_t es = json_escaped_len(sys, sys_len);
    size_t ei = json_escaped_len(input, input_len);
    char n_predict_buf[16];
    int nn = snprintf(n_predict_buf, sizeof(n_predict_buf), "%zu", n_predict);
    if (nn <= 0 || (size_t)nn >= sizeof(n_predict_buf)) {
        return NULL;
    }
    static const char p0[] = "{\"model\":\"";
    static const char p1[] = "\",\"messages\":[{\"role\":\"system\",\"content\":\"";
    static const char p2[] = "\"},{\"role\":\"user\",\"content\":\"";
    static const char p3[] =
        "\"}],\"stream\":false,\"think\":false,\"options\":{\"temperature\":0,\"num_predict\":";
    static const char p4[] = "}}";
    size_t total = (sizeof(p0) - 1) + em + (sizeof(p1) - 1) + es + (sizeof(p2) - 1) +
                   ei + (sizeof(p3) - 1) + (size_t)nn + (sizeof(p4) - 1) + 1;
    char *buf = malloc(total);
    if (buf == NULL) {
        return NULL;
    }
    char *o = buf;
    size_t n;
    n = sizeof(p0) - 1;
    memcpy(o, p0, n);
    o += n;
    o = json_escape_into(o, model, model_len);
    n = sizeof(p1) - 1;
    memcpy(o, p1, n);
    o += n;
    o = json_escape_into(o, sys, sys_len);
    n = sizeof(p2) - 1;
    memcpy(o, p2, n);
    o += n;
    o = json_escape_into(o, input, input_len);
    n = sizeof(p3) - 1;
    memcpy(o, p3, n);
    o += n;
    memcpy(o, n_predict_buf, (size_t)nn);
    o += nn;
    n = sizeof(p4) - 1;
    memcpy(o, p4, n);
    o += n;
    *o = '\0';
    if (out_len != NULL) {
        *out_len = (size_t)(o - buf);
    }
    return buf;
}

static char *read_ollama_response_file(const char *path, size_t *out_len,
                                       const char **reason_out) {
    int fd = open(path, O_RDONLY | O_NOFOLLOW);
    if (fd < 0) {
        return post_fail(reason_out, "ollama_response_invalid");
    }
    struct stat st;
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode)) {
        close(fd);
        return post_fail(reason_out, "ollama_response_invalid");
    }
    if (st.st_size <= 0) {
        close(fd);
        return post_fail(reason_out, "ollama_response_invalid");
    }
    if ((unsigned long long)st.st_size > OLLAMA_MAX_RESPONSE_BYTES) {
        close(fd);
        return post_fail(reason_out, "ollama_response_too_large");
    }
    size_t size = (size_t)st.st_size;
    char *raw = malloc(size + 1);
    if (raw == NULL) {
        close(fd);
        return post_fail(reason_out, "ollama_out_of_memory");
    }
    size_t off = 0;
    while (off < size) {
        ssize_t r = read(fd, raw + off, size - off);
        if (r < 0) {
            if (errno == EINTR) {
                continue;
            }
            free(raw);
            close(fd);
            return post_fail(reason_out, "ollama_response_invalid");
        }
        if (r == 0) {
            break;
        }
        off += (size_t)r;
    }
    close(fd);
    if (off != size) {
        free(raw);
        return post_fail(reason_out, "ollama_response_invalid");
    }
    raw[size] = '\0';
    if (memchr(raw, '\0', size) != NULL || !utf8_valid(raw, size)) {
        free(raw);
        return post_fail(reason_out, "ollama_response_invalid");
    }
    *out_len = size;
    return raw;
}

typedef struct {
    const char *s;
    size_t len;
    size_t pos;
    int depth;
    char *content;
    bool have_content;
    bool have_error;
    bool oom;
} OllamaJsonParser;

static void ollama_json_skip_ws(OllamaJsonParser *p) {
    while (p->pos < p->len) {
        char c = p->s[p->pos];
        if (c == ' ' || c == '\t' || c == '\r' || c == '\n') {
            p->pos++;
        } else {
            break;
        }
    }
}

static int json_hex_val(char c) {
    if (c >= '0' && c <= '9') {
        return c - '0';
    }
    if (c >= 'a' && c <= 'f') {
        return c - 'a' + 10;
    }
    if (c >= 'A' && c <= 'F') {
        return c - 'A' + 10;
    }
    return -1;
}

/* Decodes a JSON string, unescaping `\" \\ \/ \b \f \n \r \t \uXXXX`
   (including surrogate pairs). Raw UTF-8 is validated and copied unchanged. */
static char *ollama_json_parse_string(OllamaJsonParser *p) {
    if (p->pos >= p->len || p->s[p->pos] != '"') {
        return NULL;
    }
    p->pos++;
    size_t remaining = p->len - p->pos;
    char *buf = malloc(remaining + 1);
    if (buf == NULL) {
        p->oom = true;
        return NULL;
    }
    size_t o = 0;
    while (p->pos < p->len) {
        unsigned char c = (unsigned char)p->s[p->pos++];
        if (c == '"') {
            buf[o] = '\0';
            return buf;
        }
        if (c < 0x20) {
            free(buf);
            return NULL;
        }
        if (c == '\\') {
            if (p->pos >= p->len) {
                free(buf);
                return NULL;
            }
            char esc = p->s[p->pos++];
            switch (esc) {
            case '"':
                buf[o++] = '"';
                break;
            case '\\':
                buf[o++] = '\\';
                break;
            case '/':
                buf[o++] = '/';
                break;
            case 'b':
                buf[o++] = '\b';
                break;
            case 'f':
                buf[o++] = '\f';
                break;
            case 'n':
                buf[o++] = '\n';
                break;
            case 'r':
                buf[o++] = '\r';
                break;
            case 't':
                buf[o++] = '\t';
                break;
            case 'u': {
                if (p->pos + 4 > p->len) {
                    free(buf);
                    return NULL;
                }
                uint32_t u1 = 0;
                for (int i = 0; i < 4; i++) {
                    int hv = json_hex_val(p->s[p->pos + (size_t)i]);
                    if (hv < 0) {
                        free(buf);
                        return NULL;
                    }
                    u1 = (u1 << 4) | (uint32_t)hv;
                }
                p->pos += 4;
                uint32_t cp = u1;
                if (u1 >= 0xD800 && u1 <= 0xDBFF) {
                    if (p->pos + 6 > p->len || p->s[p->pos] != '\\' ||
                        p->s[p->pos + 1] != 'u') {
                        free(buf);
                        return NULL;
                    }
                    uint32_t u2 = 0;
                    for (int i = 0; i < 4; i++) {
                        int hv = json_hex_val(p->s[p->pos + 2 + (size_t)i]);
                        if (hv < 0) {
                            free(buf);
                            return NULL;
                        }
                        u2 = (u2 << 4) | (uint32_t)hv;
                    }
                    if (u2 < 0xDC00 || u2 > 0xDFFF) {
                        free(buf);
                        return NULL;
                    }
                    p->pos += 6;
                    cp = 0x10000u + ((u1 - 0xD800u) << 10) + (u2 - 0xDC00u);
                } else if (u1 >= 0xDC00 && u1 <= 0xDFFF) {
                    free(buf);
                    return NULL;
                }
                if (cp == 0 || cp > 0x10FFFFu) {
                    free(buf);
                    return NULL;
                }
                if (cp < 0x80) {
                    buf[o++] = (char)cp;
                } else if (cp < 0x800) {
                    buf[o++] = (char)(0xC0 | (cp >> 6));
                    buf[o++] = (char)(0x80 | (cp & 0x3F));
                } else if (cp < 0x10000) {
                    buf[o++] = (char)(0xE0 | (cp >> 12));
                    buf[o++] = (char)(0x80 | ((cp >> 6) & 0x3F));
                    buf[o++] = (char)(0x80 | (cp & 0x3F));
                } else {
                    buf[o++] = (char)(0xF0 | (cp >> 18));
                    buf[o++] = (char)(0x80 | ((cp >> 12) & 0x3F));
                    buf[o++] = (char)(0x80 | ((cp >> 6) & 0x3F));
                    buf[o++] = (char)(0x80 | (cp & 0x3F));
                }
                break;
            }
            default:
                free(buf);
                return NULL;
            }
        } else if (c < 0x80) {
            buf[o++] = (char)c;
        } else {
            uint32_t cp = 0;
            size_t n = utf8_decode((const unsigned char *)p->s + p->pos - 1,
                                   p->len - (p->pos - 1), &cp);
            if (n == 0) {
                free(buf);
                return NULL;
            }
            buf[o++] = (char)c;
            for (size_t k = 1; k < n; k++) {
                buf[o++] = p->s[p->pos + k - 1];
            }
            p->pos += n - 1;
        }
    }
    free(buf);
    return NULL;
}

static bool ollama_json_parse_literal(OllamaJsonParser *p, const char *lit) {
    size_t n = strlen(lit);
    if (p->pos + n > p->len || memcmp(p->s + p->pos, lit, n) != 0) {
        return false;
    }
    p->pos += n;
    return true;
}

static bool ollama_json_parse_number(OllamaJsonParser *p) {
    size_t i = p->pos;
    if (i < p->len && p->s[i] == '-') {
        i++;
    }
    if (i >= p->len) {
        return false;
    }
    if (p->s[i] == '0') {
        i++;
    } else if (p->s[i] >= '1' && p->s[i] <= '9') {
        i++;
        while (i < p->len && isdigit((unsigned char)p->s[i])) {
            i++;
        }
    } else {
        return false;
    }
    if (i < p->len && p->s[i] == '.') {
        i++;
        if (i >= p->len || !isdigit((unsigned char)p->s[i])) {
            return false;
        }
        while (i < p->len && isdigit((unsigned char)p->s[i])) {
            i++;
        }
    }
    if (i < p->len && (p->s[i] == 'e' || p->s[i] == 'E')) {
        i++;
        if (i < p->len && (p->s[i] == '+' || p->s[i] == '-')) {
            i++;
        }
        if (i >= p->len || !isdigit((unsigned char)p->s[i])) {
            return false;
        }
        while (i < p->len && isdigit((unsigned char)p->s[i])) {
            i++;
        }
    }
    p->pos = i;
    return true;
}

static bool ollama_json_parse_value(OllamaJsonParser *p, int sink, bool *is_string,
                                    char **string_out);

static bool ollama_json_parse_array(OllamaJsonParser *p) {
    if (p->pos >= p->len || p->s[p->pos] != '[') {
        return false;
    }
    if (++p->depth > OLLAMA_JSON_MAX_DEPTH) {
        return false;
    }
    p->pos++;
    ollama_json_skip_ws(p);
    if (p->pos < p->len && p->s[p->pos] == ']') {
        p->pos++;
        p->depth--;
        return true;
    }
    for (;;) {
        bool is_str = false;
        char *str = NULL;
        if (!ollama_json_parse_value(p, 0, &is_str, &str)) {
            free(str);
            return false;
        }
        free(str);
        ollama_json_skip_ws(p);
        if (p->pos >= p->len) {
            return false;
        }
        char c = p->s[p->pos];
        if (c == ',') {
            p->pos++;
            continue;
        }
        if (c == ']') {
            p->pos++;
            p->depth--;
            return true;
        }
        return false;
    }
}

/* sink: 0 = other, 1 = top-level response object, 2 = `message` object. */
static bool ollama_json_parse_object(OllamaJsonParser *p, int sink) {
    if (p->pos >= p->len || p->s[p->pos] != '{') {
        return false;
    }
    if (++p->depth > OLLAMA_JSON_MAX_DEPTH) {
        return false;
    }
    p->pos++;
    ollama_json_skip_ws(p);
    if (p->pos < p->len && p->s[p->pos] == '}') {
        p->pos++;
        p->depth--;
        return true;
    }
    for (;;) {
        ollama_json_skip_ws(p);
        char *key = ollama_json_parse_string(p);
        if (key == NULL) {
            return false;
        }
        ollama_json_skip_ws(p);
        if (p->pos >= p->len || p->s[p->pos] != ':') {
            free(key);
            return false;
        }
        p->pos++;
        ollama_json_skip_ws(p);
        int child_sink = 0;
        bool capture_content = false;
        bool error_key = false;
        if (sink == 1) {
            if (strcmp(key, "message") == 0) {
                child_sink = 2;
            } else if (strcmp(key, "error") == 0) {
                error_key = true;
            }
        } else if (sink == 2) {
            if (strcmp(key, "content") == 0) {
                capture_content = true;
            }
        }
        free(key);
        bool is_str = false;
        char *str = NULL;
        if (!ollama_json_parse_value(p, child_sink, &is_str, &str)) {
            free(str);
            return false;
        }
        if (error_key) {
            p->have_error = true;
        }
        if (capture_content && is_str) {
            free(p->content);
            p->content = str;
            p->have_content = true;
            str = NULL;
        }
        free(str);
        ollama_json_skip_ws(p);
        if (p->pos >= p->len) {
            return false;
        }
        char c = p->s[p->pos];
        if (c == ',') {
            p->pos++;
            continue;
        }
        if (c == '}') {
            p->pos++;
            p->depth--;
            return true;
        }
        return false;
    }
}

static bool ollama_json_parse_value(OllamaJsonParser *p, int sink, bool *is_string,
                                    char **string_out) {
    if (is_string != NULL) {
        *is_string = false;
    }
    if (string_out != NULL) {
        *string_out = NULL;
    }
    ollama_json_skip_ws(p);
    if (p->pos >= p->len) {
        return false;
    }
    char c = p->s[p->pos];
    if (c == '{') {
        return ollama_json_parse_object(p, sink);
    }
    if (c == '[') {
        return ollama_json_parse_array(p);
    }
    if (c == '"') {
        char *s = ollama_json_parse_string(p);
        if (s == NULL) {
            return false;
        }
        if (is_string != NULL) {
            *is_string = true;
        }
        if (string_out != NULL) {
            *string_out = s;
        } else {
            free(s);
        }
        return true;
    }
    if (c == 't') {
        return ollama_json_parse_literal(p, "true");
    }
    if (c == 'f') {
        return ollama_json_parse_literal(p, "false");
    }
    if (c == 'n') {
        return ollama_json_parse_literal(p, "null");
    }
    if (c == '-' || (c >= '0' && c <= '9')) {
        return ollama_json_parse_number(p);
    }
    return false;
}

static char *validate_ollama_content(const char *content, size_t input_len,
                                     const char **reason_out) {
    if (content == NULL) {
        return post_fail(reason_out, "ollama_response_invalid");
    }
    size_t raw_len = strlen(content);
    if (raw_len == 0) {
        return post_fail(reason_out, "ollama_empty_output");
    }
    if (raw_len > input_len * 2 + 128) {
        return post_fail(reason_out, "ollama_too_long");
    }
    if (memchr(content, '\0', raw_len) != NULL || !utf8_valid(content, raw_len)) {
        return post_fail(reason_out, "ollama_invalid_output");
    }
    size_t start = 0;
    size_t end = raw_len;
    while (start < end && is_ascii_space((unsigned char)content[start])) {
        start++;
    }
    while (end > start && is_ascii_space((unsigned char)content[end - 1])) {
        end--;
    }
    size_t tlen = end - start;
    if (tlen == 0) {
        return post_fail(reason_out, "ollama_empty_output");
    }
    if (!has_word_char(content + start, tlen)) {
        return post_fail(reason_out, "ollama_invalid_output");
    }
    if (contains_llama_artifact(content + start, tlen)) {
        return post_fail(reason_out, "ollama_artifact");
    }
    if (input_len >= LLAMA_MIN_GUARD_INPUT_BYTES && tlen < input_len / 4) {
        return post_fail(reason_out, "ollama_too_short");
    }
    char *result = malloc(tlen + 1);
    if (result == NULL) {
        return post_fail(reason_out, "ollama_out_of_memory");
    }
    memcpy(result, content + start, tlen);
    result[tlen] = '\0';
    return result;
}

static char *parse_ollama_response_content(const char *raw, size_t raw_len,
                                           size_t input_len, const char **reason_out) {
    size_t probe = 0;
    while (probe < raw_len &&
           (raw[probe] == ' ' || raw[probe] == '\t' || raw[probe] == '\r' ||
            raw[probe] == '\n')) {
        probe++;
    }
    if (probe >= raw_len || raw[probe] != '{') {
        return post_fail(reason_out, "ollama_response_invalid");
    }
    OllamaJsonParser p = {
        .s = raw,
        .len = raw_len,
        .pos = 0,
        .depth = 0,
        .content = NULL,
        .have_content = false,
        .have_error = false,
        .oom = false,
    };
    bool ok = ollama_json_parse_value(&p, 1, NULL, NULL);
    if (ok) {
        ollama_json_skip_ws(&p);
        if (p.pos != p.len) {
            ok = false;
        }
    }
    if (!ok) {
        free(p.content);
        if (p.oom) {
            return post_fail(reason_out, "ollama_out_of_memory");
        }
        return post_fail(reason_out, "ollama_response_invalid");
    }
    if (p.have_error) {
        free(p.content);
        return post_fail(reason_out, "ollama_response_error");
    }
    if (!p.have_content || p.content == NULL) {
        free(p.content);
        return post_fail(reason_out, "ollama_response_invalid");
    }
    char *result = validate_ollama_content(p.content, input_len, reason_out);
    free(p.content);
    return result;
}

static char *parse_ollama_response_file(const char *path, size_t input_len,
                                        const char **reason_out) {
    size_t raw_len = 0;
    char *raw = read_ollama_response_file(path, &raw_len, reason_out);
    if (raw == NULL) {
        return NULL;
    }
    char *result = parse_ollama_response_content(raw, raw_len, input_len, reason_out);
    free(raw);
    return result;
}

/* ------------------------------------------------------------------------- */
/* Provider dispatch table                                                   */
/* ------------------------------------------------------------------------- */

typedef char *(*PostRunFn)(const char *input, const char *model, const char *lang,
                           int timeout_seconds, const char *output_path,
                           const char *ollama_model, const char **reason_out);

static char *run_rules_provider(const char *input, const char *model, const char *lang,
                                int timeout_seconds, const char *output_path,
                                const char *ollama_model, const char **reason_out) {
    (void)model;
    (void)lang;
    (void)timeout_seconds;
    (void)output_path;
    (void)ollama_model;
    char *result = postprocess_rules_clean(input);
    if (result == NULL) {
        post_fail(reason_out, "out_of_memory");
    }
    return result;
}

static char *run_ollama_provider(const char *input, const char *model, const char *lang,
                                 int timeout_seconds, const char *output_path,
                                 const char *ollama_model, const char **reason_out) {
    (void)model;
    if (input == NULL || output_path == NULL || output_path[0] == '\0') {
        return post_fail(reason_out, "ollama_invalid_input");
    }
    size_t input_len = strlen(input);
    if (input_len == 0) {
        return post_fail(reason_out, "ollama_invalid_input");
    }
    if (input_len > LLAMA_MAX_INPUT_BYTES) {
        return post_fail(reason_out, "ollama_input_too_long");
    }
    if (is_all_ascii_space(input, input_len) || !utf8_valid(input, input_len)) {
        return post_fail(reason_out, "ollama_invalid_input");
    }

    char model_name[OLLAMA_MODEL_MAX_BYTES + 1];
    if (!validate_ollama_model(ollama_model, model_name, sizeof(model_name), reason_out)) {
        return NULL;
    }

    const char *env_url = getenv("SMERSH_OLLAMA_URL");
    const char *base_url =
        (env_url != NULL && env_url[0] != '\0') ? env_url : OLLAMA_DEFAULT_BASE_URL;
    if (!ollama_base_url_valid(base_url)) {
        return post_fail(reason_out, "ollama_url_rejected");
    }

    char curl_bin[POST_PATH_MAX];
    if (!resolve_curl_bin(curl_bin, sizeof(curl_bin))) {
        return post_fail(reason_out, "ollama_curl_missing");
    }

    char req_path[POST_PATH_MAX];
    char resp_path[POST_PATH_MAX];
    if (!append_suffix(output_path, ".ollama-req", req_path, sizeof(req_path)) ||
        !append_suffix(output_path, ".ollama-resp", resp_path, sizeof(resp_path))) {
        return post_fail(reason_out, "ollama_path_too_long");
    }

    size_t n_predict = ollama_n_predict_for_input(input_len);
    const char *sys = select_system_prompt(input, input_len, lang);
    size_t request_len = 0;
    char *request = build_ollama_request_json(model_name, sys, input, input_len, n_predict,
                                              &request_len);
    if (request == NULL) {
        return post_fail(reason_out, "ollama_out_of_memory");
    }
    if (!write_private_temp_file(req_path, request, request_len)) {
        free(request);
        unlink_temp_files(req_path, resp_path);
        return post_fail(reason_out, "ollama_request_write_failed");
    }
    free(request);
    if (!create_private_temp_file(resp_path)) {
        unlink_temp_files(req_path, resp_path);
        return post_fail(reason_out, "ollama_response_create_failed");
    }

    char chat_url[POST_PATH_MAX];
    int cun = snprintf(chat_url, sizeof(chat_url), "%s/api/chat", base_url);
    char data_arg[POST_PATH_MAX];
    int dan = snprintf(data_arg, sizeof(data_arg), "@%s", req_path);
    long long budget_ms = post_child_budget_ms(timeout_seconds);
    char max_time[32];
    int mtn = snprintf(max_time, sizeof(max_time), "%lld.%03lld", budget_ms / 1000LL,
                       budget_ms % 1000LL);
    if (cun < 0 || (size_t)cun >= sizeof(chat_url) || dan < 0 ||
        (size_t)dan >= sizeof(data_arg) || mtn <= 0 || (size_t)mtn >= sizeof(max_time)) {
        unlink_temp_files(req_path, resp_path);
        return post_fail(reason_out, "ollama_path_too_long");
    }

    const char *argv[32];
    int n = 0;
    argv[n++] = curl_bin;
    /* -q must be argv[1]: curl reads ~/.curlrc before other options and a
       config file could add URLs/options and leak the transcript. */
    argv[n++] = "-q";
    argv[n++] = "--silent";
    argv[n++] = "--show-error";
    argv[n++] = "--fail";
    argv[n++] = "--max-redirs";
    argv[n++] = "0";
    argv[n++] = "--noproxy";
    argv[n++] = "*";
    argv[n++] = "--proto";
    argv[n++] = "=http";
    argv[n++] = "--connect-timeout";
    argv[n++] = "3";
    argv[n++] = "--max-time";
    argv[n++] = max_time;
    argv[n++] = "-H";
    argv[n++] = "Content-Type: application/json";
    argv[n++] = "--data-binary";
    argv[n++] = data_arg;
    argv[n++] = chat_url;
    argv[n] = NULL;

    const char *run_reason = NULL;
    int status = 0;
    bool killed_by_helper = false;
    bool ran = run_helper_child(curl_bin, argv, resp_path, timeout_seconds, "ollama_timeout",
                                &status, &run_reason, &killed_by_helper);
    char *result = NULL;
    const char *fail_reason = run_reason;
    if (ran) {
        if (WIFEXITED(status) && WEXITSTATUS(status) == 0) {
            const char *val_reason = NULL;
            result = parse_ollama_response_file(resp_path, input_len, &val_reason);
            if (result == NULL) {
                fail_reason = val_reason;
            }
        } else if (WIFEXITED(status) && WEXITSTATUS(status) == 28) {
            fail_reason = "ollama_timeout";
        } else {
            fail_reason = "ollama_curl_failed";
        }
    } else if (killed_by_helper) {
        fail_reason = "ollama_timeout";
    } else if (run_reason == NULL) {
        fail_reason = "ollama_spawn_failed";
    } else if (strcmp(run_reason, "spawn_failed") == 0) {
        fail_reason = "ollama_spawn_failed";
    } else if (strcmp(run_reason, "waitpid_failed") == 0) {
        fail_reason = "ollama_waitpid_failed";
    }
    unlink_temp_files(req_path, resp_path);
    if (result == NULL) {
        return post_fail(reason_out,
                         fail_reason != NULL ? fail_reason : "ollama_response_invalid");
    }
    return result;
}

typedef struct {
    PostProvider id;
    const char *name;
    PostRunFn run;
} PostProviderEntry;

static const PostProviderEntry g_providers[] = {
    {POST_PROVIDER_RULES, "rules", run_rules_provider},
    {POST_PROVIDER_LLAMA, "llama", run_llama_provider},
    {POST_PROVIDER_OLLAMA, "ollama", run_ollama_provider},
};

static const PostProviderEntry *find_provider(PostProvider provider) {
    size_t count = sizeof(g_providers) / sizeof(g_providers[0]);
    for (size_t i = 0; i < count; i++) {
        if (g_providers[i].id == provider) {
            return &g_providers[i];
        }
    }
    return NULL;
}

bool postprocess_run(PostProvider provider, PostModel model, const char *lang,
                     const char *input, int timeout_seconds, const char *output_path,
                     const char *ollama_model, PostRunInfo *info, char **out) {
    if (info != NULL) {
        info->provider = POST_PROVIDER_RULES;
        info->fallback_reason = NULL;
    }
    if (input == NULL || out == NULL) {
        return false;
    }
    *out = NULL;
    const char *model_name = post_model_name(model);
    const char *language = (lang != NULL) ? lang : "auto";

    const char *fallback_reason = NULL;
    const PostProviderEntry *entry = find_provider(provider);
    if (entry != NULL && entry->run != NULL) {
        const char *run_reason = NULL;
        char *result = entry->run(input, model_name, language, timeout_seconds, output_path,
                                  ollama_model, &run_reason);
        if (result != NULL) {
            *out = result;
            if (info != NULL) {
                info->provider = entry->id;
                info->fallback_reason = NULL;
            }
            return true;
        }
        fallback_reason = (run_reason != NULL) ? run_reason : "provider_unavailable";
    } else {
        fallback_reason = "provider_unavailable";
    }

    /* Fallback order: selected provider -> rule-based cleaner. */
    const PostProviderEntry *rules = find_provider(POST_PROVIDER_RULES);
    if (rules == NULL || rules->run == NULL) {
        return false;
    }
    const char *rules_reason = NULL;
    char *result = rules->run(input, model_name, language, timeout_seconds, output_path,
                              ollama_model, &rules_reason);
    if (result == NULL) {
        return false;
    }
    *out = result;
    if (info != NULL) {
        info->provider = POST_PROVIDER_RULES;
        info->fallback_reason = (provider == POST_PROVIDER_RULES) ? NULL : fallback_reason;
    }
    return true;
}
