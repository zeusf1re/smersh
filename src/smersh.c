/*
 * Smersh — resident process.
 *
 * No AppKit, no Foundation. Carbon hotkey + CoreFoundation run loop,
 * AudioToolbox for capture, CGEvent + a small AppKit helper for pasting.
 */
#include <CoreFoundation/CoreFoundation.h>
#include <Carbon/Carbon.h>

#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "common.h"

static volatile sig_atomic_t g_test_toggle = 0;
static CFRunLoopTimerRef g_housekeeping_timer = NULL;
static EventHotKeyRef g_hotkey_ref = NULL;

static void on_toggle(void);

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

static void on_toggle(void) {
    /* Recording state machine is added in the next milestone. */
    log_info("hotkey toggled");
}

static volatile sig_atomic_t g_quit = 0;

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
                                                0.5, 0, 0, housekeeping, &ctx);
    CFRunLoopAddTimer(CFRunLoopGetMain(), g_housekeeping_timer, kCFRunLoopCommonModes);

    hotkey_register();

    log_info("ready");
    CFRunLoopRun();

    log_info("shutting down");
    hotkey_unregister();
    kill_all_children();
    if (g_housekeeping_timer != NULL) {
        CFRelease(g_housekeeping_timer);
    }
    return 0;
}
