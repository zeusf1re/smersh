/*
 * Smersh engine daemon.
 *
 * Launched and controlled by the SwiftUI GUI (Contents/MacOS/Smersh). It owns
 * recording, whisper and pasteboard helpers, and reports its state through
 * ~/.local/state/smersh/status.json. The GUI owns the global hotkey and sends
 * SIGUSR2 for a toggle, SIGHUP to reload the config, SIGTERM to quit.
 */
#include <CoreFoundation/CoreFoundation.h>

#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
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

#include "common.h"
#include "vocab.h"

extern char **environ;

static volatile sig_atomic_t g_test_toggle = 0;
static volatile sig_atomic_t g_hotkey_pressed = 0;
static volatile sig_atomic_t g_ptt_down = 0;
static volatile sig_atomic_t g_ptt_up = 0;
static volatile sig_atomic_t g_reload_config = 0;
static CFRunLoopTimerRef g_housekeeping_timer = NULL;

static void on_toggle(void);

typedef enum {
    STATE_IDLE = 0,
    STATE_RECORDING,
    STATE_TRANSCRIBING,
} smersh_state;

static smersh_state g_state = STATE_IDLE;
static double g_last_toggle = 0;
static double g_record_started = 0;
static double g_last_record_seconds = 0;
static double g_history_pruned_at = 0;
static pid_t g_rec_pid = -1;
static bool g_rec_ptt = false;
static bool g_ptt_release_pending = false;
static bool g_rec_stopping = false;
static double g_rec_stop_time = 0;
static const char *g_stop_reason = "limit";
static char g_wav_path[SMERSH_PATH_MAX];
static pid_t g_tr_pid = -1;
static double g_tr_started = 0;
static bool g_tr_cpu = false;
static char g_tr_out_path[SMERSH_PATH_MAX];
static char g_tr_err_path[SMERSH_PATH_MAX];
static pid_t g_post_pid = -1;
static double g_post_started = 0;
static double g_post_whisper_elapsed = 0;
static int g_post_timeout = 0;
static char g_post_provider[16];
static char g_post_model[16];
static char g_post_in_path[SMERSH_PATH_MAX];
static char g_post_out_path[SMERSH_PATH_MAX];
static char g_post_err_path[SMERSH_PATH_MAX];
static char *g_post_pre_text = NULL;

static const char *state_name(smersh_state state) {
    switch (state) {
    case STATE_RECORDING:
        return "recording";
    case STATE_TRANSCRIBING:
        return "transcribing";
    case STATE_IDLE:
    default:
        return "idle";
    }
}

static void status_write_named(const char *name) {
    const char *home = getenv("HOME");
    if (home == NULL || home[0] == '\0') {
        return;
    }
    char path[SMERSH_PATH_MAX];
    char tmp[SMERSH_PATH_MAX];
    snprintf(path, sizeof(path), "%s/.local/state/smersh/status.json", home);
    snprintf(tmp, sizeof(tmp), "%s.tmp", path);

    FILE *f = fopen(tmp, "w");
    if (f == NULL) {
        return;
    }
    fprintf(f, "{\"state\":\"%s\",\"pid\":%d,\"since\":%ld}\n", name, (int)getpid(),
            (long)time(NULL));
    if (fclose(f) != 0) {
        unlink(tmp);
        return;
    }
    rename(tmp, path);
}

static void status_write(void) {
    status_write_named(state_name(g_state));
}

static void set_state(smersh_state state) {
    g_state = state;
    status_write();
}

static bool ui_is_russian(void) {
    if (strcmp(g_cfg.ui_lang, "ru") == 0) {
        return true;
    }
    if (strcmp(g_cfg.ui_lang, "en") == 0) {
        return false;
    }
    bool russian = false;
    CFArrayRef languages = CFLocaleCopyPreferredLanguages();
    if (languages != NULL) {
        if (CFArrayGetCount(languages) > 0) {
            CFStringRef first = CFArrayGetValueAtIndex(languages, 0);
            char buffer[32];
            if (CFStringGetCString(first, buffer, sizeof(buffer), kCFStringEncodingUTF8)) {
                russian = (strncmp(buffer, "ru", 2) == 0);
            }
        }
        CFRelease(languages);
    }
    return russian;
}

static const char *tr(const char *russian, const char *english) {
    return ui_is_russian() ? russian : english;
}


static volatile sig_atomic_t g_quit = 0;

static void play_sound(const char *name) {
    if (!g_cfg.sounds) {
        return;
    }
    char path[SMERSH_PATH_MAX];
    snprintf(path, sizeof(path), "/System/Library/Sounds/%s.aiff", name);
    if (!file_exists(path)) {
        return;
    }
    const char *argv[] = {"/usr/bin/afplay", path, NULL};
    spawn_detached("/usr/bin/afplay", argv);
}

static void tmp_wav_path(char *dst, size_t cap) {
    const char *tmp = getenv("TMPDIR");
    if (tmp == NULL || tmp[0] == '\0') {
        tmp = "/tmp";
    }
    size_t n = strlen(tmp);
    snprintf(dst, cap, "%s%ssmersh-%d.wav", tmp, (n > 0 && tmp[n - 1] == '/') ? "" : "/",
             (int)getpid());
}

static bool recorder_path(char *dst, size_t cap) {
    const char *env = getenv("SMERSH_REC_HELPER");
    if (env != NULL && env[0] != '\0') {
        snprintf(dst, cap, "%s", env);
        return file_exists(dst);
    }
    snprintf(dst, cap, "%s/Helpers/smersh-rec", g_cfg.contents_dir);
    return file_exists(dst);
}

static double wav_seconds(const char *path) {
    struct stat st;
    if (stat(path, &st) != 0 || st.st_size <= 44) {
        return 0.0;
    }
    return (double)(st.st_size - 44) / (SMERSH_SAMPLE_RATE * 2.0);
}

static void tmp_file_path(char *dst, size_t cap, const char *suffix) {
    const char *tmp = getenv("TMPDIR");
    if (tmp == NULL || tmp[0] == '\0') {
        tmp = "/tmp";
    }
    size_t n = strlen(tmp);
    snprintf(dst, cap, "%s%ssmersh-%d-%s", tmp, (n > 0 && tmp[n - 1] == '/') ? "" : "/",
             (int)getpid(), suffix);
}

