//! Fast, zero-dependency Rust controller for the Noctalia Instagram DM plugin.
//! Talks directly to Niri's IPC socket ($NIRI_SOCKET) for sub-millisecond toggles.

use std::env;
use std::fs::{self, OpenOptions};
use std::io::{BufRead, BufReader, Write};
use std::os::unix::net::UnixStream;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::thread;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

const APP_CLASS: &str = "instagram-dm-popup";
const INBOX_URL: &str = "https://www.instagram.com/direct/inbox/";

const CHROMIUM_BROWSERS: &[&str] = &[
    "brave-origin",
    "brave",
    "brave-browser",
    "chromium",
    "google-chrome-stable",
    "google-chrome",
    "vivaldi-stable",
    "vivaldi",
    "microsoft-edge-stable",
    "helium",
    "ungoogled-chromium",
];

const FIREFOX_BROWSERS: &[&str] = &[
    "firefox",
    "zen-browser",
    "librewolf",
    "waterfox",
    "floorp",
];

fn home_dir() -> PathBuf {
    env::var_os("HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("/tmp"))
}

fn exe_dir() -> PathBuf {
    env::current_exe()
        .ok()
        .and_then(|p| p.parent().map(Path::to_path_buf))
        .unwrap_or_else(|| home_dir().join(".local/share/noctalia-plugins/instagram-dm"))
}

fn ext_dir() -> PathBuf {
    exe_dir().join("extension")
}

fn data_dir() -> PathBuf {
    home_dir().join(".local/share/noctalia-instagram-dm")
}

fn chromium_profile_dir() -> PathBuf {
    data_dir().join("profile")
}

fn firefox_profile_dir() -> PathBuf {
    data_dir().join("firefox-profile")
}

fn state_dir() -> PathBuf {
    let base = env::var_os("XDG_RUNTIME_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("/tmp"));
    base.join("noctalia-instagram-dm")
}

fn watch_pid_file() -> PathBuf {
    state_dir().join("watch.pid")
}

fn watch_log_file() -> PathBuf {
    state_dir().join("watch.log")
}

fn log_watch(msg: &str) {
    let dir = state_dir();
    let _ = fs::create_dir_all(&dir);
    let secs = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0);
    if let Ok(mut f) = OpenOptions::new()
        .create(true)
        .append(true)
        .open(watch_log_file())
    {
        let _ = writeln!(f, "[{secs}] {msg}");
    }
}

// ── Minimal JSON helpers (no external crates) ────────────────────────────────

fn find_json_value_start(s: &str, key: &str) -> Option<usize> {
    let needle = format!("\"{key}\":");
    let pos = s.find(&needle)?;
    let mut i = pos + needle.len();
    let bytes = s.as_bytes();
    while i < bytes.len() && bytes[i].is_ascii_whitespace() {
        i += 1;
    }
    Some(i)
}

fn json_get_u64(s: &str, key: &str) -> Option<u64> {
    let start = find_json_value_start(s, key)?;
    let bytes = s.as_bytes();
    let mut end = start;
    while end < bytes.len() && bytes[end].is_ascii_digit() {
        end += 1;
    }
    if end == start {
        return None;
    }
    s[start..end].parse::<u64>().ok()
}

fn json_get_bool(s: &str, key: &str) -> Option<bool> {
    let start = find_json_value_start(s, key)?;
    let rest = &s[start..];
    if rest.starts_with("true") {
        Some(true)
    } else if rest.starts_with("false") {
        Some(false)
    } else {
        None
    }
}

fn json_get_str(s: &str, key: &str) -> Option<String> {
    let start = find_json_value_start(s, key)?;
    let rest = &s[start..];
    if rest.starts_with("null") || !rest.starts_with('"') {
        return None;
    }
    let mut out = String::new();
    let mut chars = rest[1..].chars();
    while let Some(c) = chars.next() {
        match c {
            '"' => return Some(out),
            '\\' => match chars.next() {
                Some('n') => out.push('\n'),
                Some('r') => out.push('\r'),
                Some('t') => out.push('\t'),
                Some('"') => out.push('"'),
                Some('\\') => out.push('\\'),
                Some('/') => out.push('/'),
                Some('u') => {
                    // Skip 4 hex digits
                    for _ in 0..4 {
                        let _ = chars.next();
                    }
                }
                Some(other) => out.push(other),
                None => break,
            },
            other => out.push(other),
        }
    }
    None
}

/// Split a JSON array of objects (top-level elements) into object slices.
fn split_json_objects(array_str: &str) -> Vec<&str> {
    let mut objects = Vec::new();
    let bytes = array_str.as_bytes();
    let mut depth = 0i32;
    let mut in_str = false;
    let mut escape = false;
    let mut obj_start: Option<usize> = None;

    for (i, &b) in bytes.iter().enumerate() {
        if in_str {
            if escape {
                escape = false;
            } else if b == b'\\' {
                escape = true;
            } else if b == b'"' {
                in_str = false;
            }
            continue;
        }
        match b {
            b'"' => in_str = true,
            b'{' => {
                if depth == 0 {
                    obj_start = Some(i);
                }
                depth += 1;
            }
            b'}' => {
                depth -= 1;
                if depth == 0 {
                    if let Some(s) = obj_start.take() {
                        objects.push(&array_str[s..=i]);
                    }
                }
            }
            _ => {}
        }
    }
    objects
}

// ── Niri IPC over Unix socket ────────────────────────────────────────────────

#[derive(Debug, Clone)]
struct WindowInfo {
    id: u64,
    app_id: String,
    workspace_id: Option<u64>,
    is_focused: bool,
}

#[derive(Debug, Clone)]
struct WorkspaceInfo {
    id: u64,
    idx: u64,
    name: Option<String>,
    output: Option<String>,
    is_active: bool,
    is_focused: bool,
}

fn niri_request(payload: &str) -> Option<String> {
    let sock_path = env::var_os("NIRI_SOCKET")?;
    let mut stream = UnixStream::connect(sock_path).ok()?;
    let _ = stream.set_read_timeout(Some(Duration::from_secs(2)));
    let _ = stream.set_write_timeout(Some(Duration::from_secs(2)));
    stream.write_all(payload.as_bytes()).ok()?;
    stream.write_all(b"\n").ok()?;
    stream.flush().ok()?;
    let mut reader = BufReader::new(stream);
    let mut line = String::new();
    reader.read_line(&mut line).ok()?;
    Some(line)
}

fn is_popup_app_id(app_id: &str) -> bool {
    let low = app_id.to_lowercase();
    low == APP_CLASS
        || low.contains("www.instagram.com__direct_inbox")
        || low.contains("instagram-dm-popup")
}

fn parse_window(obj: &str) -> Option<WindowInfo> {
    let id = json_get_u64(obj, "id")?;
    let app_id = json_get_str(obj, "app_id").unwrap_or_default();
    let workspace_id = json_get_u64(obj, "workspace_id");
    let is_focused = json_get_bool(obj, "is_focused").unwrap_or(false);
    Some(WindowInfo {
        id,
        app_id,
        workspace_id,
        is_focused,
    })
}

fn get_popup_windows() -> Vec<WindowInfo> {
    let Some(resp) = niri_request("\"Windows\"") else {
        return Vec::new();
    };
    let Some(start) = resp.find('[') else {
        return Vec::new();
    };
    split_json_objects(&resp[start..])
        .into_iter()
        .filter_map(parse_window)
        .filter(|w| is_popup_app_id(&w.app_id))
        .collect()
}

fn get_focused_window_id() -> Option<u64> {
    let resp = niri_request("\"FocusedWindow\"")?;
    if resp.contains("\"FocusedWindow\":null") {
        return None;
    }
    json_get_u64(&resp, "id")
}

fn get_workspaces() -> Vec<WorkspaceInfo> {
    let Some(resp) = niri_request("\"Workspaces\"") else {
        return Vec::new();
    };
    let Some(start) = resp.find('[') else {
        return Vec::new();
    };
    split_json_objects(&resp[start..])
        .into_iter()
        .filter_map(|obj| {
            Some(WorkspaceInfo {
                id: json_get_u64(obj, "id")?,
                idx: json_get_u64(obj, "idx").unwrap_or(1),
                name: json_get_str(obj, "name"),
                output: json_get_str(obj, "output"),
                is_active: json_get_bool(obj, "is_active").unwrap_or(false),
                is_focused: json_get_bool(obj, "is_focused").unwrap_or(false),
            })
        })
        .collect()
}

fn get_focused_workspace(ws_list: &[WorkspaceInfo]) -> Option<&WorkspaceInfo> {
    ws_list
        .iter()
        .find(|w| w.is_focused)
        .or_else(|| ws_list.iter().find(|w| w.is_active))
        .or_else(|| ws_list.first())
}

fn is_popup_visible(win: &WindowInfo) -> bool {
    let ws_list = get_workspaces();
    match (get_focused_workspace(&ws_list), win.workspace_id) {
        (Some(ws), Some(wid)) => ws.id == wid,
        _ => true,
    }
}

fn niri_move_to_ws_idx(win_id: u64, idx: u64, focus: bool) {
    let req = format!(
        "{{\"Action\":{{\"MoveWindowToWorkspace\":{{\"window_id\":{win_id},\"reference\":{{\"Index\":{idx}}},\"focus\":{focus}}}}}}}"
    );
    let _ = niri_request(&req);
}

fn niri_move_to_ws_name(win_id: u64, name: &str, focus: bool) {
    let req = format!(
        "{{\"Action\":{{\"MoveWindowToWorkspace\":{{\"window_id\":{win_id},\"reference\":{{\"Name\":\"{name}\"}},\"focus\":{focus}}}}}}}"
    );
    let _ = niri_request(&req);
}

fn niri_focus_window(win_id: u64) {
    let req = format!("{{\"Action\":{{\"FocusWindow\":{{\"id\":{win_id}}}}}}}");
    let _ = niri_request(&req);
}

fn niri_close_window(win_id: u64) {
    let req = format!("{{\"Action\":{{\"CloseWindow\":{{\"id\":{win_id}}}}}}}");
    let _ = niri_request(&req);
}

fn niri_load_config() {
    let _ = niri_request("{\"Action\":{\"LoadConfigFile\":{}}}");
}

fn hide_popup_window(win_id: u64) {
    let ws_list = get_workspaces();
    let focused = get_focused_workspace(&ws_list);
    let current_id = focused.map(|w| w.id);
    let output = focused.and_then(|w| w.output.as_deref());

    if ws_list
        .iter()
        .any(|w| w.name.as_deref() == Some("instagram-dm") && Some(w.id) != current_id)
    {
        niri_move_to_ws_name(win_id, "instagram-dm", false);
        log_watch(&format!("hid warm popup id={win_id} to workspace instagram-dm"));
        return;
    }

    let same_output: Vec<&WorkspaceInfo> = ws_list
        .iter()
        .filter(|w| output.is_none() || w.output.as_deref() == output)
        .collect();
    let mut candidates: Vec<&WorkspaceInfo> = same_output
        .iter()
        .copied()
        .filter(|w| Some(w.id) != current_id)
        .collect();
    candidates.sort_by_key(|w| w.idx);

    if let Some(target) = candidates.last() {
        niri_move_to_ws_idx(win_id, target.idx, false);
        log_watch(&format!("hid warm popup id={win_id} to workspace {}", target.idx));
    } else if let Some(max_idx) = same_output.iter().map(|w| w.idx).max() {
        niri_move_to_ws_idx(win_id, max_idx + 1, false);
        log_watch(&format!("hid warm popup id={win_id} to workspace {}", max_idx + 1));
    }
}

fn show_popup_window(win_id: u64) {
    let ws_list = get_workspaces();
    if let Some(ws) = get_focused_workspace(&ws_list) {
        niri_move_to_ws_idx(win_id, ws.idx, false);
    }
    niri_focus_window(win_id);
}

// ── Browser detection & profile management ───────────────────────────────────

fn which(bin: &str) -> Option<PathBuf> {
    let p = Path::new(bin);
    if p.components().count() > 1 && p.is_file() {
        return Some(p.to_path_buf());
    }
    let path_var = env::var_os("PATH")?;
    for dir in env::split_paths(&path_var) {
        let candidate = dir.join(bin);
        if candidate.is_file() {
            return Some(candidate);
        }
    }
    None
}

fn detect_browser(requested: &str) -> Option<(PathBuf, &'static str)> {
    let req = requested.trim();
    if !req.is_empty() && !req.eq_ignore_ascii_case("auto") {
        let found = which(req)?;
        let name = found
            .file_name()
            .and_then(|n| n.to_str())
            .unwrap_or("")
            .to_lowercase();
        let kind = if ["firefox", "zen", "librewolf", "waterfox", "floorp"]
            .iter()
            .any(|fb| name.contains(fb))
        {
            "firefox"
        } else {
            "chromium"
        };
        return Some((found, kind));
    }
    for name in CHROMIUM_BROWSERS {
        if let Some(found) = which(name) {
            return Some((found, "chromium"));
        }
    }
    for name in FIREFOX_BROWSERS {
        if let Some(found) = which(name) {
            return Some((found, "firefox"));
        }
    }
    None
}

fn setup_firefox_profile() {
    let profile = firefox_profile_dir();
    let chrome = profile.join("chrome");
    let _ = fs::create_dir_all(&chrome);
    let _ = fs::write(
        profile.join("user.js"),
        "user_pref(\"toolkit.legacyUserProfileCustomizations.stylesheets\", true);\n\
         user_pref(\"browser.shell.checkDefaultBrowser\", false);\n\
         user_pref(\"browser.startup.page\", 0);\n\
         user_pref(\"browser.tabs.warnOnClose\", false);\n\
         user_pref(\"browser.sessionstore.resume_from_crash\", false);\n",
    );
    let dm_css = fs::read_to_string(ext_dir().join("dm-only.css")).unwrap_or_default();
    let _ = fs::write(
        chrome.join("userContent.css"),
        format!("@-moz-document domain(\"instagram.com\") {{\n{dm_css}\n}}\n"),
    );
    let _ = fs::write(
        chrome.join("userChrome.css"),
        "#TabsToolbar, #toolbar-menubar, #PersonalToolbar, #nav-bar {\n\
           visibility: collapse !important;\n\
           min-height: 0 !important;\n\
           max-height: 0 !important;\n\
         }\n",
    );
}

// ── Process & watcher helpers ────────────────────────────────────────────────

fn spawn_detached(cmd: &mut Command) -> Option<u32> {
    cmd.stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null());
    unsafe {
        cmd.pre_exec(|| {
            libc_setsid();
            Ok(())
        });
    }
    cmd.spawn().ok().map(|c| c.id())
}

