mod user_settings;
mod wau;
mod webview_data;
mod windows;

use notify::{EventKind, RecommendedWatcher, RecursiveMode, Watcher};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::{Duration, Instant};
use tauri::{
    image::Image,
    menu::{Menu, MenuItem},
    tray::{MouseButton, MouseButtonState, TrayIconBuilder, TrayIconEvent},
    AppHandle, Emitter, Manager, PhysicalPosition, WebviewWindow, WindowEvent,
};
#[cfg(windows)]
use std::process::Command;

const TRAY_ID: &str = "updatedock-tray";

#[derive(Debug, Clone, Serialize, Deserialize)]
struct UserAction {
    #[serde(rename = "type")]
    action_type: String,
    #[serde(rename = "packageId")]
    package_id: Option<String>,
    settings: Option<Value>,
}

#[derive(Default)]
struct WatchGuard(Mutex<Option<RecommendedWatcher>>);

struct FlyoutGuard {
    last_shown: Mutex<Option<Instant>>,
    hide_token: Mutex<u64>,
}

impl Default for FlyoutGuard {
    fn default() -> Self {
        Self {
            last_shown: Mutex::new(None),
            hide_token: Mutex::new(0),
        }
    }
}

fn data_root() -> PathBuf {
    if let Ok(override_dir) = std::env::var("UPDATEDOCK_DATA") {
        return PathBuf::from(override_dir);
    }
    #[cfg(windows)]
    {
        PathBuf::from(r"C:\ProgramData\UpdateDock")
    }
    #[cfg(not(windows))]
    {
        std::env::temp_dir().join("UpdateDock")
    }
}

fn state_path() -> PathBuf {
    data_root().join("state.json")
}

fn config_path() -> PathBuf {
    data_root().join("config.json")
}

fn logs_dir() -> PathBuf {
    data_root().join("logs")
}

fn signal_path() -> PathBuf {
    data_root().join("signals").join("user-actions.json")
}

fn deferral_path() -> PathBuf {
    data_root().join("signals").join("deferrals.json")
}

fn read_json_file(path: &Path) -> Result<Value, String> {
    let raw = fs::read_to_string(path).map_err(|e| format!("read {}: {e}", path.display()))?;
    serde_json::from_str(&raw).map_err(|e| format!("parse {}: {e}", path.display()))
}

fn safe_package_id(package_id: &str) -> Result<String, String> {
    if package_id.is_empty()
        || !package_id
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '_' | '-' | '+'))
    {
        return Err("invalid package id".into());
    }
    Ok(package_id.to_string())
}

fn queue_is_busy(state: &Value) -> bool {
    state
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
        .unwrap_or(false)
}

fn overall_status(state: &Value) -> String {
    let raw = state
        .get("overallStatus")
        .and_then(|v| v.as_str())
        .unwrap_or("up_to_date");
    let check_text = state
        .get("checkStatusText")
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|text| !text.is_empty());
    let windows_busy = state
        .get("windows")
        .map(windows::user_facing_windows_status)
        .map(|status| status == "updating")
        .unwrap_or(false);
    let device_busy = state
        .get("device")
        .map(windows::device_is_busy)
        .unwrap_or(false);
    if queue_is_busy(state)
        || windows_busy
        || device_busy
        || raw == "checking"
        || raw == "updating"
        || check_text.is_some()
    {
        "updating".into()
    } else {
        "up_to_date".into()
    }
}

fn tray_icon_bytes(status: &str) -> &'static [u8] {
    match status {
        "updating" | "checking" => include_bytes!("../icons/tray-sync.png"),
        _ => include_bytes!("../icons/tray-default.png"),
    }
}

fn tray_tooltip(status: &str) -> &'static str {
    match status {
        "updating" | "checking" => "UpdateDock — updating",
        _ => "UpdateDock — all up to date",
    }
}

