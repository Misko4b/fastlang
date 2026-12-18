#import "bridge.h"
#import <Carbon/Carbon.h>
#import <IOKit/hidsystem/IOHIDLib.h>
#import <IOKit/hidsystem/IOHIDParameter.h>
#import <pthread.h>
#import <stdatomic.h>

static CFMachPortRef      g_tap = NULL;
static CFRunLoopSourceRef g_source = NULL;
static CFRunLoopRef       g_tap_rl = NULL;
static _Atomic BOOL       g_tap_running = NO;
static _Atomic BOOL       g_tap_healthy = NO;

// Tap-detection state (owned exclusively by event-tap thread — 0 mutexes on hot path!)
static int32_t        g_pending_cmd_keycode = 0; // 55 = Left Cmd, 54 = Right Cmd
static CFAbsoluteTime g_pending_cmd_time = 0.0;
static pid_t          g_pending_cmd_front_pid = 0;
static BOOL           g_pending_opt_shift = NO;
static CFAbsoluteTime g_pending_opt_shift_time = 0.0;
static CFAbsoluteTime g_last_caps_reset_time = 0.0;
static int32_t        g_swallow_keyup_code = -1;

static const CGEventFlags kModMask =
    kCGEventFlagMaskCommand |
    kCGEventFlagMaskAlternate |
    kCGEventFlagMaskControl |
    kCGEventFlagMaskShift;

static const CFTimeInterval kMaxModifierTapSec = 0.35;

static inline void dispatch_trigger(int32_t cmd, int32_t payload) {
    dispatch_async(dispatch_get_main_queue(), ^{
        fastlang_rust_on_trigger(cmd, payload);
    });
}

// Force hardware Caps Lock state OFF via IOKit so using Caps Lock as a layout toggle never leaves CAPS on.
static void force_caps_lock_off(void) {
    io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(kIOHIDSystemClass));
    if (!svc) return;
    io_connect_t conn = IO_OBJECT_NULL;
    if (IOServiceOpen(svc, mach_task_self(), kIOHIDParamConnectType, &conn) == KERN_SUCCESS) {
        IOHIDSetModifierLockState(conn, kIOHIDCapsLockState, false);
        IOServiceClose(conn);
    }
    IOObjectRelease(svc);
}

static pid_t current_frontmost_pid(void) {
    NSRunningApplication *front = [[NSWorkspace sharedWorkspace] frontmostApplication];
    return front ? front.processIdentifier : 0;
}

static CGEventRef tap_callback(CGEventTapProxy proxy,
                               CGEventType type,
                               CGEventRef event,
                               void *userInfo) {
    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        if (g_tap != NULL) {
            CGEventTapEnable(g_tap, true);
            atomic_store(&g_tap_healthy, CGEventTapIsEnabled(g_tap));
        }
        return event;
    }

    int32_t mode = fastlang_rust_get_hotkey_mode();

    // Any mouse click/scroll immediately cancels pending modifier-only taps (e.g., Cmd+Click).
    if (type == kCGEventLeftMouseDown || type == kCGEventRightMouseDown || type == kCGEventScrollWheel) {
        g_pending_cmd_keycode = 0;
        g_pending_opt_shift = NO;
        return event;
    }

    if (type == kCGEventKeyUp) {
        CGKeyCode code = (CGKeyCode)CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode);
        if (g_swallow_keyup_code >= 0 && (int32_t)code == g_swallow_keyup_code) {
            g_swallow_keyup_code = -1;
            return NULL;
        }
        return event;
    }

    if (type == kCGEventKeyDown) {
        // Any normal key press cancels modifier-only taps (Cmd+C, Cmd+Tab, Opt+Shift+Arrow, etc.).
        g_pending_cmd_keycode = 0;
        g_pending_opt_shift = NO;

        if (mode == FASTLANG_HOTKEY_CTRL_SPACE) {
            CGKeyCode code = (CGKeyCode)CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode);
            CGEventFlags mods = CGEventGetFlags(event) & kModMask;
            if (code == 49 && mods == kCGEventFlagMaskControl) {
                BOOL isRepeat = CGEventGetIntegerValueField(event, kCGKeyboardEventAutorepeat) != 0;
                g_swallow_keyup_code = 49;
                if (!isRepeat) {
                    dispatch_trigger(FASTLANG_CMD_TOGGLE_NEXT, 0);
                }
                return NULL; // Swallow BEFORE macOS slow hotkey #60 HUD ever triggers!
            }
        }
        return event;
    }

    if (type != kCGEventFlagsChanged) {
        return event;
    }

    CGKeyCode keycode = (CGKeyCode)CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode);
    CGEventFlags rawFlags = CGEventGetFlags(event);
    CGEventFlags mods = rawFlags & kModMask;

    // Mode 1: Left Cmd tap -> Layout #0 (EN), Right Cmd tap -> Layout #1 (RU)
    if (mode == FASTLANG_HOTKEY_CMD_SPLIT) {
        if (keycode == 55 || keycode == 54) {
            BOOL cmdDown = (rawFlags & kCGEventFlagMaskCommand) != 0;
            if (cmdDown) {
                if (mods == kCGEventFlagMaskCommand) {
                    g_pending_cmd_keycode = (int32_t)keycode;
                    g_pending_cmd_time = CFAbsoluteTimeGetCurrent();
                    g_pending_cmd_front_pid = current_frontmost_pid();
                } else {
                    g_pending_cmd_keycode = 0;
                }
            } else {
                if (g_pending_cmd_keycode == (int32_t)keycode && mods == 0) {
                    CFAbsoluteTime dt = CFAbsoluteTimeGetCurrent() - g_pending_cmd_time;
                    pid_t nowPid = current_frontmost_pid();
                    // If frontmost app changed while Cmd was held (e.g. WinTab swallowed Cmd+Tab!),
                    // NEVER trigger a false language switch!
                    if (dt <= kMaxModifierTapSec && nowPid == g_pending_cmd_front_pid) {
                        int32_t targetIdx = (keycode == 55) ? 0 : 1;
                        dispatch_trigger(FASTLANG_CMD_SELECT_IDX, targetIdx);
                    }
                }
                g_pending_cmd_keycode = 0;
            }
        } else {
            // Another modifier was pressed while Cmd held -> cancel tap.
            g_pending_cmd_keycode = 0;
        }
        return event;
    }

    // Mode 2: Option + Shift tap (Windows Alt+Shift style)
    if (mode == FASTLANG_HOTKEY_OPT_SHIFT) {
        CGEventFlags optShift = kCGEventFlagMaskAlternate | kCGEventFlagMaskShift;
        if (mods == optShift) {
            g_pending_opt_shift = YES;
            g_pending_opt_shift_time = CFAbsoluteTimeGetCurrent();
        } else if (mods == 0) {
            if (g_pending_opt_shift) {
                CFAbsoluteTime dt = CFAbsoluteTimeGetCurrent() - g_pending_opt_shift_time;
                if (dt <= kMaxModifierTapSec) {
                    dispatch_trigger(FASTLANG_CMD_TOGGLE_NEXT, 0);
                }
                g_pending_opt_shift = NO;
            }
        } else if ((mods & ~optShift) != 0) {
            // Control or Command also pressed -> cancel.
            g_pending_opt_shift = NO;
        }
        return event;
    }

    // Mode 3: Caps Lock instant toggle (Shift + Caps Lock passes through for real CAPS LOCK)
    if (mode == FASTLANG_HOTKEY_CAPS_LOCK && keycode == 57) {
        if ((mods & kCGEventFlagMaskShift) != 0) {
            return event; // Shift + Caps Lock -> normal macOS CAPS LOCK
        }
        BOOL capsActivated = (rawFlags & kCGEventFlagMaskAlphaShift) != 0;
        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        if (capsActivated) {
            g_last_caps_reset_time = now;
            dispatch_trigger(FASTLANG_CMD_TOGGLE_NEXT, 0);
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
                force_caps_lock_off();
            });
            return NULL;
        }
        // Swallow synthetic off-transition from our force_caps_lock_off(), pass through manual off.
        return (now - g_last_caps_reset_time < 0.20) ? NULL : event;
    }

    return event;
}

