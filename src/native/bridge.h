#ifndef FASTLANG_BRIDGE_H
#define FASTLANG_BRIDGE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Hotkey modes
enum {
    FASTLANG_HOTKEY_CTRL_SPACE = 0, // Ctrl+Space (instant toggle, zero macOS popup)
    FASTLANG_HOTKEY_CMD_SPLIT  = 1, // Left Cmd tap -> Layout #1 (EN), Right Cmd tap -> Layout #2 (RU)
    FASTLANG_HOTKEY_OPT_SHIFT  = 2, // Option+Shift tap (Windows Alt+Shift style)
    FASTLANG_HOTKEY_CAPS_LOCK  = 3  // Caps Lock tap (instant toggle, Shift+Caps = real CAPS LOCK)
};

// Switch commands dispatched from event tap -> Rust -> input source engine
enum {
    FASTLANG_CMD_TOGGLE_NEXT = 0,
    FASTLANG_CMD_SELECT_IDX  = 1  // payload = 0..N-1
};

// Menu actions from Cocoa menu bar -> Rust
enum {
    FASTLANG_MENU_SET_HOTKEY        = 1,
    FASTLANG_MENU_TOGGLE_ROLLBACK   = 2,
    FASTLANG_MENU_TOGGLE_LOGIN      = 3,
    FASTLANG_MENU_OPEN_AX           = 4,
    FASTLANG_MENU_REBUILD_TAP       = 5
};

// ============================================================================
// Callbacks implemented in Rust (called from Objective-C)
// ============================================================================
extern void    fastlang_rust_on_trigger(int32_t cmd, int32_t payload);
extern void    fastlang_rust_on_menu_action(int32_t action, int32_t value);
extern int32_t fastlang_rust_get_hotkey_mode(void);
extern int32_t fastlang_rust_get_anti_rollback(void);
extern void    fastlang_rust_on_watchdog(int32_t tap_healthy,
                                         int32_t ax_granted,
                                         const char *current_code,
                                         const char *current_name);

// ============================================================================
// Functions implemented in Objective-C (called from Rust)
// ============================================================================
extern void    fastlang_macos_init_and_run(int32_t hotkey_mode,
                                           int32_t anti_rollback,
                                           int32_t launch_at_login);
extern void    fastlang_macos_switch_next(int32_t anti_rollback);
extern void    fastlang_macos_switch_index(int32_t index, int32_t anti_rollback);
extern void    fastlang_macos_sync_menu(int32_t hotkey_mode,
                                        int32_t anti_rollback,
                                        int32_t launch_at_login,
                                        int32_t tap_healthy,
                                        int32_t ax_granted,
                                        const char *current_code,
                                        const char *current_name);
extern int32_t fastlang_macos_set_launch_at_login(int32_t enabled);
extern int32_t fastlang_macos_is_launch_at_login_enabled(void);
extern void    fastlang_macos_open_accessibility(void);
extern void    fastlang_macos_rebuild_event_tap(void);
extern void    fastlang_macos_run_diagnostics(void);

#ifdef __OBJC__
#import <Cocoa/Cocoa.h>

void fastlang_tis_init(void (^on_changed)(NSString *code, NSString *name));
void fastlang_tis_reload_sources(void);
void fastlang_tis_switch_next(BOOL anti_rollback);
void fastlang_tis_switch_to_index(NSInteger index, BOOL anti_rollback);
NSString *fastlang_tis_current_code(void);
NSString *fastlang_tis_current_name(void);
NSUInteger fastlang_tis_source_count(void);
void fastlang_tis_run_benchmark(void);

void fastlang_tap_start(void);
void fastlang_tap_stop(void);
BOOL fastlang_tap_is_healthy(void);
void fastlang_tap_ensure_healthy(void);
void fastlang_tap_set_frontmost_pid(pid_t pid);
void fastlang_tap_sync_caps_remap(int32_t hotkey_mode);
void fastlang_tap_restore_caps_remap(void);

#endif // __OBJC__

#ifdef __cplusplus
}
#endif

#endif // FASTLANG_BRIDGE_H
