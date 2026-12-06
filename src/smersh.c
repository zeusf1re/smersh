/*
 * Smersh — resident process.
 *
 * No AppKit, no Foundation. Carbon hotkey + CoreFoundation run loop.
 * Heavy work (capture, recognition, pasteboard) runs in short-lived helpers,
 * so the resident RSS stays low.
 */
#include <CoreFoundation/CoreFoundation.h>
#include <Carbon/Carbon.h>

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
static CFRunLoopTimerRef g_housekeeping_timer = NULL;
static EventHotKeyRef g_hotkey_ref = NULL;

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
static const char *g_stop_reason = "limit";
static char g_wav_path[SMERSH_PATH_MAX];

static OSStatus hotkey_handler(EventHandlerCallRef next, EventRef event, void *user_data) {
    (void)next;
    (void)event;
    (void)user_data;
    on_toggle();
    return noErr;
}

static bool hotkey_register(void) {
    EventTypeSpec spec = {kEventClassKeyboard, kEventHotKeyPressed};
    OSStatus st = InstallApplicationEventHandler(hotkey_handler, 1, &spec, NULL, NULL);
    if (st != noErr) {
        log_error("InstallApplicationEventHandler failed: %d", (int)st);
        return false;
    }
    EventHotKeyID hotkey_id;
    hotkey_id.signature = 'SMRH';
    hotkey_id.id = 1;
    st = RegisterEventHotKey(kVK_ANSI_R, cmdKey | optionKey, hotkey_id,
                             GetApplicationEventTarget(), kEventHotKeyExclusive, &g_hotkey_ref);
    if (st != noErr) {
        log_error("RegisterEventHotKey failed: %d", (int)st);
        g_hotkey_ref = NULL;
        return false;
    }
    log_info("hotkey registered: Option+Command+R (keycode %d)", kVK_ANSI_R);
    return true;
}

static void hotkey_unregister(void) {
    if (g_hotkey_ref != NULL) {
        UnregisterEventHotKey(g_hotkey_ref);
        g_hotkey_ref = NULL;
    }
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
    g_state = STATE_IDLE;

    /* Recognition is wired in the next milestone. */
    if (g_wav_path[0] != '\0') {
        if (getenv("SMERSH_KEEP_WAV") != NULL) {
            log_info("keeping recording at %s", g_wav_path);
        } else {
            unlink(g_wav_path);
        }
        g_wav_path[0] = '\0';
    }
}

static void on_toggle(void) {
    double now = CFAbsoluteTimeGetCurrent();
    if (now - g_last_toggle < 0.25) {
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
            g_state = STATE_IDLE;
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

    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = on_signal;
    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGINT, &sa, NULL);
    sigaction(SIGUSR1, &sa, NULL);
    signal(SIGPIPE, SIG_IGN);

    CFRunLoopTimerContext ctx = {0};
    g_housekeeping_timer = CFRunLoopTimerCreate(kCFAllocatorDefault, CFAbsoluteTimeGetCurrent() + 0.5,
                                                0.25, 0, 0, housekeeping, &ctx);
    CFRunLoopAddTimer(CFRunLoopGetMain(), g_housekeeping_timer, kCFRunLoopCommonModes);

    hotkey_register();

    log_info("ready");
    CFRunLoopRun();

    log_info("shutting down");
    hotkey_unregister();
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
    kill_all_children();
    if (g_housekeeping_timer != NULL) {
        CFRelease(g_housekeeping_timer);
    }
    return 0;
}