extern "C" {
    fn setsid() -> i32;
    fn kill(pid: i32, sig: i32) -> i32;
}

fn libc_setsid() {
    unsafe {
        let _ = setsid();
    }
}

fn send_sigterm(pid: i32) {
    unsafe {
        let _ = kill(pid, 15);
    }
}

fn kill_watcher() {
    let pid_file = watch_pid_file();
    if let Ok(text) = fs::read_to_string(&pid_file) {
        if let Ok(pid) = text.trim().parse::<i32>() {
            if pid as u32 != std::process::id() {
                send_sigterm(pid);
            }
        }
    }
    let _ = fs::remove_file(pid_file);
}

fn kill_profile_browsers() {
    let patterns = [
        format!("--user-data-dir={}", chromium_profile_dir().display()),
        format!("--profile {}", firefox_profile_dir().display()),
    ];
    for pat in patterns {
        let _ = Command::new("pkill")
            .args(["-f", &pat])
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status();
    }
}

fn start_watcher() {
    kill_watcher();
    let _ = fs::create_dir_all(state_dir());
    let Ok(exe) = env::current_exe() else {
        return;
    };
    let mut cmd = Command::new(exe);
    cmd.arg("watch");
    if let Some(pid) = spawn_detached(&mut cmd) {
        let _ = fs::write(watch_pid_file(), pid.to_string());
    }
}

