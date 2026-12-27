use std::fs::{self, OpenOptions};
use std::io::Write;
use std::path::{Path, PathBuf};

const APP_ID: &str = "com.updatedock.app";
const ENV_KEY: &str = "WEBVIEW2_USER_DATA_FOLDER";
const PROBE_NAME: &str = ".updatedock-write-probe";

#[cfg_attr(not(windows), allow(dead_code))]
pub fn ensure_webview2_user_data_folder() {
    if let Some(existing) = std::env::var_os(ENV_KEY) {
        let path = PathBuf::from(existing);
        if directory_is_writable(&path) {
            return;
        }
    }

    if let Some(path) = resolve_webview2_user_data_folder(
        None,
        std::env::var_os("LOCALAPPDATA").map(PathBuf::from),
        temp_dir(),
        program_data_webview_root(),
        &sanitized_username(),
    ) {
        std::env::set_var(ENV_KEY, path);
    }
}

pub fn resolve_webview2_user_data_folder(
    existing: Option<PathBuf>,
    local_app_data: Option<PathBuf>,
    temp: Option<PathBuf>,
    program_data_root: PathBuf,
    username: &str,
) -> Option<PathBuf> {
    if let Some(path) = existing {
        if directory_is_writable(&path) {
            return Some(path);
        }
    }

    let mut candidates = Vec::new();
    if let Some(local) = local_app_data {
        candidates.push(local.join(APP_ID).join("EBWebView"));
    }
    if let Some(temp) = temp {
        candidates.push(temp.join("UpdateDock").join("EBWebView"));
    }
    candidates.push(program_data_root.join(sanitize_username(username)));

    candidates.into_iter().find(|path| directory_is_writable(path))
}

pub fn directory_is_writable(path: &Path) -> bool {
    if fs::create_dir_all(path).is_err() {
        return false;
    }
    let probe = path.join(PROBE_NAME);
    let wrote = OpenOptions::new()
        .create(true)
        .write(true)
        .truncate(true)
        .open(&probe)
        .and_then(|mut file| file.write_all(b"ok"))
        .is_ok();
    let read_ok = fs::read(&probe).map(|bytes| bytes == b"ok").unwrap_or(false);
    let _ = fs::remove_file(&probe);
    wrote && read_ok
}

pub fn sanitized_username() -> String {
    let raw = std::env::var("USERNAME")
        .or_else(|_| std::env::var("USER"))
        .unwrap_or_else(|_| "user".into());
    sanitize_username(&raw)
}

pub fn sanitize_username(raw: &str) -> String {
    let cleaned: String = raw
        .chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || c == '-' || c == '_' {
                c
            } else {
                '_'
            }
        })
        .collect();
    if cleaned.is_empty() {
        "user".into()
    } else {
        cleaned
    }
}

fn temp_dir() -> Option<PathBuf> {
    std::env::var_os("TEMP")
        .or_else(|| std::env::var_os("TMP"))
        .map(PathBuf::from)
        .or_else(|| Some(std::env::temp_dir()))
}

fn program_data_webview_root() -> PathBuf {
    #[cfg(windows)]
    {
        PathBuf::from(r"C:\ProgramData\UpdateDock\WebView2")
    }
    #[cfg(not(windows))]
    {
        std::env::temp_dir().join("UpdateDock").join("WebView2")
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::{SystemTime, UNIX_EPOCH};

    fn temp_root() -> PathBuf {
        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let root = std::env::temp_dir().join(format!("updatedock-webview-{stamp}"));
        fs::create_dir_all(&root).unwrap();
        root
    }

    #[test]
    fn sanitizes_entra_dollar_usernames() {
        assert_eq!(
            sanitize_username("AzureAD_DiegoSiciliani_$"),
            "AzureAD_DiegoSiciliani__"
        );
    }

    #[test]
    fn prefers_writable_local_app_data() {
        let root = temp_root();
        let local = root.join("local");
        let temp = root.join("temp");
        let program = root.join("program");
        let chosen = resolve_webview2_user_data_folder(
            None,
            Some(local.clone()),
            Some(temp),
            program,
            "AzureAD_DiegoSiciliani_$",
        )
        .unwrap();
        assert_eq!(chosen, local.join(APP_ID).join("EBWebView"));
        assert!(directory_is_writable(&chosen));
        let _ = fs::remove_dir_all(root);
    }

    #[test]
    fn falls_back_when_local_app_data_is_not_writable() {
        let root = temp_root();
        let blocked = root.join("blocked-file");
        fs::write(&blocked, b"not-a-dir").unwrap();
        let temp = root.join("temp");
        let program = root.join("program");
        let chosen = resolve_webview2_user_data_folder(
            None,
            Some(blocked),
            Some(temp.clone()),
            program,
            "user",
        )
        .unwrap();
        assert_eq!(chosen, temp.join("UpdateDock").join("EBWebView"));
        let _ = fs::remove_dir_all(root);
    }
}
