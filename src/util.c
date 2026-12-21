/*
 * Smersh — paths, logging, config parsing and small process helpers.
 */
#define _DARWIN_C_SOURCE
#include "common.h"

#include <errno.h>
#include <fcntl.h>
#include <mach-o/dyld.h>
#include <pthread.h>
#include <pwd.h>
#include <signal.h>
#include <spawn.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <ctype.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

extern char **environ;

smersh_config g_cfg;

static char g_home[SMERSH_PATH_MAX];
static char g_state_dir[SMERSH_PATH_MAX];
static char g_history_path[SMERSH_PATH_MAX];
static char g_config_path[SMERSH_PATH_MAX];
static pthread_mutex_t g_log_lock = PTHREAD_MUTEX_INITIALIZER;
static FILE *g_log_file = NULL;

/* Children we should reap eventually (sounds, notifications). */
#define MAX_CHILDREN 32
static pid_t g_children[MAX_CHILDREN];
static int g_children_count = 0;
static pthread_mutex_t g_children_lock = PTHREAD_MUTEX_INITIALIZER;

static void path_join(char *dst, size_t cap, const char *a, const char *b) {
    if (a[0] == '\0') {
        snprintf(dst, cap, "%s", b);
        return;
    }
    size_t n = strlen(a);
    snprintf(dst, cap, "%s%s%s", a, (n > 0 && a[n - 1] == '/') ? "" : "/", b);
}

static void real_executable_dir(char *dir, size_t cap) {
    char exe[SMERSH_PATH_MAX];
    uint32_t size = sizeof(exe);
    if (_NSGetExecutablePath(exe, &size) != 0) {
        snprintf(dir, cap, ".");
        return;
    }
    char resolved[SMERSH_PATH_MAX];
    if (realpath(exe, resolved) == NULL) {
        snprintf(resolved, sizeof(resolved), "%s", exe);
    }
    char *slash = strrchr(resolved, '/');
    if (slash != NULL) {
        *slash = '\0';
    }
    snprintf(dir, cap, "%s", resolved);
}

void paths_init(void) {
    const char *home = getenv("HOME");
    if (home == NULL || home[0] == '\0') {
        struct passwd *pw = getpwuid(getuid());
        home = (pw != NULL) ? pw->pw_dir : "/tmp";
    }
    snprintf(g_home, sizeof(g_home), "%s", home);

    char exe_dir[SMERSH_PATH_MAX];
    real_executable_dir(exe_dir, sizeof(exe_dir));

    /* exe_dir is .../Contents/MacOS; strip MacOS to get Contents. */
    char contents[SMERSH_PATH_MAX];
    snprintf(contents, sizeof(contents), "%s", exe_dir);
    char *slash = strrchr(contents, '/');
    if (slash != NULL) {
        *slash = '\0';
    }
    snprintf(g_cfg.contents_dir, sizeof(g_cfg.contents_dir), "%s", contents);

    path_join(g_state_dir, sizeof(g_state_dir), g_home, ".local/state/smersh");
    mkdir_p(g_state_dir, 0755);

    char config_dir[SMERSH_PATH_MAX];
    path_join(config_dir, sizeof(config_dir), g_home, ".config/smersh");
    mkdir_p(config_dir, 0755);
    path_join(g_config_path, sizeof(g_config_path), config_dir, "config");

    char history_dir[SMERSH_PATH_MAX];
    path_join(history_dir, sizeof(history_dir), g_home, ".local/share/smersh");
    mkdir_p(history_dir, 0755);
    path_join(g_history_path, sizeof(g_history_path), history_dir, "history.jsonl");

    pthread_mutex_lock(&g_children_lock);
    g_children_count = 0;
    pthread_mutex_unlock(&g_children_lock);
}

void log_init(void) {
    char log_path[SMERSH_PATH_MAX];
    path_join(log_path, sizeof(log_path), g_state_dir, "smersh.log");
    g_log_file = fopen(log_path, "a");
    if (g_log_file != NULL) {
        setvbuf(g_log_file, NULL, _IOLBF, 0);
    }
}

