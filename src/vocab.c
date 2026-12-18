#define _DARWIN_C_SOURCE
#include "vocab.h"

#include <ctype.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static void vocab_config_path(char *dst, size_t cap, const char *name) {
    const char *home = getenv("HOME");
    if (home == NULL || home[0] == '\0') {
        home = "/tmp";
    }
    snprintf(dst, cap, "%s/.config/smersh/%s", home, name);
}

char *vocab_read_file(const char *path, size_t *out_len) {
    FILE *file = fopen(path, "rb");
    if (file == NULL) {
        return NULL;
    }
    if (fseek(file, 0, SEEK_END) != 0) {
        fclose(file);
        return NULL;
    }
    long size = ftell(file);
    if (size < 0) {
        fclose(file);
        return NULL;
    }
    fseek(file, 0, SEEK_SET);
    char *buffer = malloc((size_t)size + 1);
    if (buffer == NULL) {
        fclose(file);
        return NULL;
    }
    size_t read = fread(buffer, 1, (size_t)size, file);
    buffer[read] = '\0';
    fclose(file);
    if (out_len != NULL) {
        *out_len = read;
    }
    return buffer;
}

bool vocab_write_file(const char *path, const char *data, size_t len) {
    FILE *file = fopen(path, "wb");
    if (file == NULL) {
        return false;
    }
    bool ok = fwrite(data, 1, len, file) == len;
    if (fclose(file) != 0) {
        ok = false;
    }
    return ok;
}

static char *trim_range_dup(const char *start, size_t len) {
    while (len > 0 && isspace((unsigned char)start[0])) {
        start++;
        len--;
    }
    while (len > 0 && isspace((unsigned char)start[len - 1])) {
        len--;
    }
    char *copy = malloc(len + 1);
    if (copy == NULL) {
        return NULL;
    }
    memcpy(copy, start, len);
    copy[len] = '\0';
    return copy;
}

char *vocab_read_prompt(void) {
    char path[4096];
    vocab_config_path(path, sizeof(path), "vocab.txt");
    char *raw = vocab_read_file(path, NULL);
    if (raw == NULL) {
        return NULL;
    }

    size_t cap = strlen(raw) + 2;
    char *out = malloc(cap);
    if (out == NULL) {
        free(raw);
        return NULL;
    }
    size_t length = 0;
    bool pending_space = false;
    char *line = raw;
    while (line != NULL && *line != '\0') {
        char *next = strchr(line, '\n');
        if (next != NULL) {
            *next = '\0';
        }
        const char *trimmed = line;
        while (*trimmed == ' ' || *trimmed == '\t' || *trimmed == '\r') {
            trimmed++;
        }
        if (*trimmed != '\0' && *trimmed != '#') {
            for (const char *p = trimmed; *p != '\0'; p++) {
                if (isspace((unsigned char)*p)) {
                    pending_space = length > 0;
                    continue;
                }
                if (pending_space && length + 1 < cap) {
                    out[length++] = ' ';
                }
                pending_space = false;
                if (length + 1 >= cap) {
                    break;
                }
                out[length++] = *p;
            }
        }
        line = next ? next + 1 : NULL;
    }
    free(raw);
    out[length] = '\0';

    /* Whisper's prompt budget is half of n_text_ctx (224 tokens). Keep a
     * compact list and cut at a word boundary to stay well below it. */
    const size_t limit = 600;
    if (length > limit) {
        size_t cut = limit;
        while (cut > 0 && out[cut - 1] != ' ') {
            cut--;
        }
        if (cut == 0) {
            cut = limit;
            while (cut > 0 && ((unsigned char)out[cut] & 0xC0) == 0x80) {
                cut--;
            }
            if (cut > 0) {
                cut--;
            }
        }
        length = cut;
        out[length] = '\0';
    }
    while (length > 0 && isspace((unsigned char)out[length - 1])) {
        out[length - 1] = '\0';
        length--;
    }
    if (length == 0) {
        free(out);
        return NULL;
    }
    return out;
}

