/*
 * Smersh — common definitions: paths, config, logging, process helpers.
 */
#ifndef SMERSH_COMMON_H
#define SMERSH_COMMON_H

#include <stdbool.h>
#include <stddef.h>
#include <sys/types.h>

#ifndef SMERSH_PATH_MAX
#define SMERSH_PATH_MAX 4096
#endif

#define SMERSH_VERSION "1.5.0"
#define SMERSH_MODEL_NAME "ggml-large-v3-turbo-q5_0.bin"
#define SMERSH_SAMPLE_RATE 16000
#define SMERSH_CHANNELS 1
#define SMERSH_BITS 16

typedef struct {
    char lang[32];
    int max_seconds;
    int paste;
    int sounds;
    int threads;
    int history;
    int history_days;
    int post_enabled;
    char post_provider[16];
    char post_model[16];
    char post_ollama_model[256];
    int post_timeout;
    char ui_lang[16];
    char model[SMERSH_PATH_MAX];
    char whisper[SMERSH_PATH_MAX];
    char contents_dir[SMERSH_PATH_MAX]; /* .../Smersh.app/Contents */
} smersh_config;

extern smersh_config g_cfg;

/* Paths, logging. */
void paths_init(void);
void log_init(void);
void log_info(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
void log_warn(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
void log_error(const char *fmt, ...) __attribute__((format(printf, 1, 2)));

/* Config file: ~/.config/smersh/config, key=value. */
void config_load(void);

/* Dictation history: ~/.local/share/smersh/history.jsonl. */
void history_append(const char *text, const char *lang, double duration);
void history_prune(void);

/* Small fs helpers. */
void mkdir_p(const char *path, int mode);
bool file_exists(const char *path);
char *read_text_file(const char *path, size_t *out_len);
bool write_text_file(const char *path, const char *data, size_t len);

/* Process helpers. */
pid_t spawn_detached(const char *path, const char *const argv[]);
pid_t spawn_and_wait(const char *path, const char *const argv[], int timeout_seconds);
void reap_children(void);
void kill_all_children(void);

/* Misc. */
void trim_in_place(char *s);
void collapse_whitespace(char *s);
char *clean_transcript(char *raw);

#endif