static void log_vwrite(const char *level, const char *fmt, va_list ap) {
    char msg[2048];
    vsnprintf(msg, sizeof(msg), fmt, ap);

    char stamp[64];
    time_t now = time(NULL);
    struct tm tm_now;
    localtime_r(&now, &tm_now);
    strftime(stamp, sizeof(stamp), "%Y-%m-%d %H:%M:%S", &tm_now);

    pthread_mutex_lock(&g_log_lock);
    if (g_log_file != NULL) {
        fprintf(g_log_file, "%s [%s] %s\n", stamp, level, msg);
        fflush(g_log_file);
    }
    pthread_mutex_unlock(&g_log_lock);

    if (getenv("SMERSH_STDERR") != NULL) {
        fprintf(stderr, "%s [%s] %s\n", stamp, level, msg);
    }
}

void log_info(const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    log_vwrite("info", fmt, ap);
    va_end(ap);
}

void log_warn(const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    log_vwrite("warn", fmt, ap);
    va_end(ap);
}

void log_error(const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    log_vwrite("error", fmt, ap);
    va_end(ap);
}

void mkdir_p(const char *path, int mode) {
    char tmp[SMERSH_PATH_MAX];
    snprintf(tmp, sizeof(tmp), "%s", path);
    size_t len = strlen(tmp);
    if (len == 0) {
        return;
    }
    for (size_t i = 1; i < len; i++) {
        if (tmp[i] == '/') {
            tmp[i] = '\0';
            mkdir(tmp, (mode_t)mode);
            tmp[i] = '/';
        }
    }
    mkdir(tmp, (mode_t)mode);
}

bool file_exists(const char *path) {
    struct stat st;
    return (path != NULL && path[0] != '\0' && stat(path, &st) == 0 && S_ISREG(st.st_mode));
}

char *read_text_file(const char *path, size_t *out_len) {
    FILE *f = fopen(path, "rb");
    if (f == NULL) {
        return NULL;
    }
    if (fseek(f, 0, SEEK_END) != 0) {
        fclose(f);
        return NULL;
    }
    long sz = ftell(f);
    if (sz < 0 || sz > (64 * 1024 * 1024)) {
        fclose(f);
        return NULL;
    }
    rewind(f);
    char *buf = malloc((size_t)sz + 1);
    if (buf == NULL) {
        fclose(f);
        return NULL;
    }
    size_t got = fread(buf, 1, (size_t)sz, f);
    fclose(f);
    buf[got] = '\0';
    if (out_len != NULL) {
        *out_len = got;
    }
    return buf;
}

bool write_text_file(const char *path, const char *data, size_t len) {
    FILE *f = fopen(path, "wb");
    if (f == NULL) {
        return false;
    }
    bool ok = (fwrite(data, 1, len, f) == len);
    if (fclose(f) != 0) {
        ok = false;
    }
    return ok;
}

void trim_in_place(char *s) {
    if (s == NULL) {
        return;
    }
    char *start = s;
    while (*start == ' ' || *start == '\t' || *start == '\r' || *start == '\n') {
        start++;
    }
    if (start != s) {
        memmove(s, start, strlen(start) + 1);
    }
    size_t len = strlen(s);
    while (len > 0) {
        char c = s[len - 1];
        if (c != ' ' && c != '\t' && c != '\r' && c != '\n') {
            break;
        }
        s[--len] = '\0';
    }
}

void collapse_whitespace(char *s) {
    if (s == NULL) {
        return;
    }
    char *w = s;
    bool pending_space = false;
    for (char *r = s; *r != '\0'; r++) {
        unsigned char c = (unsigned char)*r;
        if (c == ' ' || c == '\t' || c == '\r' || c == '\n') {
            pending_space = (w != s);
            continue;
        }
        if (pending_space) {
            *w++ = ' ';
            pending_space = false;
        }
        *w++ = (char)c;
    }
    *w = '\0';
}