static void notify(const char *message) {
    char safe[512];
    size_t j = 0;
    for (size_t i = 0; message[i] != '\0' && j + 1 < sizeof(safe); i++) {
        char c = message[i];
        if (c == '"') {
            c = '\'';
        } else if (c == '\n' || c == '\r' || c == '\t') {
            c = ' ';
        } else if (c == '\\') {
            c = '/';
        }
        safe[j++] = c;
    }
    safe[j] = '\0';

    char script[768];
    snprintf(script, sizeof(script), "display notification \"%s\" with title \"Smersh\"", safe);
    const char *argv[] = {"/usr/bin/osascript", "-e", script, NULL};
    spawn_detached("/usr/bin/osascript", argv);
}

static bool pasteboard_helper_path(char *dst, size_t cap) {
    const char *env = getenv("SMERSH_PB_HELPER");
    if (env != NULL && env[0] != '\0') {
        snprintf(dst, cap, "%s", env);
        return file_exists(dst);
    }
    snprintf(dst, cap, "%s/Helpers/smersh-pb", g_cfg.contents_dir);
    return file_exists(dst);
}

static bool insert_text(const char *text) {
    char helper[SMERSH_PATH_MAX];
    if (!pasteboard_helper_path(helper, sizeof(helper))) {
        log_error("pasteboard helper not found (expected %s/Helpers/smersh-pb)",
                  g_cfg.contents_dir);
        play_sound("Basso");
        notify(tr("Не найден помощник вставки в бандле.", "Bundled paste helper not found."));
        return false;
    }

    /* Dictation usually continues a sentence: add one trailing space. */
    size_t len = strlen(text);
    bool need_space = (len > 0);
    if (need_space) {
        char last = text[len - 1];
        need_space = (last != ' ' && last != '\n' && last != '\t');
    }
    char *payload = malloc(len + 2);
    if (payload == NULL) {
        return false;
    }
    memcpy(payload, text, len);
    if (need_space) {
        payload[len++] = ' ';
    }
    payload[len] = '\0';

    char path[SMERSH_PATH_MAX];
    tmp_file_path(path, sizeof(path), "paste.txt");
    if (!write_text_file(path, payload, len)) {
        log_error("cannot write paste payload to %s", path);
        play_sound("Basso");
        notify(tr("Не удалось подготовить текст для вставки.", "Could not prepare text for insertion."));
        free(payload);
        return false;
    }
    free(payload);

    bool do_paste = (g_cfg.paste != 0);
    const char *command = do_paste ? "paste" : "copy";
    const char *argv[] = {helper, command, path, NULL};

    log_info("inserting text (%zu chars): %s (paste=%d)", len, command, g_cfg.paste);

    int status = spawn_and_wait(helper, argv, 10);
    int code = -1;
    if (status >= 0 && WIFEXITED(status)) {
        code = WEXITSTATUS(status);
    }
    unlink(path);

    if (code == 0) {
        log_info("insertion ok (%s)", command);
        if (!do_paste) {
            play_sound("Glass");
            if (g_cfg.paste == 0) {
                notify(tr("Текст скопирован в буфер обмена (вставка отключена в конфиге).", "Text copied to the clipboard (automatic paste is disabled in the config)."));
            } else {
                notify(tr("Текст в буфере обмена. Разрешите Smersh доступ к Accessibility и нажмите ⌘V.", "Text is on the clipboard. Grant Smersh Accessibility access and press ⌘V."));
            }
        }
        return true;
    }

    if (code == 3) {
        log_warn("accessibility missing at paste time; text left on clipboard");
        play_sound("Glass");
        notify(tr("Текст в буфере обмена. Разрешите Smersh доступ к Accessibility и нажмите ⌘V.", "Text is on the clipboard. Grant Smersh Accessibility access and press ⌘V."));
        return false;
    }

    log_error("insertion failed (helper exit %d)", code);
    play_sound("Basso");
    notify(tr("Не удалось вставить текст. Подробности в логе.", "Could not insert text. See the log."));
    return false;
}

static bool post_helper_path(char *dst, size_t cap) {
    const char *env = getenv("SMERSH_POST_HELPER");
    if (env != NULL && env[0] != '\0') {
        snprintf(dst, cap, "%s", env);
        return file_exists(dst);
    }
    snprintf(dst, cap, "%s/Helpers/smersh-llm", g_cfg.contents_dir);
    return file_exists(dst);
}

/* Create/truncate a private temp file owned by the user (mode 0600). */
static bool write_private_text_file(const char *path, const char *data, size_t len) {
    int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0600);
    if (fd < 0) {
        return false;
    }
    if (fchmod(fd, 0600) != 0) {
        close(fd);
        return false;
    }
    FILE *f = fdopen(fd, "wb");
    if (f == NULL) {
        close(fd);
        return false;
    }
    bool ok = (len == 0) || (fwrite(data, 1, len, f) == len);
    if (fclose(f) != 0) {
        ok = false;
    }
    return ok;
}

static bool create_private_file(const char *path) {
    int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0600);
    if (fd < 0) {
        return false;
    }
    if (fchmod(fd, 0600) != 0) {
        close(fd);
        return false;
    }
    if (close(fd) != 0) {
        return false;
    }
    return true;
}

#define POST_META_MAX_BYTES 256u

typedef struct {
    bool have_result;
    bool have_fallback;
    char result[16];
    char fallback[32];
} PostMeta;

/* Fixed fallback reason tokens written by smersh-llm in `<output>.meta`.
   Keep this list in sync with the reason strings in src/postprocess.c; the
   helper and daemon are separate binaries, so each validates independently. */
static bool post_meta_reason_valid(const char *s) {
    static const char *const allowed[] = {
        "model_missing", "bin_missing", "spawn_failed", "timeout",
        "exit_nonzero", "waitpid_failed", "empty_output", "invalid_output",
        "artifact", "too_long", "too_short", "input_too_long",
        "invalid_input", "prompt_write_failed", "output_create_failed",
        "path_too_long", "out_of_memory", "provider_unavailable",
        "ollama_model_missing", "ollama_model_invalid", "ollama_url_rejected",
        "ollama_curl_missing", "ollama_curl_failed", "ollama_spawn_failed",
        "ollama_waitpid_failed", "ollama_timeout", "ollama_invalid_input",
        "ollama_input_too_long", "ollama_request_write_failed",
        "ollama_response_create_failed", "ollama_response_too_large",
        "ollama_response_invalid", "ollama_response_error",
        "ollama_empty_output", "ollama_invalid_output", "ollama_artifact",
        "ollama_too_long", "ollama_too_short", "ollama_out_of_memory",
        "ollama_path_too_long",
    };
    for (size_t i = 0; i < sizeof(allowed) / sizeof(allowed[0]); i++) {
        if (strcmp(s, allowed[i]) == 0) {
            return true;
        }
    }
    return false;
}