// ── Commands ─────────────────────────────────────────────────────────────────

fn is_profile_browser_running() -> bool {
    let pat = format!("--user-data-dir={}", chromium_profile_dir().display());
    Command::new("pgrep")
        .args(["-f", &pat])
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()
        .map(|s| s.success())
        .unwrap_or(false)
}

fn ensure_chromium_warm(binary: &Path) {
    if is_profile_browser_running() {
        return;
    }
    let profile = chromium_profile_dir();
    let _ = fs::create_dir_all(&profile);
    let mut warm = Command::new(binary);
    warm.arg("--no-startup-window")
        .arg(format!("--user-data-dir={}", profile.display()))
        .arg(format!("--load-extension={}", ext_dir().display()))
        .arg(format!("--disable-extensions-except={}", ext_dir().display()))
        .arg("--no-first-run")
        .arg("--no-default-browser-check")
        .arg("--ozone-platform=wayland");
    spawn_detached(&mut warm);
    // Give the singleton IPC socket a brief moment to initialize
    thread::sleep(Duration::from_millis(250));
}

fn cmd_open(width: u32, height: u32, browser: &str) {
    let existing = get_popup_windows();
    if let Some(win) = existing.first() {
        niri_focus_window(win.id);
        start_watcher();
        return;
    }

    let Some((binary, kind)) = detect_browser(browser) else {
        let _ = Command::new("notify-send")
            .args(["Instagram DM", "No supported browser found."])
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn();
        return;
    };

    let _ = fs::create_dir_all(state_dir());
    let mut cmd = Command::new(&binary);
    if kind == "chromium" {
        // Start a headless warm Chromium instance once so closing the popup window
        // keeps the browser process warm in RAM with ZERO windows on any workspace.
        ensure_chromium_warm(&binary);
        let profile = chromium_profile_dir();
        let _ = fs::create_dir_all(&profile);
        cmd.arg(format!("--app={INBOX_URL}"))
            .arg(format!("--user-data-dir={}", profile.display()))
            .arg(format!("--class={APP_CLASS}"))
            .arg(format!("--load-extension={}", ext_dir().display()))
            .arg(format!("--disable-extensions-except={}", ext_dir().display()))
            .arg(format!("--window-size={width},{height}"))
            .arg("--no-first-run")
            .arg("--no-default-browser-check")
            .arg("--ozone-platform=wayland");
    } else {
        setup_firefox_profile();
        cmd.arg("--no-remote")
            .arg("--profile")
            .arg(firefox_profile_dir())
            .arg("--class")
            .arg(APP_CLASS)
            .arg("--new-window")
            .arg(INBOX_URL);
    }

    spawn_detached(&mut cmd);
    start_watcher();
}