static bool transcript_is_noise(const char *s) {
    /* No letters or digits at all: punctuation, music notes, brackets. */
    bool has_alnum = false;
    for (const unsigned char *p = (const unsigned char *)s; *p != '\0'; p++) {
        if (isalnum(*p) || *p >= 0x80) {
            has_alnum = true;
            break;
        }
    }
    if (!has_alnum) {
        return true;
    }

    static const char *known[] = {
        "[BLANK_AUDIO]",
        "[blank_audio]",
        "(music)",
        "(Music)",
        "[Music]",
        "[MUSIC]",
        "[Музыка]",
        "[музыка]",
        "[аплодисменты]",
        "[Аплодисменты]",
        "Продолжение следует...",
        "Продолжение следует",
        "Субтитры создавал DimaTorzok",
        "Субтитры делал DimaTorzok",
        "Субтитры создал DimaTorzok",
        "Субтитры создавал DimaTorzok.",
        "Редактор субтитров А.Синецкая",
        "Корректор А.Синецкая",
        "Спасибо за просмотр!",
        "Спасибо за просмотр",
        "Подписывайтесь на канал",
        "Amara.org",
        "www.amara.org",
    };
    for (size_t i = 0; i < sizeof(known) / sizeof(known[0]); i++) {
        if (strcasecmp(s, known[i]) == 0) {
            return true;
        }
    }
    return false;
}

char *clean_transcript(char *raw) {
    if (raw == NULL) {
        return NULL;
    }
    /* Strip UTF-8 BOM. */
    char *start = raw;
    if ((unsigned char)start[0] == 0xEF && (unsigned char)start[1] == 0xBB &&
        (unsigned char)start[2] == 0xBF) {
        start += 3;
    }
    trim_in_place(start);
    collapse_whitespace(start);
    trim_in_place(start);
    if (start[0] == '\0' || transcript_is_noise(start)) {
        return strdup("");
    }
    /* Strip a leading/trailing unmatched bracket marker such as [BLANK_AUDIO]. */
    size_t len = strlen(start);
    if (len >= 2 && start[0] == '[' && start[len - 1] == ']') {
        return strdup("");
    }
    return strdup(start);
}

static void config_set_int(const char *value, int *dst) {
    char *end = NULL;
    long v = strtol(value, &end, 10);
    if (end != NULL && end != value) {
        *dst = (int)v;
    }
}