/* Reads and strictly validates the bounded `<post_out>.meta` sidecar. Only
   fixed `result=<rules|llama|ollama>` and optional `fallback=<token>` lines
   are accepted. Returns false on missing/unreadable/malformed files so the
   caller can keep the safe existing log line. */
static bool read_post_meta(PostMeta *out) {
    memset(out, 0, sizeof(*out));
    if (g_post_out_path[0] == '\0') {
        return false;
    }
    char path[SMERSH_PATH_MAX];
    int pn = snprintf(path, sizeof(path), "%s.meta", g_post_out_path);
    if (pn < 0 || (size_t)pn >= sizeof(path)) {
        return false;
    }
    int fd = open(path, O_RDONLY | O_NOFOLLOW);
    if (fd < 0) {
        return false;
    }
    struct stat st;
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size <= 0 ||
        (unsigned long long)st.st_size > POST_META_MAX_BYTES) {
        close(fd);
        return false;
    }
    char buf[POST_META_MAX_BYTES + 1];
    size_t size = (size_t)st.st_size;
    size_t off = 0;
    while (off < size) {
        ssize_t r = read(fd, buf + off, size - off);
        if (r < 0) {
            if (errno == EINTR) {
                continue;
            }
            close(fd);
            return false;
        }
        if (r == 0) {
            break;
        }
        off += (size_t)r;
    }
    close(fd);
    if (off != size || memchr(buf, '\0', off) != NULL) {
        return false;
    }
    buf[off] = '\0';

    size_t pos = 0;
    while (pos < off) {
        size_t end = pos;
        while (end < off && buf[end] != '\n') {
            end++;
        }
        if (end >= off || end == pos) {
            return false;
        }
        size_t len = end - pos;
        if (len > 72) {
            return false;
        }
        if (len > 7 && memcmp(buf + pos, "result=", 7) == 0) {
            if (out->have_result || len - 7 >= sizeof(out->result)) {
                return false;
            }
            char val[16];
            memcpy(val, buf + pos + 7, len - 7);
            val[len - 7] = '\0';
            if (strcmp(val, "rules") != 0 && strcmp(val, "llama") != 0 &&
                strcmp(val, "ollama") != 0) {
                return false;
            }
            snprintf(out->result, sizeof(out->result), "%s", val);
            out->have_result = true;
        } else if (len > 9 && memcmp(buf + pos, "fallback=", 9) == 0) {
            if (out->have_fallback || len - 9 >= sizeof(out->fallback)) {
                return false;
            }
            char val[32];
            memcpy(val, buf + pos + 9, len - 9);
            val[len - 9] = '\0';
            if (!post_meta_reason_valid(val)) {
                return false;
            }
            snprintf(out->fallback, sizeof(out->fallback), "%s", val);
            out->have_fallback = true;
        } else {
            return false;
        }
        pos = end + 1;
    }
    if (!out->have_result) {
        return false;
    }
    if (out->have_fallback && strcmp(out->result, "rules") != 0) {
        return false;
    }
    return true;
}

/* The helper runs as its own process-group leader (pgid == pid); killing the
   negative pid also reaches llama-completion and any grandchildren it spawned. */
static void kill_post_process_group(pid_t pid) {
    if (pid > 0) {
        kill(-pid, SIGKILL);
        kill(pid, SIGKILL);
    }
}

static void post_cleanup_files(void) {
    if (g_post_out_path[0] != '\0') {
        char extra[SMERSH_PATH_MAX];
        if (snprintf(extra, sizeof(extra), "%s.prompt", g_post_out_path) < (int)sizeof(extra)) {
            unlink(extra);
        }
        if (snprintf(extra, sizeof(extra), "%s.llama-out", g_post_out_path) < (int)sizeof(extra)) {
            unlink(extra);
        }
        if (snprintf(extra, sizeof(extra), "%s.ollama-req", g_post_out_path) < (int)sizeof(extra)) {
            unlink(extra);
        }
        if (snprintf(extra, sizeof(extra), "%s.ollama-resp", g_post_out_path) <
            (int)sizeof(extra)) {
            unlink(extra);
        }
        if (snprintf(extra, sizeof(extra), "%s.meta", g_post_out_path) < (int)sizeof(extra)) {
            unlink(extra);
        }
        unlink(g_post_out_path);
        g_post_out_path[0] = '\0';
    }
    if (g_post_in_path[0] != '\0') {
        unlink(g_post_in_path);
        g_post_in_path[0] = '\0';
    }
    if (g_post_err_path[0] != '\0') {
        unlink(g_post_err_path);
        g_post_err_path[0] = '\0';
    }
}

static void transcription_cleanup(void) {
    if (g_tr_out_path[0] != '\0') {
        unlink(g_tr_out_path);
        g_tr_out_path[0] = '\0';
    }
    if (g_tr_err_path[0] != '\0') {
        unlink(g_tr_err_path);
        g_tr_err_path[0] = '\0';
    }
    if (g_wav_path[0] != '\0') {
        if (getenv("SMERSH_KEEP_WAV") != NULL) {
            log_info("keeping recording at %s", g_wav_path);
        } else {
            unlink(g_wav_path);
        }
        g_wav_path[0] = '\0';
    }
    post_cleanup_files();
    if (g_post_pre_text != NULL) {
        free(g_post_pre_text);
        g_post_pre_text = NULL;
    }
}

static bool text_is_all_space(const char *s) {
    if (s == NULL) {
        return true;
    }
    for (const unsigned char *p = (const unsigned char *)s; *p != '\0'; p++) {
        if (*p != ' ' && *p != '\t' && *p != '\r' && *p != '\n') {
            return false;
        }
    }
    return true;
}

/* Strict UTF-8 validation (reject overlong forms, surrogates, out-of-range
   code points and truncated sequences). Helper output must be valid UTF-8
   before it is accepted into history or the clipboard. Keep validation rules
   in sync with utf8_decode()/utf8_valid() in src/postprocess.c; the helper
   and daemon are separate binaries, so each validates independently. */
