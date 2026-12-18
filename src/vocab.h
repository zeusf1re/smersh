/*
 * Vocabulary prompt and post-recognition replacements shared by the daemon
 * and smersh-cli. Files:
 *   ~/.config/smersh/vocab.txt     initial prompt for whisper
 *   ~/.config/smersh/replacements  lines "from=to", applied top to bottom
 */
#ifndef SMERSH_VOCAB_H
#define SMERSH_VOCAB_H

#include <stdbool.h>
#include <stddef.h>

typedef struct {
    char *from;
    char *to;
} SmershReplacement;

typedef struct {
    SmershReplacement *items;
    size_t count;
} SmershReplacements;

/* Returns malloc'd prompt text or NULL when vocab.txt is absent/empty. */
char *vocab_read_prompt(void);

/* Loads replacement rules; returns false only on allocation failure. */
bool replacements_load(SmershReplacements *set);
void replacements_free(SmershReplacements *set);

/* Applies literal, case-sensitive replacements in file order. */
char *replacements_apply(const SmershReplacements *set, const char *text);

/* Applies replacements to subtitle text lines only (skips cue numbers,
 * timestamps, WEBVTT/NOTE/STYLE headers). Returns malloc'd text. */
char *replacements_apply_subtitles(const SmershReplacements *set,
                                   const char *text, bool vtt);

/* Applies replacements to JSON "text" string values only. Returns malloc'd
 * JSON text. */
char *replacements_apply_json(const SmershReplacements *set, const char *text);

/* Small file helpers used by the CLI. Return malloc'd buffer or NULL. */
char *vocab_read_file(const char *path, size_t *out_len);
bool vocab_write_file(const char *path, const char *data, size_t len);

#endif