void config_load(void) {
    snprintf(g_cfg.lang, sizeof(g_cfg.lang), "ru");
    g_cfg.max_seconds = 120;
    g_cfg.paste = 1;
    g_cfg.sounds = 1;
    g_cfg.threads = 4;
    g_cfg.history = 1;
    g_cfg.history_days = 90;
    g_cfg.post_enabled = 0;
    snprintf(g_cfg.post_provider, sizeof(g_cfg.post_provider), "rules");
    snprintf(g_cfg.post_model, sizeof(g_cfg.post_model), "light");
    g_cfg.post_ollama_model[0] = '\0';
    g_cfg.post_timeout = 15;
    snprintf(g_cfg.ui_lang, sizeof(g_cfg.ui_lang), "system");
    g_cfg.model[0] = '\0';
    g_cfg.whisper[0] = '\0';

    const char *custom = getenv("SMERSH_CONFIG");
    const char *cfg_path = (custom != NULL && custom[0] != '\0') ? custom : g_config_path;

    FILE *f = fopen(cfg_path, "r");
    if (f != NULL) {
        char line[2048];
        while (fgets(line, sizeof(line), f) != NULL) {
            char *comment = strchr(line, '#');
            if (comment != NULL) {
                *comment = '\0';
            }
            trim_in_place(line);
            if (line[0] == '\0') {
                continue;
            }
            char *eq = strchr(line, '=');
            if (eq == NULL) {
                continue;
            }
            *eq = '\0';
            char *key = line;
            char *value = eq + 1;
            trim_in_place(key);
            trim_in_place(value);

            if (strcmp(key, "lang") == 0) {
                snprintf(g_cfg.lang, sizeof(g_cfg.lang), "%s", value);
            } else if (strcmp(key, "max_seconds") == 0) {
                config_set_int(value, &g_cfg.max_seconds);
            } else if (strcmp(key, "paste") == 0) {
                config_set_int(value, &g_cfg.paste);
            } else if (strcmp(key, "sounds") == 0) {
                config_set_int(value, &g_cfg.sounds);
            } else if (strcmp(key, "threads") == 0) {
                config_set_int(value, &g_cfg.threads);
            } else if (strcmp(key, "history") == 0) {
                config_set_int(value, &g_cfg.history);
            } else if (strcmp(key, "history_days") == 0) {
                config_set_int(value, &g_cfg.history_days);
            } else if (strcmp(key, "post_enabled") == 0) {
                config_set_int(value, &g_cfg.post_enabled);
            } else if (strcmp(key, "post_provider") == 0) {
                snprintf(g_cfg.post_provider, sizeof(g_cfg.post_provider), "%s", value);
            } else if (strcmp(key, "post_model") == 0) {
                snprintf(g_cfg.post_model, sizeof(g_cfg.post_model), "%s", value);
            } else if (strcmp(key, "post_ollama_model") == 0) {
                snprintf(g_cfg.post_ollama_model, sizeof(g_cfg.post_ollama_model), "%s", value);
            } else if (strcmp(key, "post_timeout") == 0) {
                config_set_int(value, &g_cfg.post_timeout);
            } else if (strcmp(key, "ui_lang") == 0) {
                snprintf(g_cfg.ui_lang, sizeof(g_cfg.ui_lang), "%s", value);
            } else if (strcmp(key, "model") == 0) {
                snprintf(g_cfg.model, sizeof(g_cfg.model), "%s", value);
            } else if (strcmp(key, "whisper") == 0) {
                snprintf(g_cfg.whisper, sizeof(g_cfg.whisper), "%s", value);
            }
        }
        fclose(f);
    }

    if (g_cfg.max_seconds < 1) {
        g_cfg.max_seconds = 1;
    }
    if (g_cfg.max_seconds > 600) {
        g_cfg.max_seconds = 600;
    }
    if (g_cfg.threads < 1) {
        g_cfg.threads = 1;
    }
    if (g_cfg.threads > 16) {
        g_cfg.threads = 16;
    }
    g_cfg.post_enabled = g_cfg.post_enabled ? 1 : 0;
    if (strcmp(g_cfg.post_provider, "rules") != 0 &&
        strcmp(g_cfg.post_provider, "llama") != 0 &&
        strcmp(g_cfg.post_provider, "ollama") != 0) {
        snprintf(g_cfg.post_provider, sizeof(g_cfg.post_provider), "rules");
    }
    if (strcmp(g_cfg.post_model, "light") != 0 &&
        strcmp(g_cfg.post_model, "smart") != 0) {
        snprintf(g_cfg.post_model, sizeof(g_cfg.post_model), "light");
    }
    if (g_cfg.post_timeout < 1) {
        g_cfg.post_timeout = 1;
    }
    if (g_cfg.post_timeout > 120) {
        g_cfg.post_timeout = 120;
    }

    const char *env_lang = getenv("SMERSH_LANG");
    if (env_lang != NULL && env_lang[0] != '\0') {
        snprintf(g_cfg.lang, sizeof(g_cfg.lang), "%s", env_lang);
    }

    const char *env_model = getenv("SMERSH_MODEL");
    if (env_model != NULL && env_model[0] != '\0') {
        snprintf(g_cfg.model, sizeof(g_cfg.model), "%s", env_model);
    }

    const char *env_whisper = getenv("SMERSH_WHISPER");
    if (env_whisper != NULL && env_whisper[0] != '\0') {
        snprintf(g_cfg.whisper, sizeof(g_cfg.whisper), "%s", env_whisper);
    }

    /* Resolve model: config/env, then bundled, then dev fallback. */
    if (g_cfg.model[0] == '\0') {
        char bundled[SMERSH_PATH_MAX];
        path_join(bundled, sizeof(bundled), g_cfg.contents_dir, "Resources/models/" SMERSH_MODEL_NAME);
        if (file_exists(bundled)) {
            snprintf(g_cfg.model, sizeof(g_cfg.model), "%s", bundled);
        }
    }
    if (g_cfg.model[0] == '\0') {
        char dev[SMERSH_PATH_MAX];
        path_join(dev, sizeof(dev), g_home, ".local/share/whisper-cpp/" SMERSH_MODEL_NAME);
        if (file_exists(dev)) {
            snprintf(g_cfg.model, sizeof(g_cfg.model), "%s", dev);
        }
    }

    /* Resolve whisper-cli: config/env, then bundled helper, then Homebrew. */
    if (g_cfg.whisper[0] == '\0') {
        char bundled[SMERSH_PATH_MAX];
        path_join(bundled, sizeof(bundled), g_cfg.contents_dir, "Helpers/whisper-cli");
        if (file_exists(bundled)) {
            snprintf(g_cfg.whisper, sizeof(g_cfg.whisper), "%s", bundled);
        }
    }
    if (g_cfg.whisper[0] == '\0' && file_exists("/opt/homebrew/bin/whisper-cli")) {
        snprintf(g_cfg.whisper, sizeof(g_cfg.whisper), "%s", "/opt/homebrew/bin/whisper-cli");
    }
}