static bool utf8_sequence_valid(const unsigned char *s, size_t len, size_t *consumed) {
    unsigned char c = s[0];
    if (c < 0x80) {
        *consumed = 1;
        return true;
    }
    size_t n = 0;
    uint32_t cp = 0;
    if ((c & 0xE0) == 0xC0) {
        n = 2;
        cp = c & 0x1F;
        if (cp < 2) {
            return false;
        }
    } else if ((c & 0xF0) == 0xE0) {
        n = 3;
        cp = c & 0x0F;
    } else if ((c & 0xF8) == 0xF0) {
        n = 4;
        cp = c & 0x07;
        if (cp > 4) {
            return false;
        }
    } else {
        return false;
    }
    if (len < n) {
        return false;
    }
    for (size_t i = 1; i < n; i++) {
        if ((s[i] & 0xC0) != 0x80) {
            return false;
        }
        cp = (cp << 6) | (uint32_t)(s[i] & 0x3F);
    }
    if ((n == 2 && cp < 0x80) || (n == 3 && cp < 0x800) || (n == 4 && cp < 0x10000)) {
        return false;
    }
    if (cp > 0x10FFFF || (cp >= 0xD800 && cp <= 0xDFFF)) {
        return false;
    }
    *consumed = n;
    return true;
}

static bool text_is_valid_utf8(const char *s, size_t len) {
    size_t i = 0;
    while (i < len) {
        size_t n = 0;
        if (!utf8_sequence_valid((const unsigned char *)s + i, len - i, &n)) {
            return false;
        }
        i += n;
    }
    return true;
}

/* True when `s` contains at least one letter or digit code point. Helper
   output that is punctuation-only (for example "...") must never replace
   the transcript. Mirrors cp_is_word() in src/postprocess.c: ASCII
   alphanumerics plus common Latin/Greek/Cyrillic letter ranges. */
static bool text_has_letter_or_digit(const char *s) {
    size_t len = strlen(s);
    size_t i = 0;
    while (i < len) {
        unsigned char c = (unsigned char)s[i];
        if (c < 0x80) {
            if (isalnum((int)c)) {
                return true;
            }
            i++;
            continue;
        }
        size_t n = 0;
        if (!utf8_sequence_valid((const unsigned char *)s + i, len - i, &n) || n == 0) {
            i++;
            continue;
        }
        uint32_t cp = 0;
        if (n == 2) {
            cp = ((uint32_t)(c & 0x1F) << 6) |
                 (uint32_t)((unsigned char)s[i + 1] & 0x3F);
        } else if (n == 3) {
            cp = ((uint32_t)(c & 0x0F) << 12) |
                 ((uint32_t)((unsigned char)s[i + 1] & 0x3F) << 6) |
                 (uint32_t)((unsigned char)s[i + 2] & 0x3F);
        } else if (n == 4) {
            cp = ((uint32_t)(c & 0x07) << 18) |
                 ((uint32_t)((unsigned char)s[i + 1] & 0x3F) << 12) |
                 ((uint32_t)((unsigned char)s[i + 2] & 0x3F) << 6) |
                 (uint32_t)((unsigned char)s[i + 3] & 0x3F);
        }
        if ((cp >= 0x00C0 && cp <= 0x024F) || (cp >= 0x0370 && cp <= 0x03FF) ||
            (cp >= 0x0400 && cp <= 0x04FF)) {
            return true;
        }
        i += n;
    }
    return false;
}

static void complete_transcript(char *text, double elapsed) {
    if (text == NULL || text[0] == '\0') {
        log_error("refusing to insert empty transcript");
        free(text);
        transcription_cleanup();
        set_state(STATE_IDLE);
        return;
    }
    log_info("transcription finished in %.2f s: %zu chars", elapsed, strlen(text));
    if (g_cfg.history) {
        history_append(text, g_cfg.lang, g_last_record_seconds);
    }
    if (getenv("SMERSH_LOG_TEXT") != NULL) {
        log_info("transcript: %s", text);
    }
    if (getenv("SMERSH_DEBUG_TEXT") != NULL) {
        char path[SMERSH_PATH_MAX];
        tmp_file_path(path, sizeof(path), "last.txt");
        write_text_file(path, text, strlen(text));
    }

    insert_text(text);
    free(text);
    transcription_cleanup();
    set_state(STATE_IDLE);
}

static void finish_postprocess(int status, const char *forced_reason) {
    pid_t finished_pid = g_post_pid;
    g_post_pid = -1;
    if (finished_pid > 0) {
        /* Reap any descendants left in the helper's process group, e.g. a
           llama child still alive after the helper's internal timeout. The
           helper itself was already reaped by waitpid; kill only the group. */
        kill(-finished_pid, SIGKILL);
    }
    double elapsed = CFAbsoluteTimeGetCurrent() - g_post_started;
    char *fallback = g_post_pre_text;
    g_post_pre_text = NULL;
    double whisper_elapsed = g_post_whisper_elapsed;
    const char *provider = g_post_provider;
    const char *model = g_post_model;
    int exit_code = WIFEXITED(status) ? WEXITSTATUS(status) : -1;
    char reason_buf[64];
    const char *reason = forced_reason;

    if (reason == NULL) {
        if (!WIFEXITED(status)) {
            snprintf(reason_buf, sizeof(reason_buf), "signal");
            reason = reason_buf;
        } else if (WEXITSTATUS(status) != 0) {
            snprintf(reason_buf, sizeof(reason_buf), "exit_%d", WEXITSTATUS(status));
            reason = reason_buf;
        }
    }

    if (fallback == NULL) {
        log_error("post-processing lost transcript state; returning to idle");
        transcription_cleanup();
        set_state(STATE_IDLE);
        return;
    }

    char *final_text = NULL;
    if (reason == NULL) {
        size_t out_len = 0;
        char *out = read_text_file(g_post_out_path, &out_len);
        const size_t in_len = strlen(fallback);
        if (out == NULL) {
            reason = "output_unreadable";
        } else if (out_len == 0) {
            reason = "empty_output";
        } else if (memchr(out, '\0', out_len) != NULL || !text_is_valid_utf8(out, out_len)) {
            reason = "invalid_output";
        } else if (text_is_all_space(out)) {
            reason = "empty_output";
        } else if (!text_has_letter_or_digit(out)) {
            reason = "invalid_output";
        } else if (out_len > in_len * 4 + 256) {
            reason = "output_too_long";
        } else {
            final_text = out;
            out = NULL;
        }
        free(out);
    }

    if (final_text == NULL) {
        log_warn("post-processing fallback (provider=%s, model=%s, elapsed=%.2f s, exit=%d, reason=%s, chars=%zu)",
                 provider, model, elapsed, exit_code, reason != NULL ? reason : "unknown",
                 strlen(fallback));
        final_text = fallback;
        fallback = NULL;
    } else {
        size_t in_chars = strlen(fallback);
        size_t out_chars = strlen(final_text);
        PostMeta meta;
        bool have_meta = (exit_code == 0) && read_post_meta(&meta);
        if (have_meta && strcmp(meta.result, "rules") == 0 && meta.have_fallback) {
            log_warn("post-processing rules fallback (provider=%s, model=%s, elapsed=%.2f s, exit=%d, reason=%s, chars=%zu -> %zu)",
                     provider, model, elapsed, exit_code, meta.fallback, in_chars, out_chars);
        } else if (have_meta && strcmp(meta.result, provider) == 0) {
            log_info("post-processing finished (provider=%s, model=%s, elapsed=%.2f s, chars=%zu -> %zu, result=%s)",
                     provider, model, elapsed, in_chars, out_chars, meta.result);
        } else {
            log_info("post-processing finished (provider=%s, model=%s, elapsed=%.2f s, chars=%zu -> %zu)",
                     provider, model, elapsed, in_chars, out_chars);
        }
    }
    free(fallback);
    complete_transcript(final_text, whisper_elapsed);
}