fn apply_tray_status(app: &AppHandle, status: &str) {
    if let Some(tray) = app.tray_by_id(TRAY_ID) {
        if let Ok(icon) = Image::from_bytes(tray_icon_bytes(status)) {
            let _ = tray.set_icon(Some(icon));
        }
        let _ = tray.set_tooltip(Some(tray_tooltip(status)));
    }
}

fn current_settings() -> Value {
    user_settings::load_effective_settings(&data_root())
}

pub fn prepare_desktop_process() {
    #[cfg(windows)]
    webview_data::ensure_webview2_user_data_folder();
}

fn trigger_scheduled_task(name: &str) {
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        const CREATE_NO_WINDOW: u32 = 0x08000000;
        let _ = Command::new("schtasks")
            .args(["/Run", "/TN", name])
            .creation_flags(CREATE_NO_WINDOW)
            .status();
    }
    #[cfg(not(windows))]
    {
        let _ = name;
    }
}

fn current_state() -> Result<Value, String> {
    let apps = if let Some(paths) = wau::detect_wau() {
        let deferrals = wau::load_deferrals(&deferral_path());
        wau::build_state(&paths, &deferrals)
    } else {
        let path = state_path();
        if !path.exists() {
            serde_json::json!({
                "schemaVersion": 2,
                "generatedAt": chrono::Utc::now().to_rfc3339(),
                "engine": wau::engine_name(),
                "overallStatus": "checking",
                "checkStatusText": "Checking for updates...",
                "lastCheckAt": null,
                "lastSuccessAt": null,
                "wingetPath": null,
                "queue": [],
                "waiting": [],
                "history": [],
                "summary": { "pending": 0, "updating": 0, "waiting": 0, "updated": 0, "failed": 0 }
            })
        } else {
            let mut state = read_json_file(&path)?;
            if let Some(obj) = state.as_object_mut() {
                obj.entry("engine").or_insert(Value::String("standalone".into()));
            }
            state
        }
    };
    let apps = windows::merge_store_office_queue(apps, windows::read_store_office_state(&data_root()));
    let windows_state = windows::read_windows_state(&data_root());
    let device_state = windows::read_device_state(&data_root());
    Ok(windows::merge_unified_state(
        apps,
        windows_state,
        device_state,
        current_settings(),
    ))
}

fn emit_state(app: &AppHandle) {
    if let Ok(state) = current_state() {
        apply_tray_status(app, &overall_status(&state));
        let _ = app.emit("state-updated", state);
    }
}

#[tauri::command]
fn get_state() -> Result<Value, String> {
    current_state()
}

#[tauri::command]
fn get_config() -> Result<Value, String> {
    let path = config_path();
    let defaults = serde_json::json!({
        "schemaVersion": 1,
        "branding": {
            "appName": "UpdateDock",
            "orgName": "",
            "orgBadge": "",
            "accentColor": "#0067C0"
        },
        "schedule": {
            "intervalHours": 24,
            "runAtStartup": true,
            "quietHours": { "enabled": true, "start": "08:00", "end": "18:00" }
        },
        "policy": {
            "mode": "blocklist",
            "allowlist": [],
            "blocklist": ["Microsoft.WindowsStore", "Microsoft.DesktopAppInstaller"],
            "autoUpdate": true,
            "deferralMinutes": 60,
            "maxDeferralCount": 3,
            "hiddenDeferral": true,
            "killRunningApps": false
        },
        "settings": windows::default_settings()
    });
    let mut config = if path.exists() {
        read_json_file(&path)?
    } else {
        defaults.clone()
    };
    if let (Some(obj), Some(fallback)) = (config.as_object_mut(), defaults.as_object()) {
        for key in ["branding", "schedule", "policy", "settings"] {
            if !obj.contains_key(key) {
                if let Some(value) = fallback.get(key) {
                    obj.insert(key.into(), value.clone());
                }
            }
        }
    }

    if let Some(paths) = wau::detect_wau() {
        let policy = wau::read_policy(&paths);
        if let Some(obj) = config.as_object_mut() {
            obj.insert("engine".into(), Value::String("wau".into()));
            obj.insert(
                "wau".into(),
                serde_json::json!({
                    "scheduleLabel": wau::schedule_label(&policy),
                    "notificationLevel": policy.notification_level,
                    "toastsSilenced": policy.notification_level.eq_ignore_ascii_case("None"),
                    "excluded": policy.excluded,
                    "included": policy.included,
                    "listPath": policy.list_path,
                    "updatesInterval": policy.updates_interval,
                    "updatesAtLogon": policy.updates_at_logon
                }),
            );
        }
    } else if let Some(obj) = config.as_object_mut() {
        obj.entry("engine").or_insert(Value::String("standalone".into()));
    }
    let settings = current_settings();
    user_settings::overlay_config_settings(&mut config, &settings);
    Ok(config)
}

