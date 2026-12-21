/*
 * Post-processing providers and the conservative rule-based text cleaner.
 *
 * Pure C, no third-party dependencies. The helper owns post-processing; the
 * daemon only runs the helper as a separate process.
 */
#include "postprocess.h"

#include <ctype.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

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

/* True when `s[0..len)` contains at least one letter or digit. */
static bool has_word_char(const char *s, size_t len) {
    size_t i = 0;
    while (i < len) {
        uint32_t cp = 0;
        size_t n = utf8_decode((const unsigned char *)s + i, len - i, &cp);
        if (n == 0) {
            i++;
            continue;
        }
        if (cp_is_word(cp)) {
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
/* Provider dispatch table                                                   */
/* ------------------------------------------------------------------------- */

typedef char *(*PostRunFn)(const char *input, const char *model, const char *lang);

static char *run_rules_provider(const char *input, const char *model, const char *lang) {
    (void)model;
    (void)lang;
    return postprocess_rules_clean(input);
}

/* M2/M4 replace/implement these. Returning NULL means "provider unavailable";
   postprocess_run then falls back to the rule-based cleaner. */
static char *run_llama_provider(const char *input, const char *model, const char *lang) {
    (void)input;
    (void)model;
    (void)lang;
    return NULL;
}

static char *run_ollama_provider(const char *input, const char *model, const char *lang) {
    (void)input;
    (void)model;
    (void)lang;
    return NULL;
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
                     const char *input, char **out) {
    if (input == NULL || out == NULL) {
        return false;
    }
    *out = NULL;
    const char *model_name = post_model_name(model);
    const char *language = (lang != NULL) ? lang : "auto";

    const PostProviderEntry *entry = find_provider(provider);
    if (entry != NULL && entry->run != NULL) {
        char *result = entry->run(input, model_name, language);
        if (result != NULL) {
            *out = result;
            return true;
        }
    }

    /* Fallback order: selected provider -> rule-based cleaner. */
    const PostProviderEntry *rules = find_provider(POST_PROVIDER_RULES);
    if (rules == NULL || rules->run == NULL) {
        return false;
    }
    char *result = rules->run(input, model_name, language);
    if (result == NULL) {
        return false;
    }
    *out = result;
    return true;
}
