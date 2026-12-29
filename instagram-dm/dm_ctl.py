#!/usr/bin/env python3
"""Controller for the Noctalia Instagram DM-only popup plugin (Niri + multi-browser)."""

import argparse
import json
import os
import shutil
import signal
import subprocess
import sys
import time
from pathlib import Path

APP_CLASS = "instagram-dm-popup"
INBOX_URL = "https://www.instagram.com/direct/inbox/"

PLUGIN_DIR = Path(__file__).resolve().parent
EXT_DIR = PLUGIN_DIR / "extension"
DATA_DIR = Path.home() / ".local" / "share" / "noctalia-instagram-dm"
CHROMIUM_PROFILE_DIR = DATA_DIR / "profile"
FIREFOX_PROFILE_DIR = DATA_DIR / "firefox-profile"
STATE_DIR = Path(os.environ.get("XDG_RUNTIME_DIR") or "/tmp") / "noctalia-instagram-dm"
WATCH_PID_FILE = STATE_DIR / "watch.pid"
WATCH_LOG_FILE = STATE_DIR / "watch.log"

CHROMIUM_BROWSERS = [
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
]

FIREFOX_BROWSERS = [
    "firefox",
    "zen-browser",
    "librewolf",
    "waterfox",
    "floorp",
]


def log_watch(msg: str) -> None:
    try:
        STATE_DIR.mkdir(parents=True, exist_ok=True)
        with WATCH_LOG_FILE.open("a", encoding="utf-8") as f:
            f.write(f"[{time.strftime('%H:%M:%S')}] {msg}\n")
    except Exception:
        pass


def detect_browser(requested: str) -> tuple[str, str]:
    """Return (binary_path_or_name, kind) where kind is 'chromium' or 'firefox'."""
    req = (requested or "auto").strip()
    if req and req.lower() != "auto":
        found = shutil.which(req)
        if not found:
            raise FileNotFoundError(f"Browser binary not found: {req}")
        name = Path(req).name.lower()
        kind = "firefox" if any(fb in name for fb in ("firefox", "zen", "librewolf", "waterfox", "floorp")) else "chromium"
        return found, kind

    for name in CHROMIUM_BROWSERS:
        found = shutil.which(name)
        if found:
            return found, "chromium"
    for name in FIREFOX_BROWSERS:
        found = shutil.which(name)
        if found:
            return found, "firefox"
    raise FileNotFoundError("No supported browser found (Chromium-based or Firefox-based).")


def setup_firefox_profile() -> None:
    """Create a dedicated Firefox profile with DM-only CSS and minimal popup chrome."""
    FIREFOX_PROFILE_DIR.mkdir(parents=True, exist_ok=True)
    chrome_dir = FIREFOX_PROFILE_DIR / "chrome"
    chrome_dir.mkdir(parents=True, exist_ok=True)

    user_js = FIREFOX_PROFILE_DIR / "user.js"
    user_js.write_text(
        'user_pref("toolkit.legacyUserProfileCustomizations.stylesheets", true);\n'
        'user_pref("browser.shell.checkDefaultBrowser", false);\n'
        'user_pref("browser.startup.page", 0);\n'
        'user_pref("browser.tabs.warnOnClose", false);\n'
        'user_pref("browser.sessionstore.resume_from_crash", false);\n',
        encoding="utf-8",
    )

    dm_css_path = EXT_DIR / "dm-only.css"
    dm_css = dm_css_path.read_text(encoding="utf-8") if dm_css_path.exists() else ""
    user_content = chrome_dir / "userContent.css"
    user_content.write_text(
        '@-moz-document domain("instagram.com") {\n'
        f"{dm_css}\n"
        "}\n",
        encoding="utf-8",
    )

    user_chrome = chrome_dir / "userChrome.css"
    user_chrome.write_text(
        "#TabsToolbar, #toolbar-menubar, #PersonalToolbar, #nav-bar {\n"
        "  visibility: collapse !important;\n"
        "  min-height: 0 !important;\n"
        "  max-height: 0 !important;\n"
        "}\n",
        encoding="utf-8",
    )


def is_popup_window(win: dict) -> bool:
    app_id = (win.get("app_id") or "").lower()
    if app_id == APP_CLASS:
        return True
    if "www.instagram.com__direct_inbox" in app_id:
        return True
    if "instagram-dm-popup" in app_id:
        return True
    return False