void replacements_free(SmershReplacements *set) {
    if (set == NULL) {
        return;
    }
    for (size_t i = 0; i < set->count; i++) {
        free(set->items[i].from);
        free(set->items[i].to);
    }
    free(set->items);
    set->items = NULL;
    set->count = 0;
}

bool replacements_load(SmershReplacements *set) {
    set->items = NULL;
    set->count = 0;

    char path[4096];
    vocab_config_path(path, sizeof(path), "replacements");
    char *raw = vocab_read_file(path, NULL);
    if (raw == NULL) {
        return true;
    }

    char *line = raw;
    while (line != NULL && *line != '\0') {
        char *next = strchr(line, '\n');
        if (next != NULL) {
            *next = '\0';
        }
        const char *trimmed = line;
        while (*trimmed == ' ' || *trimmed == '\t' || *trimmed == '\r') {
            trimmed++;
        }
        if (*trimmed != '\0' && *trimmed != '#') {
            const char *eq = strchr(trimmed, '=');
            if (eq != NULL) {
                char *from = trim_range_dup(trimmed, (size_t)(eq - trimmed));
                char *to = trim_range_dup(eq + 1, strlen(eq + 1));
                if (from != NULL && to != NULL && from[0] != '\0') {
                    SmershReplacement *grown = realloc(
                        set->items, (set->count + 1) * sizeof(SmershReplacement));
                    if (grown == NULL) {
                        free(from);
                        free(to);
                        free(raw);
                        replacements_free(set);
                        return false;
                    }
                    set->items = grown;
                    set->items[set->count].from = from;
                    set->items[set->count].to = to;
                    set->count++;
                } else {
                    free(from);
                    free(to);
                }
            }
        }
        line = next ? next + 1 : NULL;
    }
    free(raw);
    return true;
}

/* Returns NULL when the literal does not occur. */
static char *replace_all_once(const char *text, const char *from, const char *to) {
    size_t from_len = strlen(from);
    if (from_len == 0) {
        return NULL;
    }
    size_t count = 0;
    const char *p = text;
    while ((p = strstr(p, from)) != NULL) {
        count++;
        p += from_len;
    }
    if (count == 0) {
        return NULL;
    }
    size_t text_len = strlen(text);
    size_t to_len = strlen(to);
    size_t new_len = text_len - count * from_len + count * to_len;
    char *out = malloc(new_len + 1);
    if (out == NULL) {
        return NULL;
    }
    char *write = out;
    p = text;
    for (size_t i = 0; i < count; i++) {
        const char *hit = strstr(p, from);
        size_t prefix = (size_t)(hit - p);
        memcpy(write, p, prefix);
        write += prefix;
        memcpy(write, to, to_len);
        write += to_len;
        p = hit + from_len;
    }
    strcpy(write, p);
    return out;
}

char *replacements_apply(const SmershReplacements *set, const char *text) {
    char *current = strdup(text != NULL ? text : "");
    if (current == NULL || set == NULL) {
        return current;
    }
    for (size_t i = 0; i < set->count; i++) {
        const SmershReplacement *rule = &set->items[i];
        if (rule->from[0] == '\0') {
            continue;
        }
        char *next = replace_all_once(current, rule->from, rule->to);
        if (next != NULL) {
            free(current);
            current = next;
        }
    }
    return current;
}

typedef struct {
    char *data;
    size_t length;
    size_t capacity;
} StrBuf;

static bool sb_append(StrBuf *buf, const char *data, size_t len) {
    if (buf->length + len + 1 > buf->capacity) {
        size_t cap = buf->capacity == 0 ? 256 : buf->capacity;
        while (cap < buf->length + len + 1) {
            cap *= 2;
        }
        char *grown = realloc(buf->data, cap);
        if (grown == NULL) {
            return false;
        }
        buf->data = grown;
        buf->capacity = cap;
    }
    memcpy(buf->data + buf->length, data, len);
    buf->length += len;
    buf->data[buf->length] = '\0';
    return true;
}