static void track_child(pid_t pid) {
    if (pid <= 0) {
        return;
    }
    pthread_mutex_lock(&g_children_lock);
    if (g_children_count < MAX_CHILDREN) {
        g_children[g_children_count++] = pid;
    }
    pthread_mutex_unlock(&g_children_lock);
}

pid_t spawn_detached(const char *path, const char *const argv[]) {
    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0);
    posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0);
    posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0);

    pid_t pid = 0;
    int rc = posix_spawn(&pid, path, &actions, NULL, (char *const *)argv, environ);
    posix_spawn_file_actions_destroy(&actions);
    if (rc != 0) {
        log_warn("spawn %s failed: %s", path, strerror(rc));
        return -1;
    }
    track_child(pid);
    return pid;
}

pid_t spawn_and_wait(const char *path, const char *const argv[], int timeout_seconds) {
    pid_t pid = 0;
    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0);

    int rc = posix_spawn(&pid, path, &actions, NULL, (char *const *)argv, environ);
    posix_spawn_file_actions_destroy(&actions);
    if (rc != 0) {
        log_warn("spawn %s failed: %s", path, strerror(rc));
        return -1;
    }

    int status = 0;
    time_t deadline = time(NULL) + (timeout_seconds > 0 ? timeout_seconds : 60);
    for (;;) {
        pid_t r = waitpid(pid, &status, WNOHANG);
        if (r == pid) {
            return status;
        }
        if (r < 0 && errno != EINTR) {
            log_warn("waitpid(%d) failed: %s", (int)pid, strerror(errno));
            return -1;
        }
        if (time(NULL) >= deadline) {
            kill(pid, SIGKILL);
            waitpid(pid, &status, 0);
            log_warn("%s timed out", path);
            return -1;
        }
        usleep(50 * 1000);
    }
}

void reap_children(void) {
    pthread_mutex_lock(&g_children_lock);
    for (int i = 0; i < g_children_count;) {
        int status = 0;
        pid_t r = waitpid(g_children[i], &status, WNOHANG);
        if (r == g_children[i] || (r < 0 && errno == ECHILD)) {
            g_children[i] = g_children[--g_children_count];
        } else {
            i++;
        }
    }
    pthread_mutex_unlock(&g_children_lock);
}

