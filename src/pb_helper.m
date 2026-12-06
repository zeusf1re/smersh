/*
 * Smersh pasteboard helper.
 *
 * Runs as a short-lived child so the resident process never links AppKit.
 * It preserves the full pasteboard (all items and types), sets the recognized
 * text, synthesizes Cmd+V and restores the previous pasteboard 300 ms later.
 *
 * Usage:
 *   smersh-pb paste <utf8-file>   set text, Cmd+V, restore old clipboard
 *   smersh-pb copy  <utf8-file>   just put text on the clipboard
 *   smersh-pb save  <archive>     save current pasteboard to an archive
 *   smersh-pb restore <archive>   restore a saved pasteboard
 *   smersh-pb clear               clear the pasteboard
 *
 * Exit codes: 0 ok, 2 bad usage/input, 3 Accessibility not granted,
 *             4 pasteboard operation failed.
 */
#import <Cocoa/Cocoa.h>
#import <ApplicationServices/ApplicationServices.h>

#include <stdlib.h>
#include <unistd.h>

static NSString *read_text(NSString *path) {
    NSError *error = nil;
    NSString *text = [NSString stringWithContentsOfFile:path
                                               encoding:NSUTF8StringEncoding
                                                  error:&error];
    if (text == nil) {
        return nil;
    }
    /* Strip a BOM and surrounding whitespace, keep internal line breaks. */
    if ([text hasPrefix:@"\uFEFF"]) {
        text = [text substringFromIndex:1];
    }
    text = [text stringByTrimmingCharactersInSet:[NSCharacterSet newlineCharacterSet]];
    return text;
}

static BOOL save_pasteboard(NSString *path) {
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    NSArray<NSPasteboardItem *> *items = [pb pasteboardItems];
    NSMutableArray *encoded = [NSMutableArray array];
    for (NSPasteboardItem *item in items) {
        NSMutableDictionary *data = [NSMutableDictionary dictionary];
        for (NSString *type in [item types]) {
            NSData *value = [item dataForType:type];
            if (value != nil) {
                data[type] = value;
            }
        }
        if (data.count > 0) {
            [encoded addObject:@{@"data": data}];
        }
    }
    NSDictionary *root = @{@"version": @1, @"items": encoded};
    NSError *error = nil;
    NSData *blob = [NSPropertyListSerialization dataWithPropertyList:root
                                                              format:NSPropertyListBinaryFormat_v1_0
                                                             options:0
                                                               error:&error];
    if (blob == nil) {
        NSLog(@"smersh-pb: archive failed: %@", error);
        return NO;
    }
    return [blob writeToFile:path atomically:YES];
}

static BOOL restore_pasteboard(NSString *path) {
    NSData *blob = [NSData dataWithContentsOfFile:path];
    if (blob == nil) {
        return NO;
    }
    NSError *error = nil;
    id root = [NSPropertyListSerialization propertyListWithData:blob
                                                        options:NSPropertyListImmutable
                                                         format:NULL
                                                          error:&error];
    if (![root isKindOfClass:[NSDictionary class]]) {
        return NO;
    }
    NSArray *items = root[@"items"];
    if (![items isKindOfClass:[NSArray class]]) {
        return NO;
    }

    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb clearContents];

    NSMutableArray<NSPasteboardItem *> *restored = [NSMutableArray array];
    for (NSDictionary *entry in items) {
        NSDictionary *data = entry[@"data"];
        if (![data isKindOfClass:[NSDictionary class]] || data.count == 0) {
            continue;
        }
        NSPasteboardItem *item = [[NSPasteboardItem alloc] init];
        BOOL any = NO;
        for (NSString *type in data) {
            NSData *value = data[type];
            if ([type isKindOfClass:[NSString class]] && [value isKindOfClass:[NSData class]]) {
                if ([item setData:value forType:type]) {
                    any = YES;
                }
            }
        }
        if (any) {
            [restored addObject:item];
        }
    }
    if (restored.count == 0) {
        return YES; /* empty clipboard is a valid previous state */
    }
    return [pb writeObjects:restored];
}

static void set_text(NSString *text) {
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb clearContents];
    [pb setString:text forType:NSPasteboardTypeString];
}

static void send_cmd_v(void) {
    CGEventSourceRef source = CGEventSourceCreate(kCGEventSourceStateHIDSystemState);
    CGEventRef down = CGEventCreateKeyboardEvent(source, (CGKeyCode)9, true);
    CGEventRef up = CGEventCreateKeyboardEvent(source, (CGKeyCode)9, false);
    if (down != NULL) {
        CGEventSetFlags(down, kCGEventFlagMaskCommand);
        CGEventPost(kCGHIDEventTap, down);
        CFRelease(down);
    }
    usleep(15 * 1000);
    if (up != NULL) {
        CGEventSetFlags(up, kCGEventFlagMaskCommand);
        CGEventPost(kCGHIDEventTap, up);
        CFRelease(up);
    }
    if (source != NULL) {
        CFRelease(source);
    }
}

int main(int argc, char *argv[]) {
    @autoreleasepool {
        if (argc < 2) {
            fprintf(stderr, "usage: smersh-pb paste|copy|save|restore|clear [file]\n");
            return 2;
        }
        NSString *command = [NSString stringWithUTF8String:argv[1]];

        if ([command isEqualToString:@"clear"]) {
            [[NSPasteboard generalPasteboard] clearContents];
            return 0;
        }

        if ([command isEqualToString:@"ax"]) {
            if (AXIsProcessTrusted()) {
                return 0;
            }
            if (getenv("SMERSH_NO_AX_PROMPT") == NULL) {
                CFStringRef keys[] = {kAXTrustedCheckOptionPrompt};
                CFBooleanRef values[] = {kCFBooleanTrue};
                CFDictionaryRef options = CFDictionaryCreate(
                    kCFAllocatorDefault, (const void **)keys, (const void **)values, 1,
                    &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
                if (options != NULL) {
                    AXIsProcessTrustedWithOptions(options);
                    CFRelease(options);
                }
            }
            return 3;
        }

        if (argc < 3) {
            fprintf(stderr, "smersh-pb: %s requires a file argument\n", argv[1]);
            return 2;
        }
        NSString *path = [NSString stringWithUTF8String:argv[2]];

        if ([command isEqualToString:@"save"]) {
            return save_pasteboard(path) ? 0 : 4;
        }
        if ([command isEqualToString:@"restore"]) {
            return restore_pasteboard(path) ? 0 : 4;
        }
        if ([command isEqualToString:@"copy"] || [command isEqualToString:@"paste"]) {
            NSString *text = read_text(path);
            if (text == nil || text.length == 0) {
                return 2;
            }
            if ([command isEqualToString:@"copy"]) {
                set_text(text);
                return 0;
            }

            if (!AXIsProcessTrusted()) {
                /* Keep the text in the clipboard so the user can paste manually. */
                set_text(text);
                return 3;
            }

            NSString *archive = [NSTemporaryDirectory()
                stringByAppendingPathComponent:[NSString stringWithFormat:@"smersh-pb-%d.plist", getpid()]];
            BOOL saved = save_pasteboard(archive);
            set_text(text);
            send_cmd_v();
            usleep(300 * 1000);
            if (saved) {
                restore_pasteboard(archive);
                [[NSFileManager defaultManager] removeItemAtPath:archive error:NULL];
            }
            return 0;
        }

        fprintf(stderr, "smersh-pb: unknown command %s\n", argv[1]);
        return 2;
    }
}