typedef struct {
    const char *content;
    size_t content_len;
    const char *newline;
    size_t newline_len;
} SubLine;

static bool contains_timing(const char *s, size_t len) {
    if (len < 3) {
        return false;
    }
    for (size_t i = 0; i + 2 < len; i++) {
        if (s[i] == '-' && s[i + 1] == '-' && s[i + 2] == '>') {
            return true;
        }
    }
    return false;
}

char *replacements_apply_subtitles(const SmershReplacements *set,
                                   const char *text, bool vtt) {
    if (text == NULL) {
        return strdup("");
    }
    size_t count = 0;
    size_t cap = 32;
    SubLine *lines = malloc(cap * sizeof(SubLine));
    if (lines == NULL) {
        return strdup(text);
    }

    size_t length = strlen(text);
    size_t pos = 0;
    while (pos < length) {
        size_t line_start = pos;
        const char *nl = memchr(text + pos, '\n', length - pos);
        size_t nl_pos = nl != NULL ? (size_t)(nl - text) : length;
        size_t raw_len = nl_pos - line_start;
        size_t content_len = raw_len;
        if (content_len > 0 && text[line_start + content_len - 1] == '\r') {
            content_len--;
        }
        size_t newline_len = (nl != NULL ? 1 : 0) + (content_len < raw_len ? 1 : 0);
        if (count == cap) {
            cap *= 2;
            SubLine *grown = realloc(lines, cap * sizeof(SubLine));
            if (grown == NULL) {
                free(lines);
                return strdup(text);
            }
            lines = grown;
        }
        lines[count].content = text + line_start;
        lines[count].content_len = content_len;
        lines[count].newline = text + line_start + content_len;
        lines[count].newline_len = newline_len;
        count++;
        pos = nl != NULL ? nl_pos + 1 : length;
    }

    StrBuf out = {0};
    if (!sb_append(&out, "", 0)) {
        free(lines);
        return strdup(text);
    }
    for (size_t i = 0; i < count; i++) {
        const SubLine *line = &lines[i];
        char *trimmed = trim_range_dup(line->content, line->content_len);
        if (trimmed == NULL) {
            continue;
        }
        bool skip = trimmed[0] == '\0' || contains_timing(line->content, line->content_len);
        if (!skip && vtt) {
            if (strncmp(trimmed, "WEBVTT", 6) == 0 &&
                (trimmed[6] == '\0' || trimmed[6] == ' ' || trimmed[6] == '\t')) {
                skip = true;
            } else if ((strncmp(trimmed, "NOTE", 4) == 0 &&
                        (trimmed[4] == '\0' || trimmed[4] == ' ' || trimmed[4] == '\t')) ||
                       strcmp(trimmed, "STYLE") == 0 || strcmp(trimmed, "REGION") == 0) {
                skip = true;
            } else if (i + 1 < count &&
                       contains_timing(lines[i + 1].content, lines[i + 1].content_len)) {
                skip = true; /* cue identifier */
            }
        } else if (!skip) {
            bool all_digits = true;
            for (const char *d = trimmed; *d != '\0'; d++) {
                if (!isdigit((unsigned char)*d)) {
                    all_digits = false;
                    break;
                }
            }
            if (all_digits) {
                skip = true;
            }
        }

        if (skip) {
            sb_append(&out, line->content, line->content_len);
        } else {
            char *line_copy = strndup(line->content, line->content_len);
            char *replaced = line_copy != NULL
                ? replacements_apply(set, line_copy)
                : NULL;
            if (replaced != NULL) {
                sb_append(&out, replaced, strlen(replaced));
                free(replaced);
            } else {
                sb_append(&out, line->content, line->content_len);
            }
            free(line_copy);
        }
        if (line->newline_len > 0) {
            sb_append(&out, line->newline, line->newline_len);
        }
        free(trimmed);
    }
    free(lines);
    if (out.data == NULL) {
        return strdup(text);
    }
    return out.data;
}

