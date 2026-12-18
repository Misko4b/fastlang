#import "bridge.h"
#import <Carbon/Carbon.h>
#import <IOKit/hidsystem/IOHIDLib.h>
#import <IOKit/hidsystem/IOHIDParameter.h>
#import <dlfcn.h>
#import <pthread.h>
#import <stdatomic.h>

// Device-dependent macOS Command flags (distinguish Left Cmd vs Right Cmd reliably)
static const CGEventFlags kDeviceLeftCmdMask  = 0x00000008ULL;
static const CGEventFlags kDeviceRightCmdMask = 0x00000010ULL;

// HID Usage IDs for zero-delay Caps Lock remapping (Caps Lock -> F18 = macOS keycode 79).
// Remapping Caps Lock at the HID layer eliminates Apple's built-in ~100ms Caps Lock hold delay,
// prevents the Caps Lock LED from blinking, and guarantees the first typed letter is never capitalized!
static const uint64_t kHidUsageCapsLock = 0x700000039ULL;
static const uint64_t kHidUsageF18      = 0x70000006DULL;
static const CGKeyCode kKeycodeF18      = 79;

// IOKit HID EventSystemClient functions (same mechanism used by Apple's `hidutil`)
typedef IOHIDEventSystemClientRef (*IOHIDEventSystemClientCreateSimpleClient_fn)(CFAllocatorRef allocator);
typedef Boolean (*IOHIDEventSystemClientSetProperty_fn)(IOHIDEventSystemClientRef client, CFStringRef key, CFTypeRef value);
typedef CFTypeRef (*IOHIDEventSystemClientCopyProperty_fn)(IOHIDEventSystemClientRef client, CFStringRef key);

static IOHIDEventSystemClientCreateSimpleClient_fn fn_HIDCreateClient = NULL;
static IOHIDEventSystemClientSetProperty_fn        fn_HIDSetProp = NULL;
static IOHIDEventSystemClientCopyProperty_fn       fn_HIDCopyProp = NULL;

static void resolve_hid_symbols(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        void *iokit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY);
        if (iokit) {
            fn_HIDCreateClient = (IOHIDEventSystemClientCreateSimpleClient_fn)dlsym(iokit, "IOHIDEventSystemClientCreateSimpleClient");
            fn_HIDSetProp = (IOHIDEventSystemClientSetProperty_fn)dlsym(iokit, "IOHIDEventSystemClientSetProperty");
            fn_HIDCopyProp = (IOHIDEventSystemClientCopyProperty_fn)dlsym(iokit, "IOHIDEventSystemClientCopyProperty");
        }
    });
}

static BOOL g_caps_remap_applied = NO;

static void set_caps_to_f18_remap(BOOL enable) {
    resolve_hid_symbols();
    if (!fn_HIDCreateClient || !fn_HIDSetProp) return;

    IOHIDEventSystemClientRef client = fn_HIDCreateClient(kCFAllocatorDefault);
    if (!client) return;

    // Preserve any unrelated custom user key mappings already configured on the system.
    NSMutableArray<NSDictionary *> *filtered = [NSMutableArray array];
    if (fn_HIDCopyProp) {
        CFTypeRef existingRef = fn_HIDCopyProp(client, CFSTR("UserKeyMapping"));
        if (existingRef) {
            if (CFGetTypeID(existingRef) == CFArrayGetTypeID()) {
                NSArray *existing = (__bridge NSArray *)existingRef;
                for (id item in existing) {
                    if ([item isKindOfClass:[NSDictionary class]]) {
                        NSDictionary *d = (NSDictionary *)item;
                        uint64_t src = [d[@"HIDKeyboardModifierMappingSrc"] unsignedLongLongValue];
                        uint64_t dst = [d[@"HIDKeyboardModifierMappingDst"] unsignedLongLongValue];
                        if (src == kHidUsageCapsLock && dst == kHidUsageF18) {
                            continue; // Strip our own mapping before re-adding or removing
                        }
                        [filtered addObject:d];
                    }
                }
            }
            CFRelease(existingRef);
        }
    }

    if (enable) {
        [filtered addObject:@{
            @"HIDKeyboardModifierMappingSrc": @(kHidUsageCapsLock),
            @"HIDKeyboardModifierMappingDst": @(kHidUsageF18),
        }];
    }

    fn_HIDSetProp(client, CFSTR("UserKeyMapping"), (__bridge CFArrayRef)filtered);
    CFRelease(client);
    g_caps_remap_applied = enable;
}

