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
        "autoStart": true,
        "includeStoreOffice": "On",
        "driversFirmware": "Automatic",
        "updateStore": true,
        "updateOffice": true,
        "updateDrivers": true
    })
}

pub fn device_state_path(root: &Path) -> PathBuf {
    root.join("device-state.json")
}

pub fn store_office_state_path(root: &Path) -> PathBuf {
    root.join("store-office-state.json")
}

pub fn default_device_state() -> Value {
    json!({
        "vendor": "none",
        "status": "idle",
        "queue": [],
        "lastCheckAt": null,
        "failed": false,
        "failureLog": null
    })
}

pub fn default_store_office_state() -> Value {
    json!({
        "queue": [],
        "lastCheckAt": null,
        "failed": false,
        "failureLog": null
    })
}

pub fn read_device_state(root: &Path) -> Value {
    let path = device_state_path(root);
    if let Ok(raw) = fs::read_to_string(&path) {
        if let Ok(value) = serde_json::from_str::<Value>(&raw) {
            return normalize_device_state(value);
        }
    }
    default_device_state()
}

pub fn read_store_office_state(root: &Path) -> Value {
    let path = store_office_state_path(root);
    if let Ok(raw) = fs::read_to_string(&path) {
        if let Ok(value) = serde_json::from_str::<Value>(&raw) {
            return value;
        }
    }
    default_store_office_state()
}

pub fn normalize_device_state(mut value: Value) -> Value {
    let failed = value.get("failed").and_then(|v| v.as_bool()).unwrap_or(false);
    let status = value
        .get("status")
        .and_then(|v| v.as_str())
        .unwrap_or("idle")
        .to_string();
    let busy = !failed && (status == "updating" || status == "checking");
    if let Some(obj) = value.as_object_mut() {
        if failed || !busy {
            obj.insert("status".into(), Value::String("idle".into()));
            obj.insert("queue".into(), json!([]));
        }
        if failed {
            obj.insert("failed".into(), Value::Bool(true));
        }
    }
    value
}

pub fn device_is_busy(state: &Value) -> bool {
    if state.get("failed").and_then(|v| v.as_bool()).unwrap_or(false) {
        return false;
    }
    matches!(
        state.get("status").and_then(|v| v.as_str()),
        Some("updating" | "checking")
    )
}

