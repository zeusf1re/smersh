/*
 * Smersh — resident process.
 *
 * No AppKit, no Foundation. CoreFoundation run loop; the global hotkey lives in
 * a tiny Cocoa helper (WindowServer/Carbon), while capture, recognition and
 * pasteboard run in short-lived helpers. Resident RSS stays low.
 */
#include <CoreFoundation/CoreFoundation.h>

#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#include "common.h"

extern char **environ;

static volatile sig_atomic_t g_test_toggle = 0;
static volatile sig_atomic_t g_hotkey_pressed = 0;
static CFRunLoopTimerRef g_housekeeping_timer = NULL;
static pid_t g_hotkey_pid = -1;
static double g_hotkey_retry_at = 0;

static void on_toggle(void);

typedef enum {
    STATE_IDLE = 0,
    STATE_RECORDING,
    STATE_TRANSCRIBING,
} smersh_state;

static smersh_state g_state = STATE_IDLE;
static double g_last_toggle = 0;
static double g_record_started = 0;
static pid_t g_rec_pid = -1;
static bool g_rec_stopping = false;
static double g_rec_stop_time = 0;
static const char *g_stop_reason = "limit";
static char g_wav_path[SMERSH_PATH_MAX];
static pid_t g_tr_pid = -1;
static double g_tr_started = 0;
static char g_tr_out_path[SMERSH_PATH_MAX];
static char g_tr_err_path[SMERSH_PATH_MAX];

static bool hotkey_helper_path(char *dst, size_t cap) {
    const char *env = getenv("SMERSH_HOTKEY_HELPER");
    if (env != NULL && env[0] != '\0') {
        snprintf(dst, cap, "%s", env);
        return file_exists(dst);
    }
    snprintf(dst, cap, "%s/Helpers/smersh-hotkey", g_cfg.contents_dir);
    return file_exists(dst);
}

static pid_t spawn_hotkey_helper(const char *helper) {
    const char *argv[] = {helper, NULL};
    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0);
    posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0);
    posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0);

    pid_t pid = 0;
    int rc = posix_spawn(&pid, helper, &actions, NULL, (char *const *)argv, environ);
    posix_spawn_file_actions_destroy(&actions);
    if (rc != 0) {
        log_error("cannot start hotkey helper %s: %s", helper, strerror(rc));
        return -1;
    }
    return pid;
}

static void hotkey_helper_spawn(void) {
    if (g_hotkey_pid > 0) {
        return;
    }
    double now = CFAbsoluteTimeGetCurrent();
    if (now < g_hotkey_retry_at) {
        return;
    }
    char helper[SMERSH_PATH_MAX];
    if (!hotkey_helper_path(helper, sizeof(helper))) {
        log_error("hotkey helper not found (expected %s/Helpers/smersh-hotkey)",
                  g_cfg.contents_dir);
        g_hotkey_retry_at = now + 30.0;
        return;
    }
    pid_t pid = spawn_hotkey_helper(helper);
    if (pid < 0) {
        g_hotkey_retry_at = now + 10.0;
        return;
    }
    g_hotkey_pid = pid;
    log_info("hotkey helper started (pid %d)", (int)pid);
}