static bool start_postprocess(char *text, double whisper_elapsed) {
    char helper[SMERSH_PATH_MAX];
    if (!post_helper_path(helper, sizeof(helper))) {
        log_warn("post-processing fallback (provider=%s, model=%s, elapsed=0.00 s, exit=-1, reason=helper_missing, chars=%zu)",
                 g_cfg.post_provider, g_cfg.post_model, strlen(text));
        return false;
    }

    tmp_file_path(g_post_in_path, sizeof(g_post_in_path), "post-in.txt");
    tmp_file_path(g_post_out_path, sizeof(g_post_out_path), "post-out.txt");
    tmp_file_path(g_post_err_path, sizeof(g_post_err_path), "post-err.txt");
    if (!write_private_text_file(g_post_in_path, text, strlen(text))) {
        log_warn("post-processing fallback (provider=%s, model=%s, elapsed=0.00 s, exit=-1, reason=input_write_failed, chars=%zu)",
                 g_cfg.post_provider, g_cfg.post_model, strlen(text));
        post_cleanup_files();
        return false;
    }
    if (!create_private_file(g_post_out_path)) {
        log_warn("post-processing fallback (provider=%s, model=%s, elapsed=0.00 s, exit=-1, reason=output_create_failed, chars=%zu)",
                 g_cfg.post_provider, g_cfg.post_model, strlen(text));
        post_cleanup_files();
        return false;
    }

    char timeout_arg[16];
    snprintf(timeout_arg, sizeof(timeout_arg), "%d", g_cfg.post_timeout);
    const char *argv[20];
    int n = 0;
    argv[n++] = helper;
    argv[n++] = "--provider";
    argv[n++] = g_cfg.post_provider;
    argv[n++] = "--model";
    argv[n++] = g_cfg.post_model;
    argv[n++] = "--lang";
    argv[n++] = g_cfg.lang;
    argv[n++] = "--input";
    argv[n++] = g_post_in_path;
    argv[n++] = "--output";
    argv[n++] = g_post_out_path;
    argv[n++] = "--timeout";
    argv[n++] = timeout_arg;
    argv[n++] = "--ollama-model";
    argv[n++] = g_cfg.post_ollama_model;
    argv[n] = NULL;

    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0);
    posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0);
    posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, g_post_err_path,
                                     O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0600);

    /* Start smersh-llm as its own process-group leader so timeout/shutdown
       kills also reach llama-completion and any grandchildren it spawned. */
    posix_spawnattr_t attr;
    int rc = posix_spawnattr_init(&attr);
    bool attr_ready = (rc == 0);
    if (rc == 0) {
        rc = posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETPGROUP);
    }
    if (rc == 0) {
        rc = posix_spawnattr_setpgroup(&attr, 0);
    }

    pid_t pid = 0;
    if (rc == 0) {
        rc = posix_spawn(&pid, helper, &actions, &attr, (char *const *)argv, environ);
    }
    if (attr_ready) {
        posix_spawnattr_destroy(&attr);
    }
    posix_spawn_file_actions_destroy(&actions);
    if (rc != 0) {
        log_warn("post-processing fallback (provider=%s, model=%s, elapsed=0.00 s, exit=-1, reason=spawn_failed, error=%s, chars=%zu)",
                 g_cfg.post_provider, g_cfg.post_model, strerror(rc), strlen(text));
        post_cleanup_files();
        return false;
    }

    snprintf(g_post_provider, sizeof(g_post_provider), "%s", g_cfg.post_provider);
    snprintf(g_post_model, sizeof(g_post_model), "%s", g_cfg.post_model);
    g_post_timeout = g_cfg.post_timeout;
    g_post_whisper_elapsed = whisper_elapsed;
    g_post_started = CFAbsoluteTimeGetCurrent();
    g_post_pid = pid;
    g_post_pre_text = text;
    log_info("post-processing started (provider=%s, model=%s, timeout=%d, chars=%zu, pid %d)",
             g_post_provider, g_post_model, g_post_timeout, strlen(text), (int)pid);
    return true;
}

