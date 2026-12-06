/*
 * Smersh — resident process.
 *
 * No AppKit, no Foundation. Carbon hotkey + CoreFoundation run loop,
 * AudioToolbox for capture, CGEvent + a small AppKit helper for pasting.
 */
#include <CoreFoundation/CoreFoundation.h>

#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "common.h"

static volatile sig_atomic_t g_quit = 0;
static CFRunLoopTimerRef g_housekeeping_timer = NULL;

static void on_signal(int sig) {
    (void)sig;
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
    signal(SIGPIPE, SIG_IGN);

    CFRunLoopTimerContext ctx = {0};
    g_housekeeping_timer = CFRunLoopTimerCreate(kCFAllocatorDefault, CFAbsoluteTimeGetCurrent() + 0.5,
                                                0.5, 0, 0, housekeeping, &ctx);
    CFRunLoopAddTimer(CFRunLoopGetMain(), g_housekeeping_timer, kCFRunLoopCommonModes);

    log_info("ready");
    CFRunLoopRun();

    log_info("shutting down");
    kill_all_children();
    if (g_housekeeping_timer != NULL) {
        CFRelease(g_housekeeping_timer);
    }
    return 0;
}