def get_popup_windows() -> list[dict]:
    try:
        res = subprocess.run(
            ["niri", "msg", "--json", "windows"],
            capture_output=True,
            text=True,
            timeout=3,
        )
        if res.returncode != 0 or not res.stdout.strip():
            return []
        windows = json.loads(res.stdout)
        return [w for w in windows if is_popup_window(w)]
    except Exception:
        return []


def get_focused_window_id() -> int | None:
    try:
        res = subprocess.run(
            ["niri", "msg", "--json", "focused-window"],
            capture_output=True,
            text=True,
            timeout=3,
        )
        if res.returncode != 0 or not res.stdout.strip():
            return None
        data = json.loads(res.stdout)
        return data.get("id") if isinstance(data, dict) else None
    except Exception:
        return None


def get_workspaces() -> list[dict]:
    try:
        res = subprocess.run(
            ["niri", "msg", "--json", "workspaces"],
            capture_output=True,
            text=True,
            timeout=3,
        )
        if res.returncode != 0 or not res.stdout.strip():
            return []
        return json.loads(res.stdout)
    except Exception:
        return []


def get_focused_workspace(workspaces: list[dict] | None = None) -> dict | None:
    ws_list = workspaces if workspaces is not None else get_workspaces()
    for ws in ws_list:
        if ws.get("is_focused"):
            return ws
    for ws in ws_list:
        if ws.get("is_active"):
            return ws
    return ws_list[0] if ws_list else None


def get_hide_workspace_ref(win: dict) -> str | None:
    """Pick a background workspace to park the warm popup window on."""
    ws_list = get_workspaces()
    if not ws_list:
        return None
    focused = get_focused_workspace(ws_list)
    current_id = focused.get("id") if focused else None
    output = focused.get("output") if focused else None

    # Prefer a dedicated named workspace if the user configured one
    for ws in ws_list:
        if ws.get("name") == "instagram-dm" and ws.get("id") != current_id:
            return "instagram-dm"

    # Otherwise pick the last (usually empty) workspace on the same output
    same_output = [ws for ws in ws_list if (output is None or ws.get("output") == output)]
    candidates = [ws for ws in same_output if ws.get("id") != current_id]
    if candidates:
        candidates.sort(key=lambda w: w.get("idx", 0))
        return str(candidates[-1]["idx"])

    # Fallback: create/target one workspace past the highest index
    if same_output:
        max_idx = max(w.get("idx", 1) for w in same_output)
        return str(max_idx + 1)
    return None


def hide_popup_window(win_id: int) -> None:
    """Hide (minimize) the popup by moving it to a background workspace without closing the browser."""
    wins = get_popup_windows()
    win = next((w for w in wins if w.get("id") == win_id), None)
    if win is None:
        return
    ref = get_hide_workspace_ref(win)
    if not ref:
        return
    try:
        subprocess.run(
            ["niri", "msg", "action", "move-window-to-workspace", "--window-id", str(win_id), "--focus", "false", ref],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=3,
        )
        log_watch(f"hid warm popup id={win_id} to workspace {ref}")
    except Exception:
        pass


def show_popup_window(win_id: int) -> None:
    """Bring the warm popup window onto the currently focused workspace and focus it."""
    focused_ws = get_focused_workspace()
    try:
        if focused_ws is not None:
            ref = str(focused_ws["idx"])
            subprocess.run(
                ["niri", "msg", "action", "move-window-to-workspace", "--window-id", str(win_id), "--focus", "false", ref],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=3,
            )
        subprocess.run(
            ["niri", "msg", "action", "focus-window", "--id", str(win_id)],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=3,
        )
    except Exception:
        pass


def is_popup_visible(win: dict) -> bool:
    focused_ws = get_focused_workspace()
    if focused_ws is None:
        return True
    return win.get("workspace_id") == focused_ws.get("id")


def close_window_id(win_id: int) -> None:
    try:
        subprocess.run(
            ["niri", "msg", "action", "close-window", "--id", str(win_id)],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=3,
        )
    except Exception:
        pass


def kill_watcher() -> None:
    if not WATCH_PID_FILE.exists():
        return
    try:
        pid = int(WATCH_PID_FILE.read_text().strip())
        if pid != os.getpid():
            os.kill(pid, signal.SIGTERM)
    except Exception:
        pass
    try:
        WATCH_PID_FILE.unlink(missing_ok=True)
    except Exception:
        pass


def kill_profile_browsers() -> None:
    patterns = [
        f"--user-data-dir={CHROMIUM_PROFILE_DIR}",
        f"--profile {FIREFOX_PROFILE_DIR}",
    ]
    for pattern in patterns:
        try:
            subprocess.run(
                ["pkill", "-f", pattern],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=3,
            )
        except Exception:
            pass