void kill_all_children(void) {
    pthread_mutex_lock(&g_children_lock);
    for (int i = 0; i < g_children_count; i++) {
        kill(g_children[i], SIGTERM);
    }
    g_children_count = 0;
    pthread_mutex_unlock(&g_children_lock);
}


static char *json_escape_text(const char *text) {
    size_t len = strlen(text);
    char *out = malloc(len * 6 + 1);
    if (out == NULL) {
        return NULL;
    }
    char *w = out;
    for (const unsigned char *p = (const unsigned char *)text; *p != '\0'; p++) {
        switch (*p) {
        case '"': *w++ = '\\'; *w++ = '"'; break;
        case '\\': *w++ = '\\'; *w++ = '\\'; break;
        case '\n': *w++ = '\\'; *w++ = 'n'; break;
        case '\r': *w++ = '\\'; *w++ = 'r'; break;
        case '\t': *w++ = '\\'; *w++ = 't'; break;
        case '\b': *w++ = '\\'; *w++ = 'b'; break;
        case '\f': *w++ = '\\'; *w++ = 'f'; break;
        default:
            if (*p < 0x20) {
                w += sprintf(w, "\\u%04x", *p);
            } else {
                *w++ = (char)*p;
            }
            break;
        }
    }
    *w = '\0';
    return out;
}

void history_append(const char *text, const char *lang, double duration) {
    if (g_cfg.history == 0 || text == NULL || text[0] == '\0' || g_history_path[0] == '\0') {
        return;
    }
    char *escaped_text = json_escape_text(text);
    char *escaped_lang = json_escape_text(lang != NULL ? lang : "");
    if (escaped_text == NULL || escaped_lang == NULL) {
        free(escaped_text);
        free(escaped_lang);
        return;
    }
    FILE *file = fopen(g_history_path, "a");
    if (file == NULL) {
        log_warn("cannot append history to %s: %s", g_history_path, strerror(errno));
    } else {
        if (duration < 0) {
            duration = 0;
        }
        fprintf(file, "{\"ts\":%ld,\"lang\":\"%s\",\"duration\":%.2f,\"text\":\"%s\"}\n",
                (long)time(NULL), escaped_lang, duration, escaped_text);
        fclose(file);
    }
    free(escaped_text);
    free(escaped_lang);
}

void history_prune(void) {
    if (g_cfg.history_days <= 0 || g_history_path[0] == '\0') {
        return;
    }
    FILE *input = fopen(g_history_path, "r");
    if (input == NULL) {
        return;
    }
    char tmp[SMERSH_PATH_MAX];
    snprintf(tmp, sizeof(tmp), "%s.tmp.%d", g_history_path, (int)getpid());
    FILE *output = fopen(tmp, "w");
    if (output == NULL) {
        fclose(input);
        return;
    }
    long cutoff = (long)time(NULL) - (long)g_cfg.history_days * 86400L;
    char *line = NULL;
    size_t cap = 0;
    ssize_t length = 0;
    size_t kept = 0;
    size_t dropped = 0;
    while ((length = getline(&line, &cap, input)) != -1) {
        const char *ts = strstr(line, "\"ts\":");
        long value = ts != NULL ? strtol(ts + 5, NULL, 10) : -1;
        if (ts != NULL && value >= cutoff) {
            fwrite(line, 1, (size_t)length, output);
            kept++;
        } else {
            dropped++;
        }
    }
    free(line);
    fclose(input);
    if (fclose(output) != 0) {
        unlink(tmp);
        return;
    }
    if (dropped == 0) {
        unlink(tmp);
        return;
    }
    if (rename(tmp, g_history_path) != 0) {
        log_warn("cannot replace history file: %s", strerror(errno));
        unlink(tmp);
        return;
    }
    log_info("history pruned: kept %zu, removed %zu", kept, dropped);
}
