use crate::windows;
use serde_json::{json, Value};
use std::fs;
use std::path::{Path, PathBuf};

pub fn signals_settings_path(root: &Path) -> PathBuf {
    root.join("signals").join("user-settings.json")
}

pub fn local_settings_path() -> Option<PathBuf> {
    #[cfg(windows)]
    {
        std::env::var_os("LOCALAPPDATA").map(|dir| {
            PathBuf::from(dir)
                .join("UpdateDock")
                .join("user-settings.json")
        })
    }
    #[cfg(not(windows))]
    {
        std::env::var_os("HOME").map(|dir| {
            PathBuf::from(dir)
                .join(".local")
                .join("share")
                .join("UpdateDock")
                .join("user-settings.json")
        })
    }
}

pub fn persist_user_settings(root: &Path, settings: &Value) -> Result<PathBuf, String> {
    let body = serde_json::to_vec_pretty(settings).map_err(|e| e.to_string())?;
    let primary = signals_settings_path(root);
    if write_json_file(&primary, &body).is_ok() {
        return Ok(primary);
    }
    if let Some(fallback) = local_settings_path() {
        write_json_file(&fallback, &body)?;
        return Ok(fallback);
    }
    Err("could not persist settings".into())
}

pub fn load_saved_user_settings(root: &Path) -> Option<Value> {
    read_settings_file(&signals_settings_path(root)).or_else(|| {
        local_settings_path().and_then(|path| read_settings_file(&path))
    })
}

pub fn pending_action_settings(root: &Path) -> Option<Value> {
    let path = root.join("signals").join("user-actions.json");
    let raw = fs::read_to_string(path).ok()?;
    let doc: Value = serde_json::from_str(&raw).ok()?;
    let actions = doc.get("actions")?.as_array()?;
    actions.iter().rev().find_map(|action| {
        if action.get("type").and_then(|v| v.as_str()) == Some("save_settings") {
            action.get("settings").cloned()
        } else {
            None
        }
    })
}

pub fn merge_settings(base: &Value, overlay: &Value) -> Value {
    let mut merged = windows::default_settings();
    if let Some(obj) = merged.as_object_mut() {
        if let Some(existing) = base.as_object() {
            for (key, value) in existing {
                obj.insert(key.clone(), value.clone());
            }
        }
        if let Some(existing) = overlay.as_object() {
            for (key, value) in existing {
                obj.insert(key.clone(), value.clone());
            }
        }
        if obj.get("includeStoreOffice").and_then(|v| v.as_str()) == Some("Off") {
            obj.insert("updateStore".into(), Value::Bool(false));
            obj.insert("updateOffice".into(), Value::Bool(false));
        }
        if obj.get("driversFirmware").and_then(|v| v.as_str()) == Some("Off") {
            obj.insert("updateDrivers".into(), Value::Bool(false));
        }
    }
    merged
}

pub fn load_effective_settings(root: &Path) -> Value {
    let config_settings = if root.join("config.json").exists() {
        fs::read_to_string(root.join("config.json"))
            .ok()
            .and_then(|raw| serde_json::from_str::<Value>(&raw).ok())
            .map(|config| windows::settings_from_config(&config))
            .unwrap_or_else(windows::default_settings)
    } else {
        windows::default_settings()
    };

    let mut effective = config_settings;
    if let Some(saved) = load_saved_user_settings(root) {
        effective = merge_settings(&effective, &saved);
    }
    if let Some(pending) = pending_action_settings(root) {
        effective = merge_settings(&effective, &pending);
    }
    effective
}

fn read_settings_file(path: &Path) -> Option<Value> {
    let raw = fs::read_to_string(path).ok()?;
    let value: Value = serde_json::from_str(&raw).ok()?;
    if value.get("settings").is_some() {
        value.get("settings").cloned()
    } else if value.is_object() {
        Some(value)
    } else {
        None
    }
}

fn write_json_file(path: &Path, body: &[u8]) -> Result<(), String> {
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent).map_err(|e| e.to_string())?;
    }
    let tmp = path.with_extension("json.tmp");
    fs::write(&tmp, body).map_err(|e| e.to_string())?;
    fs::rename(&tmp, path).map_err(|e| e.to_string())?;
    Ok(())
}

pub fn overlay_config_settings(config: &mut Value, settings: &Value) {
    if let Some(obj) = config.as_object_mut() {
        obj.insert("settings".into(), settings.clone());
        obj.entry("schemaVersion").or_insert(json!(1));
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicU64, Ordering};
    use std::time::{SystemTime, UNIX_EPOCH};

    fn temp_root() -> PathBuf {
        static COUNTER: AtomicU64 = AtomicU64::new(0);
        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let n = COUNTER.fetch_add(1, Ordering::Relaxed);
        let root = std::env::temp_dir().join(format!(
            "updatedock-settings-{}-{}-{}",
            std::process::id(),
            stamp,
            n
        ));
        fs::create_dir_all(root.join("signals")).unwrap();
        root
    }

    #[test]
    fn saving_settings_persists_and_is_returned_on_subsequent_load() {
        let root = temp_root();
        fs::write(
            root.join("config.json"),
            serde_json::to_vec_pretty(&json!({
                "schemaVersion": 1,
                "settings": {
                    "appsSchedule": "Automatic",
                    "checkFrequency": "Daily",
                    "quietHours": "08:00-18:00",
                    "restartMode": "Tonight",
                    "deferUpdates": "Off"
                }
            }))
            .unwrap(),
        )
        .unwrap();

        let saved = json!({
            "appsSchedule": "Manual",
            "checkFrequency": "Weekly",
            "quietHours": "07:00-22:00",
            "restartMode": "AskMe",
            "deferUpdates": "1day",
            "includeStoreOffice": "Off",
            "driversFirmware": "Off"
        });
        persist_user_settings(&root, &saved).unwrap();

        let loaded = load_effective_settings(&root);
        assert_eq!(loaded["appsSchedule"], "Manual");
        assert_eq!(loaded["checkFrequency"], "Weekly");
        assert_eq!(loaded["quietHours"], "07:00-22:00");
        assert_eq!(loaded["restartMode"], "AskMe");
        assert_eq!(loaded["deferUpdates"], "1day");
        assert_eq!(loaded["includeStoreOffice"], "Off");
        assert_eq!(loaded["updateStore"], false);
        assert_eq!(loaded["driversFirmware"], "Off");
        assert_eq!(loaded["updateDrivers"], false);

        let reloaded = load_effective_settings(&root);
        assert_eq!(reloaded["restartMode"], "AskMe");
        let _ = fs::remove_dir_all(root);
    }

    #[test]
    fn pending_save_settings_action_overlays_config() {
        let root = temp_root();
        fs::write(
            root.join("config.json"),
            serde_json::to_vec_pretty(&json!({
                "settings": { "restartMode": "Tonight" }
            }))
            .unwrap(),
        )
        .unwrap();
        fs::write(
            root.join("signals").join("user-actions.json"),
            serde_json::to_vec_pretty(&json!({
                "actions": [{
                    "type": "save_settings",
                    "settings": { "restartMode": "Automatic" }
                }]
            }))
            .unwrap(),
        )
        .unwrap();

        let loaded = load_effective_settings(&root);
        assert_eq!(loaded["restartMode"], "Automatic");
        let _ = fs::remove_dir_all(root);
    }
}