pub fn merge_store_office_queue(mut apps: Value, extra: Value) -> Value {
    let extra_failed = extra.get("failed").and_then(|v| v.as_bool()).unwrap_or(false);
    let extra_items = extra
        .get("queue")
        .and_then(|v| v.as_array())
        .cloned()
        .unwrap_or_default();
    if let Some(obj) = apps.as_object_mut() {
        let mut queue = obj
            .get("queue")
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default();
        let mut seen = std::collections::HashSet::new();
        for item in &queue {
            if let Some(id) = item.get("packageId").and_then(|v| v.as_str()) {
                seen.insert(id.to_string());
            }
        }
        for item in extra_items {
            let status = item.get("status").and_then(|v| v.as_str()).unwrap_or("");
            if extra_failed || matches!(status, "failed" | "waiting_for_close" | "completed") {
                continue;
            }
            let id = item
                .get("packageId")
                .and_then(|v| v.as_str())
                .unwrap_or("")
                .to_string();
            if id.is_empty() || seen.contains(&id) {
                continue;
            }
            seen.insert(id);
            queue.push(item);
        }
        obj.insert("queue".into(), Value::Array(queue));
    }
    apps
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

pub fn merge_unified_state(mut apps: Value, windows: Value, device: Value, settings: Value) -> Value {
    if let Some(obj) = apps.as_object_mut() {
        obj.insert("schemaVersion".into(), json!(2));
        obj.insert("windows".into(), windows);
        obj.insert("device".into(), device);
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
        let device_busy = obj.get("device").map(device_is_busy).unwrap_or(false);
        let apps_status = obj
            .get("overallStatus")
            .and_then(|v| v.as_str())
            .unwrap_or("up_to_date")
            .to_string();
        let check_text = obj
            .get("checkStatusText")
            .and_then(|v| v.as_str())
            .map(str::trim)
            .filter(|text| !text.is_empty())
            .map(|text| text.to_string());
        let checking = apps_status == "checking";
        let updating = apps_status == "updating";
        if apps_busy || windows_busy || device_busy || updating {
            obj.insert("overallStatus".into(), Value::String("updating".into()));
            if check_text.is_none() {
                let fallback = if apps_busy || windows_busy || device_busy || updating {
                    "Updating..."
                } else {
                    "Checking for updates..."
                };
                obj.insert("checkStatusText".into(), Value::String(fallback.into()));
            }
        } else if checking || check_text.is_some() {
            obj.insert("overallStatus".into(), Value::String("checking".into()));
            if check_text.is_none() {
                obj.insert(
                    "checkStatusText".into(),
                    Value::String("Checking for updates...".into()),
                );
            }
        } else {
            obj.insert("overallStatus".into(), Value::String("up_to_date".into()));
        }
    }
    apps
}

pub fn settings_from_config(config: &Value) -> Value {
    let mut settings = default_settings();
    if let (Some(obj), Some(existing)) = (
        settings.as_object_mut(),
        config.get("settings").and_then(|v| v.as_object()),
    ) {
        for (key, value) in existing {
            obj.insert(key.clone(), value.clone());
        }
        if obj.get("includeStoreOffice").and_then(|v| v.as_str()) == Some("Off") {
            obj.insert("updateStore".into(), Value::Bool(false));
            obj.insert("updateOffice".into(), Value::Bool(false));
        }
        if obj.get("driversFirmware").and_then(|v| v.as_str()) == Some("Off") {
            obj.insert("updateDrivers".into(), Value::Bool(false));
        }
    }
    settings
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
    fn keeps_checking_status_when_idle() {
        let apps = json!({
            "overallStatus": "checking",
            "checkPhase": "apps",
            "checkStatusText": "Checking apps…",
            "queue": []
        });
        let windows = json!({
            "status": "up_to_date",
            "failed": false
        });
        let merged = merge_unified_state(apps, windows, default_device_state(), default_settings());
        assert_eq!(merged["overallStatus"], "checking");
        assert_eq!(merged["checkStatusText"], "Checking apps…");
    }

    #[test]
    fn keeps_updating_status_when_queue_is_empty() {
        let apps = json!({
            "overallStatus": "updating",
            "queue": []
        });
        let windows = json!({
            "status": "up_to_date",
            "failed": false
        });
        let merged = merge_unified_state(apps, windows, default_device_state(), default_settings());
        assert_eq!(merged["overallStatus"], "updating");
        assert_eq!(merged["checkStatusText"], "Updating...");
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
        let merged = merge_unified_state(apps, windows, default_device_state(), default_settings());
        assert_eq!(merged["overallStatus"], "updating");
        assert_eq!(merged["schemaVersion"], 2);
    }

    #[test]
    fn restart_tonight_does_not_look_like_failure() {
        let apps = json!({ "overallStatus": "error", "queue": [{ "status": "failed" }] });
        let windows = json!({ "status": "restart_tonight", "failed": false, "restartPending": true });
        let merged = merge_unified_state(apps, windows, default_device_state(), default_settings());
        assert_eq!(merged["overallStatus"], "up_to_date");
        assert_eq!(merged["windows"]["status"], "restart_tonight");
    }

    #[test]
    fn merges_busy_device_into_updating() {
        let apps = json!({
            "overallStatus": "up_to_date",
            "queue": []
        });
        let windows = json!({
            "status": "up_to_date",
            "failed": false
        });
        let device = json!({
            "status": "updating",
            "failed": false,
            "queue": [{ "name": "Dock firmware", "status": "downloading", "progress": 40 }]
        });
        let merged = merge_unified_state(apps, windows, normalize_device_state(device), default_settings());
        assert_eq!(merged["overallStatus"], "updating");
        assert_eq!(merged["device"]["queue"][0]["name"], "Dock firmware");
    }

    #[test]
    fn hides_device_failures_and_idle_queues() {
        let failed = json!({
            "status": "updating",
            "failed": true,
            "queue": [{ "name": "Wi-Fi driver", "status": "failed" }],
            "failureLog": "Dell Command Update returned 5"
        });
        let normalized = normalize_device_state(failed);
        assert_eq!(normalized["status"], "idle");
        assert_eq!(normalized["queue"].as_array().unwrap().len(), 0);
        assert!(!device_is_busy(&normalized));

        let idle = json!({
            "status": "idle",
            "failed": false,
            "queue": [{ "name": "Dock firmware", "status": "queued" }]
        });
        let hidden = normalize_device_state(idle);
        assert_eq!(hidden["queue"].as_array().unwrap().len(), 0);
    }

    #[test]
    fn merges_store_and_office_into_apps_queue() {
        let apps = json!({
            "queue": [{ "packageId": "Mozilla.Firefox", "status": "downloading" }]
        });
        let extra = json!({
            "failed": false,
            "queue": [
                { "packageId": "Microsoft.WindowsStore", "name": "Microsoft Store", "status": "queued" },
                { "packageId": "Office.Microsoft365", "name": "Microsoft 365", "status": "installing" },
                { "packageId": "Broken.App", "name": "Broken", "status": "failed" }
            ]
        });
        let merged = merge_store_office_queue(apps, extra);
        let ids: Vec<&str> = merged["queue"]
            .as_array()
            .unwrap()
            .iter()
            .filter_map(|item| item.get("packageId").and_then(|v| v.as_str()))
            .collect();
        assert_eq!(ids, vec!["Mozilla.Firefox", "Microsoft.WindowsStore", "Office.Microsoft365"]);
    }
}