void fastlang_tap_sync_caps_remap(int32_t hotkey_mode) {
    BOOL want = (hotkey_mode == FASTLANG_HOTKEY_CAPS_LOCK);
    if (want) {
        // Always re-apply in Caps Lock mode (handles newly connected Bluetooth/USB keyboards & wake).
        set_caps_to_f18_remap(YES);
    } else if (g_caps_remap_applied) {
        set_caps_to_f18_remap(NO);
    }
}

void fastlang_tap_restore_caps_remap(void) {
    if (g_caps_remap_applied) {
        set_caps_to_f18_remap(NO);
    }
}

// Toggle real hardware CAPS LOCK state (used when pressing Shift + Caps Lock in Caps Lock mode).
static void toggle_hardware_caps_lock(void) {
    io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(kIOHIDSystemClass));
    if (!svc) return;
    io_connect_t conn = IO_OBJECT_NULL;
    if (IOServiceOpen(svc, mach_task_self(), kIOHIDParamConnectType, &conn) == KERN_SUCCESS) {
        bool state = false;
        if (IOHIDGetModifierLockState(conn, kIOHIDCapsLockState, &state) == KERN_SUCCESS) {
            IOHIDSetModifierLockState(conn, kIOHIDCapsLockState, !state);
        }
        IOServiceClose(conn);
    }
    IOObjectRelease(svc);
}

// Fallback force-off if hardware Caps Lock keycode 57 ever fires before HID remap applies.
static void force_hardware_caps_lock_off(void) {
    io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(kIOHIDSystemClass));
    if (!svc) return;
    io_connect_t conn = IO_OBJECT_NULL;
    if (IOServiceOpen(svc, mach_task_self(), kIOHIDParamConnectType, &conn) == KERN_SUCCESS) {
        IOHIDSetModifierLockState(conn, kIOHIDCapsLockState, false);
        IOServiceClose(conn);
    }
    IOObjectRelease(svc);
}

// ============================================================================
// Ultra-Low-Latency Lock-Free CGEventTap (ZERO AppKit/ObjC calls in callback!)
// ============================================================================

static CFMachPortRef      g_tap = NULL;
static CFRunLoopSourceRef g_source = NULL;
static CFRunLoopRef       g_tap_rl = NULL;
static _Atomic BOOL       g_tap_running = NO;
static _Atomic BOOL       g_tap_healthy = NO;
static _Atomic int32_t    g_frontmost_pid = 0;

// Tap-detection state (owned strictly by event-tap thread — 0 mutexes, 0 ObjC allocations!)
static int32_t        g_pending_cmd_keycode = 0; // 55 = Left Cmd, 54 = Right Cmd
static CFAbsoluteTime g_pending_cmd_time = 0.0;
static int32_t        g_pending_cmd_front_pid = 0;
static BOOL           g_pending_opt_shift = NO;
static CFAbsoluteTime g_pending_opt_shift_time = 0.0;
static CFAbsoluteTime g_last_caps_reset_time = 0.0;
static int32_t        g_swallow_keyup_code = -1;

static const CGEventFlags kModMask =
    kCGEventFlagMaskCommand |
    kCGEventFlagMaskAlternate |
    kCGEventFlagMaskControl |
    kCGEventFlagMaskShift;

static const CFTimeInterval kMaxModifierTapSec = 0.45;

void fastlang_tap_set_frontmost_pid(pid_t pid) {
    atomic_store_explicit(&g_frontmost_pid, (int32_t)pid, memory_order_release);
}

