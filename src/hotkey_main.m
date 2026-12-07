/*
 * Smersh hotkey helper.
 *
 * Carbon global hotkeys are only dispatched inside a real Cocoa application
 * context (NSApplication). The resident process intentionally does not link
 * AppKit, so this small helper owns the hotkey and signals its parent with
 * SIGUSR2 on every press. Its memory is not counted against the resident
 * process RSS.
 */
#import <Cocoa/Cocoa.h>
#import <Carbon/Carbon.h>

#include <signal.h>
#include <stdio.h>
#include <unistd.h>

#include "common.h"

static bool g_key_down = false;
static NSApplication *g_app = NULL;

static void check_parent(CFRunLoopTimerRef timer, void *info) {
    (void)timer;
    (void)info;
    if (getppid() == 1) {
        [g_app terminate:nil];
    }
}

static OSStatus hotkey_handler(EventHandlerCallRef next, EventRef event, void *user_data) {
    (void)next;
    (void)user_data;

    UInt32 kind = GetEventKind(event);
    if (kind == kEventHotKeyPressed) {
        if (!g_key_down) {
            g_key_down = true;
            pid_t parent = getppid();
            if (parent > 1) {
                kill(parent, SIGUSR2);
            }
        }
    } else if (kind == kEventHotKeyReleased) {
        g_key_down = false;
    }
    return noErr;
}

int main(void) {
    @autoreleasepool {
        paths_init();
        log_init();

        g_app = [NSApplication sharedApplication];
        [g_app setActivationPolicy:NSApplicationActivationPolicyAccessory];

        EventTypeSpec spec[2] = {
            {kEventClassKeyboard, kEventHotKeyPressed},
            {kEventClassKeyboard, kEventHotKeyReleased},
        };
        OSStatus st = InstallApplicationEventHandler(hotkey_handler, 2, spec, NULL, NULL);
        if (st != noErr) {
            log_error("hotkey helper: InstallApplicationEventHandler failed: %d", (int)st);
            return 1;
        }

        EventHotKeyRef ref = NULL;
        st = RegisterEventHotKey(kVK_ANSI_R, cmdKey | optionKey, (EventHotKeyID){'SMRH', 1},
                                 GetApplicationEventTarget(), kEventHotKeyExclusive, &ref);
        if (st != noErr) {
            log_error("hotkey helper: RegisterEventHotKey failed: %d", (int)st);
            return 1;
        }

        CFRunLoopTimerContext ctx = {0};
        CFRunLoopTimerRef timer = CFRunLoopTimerCreate(kCFAllocatorDefault,
                                                       CFAbsoluteTimeGetCurrent() + 1.0, 1.0,
                                                       0, 0, check_parent, &ctx);
        if (timer != NULL) {
            CFRunLoopAddTimer(CFRunLoopGetMain(), timer, kCFRunLoopCommonModes);
        }

        log_info("hotkey helper ready (pid %d, parent %d)", (int)getpid(), (int)getppid());
        [g_app run];

        if (ref != NULL) {
            UnregisterEventHotKey(ref);
        }
        if (timer != NULL) {
            CFRelease(timer);
        }
    }
    return 0;
}