static bool start_transcription(bool force_cpu) {
    if (g_cfg.whisper[0] == '\0' || !file_exists(g_cfg.whisper)) {
        log_error("whisper-cli not found");
        notify(tr("Не найден whisper-cli в бандле.", "Bundled whisper-cli not found."));
        return false;
    }
    if (g_cfg.model[0] == '\0' || !file_exists(g_cfg.model)) {
        log_error("model not found");
        notify(tr("Не найдена модель whisper в бандле.", "Bundled whisper model not found."));
        return false;
    }
    if (g_wav_path[0] == '\0') {
        log_error("transcription requested without a recording");
        return false;
    }

    tmp_file_path(g_tr_out_path, sizeof(g_tr_out_path), "out.txt");
    tmp_file_path(g_tr_err_path, sizeof(g_tr_err_path), "err.txt");

    g_tr_cpu = force_cpu || getenv("SMERSH_FORCE_CPU") != NULL;
    char threads[16];
    snprintf(threads, sizeof(threads), "%d", g_cfg.threads);
    char *prompt = vocab_read_prompt();
    if (prompt != NULL) {
        log_info("vocab prompt: %zu chars", strlen(prompt));
    }
    const char *argv[20];
    int n = 0;
    argv[n++] = g_cfg.whisper;
    argv[n++] = "-m";
    argv[n++] = g_cfg.model;
    argv[n++] = "-f";
    argv[n++] = g_wav_path;
    argv[n++] = "-l";
    argv[n++] = g_cfg.lang;
    argv[n++] = "-t";
    argv[n++] = threads;
    if (g_tr_cpu) {
        argv[n++] = "-ng";
    }
    argv[n++] = "-nt";
    argv[n++] = "-np";
    argv[n++] = "-sns";
    if (prompt != NULL && prompt[0] != '\0') {
        argv[n++] = "--prompt";
        argv[n++] = prompt;
    }
    argv[n] = NULL;

    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0);
    posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, g_tr_out_path,
                                     O_WRONLY | O_CREAT | O_TRUNC, 0600);
    posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, g_tr_err_path,
                                     O_WRONLY | O_CREAT | O_TRUNC, 0600);

    pid_t pid = 0;
    int rc = posix_spawn(&pid, g_cfg.whisper, &actions, NULL, (char *const *)argv, environ);
    posix_spawn_file_actions_destroy(&actions);
    free(prompt);
    if (rc != 0) {
        log_error("cannot start whisper-cli: %s", strerror(rc));
        notify(tr("Не удалось запустить распознавание.", "Could not start recognition."));
        transcription_cleanup();
        return false;
    }

    g_tr_pid = pid;
    g_tr_started = CFAbsoluteTimeGetCurrent();
    set_state(STATE_TRANSCRIBING);
    log_info("transcribing %s (lang=%s, backend=%s, pid %d)", g_wav_path, g_cfg.lang,
             g_tr_cpu ? "cpu" : "default", (int)pid);
    return true;
}

static void finish_transcription(int status) {
    pid_t pid = g_tr_pid;
    g_tr_pid = -1;
    double elapsed = CFAbsoluteTimeGetCurrent() - g_tr_started;
    bool ok = WIFEXITED(status) && WEXITSTATUS(status) == 0;
    int code = WIFEXITED(status) ? WEXITSTATUS(status) : -1;

    if (!ok) {
        char *err = read_text_file(g_tr_err_path, NULL);
        if (err != NULL) {
            trim_in_place(err);
            size_t n = strlen(err);
            if (n > 600) {
                memmove(err, err + (n - 600), 600);
                err[600] = '\0';
            }
            log_error("whisper failed (pid %d, code %d, %.2f s, backend=%s): %s",
                      (int)pid, code, elapsed, g_tr_cpu ? "cpu" : "default", err);
            free(err);
        } else {
            log_error("whisper failed (pid %d, code %d, %.2f s, backend=%s)", (int)pid, code,
                      elapsed, g_tr_cpu ? "cpu" : "default");
        }

        if (!g_tr_cpu) {
            log_warn("retrying transcription on the CPU backend");
            if (start_transcription(true)) {
                return;
            }
            set_state(STATE_IDLE);
            return;
        }

        play_sound("Basso");
        notify(tr("Не удалось распознать речь. Подробности в логе.", "Could not recognize speech. See the log."));
        transcription_cleanup();
        set_state(STATE_IDLE);
        return;
    }

    char *raw = read_text_file(g_tr_out_path, NULL);
    char *text = clean_transcript(raw);
    free(raw);
    if (text != NULL && text[0] != '\0') {
        SmershReplacements rules;
        if (replacements_load(&rules) && rules.count > 0) {
            char *replaced = replacements_apply(&rules, text);
            if (replaced != NULL) {
                if (strcmp(replaced, text) != 0) {
                    log_info("applied %zu replacement rule(s)", rules.count);
                }
                free(text);
                text = replaced;
            }
        }
        replacements_free(&rules);
    }
    if (text == NULL || text[0] == '\0') {
        log_info("transcription finished in %.2f s: no speech", elapsed);
        free(text);
        play_sound("Basso");
        notify(tr("Речь не распознана.", "No speech recognized."));
        transcription_cleanup();
        set_state(STATE_IDLE);
        return;
    }

    if (g_cfg.post_enabled) {
        if (start_postprocess(text, elapsed)) {
            return;
        }
    }
    complete_transcript(text, elapsed);
}

static pid_t spawn_recorder(const char *helper, const char *path) {
    char maxbuf[16];
    snprintf(maxbuf, sizeof(maxbuf), "%d", g_cfg.max_seconds);
    const char *argv[] = {helper, path, maxbuf, NULL};

    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0);
    posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0);
    posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0);

    pid_t pid = 0;
    int rc = posix_spawn(&pid, helper, &actions, NULL, (char *const *)argv, environ);
    posix_spawn_file_actions_destroy(&actions);
    if (rc != 0) {
        log_error("cannot start recorder %s: %s", helper, strerror(rc));
        return -1;
    }
    return pid;
}

static void start_recording(void) {
    char helper[SMERSH_PATH_MAX];
    if (!recorder_path(helper, sizeof(helper))) {
        log_error("recording helper not found (expected %s/Helpers/smersh-rec)",
                  g_cfg.contents_dir);
        play_sound("Basso");
        return;
    }

    char path[SMERSH_PATH_MAX];
    tmp_wav_path(path, sizeof(path));

    play_sound("Tink");
    if (g_cfg.sounds) {
        /* Do not capture the cue itself. */
        usleep(120 * 1000);
    }

    pid_t pid = spawn_recorder(helper, path);
    if (pid < 0) {
        play_sound("Basso");
        return;
    }

    snprintf(g_wav_path, sizeof(g_wav_path), "%s", path);
    g_record_started = CFAbsoluteTimeGetCurrent();
    g_rec_pid = pid;
    g_rec_ptt = false;
    g_ptt_release_pending = false;
    g_rec_stopping = false;
    g_rec_stop_time = 0;
    g_stop_reason = "limit";
    set_state(STATE_RECORDING);
    log_info("recording started (helper pid %d)", (int)pid);
}

