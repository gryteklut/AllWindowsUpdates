use serde_json::{json, Value};
use std::fs;
use std::path::{Path, PathBuf};
#[cfg(windows)]
use std::process::Command;

pub fn windows_state_path(root: &Path) -> PathBuf {
    root.join("windows-state.json")
}

pub fn default_windows_state() -> Value {
    json!({
        "status": "up_to_date",
        "title": "Windows",
        "progress": 0,
        "phase": "idle",
        "restartPending": false,
        "deferredUntil": null,
        "lastCheckAt": null,
        "failed": false,
        "failureLog": null
    })
}

pub fn default_settings() -> Value {
    json!({
        "appsSchedule": "Automatic",
        "checkFrequency": "Daily",
        "quietHours": "08:00-18:00",
        "restartMode": "Tonight",
        "deferUpdates": "Off",
        "appEngine": "Auto",
        "autoStart": true
    })
}

pub fn read_windows_state(root: &Path) -> Value {
    let path = windows_state_path(root);
    if let Ok(raw) = fs::read_to_string(&path) {
        if let Ok(value) = serde_json::from_str::<Value>(&raw) {
            return normalize_windows_state(value);
        }
    }
    #[cfg(windows)]
    {
        return live_windows_state();
    }
    #[cfg(not(windows))]
    {
        default_windows_state()
    }
}

pub fn normalize_windows_state(mut value: Value) -> Value {
    let failed = value.get("failed").and_then(|v| v.as_bool()).unwrap_or(false);
    if failed {
        if let Some(obj) = value.as_object_mut() {
            obj.insert("status".into(), Value::String("up_to_date".into()));
            obj.insert("restartPending".into(), Value::Bool(false));
        }
    }
    value
}

pub fn user_facing_windows_status(state: &Value) -> &'static str {
    if state.get("failed").and_then(|v| v.as_bool()).unwrap_or(false) {
        return "up_to_date";
    }
    match state.get("status").and_then(|v| v.as_str()).unwrap_or("up_to_date") {
        "updating" | "checking" => "updating",
        "restart_tonight" => "restart_tonight",
        "deferred" => "deferred",
        _ => "up_to_date",
    }
}

pub fn merge_unified_state(mut apps: Value, windows: Value, settings: Value) -> Value {
    if let Some(obj) = apps.as_object_mut() {
        obj.insert("schemaVersion".into(), json!(2));
        obj.insert("windows".into(), windows);
        obj.insert("settings".into(), settings);
        let apps_busy = obj
            .get("queue")
            .and_then(|v| v.as_array())
            .map(|queue| {
                queue.iter().any(|item| {
                    matches!(
                        item.get("status").and_then(|v| v.as_str()),
                        Some("queued" | "downloading" | "installing" | "completed")
                    )
                })
            })
            .unwrap_or(false);
        let windows_busy = obj
            .get("windows")
            .map(user_facing_windows_status)
            .map(|status| status == "updating")
            .unwrap_or(false);
        if apps_busy || windows_busy {
            obj.insert("overallStatus".into(), Value::String("updating".into()));
        } else {
            obj.insert("overallStatus".into(), Value::String("up_to_date".into()));
        }
    }
    apps
}

pub fn settings_from_config(config: &Value) -> Value {
    if let Some(settings) = config.get("settings") {
        return settings.clone();
    }
    default_settings()
}

#[cfg(windows)]
fn live_windows_state() -> Value {
    let restart = reboot_pending();
    let deferred_until = pause_expiry();
    let deferred = deferred_until
        .as_ref()
        .and_then(|stamp| chrono::DateTime::parse_from_rfc3339(stamp).ok())
        .map(|when| when > chrono::Utc::now())
        .unwrap_or(false);

    if deferred {
        return json!({
            "status": "deferred",
            "title": "Windows",
            "progress": 0,
            "phase": "deferred",
            "restartPending": false,
            "deferredUntil": deferred_until,
            "lastCheckAt": chrono::Utc::now().to_rfc3339(),
            "failed": false,
            "failureLog": null
        });
    }

    if restart {
        return json!({
            "status": "restart_tonight",
            "title": "Windows",
            "progress": 100,
            "phase": "restart",
            "restartPending": true,
            "deferredUntil": null,
            "lastCheckAt": chrono::Utc::now().to_rfc3339(),
            "failed": false,
            "failureLog": null
        });
    }

    default_windows_state()
}

#[cfg(windows)]
fn reboot_pending() -> bool {
    registry_key_exists(r"HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired")
        || registry_key_exists(r"HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending")
}

#[cfg(windows)]
fn pause_expiry() -> Option<String> {
    registry_value(
        r"HKLM\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings",
        "PauseUpdatesExpiryTime",
    )
}

#[cfg(windows)]
fn registry_key_exists(key: &str) -> bool {
    Command::new("reg")
        .args(["query", key])
        .output()
        .map(|out| out.status.success())
        .unwrap_or(false)
}

#[cfg(windows)]
fn registry_value(key: &str, name: &str) -> Option<String> {
    let output = Command::new("reg").args(["query", key, "/v", name]).output().ok()?;
    if !output.status.success() {
        return None;
    }
    let text = String::from_utf8_lossy(&output.stdout);
    for line in text.lines() {
        let line = line.trim();
        if line.starts_with(name) {
            let parts: Vec<&str> = line.split_whitespace().collect();
            if parts.len() >= 3 {
                return Some(parts[2..].join(" "));
            }
        }
    }
    None
}

pub fn write_settings(config_path: &Path, settings: &Value) -> Result<(), String> {
    let mut config = if config_path.exists() {
        let raw = fs::read_to_string(config_path).map_err(|e| e.to_string())?;
        serde_json::from_str::<Value>(&raw).unwrap_or_else(|_| json!({}))
    } else {
        json!({})
    };
    if let Some(obj) = config.as_object_mut() {
        obj.insert("settings".into(), settings.clone());
        obj.entry("schemaVersion").or_insert(json!(1));
    }
    if let Some(parent) = config_path.parent() {
        fs::create_dir_all(parent).map_err(|e| e.to_string())?;
    }
    fs::write(
        config_path,
        serde_json::to_vec_pretty(&config).map_err(|e| e.to_string())?,
    )
    .map_err(|e| e.to_string())?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hides_windows_failures_from_user_facing_status() {
        let failed = json!({
            "status": "updating",
            "failed": true,
            "failureLog": "0x80240034"
        });
        let normalized = normalize_windows_state(failed);
        assert_eq!(user_facing_windows_status(&normalized), "up_to_date");
        assert_eq!(normalized["status"], "up_to_date");
    }

    #[test]
    fn merges_busy_windows_into_updating() {
        let apps = json!({
            "overallStatus": "up_to_date",
            "queue": []
        });
        let windows = json!({
            "status": "updating",
            "failed": false
        });
        let merged = merge_unified_state(apps, windows, default_settings());
        assert_eq!(merged["overallStatus"], "updating");
        assert_eq!(merged["schemaVersion"], 2);
    }

    #[test]
    fn restart_tonight_does_not_look_like_failure() {
        let apps = json!({ "overallStatus": "error", "queue": [{ "status": "failed" }] });
        let windows = json!({ "status": "restart_tonight", "failed": false, "restartPending": true });
        let merged = merge_unified_state(apps, windows, default_settings());
        assert_eq!(merged["overallStatus"], "up_to_date");
        assert_eq!(merged["windows"]["status"], "restart_tonight");
    }
}