static inline void dispatch_trigger(int32_t cmd, int32_t payload) {
    dispatch_async(dispatch_get_main_queue(), ^{
        fastlang_rust_on_trigger(cmd, payload);
    });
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
        // Any normal key press cancels modifier-only taps (Cmd+C, Cmd+V, Cmd+Tab, Opt+Shift+Arrow).
        g_pending_cmd_keycode = 0;
        g_pending_opt_shift = NO;

        CGKeyCode code = (CGKeyCode)CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode);
        CGEventFlags mods = CGEventGetFlags(event) & kModMask;
        BOOL isRepeat = CGEventGetIntegerValueField(event, kCGKeyboardEventAutorepeat) != 0;

        // Mode 0: Ctrl + Space (instant toggle, swallows slow macOS #60 HUD)
        if (mode == FASTLANG_HOTKEY_CTRL_SPACE) {
            if (code == 49 && mods == kCGEventFlagMaskControl) {
                g_swallow_keyup_code = 49;
                if (!isRepeat) {
                    dispatch_trigger(FASTLANG_CMD_TOGGLE_NEXT, 0);
                }
                return NULL;
            }
        }

        // Mode 3: Zero-delay Caps Lock (HID remapped Caps Lock -> F18 keycode 79!)
        if (mode == FASTLANG_HOTKEY_CAPS_LOCK && code == kKeycodeF18) {
            g_swallow_keyup_code = kKeycodeF18;
            if (!isRepeat) {
                if ((mods & kCGEventFlagMaskShift) != 0) {
                    // Shift + Caps Lock -> toggle real hardware CAPS LOCK cleanly
                    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
                        toggle_hardware_caps_lock();
                    });
                } else {
                    // Instant 0ms layout switch (never touches hardware Caps Lock LED!)
                    dispatch_trigger(FASTLANG_CMD_TOGGLE_NEXT, 0);
                }
            }
            return NULL;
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
            CGEventFlags thisCmdBit = (keycode == 55) ? kDeviceLeftCmdMask : kDeviceRightCmdMask;
            CGEventFlags otherCmdBit = (keycode == 55) ? kDeviceRightCmdMask : kDeviceLeftCmdMask;
            BOOL thisDown = (rawFlags & thisCmdBit) != 0;
            BOOL otherDown = (rawFlags & otherCmdBit) != 0;

            if (thisDown) {
                // Only arm tap when ONLY this single Command key is pressed (no Shift/Ctrl/Opt/other Cmd).
                if (mods == kCGEventFlagMaskCommand && !otherDown) {
                    g_pending_cmd_keycode = (int32_t)keycode;
                    g_pending_cmd_time = CFAbsoluteTimeGetCurrent();
                    g_pending_cmd_front_pid = atomic_load_explicit(&g_frontmost_pid, memory_order_acquire);
                } else {
                    g_pending_cmd_keycode = 0;
                }
            } else {
                // Released this Command key cleanly.
                if (g_pending_cmd_keycode == (int32_t)keycode && !otherDown && (mods & ~kCGEventFlagMaskCommand) == 0) {
                    CFAbsoluteTime dt = CFAbsoluteTimeGetCurrent() - g_pending_cmd_time;
                    int32_t nowPid = atomic_load_explicit(&g_frontmost_pid, memory_order_acquire);
                    // Guard against WinTab swallowing Cmd+Tab (which changes frontmost app without KeyDown reaching us)
                    if (dt <= kMaxModifierTapSec && nowPid == g_pending_cmd_front_pid) {
                        int32_t targetIdx = (keycode == 55) ? 0 : 1;
                        dispatch_trigger(FASTLANG_CMD_SELECT_IDX, targetIdx);
                    }
                }
                g_pending_cmd_keycode = 0;
            }
        } else {
            // Any other modifier pressed while Cmd held -> cancel tap.
            g_pending_cmd_keycode = 0;
        }
        return event;
    }

    // Mode 2: Option + Shift tap (exact Windows Alt+Shift feel!)
    // Triggers the moment the FIRST of Option/Shift is released (no waiting for both keys to lift,
    // and supports holding Option + tapping Shift repeatedly!).
    if (mode == FASTLANG_HOTKEY_OPT_SHIFT) {
        CGEventFlags optShift = kCGEventFlagMaskAlternate | kCGEventFlagMaskShift;
        if (mods == optShift) {
            g_pending_opt_shift = YES;
            g_pending_opt_shift_time = CFAbsoluteTimeGetCurrent();
        } else if ((mods & ~optShift) != 0) {
            // Command or Control pressed -> cancel.
            g_pending_opt_shift = NO;
        } else if (g_pending_opt_shift) {
            // Transitioned out of Option+Shift (to Option, Shift, or none) without any other key pressed!
            CFAbsoluteTime dt = CFAbsoluteTimeGetCurrent() - g_pending_opt_shift_time;
            if (dt <= kMaxModifierTapSec) {
                dispatch_trigger(FASTLANG_CMD_TOGGLE_NEXT, 0);
            }
            g_pending_opt_shift = NO;
        }
        return event;
    }

    // Fallback for Mode 3 if raw keycode 57 ever arrives before HID remap takes effect
    if (mode == FASTLANG_HOTKEY_CAPS_LOCK && keycode == 57) {
        if ((mods & kCGEventFlagMaskShift) != 0) {
            return event;
        }
        BOOL capsActivated = (rawFlags & kCGEventFlagMaskAlphaShift) != 0;
        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        if (capsActivated) {
            g_last_caps_reset_time = now;
            dispatch_trigger(FASTLANG_CMD_TOGGLE_NEXT, 0);
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
                force_hardware_caps_lock_off();
            });
            return NULL;
        }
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