static void request_stop_recording(const char *reason) {
    if (g_rec_pid <= 0) {
        return;
    }
    if (g_rec_stopping) {
        log_info("stop already requested");
        return;
    }
    g_rec_stopping = true;
    g_stop_reason = reason;
    g_rec_stop_time = CFAbsoluteTimeGetCurrent();
    log_info("stopping recorder (%s)", reason);
    kill(g_rec_pid, SIGUSR1);
    if (g_housekeeping_timer != NULL) {
        CFRunLoopTimerSetNextFireDate(g_housekeeping_timer, CFAbsoluteTimeGetCurrent() + 0.02);
    }
}

static void finalize_recording(int status) {
    pid_t pid = g_rec_pid;
    g_rec_pid = -1;
    g_rec_ptt = false;
    g_ptt_release_pending = false;
    g_rec_stopping = false;
    g_rec_stop_time = 0;
    g_record_started = 0;

    const char *reason = g_stop_reason;
    double seconds = wav_seconds(g_wav_path);
    g_last_record_seconds = seconds > 0 ? seconds : 0;
    bool ok = WIFEXITED(status) && WEXITSTATUS(status) == 0;
    int code = WIFEXITED(status) ? WEXITSTATUS(status) : -1;

    if (pid > 0) {
        log_info("recorder %d exited%s%s", (int)pid, ok ? "" : " with error",
                 WIFEXITED(status) ? "" : " (signal)");
    }

    if (!ok) {
        log_error("capture failed (%s); microphone permission?",
                  code == 3 ? "exit 3" : (code >= 0 ? "non-zero exit" : "signal"));
        play_sound("Basso");
        notify(tr("Не удалось записать звук. Проверьте доступ к микрофону.", "Could not capture audio. Check microphone access."));
        if (g_wav_path[0] != '\0') {
            unlink(g_wav_path);
            g_wav_path[0] = '\0';
        }
        set_state(STATE_IDLE);
        return;
    }

    if (seconds < 0.4) {
        log_info("recording ignored: %.2f s is shorter than 0.4 s (%s)", seconds, reason);
        play_sound("Pop");
        if (g_wav_path[0] != '\0') {
            unlink(g_wav_path);
            g_wav_path[0] = '\0';
        }
        set_state(STATE_IDLE);
        return;
    }

    play_sound("Pop");
    log_info("recording finished (%s): %.2f s", reason, seconds);

    if (!start_transcription(false)) {
        set_state(STATE_IDLE);
    }
}

static void on_toggle(void) {
    double now = CFAbsoluteTimeGetCurrent();
    if (now - g_last_toggle < 0.08) {
        log_info("toggle debounced");
        return;
    }
    g_last_toggle = now;

    switch (g_state) {
    case STATE_IDLE:
        start_recording();
        break;
    case STATE_RECORDING:
        request_stop_recording("toggle");
        break;
    case STATE_TRANSCRIBING:
        log_info("toggle ignored: transcription in progress");
        play_sound("Basso");
        break;
    }
}

static void on_ptt_down(void) {
    if (g_state == STATE_IDLE) {
        start_recording();
        if (g_state == STATE_RECORDING) {
            g_rec_ptt = true;
            log_info("push-to-talk pressed");
        }
    } else {
        log_info("push-to-talk press ignored in state %s", state_name(g_state));
    }
}

static void on_ptt_up(void) {
    if (g_state == STATE_RECORDING && g_rec_ptt) {
        double elapsed = CFAbsoluteTimeGetCurrent() - g_record_started;
        if (elapsed < 0.2) {
            // Let the freshly spawned recorder install its signal handler.
            g_ptt_release_pending = true;
            log_info("push-to-talk release deferred (%.0f ms)", elapsed * 1000.0);
        } else {
            request_stop_recording("push-to-talk");
        }
    } else if (g_state != STATE_IDLE) {
        log_info("push-to-talk release ignored in state %s", state_name(g_state));
    }
}

static void on_signal(int sig) {
    if (sig == SIGUSR1) {
        g_test_toggle = 1;
        return;
    }
    if (sig == SIGUSR2) {
        g_hotkey_pressed = 1;
        return;
    }
    if (sig == SIGWINCH) {
        g_ptt_down = 1;
        return;
    }
    if (sig == SIGURG) {
        g_ptt_up = 1;
        return;
    }
    if (sig == SIGHUP) {
        g_reload_config = 1;
        return;
    }
    g_quit = 1;
    if (g_housekeeping_timer != NULL) {
        CFRunLoopTimerSetNextFireDate(g_housekeeping_timer, 0);
    }
}