static void hotkey_helper_check(void) {
    if (g_hotkey_pid > 0) {
        int status = 0;
        pid_t r = waitpid(g_hotkey_pid, &status, WNOHANG);
        if (r == g_hotkey_pid) {
            if (WIFEXITED(status)) {
                log_warn("hotkey helper exited (code %d); will retry", WEXITSTATUS(status));
            } else {
                log_warn("hotkey helper terminated by signal; will retry");
            }
            g_hotkey_pid = -1;
            g_hotkey_retry_at = CFAbsoluteTimeGetCurrent() + 5.0;
        } else if (r < 0 && errno != EINTR) {
            log_warn("waitpid(hotkey helper) failed: %s", strerror(errno));
            g_hotkey_pid = -1;
            g_hotkey_retry_at = CFAbsoluteTimeGetCurrent() + 5.0;
        }
    }
    hotkey_helper_spawn();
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

static void open_accessibility_settings(void) {
    const char *url =
        "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility";
    const char *argv[] = {"/usr/bin/open", url, NULL};
    spawn_detached("/usr/bin/open", argv);
}

static bool pasteboard_helper_path(char *dst, size_t cap);

static void accessibility_check_at_startup(void) {
    char helper[SMERSH_PATH_MAX];
    if (!pasteboard_helper_path(helper, sizeof(helper))) {
        log_warn("pasteboard helper not found; cannot check Accessibility");
        return;
    }
    const char *argv[] = {helper, "ax", NULL};
    int status = spawn_and_wait(helper, argv, 10);
    int code = (status >= 0 && WIFEXITED(status)) ? WEXITSTATUS(status) : -1;
    if (code == 0) {
        log_info("accessibility: granted");
        return;
    }
    log_warn("accessibility: NOT granted (paste will fall back to clipboard)");
    if (getenv("SMERSH_NO_AX_PROMPT") == NULL) {
        open_accessibility_settings();
    }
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
        notify("Не найден помощник вставки в бандле.");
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
        notify("Не удалось подготовить текст для вставки.");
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
                notify("Текст скопирован в буфер обмена (вставка отключена в конфиге).");
            } else {
                notify("Текст в буфере обмена. Разрешите Smersh доступ к Accessibility и нажмите ⌘V.");
            }
        }
        return true;
    }

    if (code == 3) {
        log_warn("accessibility missing at paste time; text left on clipboard");
        play_sound("Glass");
        notify("Текст в буфере обмена. Разрешите Smersh доступ к Accessibility и нажмите ⌘V.");
        return false;
    }

    log_error("insertion failed (helper exit %d)", code);
    play_sound("Basso");
    notify("Не удалось вставить текст. Подробности в логе.");
    return false;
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
}