def start_watcher() -> None:
    kill_watcher()
    STATE_DIR.mkdir(parents=True, exist_ok=True)
    proc = subprocess.Popen(
        [sys.executable, str(Path(__file__).resolve()), "watch"],
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        start_new_session=True,
    )
    WATCH_PID_FILE.write_text(str(proc.pid))


def cmd_open(width: int, height: int, browser: str) -> None:
    existing = get_popup_windows()
    if existing:
        show_popup_window(existing[0]["id"])
        start_watcher()
        return

    try:
        binary, kind = detect_browser(browser)
    except FileNotFoundError as exc:
        log_watch(str(exc))
        subprocess.run(
            ["notify-send", "Instagram DM", str(exc)],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        return

    STATE_DIR.mkdir(parents=True, exist_ok=True)

    if kind == "chromium":
        CHROMIUM_PROFILE_DIR.mkdir(parents=True, exist_ok=True)
        args = [
            binary,
            f"--app={INBOX_URL}",
            f"--user-data-dir={CHROMIUM_PROFILE_DIR}",
            f"--class={APP_CLASS}",
            f"--load-extension={EXT_DIR}",
            f"--disable-extensions-except={EXT_DIR}",
            f"--window-size={width},{height}",
            "--no-first-run",
            "--no-default-browser-check",
            "--ozone-platform=wayland",
        ]
    else:
        setup_firefox_profile()
        args = [
            binary,
            "--no-remote",
            "--profile",
            str(FIREFOX_PROFILE_DIR),
            "--class",
            APP_CLASS,
            "--new-window",
            INBOX_URL,
        ]

    subprocess.Popen(
        args,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        start_new_session=True,
    )
    start_watcher()


def cmd_close() -> None:
    kill_watcher()
    for win in get_popup_windows():
        close_window_id(win["id"])
    kill_profile_browsers()


def cmd_logout() -> None:
    """Close the popup and remove all saved login data/cookies from dedicated profiles."""
    cmd_close()
    # Give browser processes a moment to exit and release file locks
    time.sleep(0.4)
    kill_profile_browsers()
    time.sleep(0.2)
    for profile_dir in (CHROMIUM_PROFILE_DIR, FIREFOX_PROFILE_DIR):
        try:
            if profile_dir.exists():
                shutil.rmtree(profile_dir)
        except Exception as exc:
            log_watch(f"failed to remove {profile_dir}: {exc}")
    log_watch("login session removed")


def cmd_toggle(width: int, height: int, browser: str) -> None:
    existing = get_popup_windows()
    if existing:
        win = existing[0]
        if is_popup_visible(win):
            kill_watcher()
            hide_popup_window(win["id"])
        else:
            show_popup_window(win["id"])
            start_watcher()
    else:
        cmd_open(width, height, browser)


def cmd_status() -> None:
    existing = get_popup_windows()
    if existing and is_popup_visible(existing[0]):
        print("open")
    else:
        print("closed")


def cmd_watch() -> None:
    """Close the Instagram DM popup automatically when focus leaves it."""
    STATE_DIR.mkdir(parents=True, exist_ok=True)
    WATCH_PID_FILE.write_text(str(os.getpid()))
    log_watch(f"watcher started pid={os.getpid()}")

    def _cleanup(*_args):
        try:
            if WATCH_PID_FILE.exists() and WATCH_PID_FILE.read_text().strip() == str(os.getpid()):
                WATCH_PID_FILE.unlink(missing_ok=True)
        except Exception:
            pass
        log_watch(f"watcher exiting pid={os.getpid()}")
        sys.exit(0)

    signal.signal(signal.SIGTERM, _cleanup)
    signal.signal(signal.SIGINT, _cleanup)

    popup_id = None
    deadline = time.monotonic() + 15.0
    while time.monotonic() < deadline:
        wins = get_popup_windows()
        if wins:
            popup_id = wins[0]["id"]
            log_watch(f"found popup id={popup_id}")
            break
        time.sleep(0.1)

    if popup_id is None:
        log_watch("timed out waiting for popup")
        _cleanup()

    saw_focus = get_focused_window_id() == popup_id
    focused_at = time.monotonic() if saw_focus else None
    grace_seconds = 0.2
    if saw_focus:
        log_watch(f"popup already focused id={popup_id}")

    try:
        stream = subprocess.Popen(
            ["niri", "msg", "--json", "event-stream"],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            bufsize=1,
        )
    except Exception as exc:
        log_watch(f"failed to start event-stream: {exc}")
        _cleanup()

    def _mark_focused() -> None:
        nonlocal saw_focus, focused_at
        if not saw_focus:
            saw_focus = True
            focused_at = time.monotonic()
            log_watch(f"popup gained focus id={popup_id}")

    def _handle_focus_lost(new_id) -> bool:
        if not saw_focus or focused_at is None:
            return False
        if (time.monotonic() - focused_at) < grace_seconds:
            return False
        log_watch(f"focus moved to {new_id}; hiding warm popup id={popup_id}")
        hide_popup_window(popup_id)
        return True

    try:
        assert stream.stdout is not None
        for line in stream.stdout:
            line = line.strip()
            if not line:
                continue
            try:
                event = json.loads(line)
            except json.JSONDecodeError:
                continue

            if "WindowClosed" in event:
                closed_id = event["WindowClosed"].get("id")
                if closed_id == popup_id:
                    log_watch(f"popup closed id={popup_id}")
                    break

            elif "WindowsChanged" in event:
                wins = event["WindowsChanged"].get("windows", [])
                matching = [w for w in wins if is_popup_window(w)]
                if matching:
                    popup_id = matching[0].get("id", popup_id)
                    if matching[0].get("is_focused"):
                        _mark_focused()
                else:
                    log_watch("WindowsChanged: popup no longer present")
                    break

            elif "WindowOpenedOrChanged" in event:
                win = event["WindowOpenedOrChanged"].get("window", {})
                if is_popup_window(win):
                    popup_id = win.get("id", popup_id)
                    if win.get("is_focused"):
                        _mark_focused()

            elif "WindowFocusChanged" in event:
                focused_id = event["WindowFocusChanged"].get("id")
                if focused_id == popup_id:
                    _mark_focused()
                elif _handle_focus_lost(focused_id):
                    break
    finally:
        try:
            stream.terminate()
            stream.wait(timeout=1)
        except Exception:
            pass
        _cleanup()


def cmd_set_shortcut(shortcut: str, width: int, height: int, browser: str) -> None:
    """Write or clear the optional Niri keybind file for toggling Instagram DM."""
    niri_dir = Path.home() / ".config" / "niri"
    bind_file = niri_dir / "instagram-dm-bind.kdl"
    if not niri_dir.is_dir():
        return

    key = (shortcut or "").strip()
    if not key:
        if bind_file.exists():
            bind_file.unlink(missing_ok=True)
            subprocess.run(
                ["niri", "msg", "action", "load-config-file"],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=3,
            )
        return

    # Basic safety check: disallow quotes, braces, or newlines in keybind string
    if any(ch in key for ch in ('"', "'", "{", "}", "\n", "\r", ";")):
        log_watch(f"rejected invalid shortcut string: {key!r}")
        return

    ctl_path = str(Path(__file__).resolve())
    content = (
        "// Auto-generated by Noctalia plugin amvzen/instagram-dm\n"
        "binds {\n"
        f'    {key} {{ spawn "python3" "{ctl_path}" "toggle" "--width" "{width}" "--height" "{height}" "--browser" "{browser}"; }}\n'
        "}\n"
    )
    bind_file.write_text(content, encoding="utf-8")
    subprocess.run(
        ["niri", "msg", "action", "load-config-file"],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        timeout=3,
    )
    log_watch(f"updated Niri shortcut to: {key}")


def main() -> None:
    parser = argparse.ArgumentParser(description="Control Instagram DM popup")
    parser.add_argument("action", choices=["open", "close", "logout", "toggle", "status", "watch", "set-shortcut"])
    parser.add_argument("--width", type=int, default=460)
    parser.add_argument("--height", type=int, default=680)
    parser.add_argument("--browser", type=str, default="auto")
    parser.add_argument("--shortcut", type=str, default="")
    args = parser.parse_args()

    if args.action == "open":
        cmd_open(args.width, args.height, args.browser)
    elif args.action == "close":
        cmd_close()
    elif args.action == "logout":
        cmd_logout()
    elif args.action == "toggle":
        cmd_toggle(args.width, args.height, args.browser)
    elif args.action == "status":
        cmd_status()
    elif args.action == "watch":
        cmd_watch()
    elif args.action == "set-shortcut":
        cmd_set_shortcut(args.shortcut, args.width, args.height, args.browser)


if __name__ == "__main__":
    main()