#[tauri::command]
fn get_log(package_id: String) -> Result<String, String> {
    let id = safe_package_id(&package_id)?;
    let path = logs_dir().join(format!("{id}.log"));
    if path.exists() {
        return fs::read_to_string(&path).map_err(|e| e.to_string());
    }
    if let Some(paths) = wau::detect_wau() {
        if let Some(text) = wau::read_wau_log(&paths, &id) {
            return Ok(text);
        }
    }
    Ok(format!("No log found for {id}.\n"))
}

#[tauri::command]
fn write_user_action(action: UserAction) -> Result<(), String> {
    match action.action_type.as_str() {
        "defer" | "update_when_closed" | "check_now" | "pause" | "resume_windows" | "restart_now"
        | "save_settings" => {}
        _ => return Err("unsupported action".into()),
    }
    if matches!(action.action_type.as_str(), "defer" | "update_when_closed") {
        let id = action.package_id.as_deref().unwrap_or("");
        safe_package_id(id)?;
    }
    if action.action_type == "save_settings" {
        if let Some(settings) = &action.settings {
            user_settings::persist_user_settings(&data_root(), settings)?;
            let _ = windows::write_settings(&config_path(), settings);
        }
    }

    if matches!(action.action_type.as_str(), "defer" | "update_when_closed") {
        remember_deferral(&action)?;
    }

    let check_now = action.action_type == "check_now";
    let dir = data_root().join("signals");
    fs::create_dir_all(&dir).map_err(|e| e.to_string())?;

    let path = signal_path();
    let mut actions: Vec<UserAction> = if path.exists() {
        let raw = fs::read_to_string(&path).unwrap_or_else(|_| "{\"actions\":[]}".into());
        serde_json::from_str::<Value>(&raw)
            .ok()
            .and_then(|v| v.get("actions").cloned())
            .and_then(|v| serde_json::from_value(v).ok())
            .unwrap_or_default()
    } else {
        Vec::new()
    };
    actions.push(action);
    let body = serde_json::json!({ "actions": actions });
    let tmp = path.with_extension("json.tmp");
    fs::write(&tmp, serde_json::to_vec_pretty(&body).map_err(|e| e.to_string())?)
        .map_err(|e| e.to_string())?;
    fs::rename(&tmp, &path).map_err(|e| e.to_string())?;

    if check_now {
        if wau::detect_wau().is_some() {
            let _ = wau::trigger_wau_task();
        }
        trigger_scheduled_task("UpdateDock-Worker");
    }
    Ok(())
}

fn remember_deferral(action: &UserAction) -> Result<(), String> {
    let id = action.package_id.clone().unwrap_or_default();
    let dir = data_root().join("signals");
    fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
    let path = deferral_path();
    let mut map = wau::load_deferrals(&path);
    let previous = map.get(&id).cloned().unwrap_or(Value::Null);
    let count = previous.get("deferCount").and_then(|v| v.as_i64()).unwrap_or(0) + 1;
    let defer_until = if action.action_type == "defer" {
        Value::String((chrono::Utc::now() + chrono::Duration::hours(1)).to_rfc3339())
    } else {
        Value::Null
    };
    map.insert(
        id,
        serde_json::json!({
            "deferUntil": defer_until,
            "deferCount": count,
            "updateWhenClosed": action.action_type == "update_when_closed",
            "hidden": false
        }),
    );
    fs::write(&path, serde_json::to_vec_pretty(&map).map_err(|e| e.to_string())?).map_err(|e| e.to_string())?;
    Ok(())
}