static bool start_transcription(void) {
    if (g_cfg.whisper[0] == '\0' || !file_exists(g_cfg.whisper)) {
        log_error("whisper-cli not found");
        notify("Не найден whisper-cli в бандле.");
        return false;
    }
    if (g_cfg.model[0] == '\0' || !file_exists(g_cfg.model)) {
        log_error("model not found");
        notify("Не найдена модель whisper в бандле.");
        return false;
    }
    if (g_wav_path[0] == '\0') {
        log_error("transcription requested without a recording");
        return false;
    }

    tmp_file_path(g_tr_out_path, sizeof(g_tr_out_path), "out.txt");
    tmp_file_path(g_tr_err_path, sizeof(g_tr_err_path), "err.txt");

    char threads[16];
    snprintf(threads, sizeof(threads), "%d", g_cfg.threads);
    const char *argv[] = {
        g_cfg.whisper, "-m", g_cfg.model, "-f", g_wav_path,
        "-l", g_cfg.lang, "-t", threads, "-nt", "-np", "-sns", NULL,
    };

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
    if (rc != 0) {
        log_error("cannot start whisper-cli: %s", strerror(rc));
        notify("Не удалось запустить распознавание.");
        transcription_cleanup();
        return false;
    }

    g_tr_pid = pid;
    g_tr_started = CFAbsoluteTimeGetCurrent();
    g_state = STATE_TRANSCRIBING;
    log_info("transcribing %s (lang=%s, pid %d)", g_wav_path, g_cfg.lang, (int)pid);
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
            log_error("whisper failed (pid %d, code %d, %.2f s): %s", (int)pid, code, elapsed, err);
            free(err);
        } else {
            log_error("whisper failed (pid %d, code %d, %.2f s)", (int)pid, code, elapsed);
        }
        play_sound("Basso");
        notify("Не удалось распознать речь. Подробности в логе.");
        transcription_cleanup();
        g_state = STATE_IDLE;
        return;
    }

    char *raw = read_text_file(g_tr_out_path, NULL);
    char *text = clean_transcript(raw);
    free(raw);
    if (text == NULL || text[0] == '\0') {
        log_info("transcription finished in %.2f s: no speech", elapsed);
        free(text);
        play_sound("Basso");
        notify("Речь не распознана.");
        transcription_cleanup();
        g_state = STATE_IDLE;
        return;
    }

    log_info("transcription finished in %.2f s: %zu chars", elapsed, strlen(text));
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
    g_state = STATE_IDLE;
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
    g_rec_stopping = false;
    g_rec_stop_time = 0;
    g_stop_reason = "limit";
    g_state = STATE_RECORDING;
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
    g_rec_stopping = false;
    g_rec_stop_time = 0;
    g_record_started = 0;

    const char *reason = g_stop_reason;
    double seconds = wav_seconds(g_wav_path);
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
        notify("Не удалось записать звук. Проверьте доступ к микрофону.");
        if (g_wav_path[0] != '\0') {
            unlink(g_wav_path);
            g_wav_path[0] = '\0';
        }
        g_state = STATE_IDLE;
        return;
    }

    if (seconds < 0.4) {
        log_info("recording ignored: %.2f s is shorter than 0.4 s (%s)", seconds, reason);
        play_sound("Pop");
        if (g_wav_path[0] != '\0') {
            unlink(g_wav_path);
            g_wav_path[0] = '\0';
        }
        g_state = STATE_IDLE;
        return;
    }

    play_sound("Pop");
    log_info("recording finished (%s): %.2f s", reason, seconds);

    if (!start_transcription()) {
        g_state = STATE_IDLE;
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

static void on_signal(int sig) {
    if (sig == SIGUSR1) {
        g_test_toggle = 1;
        return;
    }
    if (sig == SIGUSR2) {
        g_hotkey_pressed = 1;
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
    if (g_hotkey_pressed) {
        g_hotkey_pressed = 0;
        on_toggle();
    }
    if (g_test_toggle) {
        g_test_toggle = 0;
        on_toggle();
    }
    hotkey_helper_check();
    if (g_rec_pid > 0) {
        int status = 0;
        pid_t r = waitpid(g_rec_pid, &status, WNOHANG);
        if (r == g_rec_pid) {
            finalize_recording(status);
        } else if (r < 0 && errno != EINTR) {
            log_warn("waitpid(recorder) failed: %s", strerror(errno));
            kill(g_rec_pid, SIGTERM);
            g_rec_pid = -1;
            g_state = STATE_IDLE;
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
            g_state = STATE_IDLE;
        } else if (CFAbsoluteTimeGetCurrent() - g_tr_started > 120.0) {
            log_error("transcription timed out, killing whisper");
            kill(g_tr_pid, SIGKILL);
            status = 0;
            waitpid(g_tr_pid, &status, 0);
            finish_transcription(status);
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
    log_info("model=%s", g_cfg.model[0] ? g_cfg.model : "(not found)");
    log_info("whisper=%s", g_cfg.whisper[0] ? g_cfg.whisper : "(not found)");
    log_info("contents=%s", g_cfg.contents_dir);

    if (g_cfg.model[0] == '\0') {
        log_warn("model not found; recognition will fail until the model is installed");
    }

    accessibility_check_at_startup();

    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = on_signal;
    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGINT, &sa, NULL);
    sigaction(SIGUSR1, &sa, NULL);
    sigaction(SIGUSR2, &sa, NULL);
    signal(SIGPIPE, SIG_IGN);

    CFRunLoopTimerContext ctx = {0};
    g_housekeeping_timer = CFRunLoopTimerCreate(kCFAllocatorDefault, CFAbsoluteTimeGetCurrent() + 0.5,
                                                0.25, 0, 0, housekeeping, &ctx);
    CFRunLoopAddTimer(CFRunLoopGetMain(), g_housekeeping_timer, kCFRunLoopCommonModes);

    hotkey_helper_spawn();

    log_info("ready");
    CFRunLoopRun();

    log_info("shutting down");
    if (g_hotkey_pid > 0) {
        kill(g_hotkey_pid, SIGTERM);
        int status = 0;
        waitpid(g_hotkey_pid, &status, 0);
        g_hotkey_pid = -1;
    }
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
    transcription_cleanup();
    kill_all_children();
    if (g_housekeeping_timer != NULL) {
        CFRelease(g_housekeeping_timer);
    }
    return 0;
}