fn cmd_close() {
    kill_watcher();
    for win in get_popup_windows() {
        niri_close_window(win.id);
    }
    kill_profile_browsers();
}

fn cmd_logout() {
    cmd_close();
    thread::sleep(Duration::from_millis(350));
    kill_profile_browsers();
    thread::sleep(Duration::from_millis(150));
    for dir in [chromium_profile_dir(), firefox_profile_dir()] {
        if dir.exists() {
            let _ = fs::remove_dir_all(&dir);
        }
    }
    log_watch("login session removed");
}

fn cmd_toggle(width: u32, height: u32, browser: &str) {
    let existing = get_popup_windows();
    if let Some(win) = existing.first() {
        kill_watcher();
        // Close only the window; the warm Chromium --no-startup-window process stays alive
        // with zero visible windows on any workspace.
        niri_close_window(win.id);
    } else {
        cmd_open(width, height, browser);
    }
}

fn cmd_status() {
    if !get_popup_windows().is_empty() {
        println!("open");
    } else {
        println!("closed");
    }
}

fn cmd_set_shortcut(shortcut: &str, width: u32, height: u32, browser: &str) {
    let niri_dir = home_dir().join(".config/niri");
    if !niri_dir.is_dir() {
        return;
    }
    let bind_file = niri_dir.join("instagram-dm-bind.kdl");
    let key = shortcut.trim();
    if key.is_empty() {
        if bind_file.exists() {
            let _ = fs::remove_file(&bind_file);
            niri_load_config();
        }
        return;
    }
    if key
        .chars()
        .any(|c| matches!(c, '"' | '\'' | '{' | '}' | '\n' | '\r' | ';'))
    {
        return;
    }
    let ctl = env::current_exe()
        .map(|p| p.display().to_string())
        .unwrap_or_else(|_| exe_dir().join("dm_ctl").display().to_string());
    let content = format!(
        "// Auto-generated by Noctalia plugin amvzen/instagram-dm\n\
         binds {{\n\
             {key} {{ spawn \"{ctl}\" \"toggle\" \"--width\" \"{width}\" \"--height\" \"{height}\" \"--browser\" \"{browser}\"; }}\n\
         }}\n"
    );
    let _ = fs::write(bind_file, content);
    niri_load_config();
}

