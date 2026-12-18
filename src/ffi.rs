use std::ffi::{CStr, CString};
use std::os::raw::c_char;
use std::sync::atomic::{AtomicI32, Ordering};
use std::sync::{Mutex, OnceLock};

use crate::config::{Config, HotkeyMode};

// Lock-free hot-path atomics read directly from the real-time CGEventTap thread (< 10 ns).
static HOTKEY_MODE: AtomicI32 = AtomicI32::new(0);
static ANTI_ROLLBACK: AtomicI32 = AtomicI32::new(1);

unsafe extern "C" {
    pub fn fastlang_macos_init_and_run(
        hotkey_mode: i32,
        anti_rollback: i32,
        launch_at_login: i32,
    );
    pub fn fastlang_macos_switch_next(anti_rollback: i32);
    pub fn fastlang_macos_switch_index(index: i32, anti_rollback: i32);
    pub fn fastlang_macos_sync_menu(
        hotkey_mode: i32,
        anti_rollback: i32,
        launch_at_login: i32,
        tap_healthy: i32,
        ax_granted: i32,
        current_code: *const c_char,
        current_name: *const c_char,
    );
    pub fn fastlang_macos_set_launch_at_login(enabled: i32) -> i32;
    pub fn fastlang_macos_is_launch_at_login_enabled() -> i32;
    pub fn fastlang_macos_open_accessibility();
    pub fn fastlang_macos_rebuild_event_tap();
    pub fn fastlang_macos_run_diagnostics();
}

struct AppState {
    config: Config,
    tap_healthy: i32,
    ax_granted: i32,
    current_code: String,
    current_name: String,
}

static STATE: OnceLock<Mutex<AppState>> = OnceLock::new();

fn state() -> &'static Mutex<AppState> {
    STATE.get_or_init(|| {
        let mut config = Config::load();
        if unsafe { fastlang_macos_is_launch_at_login_enabled() != 0 } {
            config.launch_at_login = true;
        }
        HOTKEY_MODE.store(config.hotkey_mode as i32, Ordering::Relaxed);
        ANTI_ROLLBACK.store(if config.anti_rollback { 1 } else { 0 }, Ordering::Relaxed);
        Mutex::new(AppState {
            config,
            tap_healthy: 0,
            ax_granted: 0,
            current_code: "EN".to_string(),
            current_name: String::new(),
        })
    })
}

pub fn run_app() {
    let cfg = {
        let guard = state().lock().unwrap();
        guard.config.clone()
    };
    HOTKEY_MODE.store(cfg.hotkey_mode as i32, Ordering::Release);
    ANTI_ROLLBACK.store(if cfg.anti_rollback { 1 } else { 0 }, Ordering::Release);
    unsafe {
        fastlang_macos_init_and_run(
            cfg.hotkey_mode as i32,
            if cfg.anti_rollback { 1 } else { 0 },
            if cfg.launch_at_login { 1 } else { 0 },
        );
    }
}

pub fn run_diagnostics() {
    unsafe {
        fastlang_macos_run_diagnostics();
    }
}

fn cstr_to_string(ptr: *const c_char) -> String {
    if ptr.is_null() {
        return String::new();
    }
    unsafe { CStr::from_ptr(ptr).to_string_lossy().into_owned() }
}

fn push_menu(st: &AppState) {
    let code = CString::new(st.current_code.replace('\0', "")).unwrap_or_default();
    let name = CString::new(st.current_name.replace('\0', "")).unwrap_or_default();
    unsafe {
        fastlang_macos_sync_menu(
            st.config.hotkey_mode as i32,
            if st.config.anti_rollback { 1 } else { 0 },
            if st.config.launch_at_login { 1 } else { 0 },
            st.tap_healthy,
            st.ax_granted,
            code.as_ptr(),
            name.as_ptr(),
        );
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn fastlang_rust_get_hotkey_mode() -> i32 {
    HOTKEY_MODE.load(Ordering::Acquire)
}

#[unsafe(no_mangle)]
pub extern "C" fn fastlang_rust_get_anti_rollback() -> i32 {
    ANTI_ROLLBACK.load(Ordering::Acquire)
}

#[unsafe(no_mangle)]
pub extern "C" fn fastlang_rust_on_trigger(cmd: i32, payload: i32) {
    let anti_rollback = ANTI_ROLLBACK.load(Ordering::Acquire);
    match cmd {
        0 => unsafe { fastlang_macos_switch_next(anti_rollback) },
        1 => unsafe { fastlang_macos_switch_index(payload, anti_rollback) },
        _ => {}
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn fastlang_rust_on_menu_action(action: i32, value: i32) {
    let mut toggle_login: Option<bool> = None;
    let mut open_ax = false;
    let mut rebuild_tap = false;

    {
        let mut guard = state().lock().unwrap();
        match action {
            1 => {
                guard.config.hotkey_mode = HotkeyMode::from_i32(value);
                HOTKEY_MODE.store(guard.config.hotkey_mode as i32, Ordering::Release);
                let _ = guard.config.save();
            }
            2 => {
                guard.config.anti_rollback = !guard.config.anti_rollback;
                ANTI_ROLLBACK.store(
                    if guard.config.anti_rollback { 1 } else { 0 },
                    Ordering::Release,
                );
                let _ = guard.config.save();
            }
            3 => {
                toggle_login = Some(!guard.config.launch_at_login);
            }
            4 => open_ax = true,
            5 => rebuild_tap = true,
            _ => {}
        }
        if toggle_login.is_none() {
            push_menu(&guard);
        }
    }

    if let Some(next_login) = toggle_login {
        let ok = unsafe { fastlang_macos_set_launch_at_login(if next_login { 1 } else { 0 }) };
        let mut guard = state().lock().unwrap();
        if ok != 0 {
            guard.config.launch_at_login = next_login;
            let _ = guard.config.save();
        }
        push_menu(&guard);
    }
    if open_ax {
        unsafe { fastlang_macos_open_accessibility() };
    }
    if rebuild_tap {
        unsafe { fastlang_macos_rebuild_event_tap() };
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn fastlang_rust_on_watchdog(
    tap_healthy: i32,
    ax_granted: i32,
    current_code: *const c_char,
    current_name: *const c_char,
) {
    let code = cstr_to_string(current_code);
    let name = cstr_to_string(current_name);
    let mut guard = state().lock().unwrap();
    let changed = guard.tap_healthy != tap_healthy
        || guard.ax_granted != ax_granted
        || guard.current_code != code
        || guard.current_name != name;
    guard.tap_healthy = tap_healthy;
    guard.ax_granted = ax_granted;
    guard.current_code = code;
    guard.current_name = name;
    if changed {
        push_menu(&guard);
    }
}