static void *tap_thread_main(void *arg) {
    @autoreleasepool {
        pthread_setname_np("com.fastlang.eventtap");
        pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);

        CGEventMask mask =
            CGEventMaskBit(kCGEventKeyDown) |
            CGEventMaskBit(kCGEventKeyUp) |
            CGEventMaskBit(kCGEventFlagsChanged) |
            CGEventMaskBit(kCGEventLeftMouseDown) |
            CGEventMaskBit(kCGEventRightMouseDown) |
            CGEventMaskBit(kCGEventScrollWheel);

        CFMachPortRef tap = CGEventTapCreate(
            kCGSessionEventTap,
            kCGHeadInsertEventTap,
            kCGEventTapOptionDefault,
            mask,
            tap_callback,
            NULL
        );

        if (!tap) {
            atomic_store(&g_tap_healthy, NO);
            atomic_store(&g_tap_running, NO);
            return NULL;
        }

        CFRunLoopSourceRef src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0);
        CFRunLoopRef rl = CFRunLoopGetCurrent();

        g_tap = tap;
        g_source = src;
        g_tap_rl = rl;
        CFRetain(rl);

        CFRunLoopAddSource(rl, src, kCFRunLoopCommonModes);
        CGEventTapEnable(tap, true);
        atomic_store(&g_tap_healthy, CGEventTapIsEnabled(tap));

        CFRunLoopRun();

        CGEventTapEnable(tap, false);
        CFRunLoopRemoveSource(rl, src, kCFRunLoopCommonModes);
        CFRelease(src);
        CFMachPortInvalidate(tap);
        CFRelease(tap);
        CFRelease(rl);

        g_tap = NULL;
        g_source = NULL;
        g_tap_rl = NULL;
        atomic_store(&g_tap_healthy, NO);
        atomic_store(&g_tap_running, NO);
    }
    return NULL;
}

void fastlang_tap_start(void) {
    BOOL expected = NO;
    if (!atomic_compare_exchange_strong(&g_tap_running, &expected, YES)) {
        return;
    }
    pthread_t tid;
    pthread_attr_t attr;
    pthread_attr_init(&attr);
    pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
    if (pthread_create(&tid, &attr, tap_thread_main, NULL) != 0) {
        atomic_store(&g_tap_running, NO);
        atomic_store(&g_tap_healthy, NO);
    }
    pthread_attr_destroy(&attr);
}

void fastlang_tap_stop(void) {
    CFRunLoopRef rl = g_tap_rl;
    if (rl) CFRunLoopStop(rl);
}

BOOL fastlang_tap_is_healthy(void) {
    if (!g_tap) return NO;
    BOOL ok = CGEventTapIsEnabled(g_tap);
    atomic_store(&g_tap_healthy, ok);
    return ok;
}

void fastlang_tap_ensure_healthy(void) {
    if (g_tap) {
        if (!CGEventTapIsEnabled(g_tap)) {
            CGEventTapEnable(g_tap, true);
        }
        atomic_store(&g_tap_healthy, CGEventTapIsEnabled(g_tap));
        return;
    }
    if (AXIsProcessTrusted()) {
        fastlang_tap_start();
    }
}