fn cmd_watch() {
    let _ = fs::create_dir_all(state_dir());
    let my_pid = std::process::id().to_string();
    let _ = fs::write(watch_pid_file(), &my_pid);
    log_watch(&format!("watcher started pid={my_pid}"));

    let cleanup = || {
        if let Ok(t) = fs::read_to_string(watch_pid_file()) {
            if t.trim() == my_pid {
                let _ = fs::remove_file(watch_pid_file());
            }
        }
        log_watch(&format!("watcher exiting pid={my_pid}"));
    };

    // Wait up to 15s for the popup window to appear
    let deadline = Instant::now() + Duration::from_secs(15);
    let mut popup_id: Option<u64> = None;
    while Instant::now() < deadline {
        if let Some(w) = get_popup_windows().first() {
            popup_id = Some(w.id);
            log_watch(&format!("found popup id={}", w.id));
            break;
        }
        thread::sleep(Duration::from_millis(50));
    }

    let Some(mut popup_id) = popup_id else {
        cleanup();
        return;
    };

    let mut saw_focus = get_focused_window_id() == Some(popup_id);
    let mut focused_at = saw_focus.then(Instant::now);
    let grace = Duration::from_millis(200);
    if saw_focus {
        log_watch(&format!("popup already focused id={popup_id}"));
    }

    let Some(sock_path) = env::var_os("NIRI_SOCKET") else {
        cleanup();
        return;
    };
    let Ok(mut stream) = UnixStream::connect(sock_path) else {
        cleanup();
        return;
    };
    if stream.write_all(b"\"EventStream\"\n").is_err() || stream.flush().is_err() {
        cleanup();
        return;
    }

    let reader = BufReader::new(stream);
    for line in reader.lines().map_while(Result::ok) {
        if line.contains("\"WindowClosed\"") {
            if json_get_u64(&line, "id") == Some(popup_id) {
                log_watch(&format!("popup closed id={popup_id}"));
                break;
            }
        } else if line.contains("\"WindowsChanged\"") {
            if let Some(start) = line.find('[') {
                let found = split_json_objects(&line[start..])
                    .into_iter()
                    .filter_map(parse_window)
                    .find(|w| is_popup_app_id(&w.app_id));
                if let Some(w) = found {
                    popup_id = w.id;
                    if w.is_focused && !saw_focus {
                        saw_focus = true;
                        focused_at = Some(Instant::now());
                        log_watch(&format!("popup gained focus id={popup_id}"));
                    }
                } else {
                    break;
                }
            }
        } else if line.contains("\"WindowOpenedOrChanged\"") {
            if let Some(w) = parse_window(&line) {
                if is_popup_app_id(&w.app_id) {
                    popup_id = w.id;
                    if w.is_focused && !saw_focus {
                        saw_focus = true;
                        focused_at = Some(Instant::now());
                        log_watch(&format!("popup gained focus id={popup_id}"));
                    }
                }
            }
        } else if line.contains("\"WindowFocusChanged\"") {
            let focused_id = json_get_u64(&line, "id");
            if focused_id == Some(popup_id) {
                if !saw_focus {
                    saw_focus = true;
                    focused_at = Some(Instant::now());
                    log_watch(&format!("popup gained focus id={popup_id}"));
                }
            } else if saw_focus {
                if let Some(at) = focused_at {
                    if at.elapsed() >= grace {
                        log_watch(&format!(
                            "focus moved to {focused_id:?}; closing popup window id={popup_id}"
                        ));
                        niri_close_window(popup_id);
                        break;
                    }
                }
            }
        }
    }

    cleanup();
}