static void housekeeping(CFRunLoopTimerRef timer, void *info) {
    (void)timer;
    (void)info;
    if (g_quit) {
        CFRunLoopStop(CFRunLoopGetMain());
        return;
    }
    if (getppid() == 1) {
        log_info("GUI parent exited; stopping daemon");
        CFRunLoopStop(CFRunLoopGetMain());
        return;
    }
    if (g_reload_config) {
        g_reload_config = 0;
        config_load();
        log_info("config reloaded: lang=%s max_seconds=%d paste=%d sounds=%d threads=%d post=%d provider=%s model=%s ollama_model=%s timeout=%d",
                 g_cfg.lang, g_cfg.max_seconds, g_cfg.paste, g_cfg.sounds, g_cfg.threads,
                 g_cfg.post_enabled, g_cfg.post_provider, g_cfg.post_model,
                 g_cfg.post_ollama_model[0] ? g_cfg.post_ollama_model : "(none)",
                 g_cfg.post_timeout);
        history_prune();
        g_history_pruned_at = CFAbsoluteTimeGetCurrent();
    }
    if (CFAbsoluteTimeGetCurrent() - g_history_pruned_at > 3600.0) {
        history_prune();
        g_history_pruned_at = CFAbsoluteTimeGetCurrent();
    }
    if (g_ptt_down) {
        g_ptt_down = 0;
        on_ptt_down();
    }
    if (g_ptt_up) {
        g_ptt_up = 0;
        on_ptt_up();
    }
    if (g_ptt_release_pending && g_state == STATE_RECORDING && g_rec_ptt &&
        CFAbsoluteTimeGetCurrent() - g_record_started >= 0.2) {
        g_ptt_release_pending = false;
        request_stop_recording("push-to-talk");
    }
    if (g_hotkey_pressed) {
        g_hotkey_pressed = 0;
        on_toggle();
    }
    if (g_test_toggle) {
        g_test_toggle = 0;
        on_toggle();
    }
    if (g_rec_pid > 0) {
        int status = 0;
        pid_t r = waitpid(g_rec_pid, &status, WNOHANG);
        if (r == g_rec_pid) {
            finalize_recording(status);
        } else if (r < 0 && errno != EINTR) {
            log_warn("waitpid(recorder) failed: %s", strerror(errno));
            kill(g_rec_pid, SIGTERM);
            g_rec_pid = -1;
            set_state(STATE_IDLE);
        } else {
            double now = CFAbsoluteTimeGetCurrent();
            bool stuck_stop = g_rec_stopping && g_rec_stop_time > 0 &&
                              now - g_rec_stop_time > 5.0;
            bool stuck_max = !g_rec_stopping && g_record_started > 0 &&
                             now - g_record_started > (double)g_cfg.max_seconds + 30.0;
            if (stuck_stop || stuck_max) {
                log_error("recorder did not finish (%s); killing",
                          stuck_stop ? "stop timeout" : "max timeout");
                kill(g_rec_pid, SIGKILL);
                status = 0;
                waitpid(g_rec_pid, &status, 0);
                finalize_recording(status);
            }
        }
    }
    if (g_tr_pid > 0) {
        int status = 0;
        pid_t r = waitpid(g_tr_pid, &status, WNOHANG);
        if (r == g_tr_pid) {
            finish_transcription(status);
        } else if (r < 0 && errno != EINTR) {
            log_warn("waitpid(whisper) failed: %s", strerror(errno));
            g_tr_pid = -1;
            set_state(STATE_IDLE);
        } else if (CFAbsoluteTimeGetCurrent() - g_tr_started > (g_tr_cpu ? 300.0 : 120.0)) {
            log_error("transcription timed out, killing whisper");
            kill(g_tr_pid, SIGKILL);
            status = 0;
            waitpid(g_tr_pid, &status, 0);
            finish_transcription(status);
        }
    }
    if (g_post_pid > 0) {
        int status = 0;
        pid_t r = waitpid(g_post_pid, &status, WNOHANG);
        if (r == g_post_pid) {
            finish_postprocess(status, NULL);
        } else if (r < 0 && errno != EINTR) {
            log_warn("waitpid(post helper) failed: %s; killing helper", strerror(errno));
            kill_post_process_group(g_post_pid);
            finish_postprocess(0, "waitpid_failed");
        } else {
            double elapsed = CFAbsoluteTimeGetCurrent() - g_post_started;
            if (elapsed > (double)g_post_timeout) {
                log_error("post-processing timed out after %.2f s; killing helper", elapsed);
                kill_post_process_group(g_post_pid);
                status = 0;
                waitpid(g_post_pid, &status, 0);
                finish_postprocess(status, "timeout");
            }
        }
    }
    reap_children();
}

int main(void) {
    paths_init();
    log_init();
    config_load();

    log_info("Smersh %s starting (pid %d)", SMERSH_VERSION, (int)getpid());
    log_info("config: lang=%s max_seconds=%d paste=%d sounds=%d threads=%d",
             g_cfg.lang, g_cfg.max_seconds, g_cfg.paste, g_cfg.sounds, g_cfg.threads);
    log_info("post-processing: enabled=%d provider=%s model=%s ollama_model=%s timeout=%d",
             g_cfg.post_enabled, g_cfg.post_provider, g_cfg.post_model,
             g_cfg.post_ollama_model[0] ? g_cfg.post_ollama_model : "(none)", g_cfg.post_timeout);
    history_prune();
    g_history_pruned_at = CFAbsoluteTimeGetCurrent();
    log_info("model=%s", g_cfg.model[0] ? g_cfg.model : "(not found)");
    log_info("whisper=%s", g_cfg.whisper[0] ? g_cfg.whisper : "(not found)");
    log_info("contents=%s", g_cfg.contents_dir);

    if (g_cfg.model[0] == '\0') {
        log_warn("model not found; recognition will fail until the model is installed");
    }

    status_write();

    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = on_signal;
    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGINT, &sa, NULL);
    sigaction(SIGUSR1, &sa, NULL);
    sigaction(SIGUSR2, &sa, NULL);
    sigaction(SIGWINCH, &sa, NULL);
    sigaction(SIGURG, &sa, NULL);
    sigaction(SIGHUP, &sa, NULL);
    signal(SIGPIPE, SIG_IGN);

    CFRunLoopTimerContext ctx = {0};
    g_housekeeping_timer = CFRunLoopTimerCreate(kCFAllocatorDefault, CFAbsoluteTimeGetCurrent() + 0.5,
                                                0.25, 0, 0, housekeeping, &ctx);
    CFRunLoopAddTimer(CFRunLoopGetMain(), g_housekeeping_timer, kCFRunLoopCommonModes);

    log_info("ready");
    CFRunLoopRun();

    log_info("shutting down");
    status_write_named("stopped");
    if (g_rec_pid > 0) {
        kill(g_rec_pid, SIGTERM);
        int status = 0;
        for (int i = 0; i < 100; i++) {
            if (waitpid(g_rec_pid, &status, WNOHANG) == g_rec_pid) {
                break;
            }
            usleep(10 * 1000);
        }
        g_rec_pid = -1;
        if (g_wav_path[0] != '\0') {
            unlink(g_wav_path);
        }
    }
    if (g_tr_pid > 0) {
        kill(g_tr_pid, SIGTERM);
        int status = 0;
        waitpid(g_tr_pid, &status, 0);
        g_tr_pid = -1;
    }
    if (g_post_pid > 0) {
        kill_post_process_group(g_post_pid);
        int status = 0;
        waitpid(g_post_pid, &status, 0);
        g_post_pid = -1;
    }
    if (g_post_pre_text != NULL) {
        /* Shutting down mid-post-processing: finalize with the pre-processing
           transcript instead of dropping it. Detach first so the pointer is
           freed exactly once (complete_transcript/transcription_cleanup). */
        char *pre_text = g_post_pre_text;
        g_post_pre_text = NULL;
        log_warn("shutdown during post-processing; finalizing with pre-processing text");
        complete_transcript(pre_text, g_post_whisper_elapsed);
        /* complete_transcript() sets state back to idle; keep the final
           status.json consistent with the exited daemon. */
        status_write_named("stopped");
    }
    transcription_cleanup();
    kill_all_children();
    if (g_housekeeping_timer != NULL) {
        CFRelease(g_housekeeping_timer);
    }
    return 0;
}