fn position_flyout(window: &WebviewWindow) {
    let monitor = window
        .current_monitor()
        .ok()
        .flatten()
        .or_else(|| window.primary_monitor().ok().flatten());
    let Some(monitor) = monitor else { return };
    let scale = window.scale_factor().unwrap_or_else(|_| monitor.scale_factor());
    let work = monitor.work_area();
    let Ok(win) = window.outer_size() else { return };
    let margin = (12.0 * scale).round() as i32;
    let mut x = work.position.x + work.size.width as i32 - win.width as i32 - margin;
    let mut y = work.position.y + work.size.height as i32 - win.height as i32 - margin;
    let min_x = work.position.x + margin;
    let min_y = work.position.y + margin;
    if x < min_x {
        x = min_x;
    }
    if y < min_y {
        y = min_y;
    }
    let _ = window.set_position(PhysicalPosition::new(x, y));
}

fn bump_hide_token(app: &AppHandle) -> u64 {
    if let Ok(mut token) = app.state::<FlyoutGuard>().hide_token.lock() {
        *token = token.wrapping_add(1);
        *token
    } else {
        0
    }
}

fn show_flyout(app: &AppHandle) {
    if let Some(window) = app.get_webview_window("main") {
        let _ = bump_hide_token(app);
        position_flyout(&window);
        let _ = window.show();
        let _ = window.set_focus();
        let _ = app.emit("flyout-shown", ());
        if let Ok(mut stamp) = app.state::<FlyoutGuard>().last_shown.lock() {
            *stamp = Some(Instant::now());
        }
    }
}

fn hide_flyout_window(app: &AppHandle) {
    if let Some(window) = app.get_webview_window("main") {
        let _ = window.hide();
    }
}

fn request_hide_flyout(app: &AppHandle) {
    if let Some(window) = app.get_webview_window("main") {
        if !window.is_visible().unwrap_or(false) {
            return;
        }
        let token = bump_hide_token(app);
        let _ = app.emit("flyout-hide", ());
        let handle = app.clone();
        std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(280));
            let current = handle
                .state::<FlyoutGuard>()
                .hide_token
                .lock()
                .ok()
                .map(|value| *value)
                .unwrap_or(0);
            if current == token {
                hide_flyout_window(&handle);
            }
        });
    }
}

fn toggle_flyout(app: &AppHandle) {
    if let Some(window) = app.get_webview_window("main") {
        if window.is_visible().unwrap_or(false) {
            request_hide_flyout(app);
        } else {
            show_flyout(app);
        }
    }
}

fn apply_window_glass(window: &WebviewWindow) {
    let _ = window.set_background_color(Some(tauri::window::Color(0, 0, 0, 0)));
    let _ = window.set_shadow(true);
    #[cfg(target_os = "windows")]
    {
        let dark = window
            .theme()
            .map(|theme| theme == tauri::Theme::Dark)
            .unwrap_or(true);
        let acrylic = if dark {
            (23, 23, 23, 158)
        } else {
            (255, 255, 255, 158)
        };
        let _ = window_vibrancy::apply_mica(window, None)
            .or_else(|_| window_vibrancy::apply_acrylic(window, Some(acrylic)));
        apply_windows_chrome(window, dark);
    }
}