fn main() {
    let args: Vec<String> = env::args().skip(1).collect();
    if args.is_empty() {
        eprintln!("usage: dm_ctl <open|close|logout|toggle|status|watch|set-shortcut> [options]");
        std::process::exit(1);
    }

    let action = args[0].as_str();
    let mut width: u32 = 460;
    let mut height: u32 = 680;
    let mut browser = String::from("auto");
    let mut shortcut = String::new();

    let mut i = 1;
    while i < args.len() {
        match args[i].as_str() {
            "--width" if i + 1 < args.len() => {
                width = args[i + 1].parse().unwrap_or(460);
                i += 2;
            }
            "--height" if i + 1 < args.len() => {
                height = args[i + 1].parse().unwrap_or(680);
                i += 2;
            }
            "--browser" if i + 1 < args.len() => {
                browser = args[i + 1].clone();
                i += 2;
            }
            "--shortcut" if i + 1 < args.len() => {
                shortcut = args[i + 1].clone();
                i += 2;
            }
            _ => i += 1,
        }
    }

    match action {
        "open" => cmd_open(width, height, &browser),
        "close" => cmd_close(),
        "logout" => cmd_logout(),
        "toggle" => cmd_toggle(width, height, &browser),
        "status" => cmd_status(),
        "watch" => cmd_watch(),
        "set-shortcut" => cmd_set_shortcut(&shortcut, width, height, &browser),
        other => {
            eprintln!("unknown action: {other}");
            std::process::exit(1);
        }
    }
}
