use std::env;
use std::fs;
use std::path::PathBuf;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(i32)]
pub enum HotkeyMode {
    CtrlSpace = 0,
    CmdSplit = 1,
    OptShift = 2,
    CapsLock = 3,
}

impl HotkeyMode {
    pub fn from_i32(v: i32) -> Self {
        match v {
            1 => Self::CmdSplit,
            2 => Self::OptShift,
            3 => Self::CapsLock,
            _ => Self::CtrlSpace,
        }
    }

    pub fn as_str(self) -> &'static str {
        match self {
            Self::CtrlSpace => "ctrl_space",
            Self::CmdSplit => "cmd_split",
            Self::OptShift => "opt_shift",
            Self::CapsLock => "caps_lock",
        }
    }

    pub fn from_str(s: &str) -> Self {
        match s.trim() {
            "cmd_split" => Self::CmdSplit,
            "opt_shift" => Self::OptShift,
            "caps_lock" => Self::CapsLock,
            _ => Self::CtrlSpace,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Config {
    pub hotkey_mode: HotkeyMode,
    pub anti_rollback: bool,
    pub launch_at_login: bool,
}

impl Default for Config {
    fn default() -> Self {
        Self {
            hotkey_mode: HotkeyMode::CtrlSpace,
            anti_rollback: true,
            launch_at_login: true,
        }
    }
}

impl Config {
    pub fn config_path() -> Option<PathBuf> {
        let home = env::var_os("HOME")?;
        Some(
            PathBuf::from(home)
                .join("Library")
                .join("Application Support")
                .join("FastLang")
                .join("config.json"),
        )
    }

    pub fn load() -> Self {
        let Some(path) = Self::config_path() else {
            return Self::default();
        };
        match fs::read_to_string(&path) {
            Ok(text) => Self::from_json(&text),
            Err(_) => Self::default(),
        }
    }

    pub fn save(&self) -> Result<(), String> {
        let Some(path) = Self::config_path() else {
            return Err("HOME not set".to_string());
        };
        if let Some(parent) = path.parent() {
            fs::create_dir_all(parent).map_err(|e| e.to_string())?;
        }
        let tmp = path.with_extension("json.tmp");
        fs::write(&tmp, self.to_json()).map_err(|e| e.to_string())?;
        fs::rename(&tmp, &path).map_err(|e| e.to_string())?;
        Ok(())
    }

    pub fn to_json(&self) -> String {
        format!(
            "{{\n  \"hotkey_mode\": \"{}\",\n  \"anti_rollback\": {},\n  \"launch_at_login\": {}\n}}\n",
            self.hotkey_mode.as_str(),
            self.anti_rollback,
            self.launch_at_login
        )
    }

    pub fn from_json(text: &str) -> Self {
        let mut cfg = Self::default();
        for raw_line in text.lines() {
            let line = raw_line.trim().trim_end_matches(',');
            let Some((k_raw, v_raw)) = line.split_once(':') else {
                continue;
            };
            let key = k_raw.trim().trim_matches('"');
            let val = v_raw.trim().trim_matches('"');
            match key {
                "hotkey_mode" => cfg.hotkey_mode = HotkeyMode::from_str(val),
                "anti_rollback" => cfg.anti_rollback = val == "true",
                "launch_at_login" => cfg.launch_at_login = val == "true",
                _ => {}
            }
        }
        cfg
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn config_roundtrip() {
        let cfg = Config {
            hotkey_mode: HotkeyMode::CmdSplit,
            anti_rollback: false,
            launch_at_login: false,
        };
        assert_eq!(Config::from_json(&cfg.to_json()), cfg);
    }

    #[test]
    fn config_handles_partial_input() {
        let decoded = Config::from_json("{\n  \"hotkey_mode\": \"caps_lock\"\n}");
        assert_eq!(decoded.hotkey_mode, HotkeyMode::CapsLock);
        assert!(decoded.anti_rollback);
        assert!(decoded.launch_at_login);
    }
}