#[cfg(target_os = "windows")]
fn apply_windows_chrome(window: &WebviewWindow, dark: bool) {
    const DWMWA_WINDOW_CORNER_PREFERENCE: u32 = 33;
    const DWMWA_BORDER_COLOR: u32 = 34;
    const DWMWCP_ROUND: u32 = 2;

    let Ok(hwnd) = window.hwnd() else { return };
    unsafe {
        let corner = DWMWCP_ROUND;
        let _ = DwmSetWindowAttribute(
            hwnd.0 as isize,
            DWMWA_WINDOW_CORNER_PREFERENCE,
            &corner as *const u32 as *const core::ffi::c_void,
            std::mem::size_of_val(&corner) as u32,
        );
        // COLORREF is 0x00BBGGRR. Keep a quiet Windows 11 edge instead of a hard white frame.
        let border: u32 = if dark { 0x002B2B2B } else { 0x00E5E5E5 };
        let _ = DwmSetWindowAttribute(
            hwnd.0 as isize,
            DWMWA_BORDER_COLOR,
            &border as *const u32 as *const core::ffi::c_void,
            std::mem::size_of_val(&border) as u32,
        );
    }
}

#[cfg(target_os = "windows")]
#[link(name = "dwmapi")]
extern "system" {
    fn DwmSetWindowAttribute(
        hwnd: isize,
        dw_attribute: u32,
        pv_attribute: *const core::ffi::c_void,
        cb_attribute: u32,
    ) -> i32;
}

fn recently_shown(app: &AppHandle) -> bool {
    app.state::<FlyoutGuard>()
        .last_shown
        .lock()
        .ok()
        .and_then(|stamp| *stamp)
        .map(|when| when.elapsed() < Duration::from_millis(280))
        .unwrap_or(false)
}

#[tauri::command]
fn hide_flyout(app: AppHandle) {
    let _ = bump_hide_token(&app);
    hide_flyout_window(&app);
}

#[tauri::command]
fn resize_flyout(app: AppHandle, height: f64) {
    if let Some(window) = app.get_webview_window("main") {
        let clamped = height.ceil().clamp(46.0, 520.0);
        let _ = window.set_size(tauri::LogicalSize::new(268.0, clamped));
        position_flyout(&window);
    }
}