static char *json_escape_match(const char *s) {
    StrBuf out = {0};
    if (!sb_append(&out, "", 0)) {
        return NULL;
    }
    for (const unsigned char *p = (const unsigned char *)s; *p != '\0'; p++) {
        switch (*p) {
        case '"': sb_append(&out, "\\\"", 2); break;
        case '\\': sb_append(&out, "\\\\", 2); break;
        case '\n': sb_append(&out, "\\n", 2); break;
        case '\r': sb_append(&out, "\\r", 2); break;
        case '\t': sb_append(&out, "\\t", 2); break;
        case '\b': sb_append(&out, "\\b", 2); break;
        case '\f': sb_append(&out, "\\f", 2); break;
        default:
            if (*p < 0x20) {
                char escaped[8];
                snprintf(escaped, sizeof(escaped), "\\u%04x", *p);
                sb_append(&out, escaped, 6);
            } else {
                sb_append(&out, (const char *)p, 1);
            }
            break;
        }
    }
    return out.data;
}

static char *apply_json_inner(const SmershReplacements *set,
                              const char *inner, size_t len) {
    char *current = strndup(inner, len);
    if (current == NULL || set == NULL) {
        return current;
    }
    for (size_t i = 0; i < set->count; i++) {
        const SmershReplacement *rule = &set->items[i];
        if (rule->from[0] == '\0') {
            continue;
        }
        char *from = json_escape_match(rule->from);
        char *to = json_escape_match(rule->to);
        if (from != NULL && to != NULL) {
            char *next = replace_all_once(current, from, to);
            if (next != NULL) {
                free(current);
                current = next;
            }
        }
        free(from);
        free(to);
    }
    return current;
}

/* Returns index of closing quote or len if unterminated. */
static size_t scan_json_string(const char *text, size_t len, size_t quote_index) {
    size_t i = quote_index + 1;
    while (i < len) {
        if (text[i] == '\\') {
            i += 2;
            continue;
        }
        if (text[i] == '"') {
            return i;
        }
        i++;
    }
    return len;
}

char *replacements_apply_json(const SmershReplacements *set, const char *text) {
    if (text == NULL) {
        return strdup("");
    }
    if (set == NULL || set->count == 0) {
        return strdup(text);
    }
    StrBuf out = {0};
    if (!sb_append(&out, "", 0)) {
        return strdup(text);
    }
    size_t len = strlen(text);
    size_t copy_from = 0;
    size_t i = 0;
    while (i < len) {
        if (text[i] != '"') {
            i++;
            continue;
        }
        size_t close = scan_json_string(text, len, i);
        if (close >= len) {
            break;
        }
        size_t token_len = close - i - 1;
        bool is_text_key = token_len == 4 && memcmp(text + i + 1, "text", 4) == 0;
        if (is_text_key) {
            size_t p = close + 1;
            while (p < len && isspace((unsigned char)text[p])) p++;
            if (p < len && text[p] == ':') {
                p++;
                while (p < len && isspace((unsigned char)text[p])) p++;
                if (p < len && text[p] == '"') {
                    size_t value_close = scan_json_string(text, len, p);
                    if (value_close < len) {
                        sb_append(&out, text + copy_from, p + 1 - copy_from);
                        char *inner = apply_json_inner(set, text + p + 1,
                                                       value_close - p - 1);
                        if (inner != NULL) {
                            sb_append(&out, inner, strlen(inner));
                            free(inner);
                        } else {
                            sb_append(&out, text + p + 1, value_close - p - 1);
                        }
                        copy_from = value_close;
                        i = value_close + 1;
                        continue;
                    }
                }
            }
        }
        i = close + 1;
    }
    if (copy_from < len) {
        sb_append(&out, text + copy_from, len - copy_from);
    }
    return out.data != NULL ? out.data : strdup(text);
}