fn start_watcher(app: AppHandle) -> Result<RecommendedWatcher, String> {
    let root = data_root();
    let _ = fs::create_dir_all(&root);
    let handle = app.clone();
    let mut watcher = notify::recommended_watcher(move |res: Result<notify::Event, notify::Error>| {
        if let Ok(event) = res {
            let touches_state = event.paths.iter().any(|p| {
                p.file_name()
                    .and_then(|n| n.to_str())
                    .map(|n| {
                        n.eq_ignore_ascii_case("state.json")
                            || n.eq_ignore_ascii_case("updates.log")
                            || n.eq_ignore_ascii_case("deferrals.json")
                            || n.eq_ignore_ascii_case("windows-state.json")
                            || n.eq_ignore_ascii_case("device-state.json")
                            || n.eq_ignore_ascii_case("store-office-state.json")
                            || n.eq_ignore_ascii_case("config.json")
                            || n.eq_ignore_ascii_case("user-settings.json")
                    })
                    .unwrap_or(false)
            });
            if touches_state
                && matches!(
                    event.kind,
                    EventKind::Modify(_) | EventKind::Create(_) | EventKind::Any
                )
            {
                emit_state(&handle);
            }
        }
    })
    .map_err(|e| e.to_string())?;

    if root.exists() {
        watcher
            .watch(&root, RecursiveMode::NonRecursive)
            .map_err(|e| e.to_string())?;
    }
    let signals = root.join("signals");
    if signals.exists() {
        let _ = watcher.watch(&signals, RecursiveMode::NonRecursive);
    }
    if let Some(paths) = wau::detect_wau() {
        if let Some(log_dir) = paths.log_file.parent() {
            if log_dir.exists() {
                let _ = watcher.watch(log_dir, RecursiveMode::NonRecursive);
            }
        }
    }
    Ok(watcher)
}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    tauri::Builder::default()
        .plugin(tauri_plugin_single_instance::init(|app, _args, _cwd| {
            show_flyout(app);
        }))
        .manage(WatchGuard::default())
        .manage(FlyoutGuard::default())
        .invoke_handler(tauri::generate_handler![
            get_state,
            get_config,
            get_log,
            write_user_action,
            hide_flyout,
            resize_flyout
        ])
        .setup(|app| {
            let open = MenuItem::with_id(app, "open", "Open UpdateDock", true, None::<&str>)?;
            let check = MenuItem::with_id(app, "check", "Check for updates now", true, None::<&str>)?;
            let pause = MenuItem::with_id(app, "pause", "Pause updates (1h)", true, None::<&str>)?;
            let quit = MenuItem::with_id(app, "quit", "Quit", true, None::<&str>)?;
            let menu = Menu::with_items(app, &[&open, &check, &pause, &quit])?;

            let icon = Image::from_bytes(include_bytes!("../icons/tray-default.png"))
                .unwrap_or_else(|_| app.default_window_icon().unwrap().clone());

            let _tray = TrayIconBuilder::with_id(TRAY_ID)
                .icon(icon)
                .tooltip("UpdateDock")
                .menu(&menu)
                .show_menu_on_left_click(false)
                .on_menu_event(|app, event| match event.id.as_ref() {
                    "open" => show_flyout(app),
                    "check" => {
                        let _ = write_user_action(UserAction {
                            action_type: "check_now".into(),
                            package_id: None,
                            settings: None,
                        });
                        show_flyout(app);
                        let _ = app.emit("check-started", ());
                    }
                    "pause" => {
                        let _ = write_user_action(UserAction {
                            action_type: "pause".into(),
                            package_id: None,
                            settings: None,
                        });
                    }
                    "quit" => app.exit(0),
                    _ => {}
                })
                .on_tray_icon_event(|tray, event| {
                    if let TrayIconEvent::Click {
                        button: MouseButton::Left,
                        button_state: MouseButtonState::Up,
                        ..
                    } = event
                    {
                        toggle_flyout(tray.app_handle());
                    }
                })
                .build(app)?;

            if let Some(window) = app.get_webview_window("main") {
                apply_window_glass(&window);
                let handle = app.handle().clone();
                window.on_window_event(move |event| {
                    if let WindowEvent::Focused(false) = event {
                        if !recently_shown(&handle) {
                            request_hide_flyout(&handle);
                        }
                    }
                });
            }

            emit_state(app.handle());

            match start_watcher(app.handle().clone()) {
                Ok(watcher) => {
                    if let Ok(mut guard) = app.state::<WatchGuard>().0.lock() {
                        *guard = Some(watcher);
                    }
                }
                Err(err) => {
                    eprintln!("state watcher unavailable: {err}");
                }
            }

            Ok(())
        })
        .run(tauri::generate_context!())
        .expect("error while running UpdateDock");
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_path_traversal_package_ids() {
        assert!(safe_package_id("../secret").is_err());
        assert!(safe_package_id("Mozilla.Firefox").is_ok());
        assert!(safe_package_id("Notepad++.Notepad++").is_ok());
    }

    #[test]
    fn maps_status_to_tooltip() {
        assert!(tray_tooltip("up_to_date").contains("up to date"));
        assert!(tray_tooltip("error").contains("up to date"));
        assert!(tray_tooltip("waiting").contains("up to date"));
        assert!(tray_tooltip("updating").contains("updating"));
        assert!(tray_tooltip("checking").contains("updating"));
    }

    #[test]
    fn tray_follows_active_status_even_when_queue_is_empty() {
        let checking = serde_json::json!({
            "overallStatus": "checking",
            "queue": []
        });
        assert_eq!(overall_status(&checking), "updating");

        let updating = serde_json::json!({
            "overallStatus": "updating",
            "queue": []
        });
        assert_eq!(overall_status(&updating), "updating");

        let idle = serde_json::json!({
            "overallStatus": "up_to_date",
            "queue": []
        });
        assert_eq!(overall_status(&idle), "up_to_date");
    }
}
