# Grabit Launcher

Launch grabit for region screenshots, screen recording, OCR, history, pins, and uploads from a bar widget, a mode menu, and a control-center shortcut.

grabit is a screenshot, screen-recording, OCR, and upload tool for Wayland compositors with `wlr-screencopy` or `ext-image-copy` support (Sway, Hyprland, niri, and others), plus KDE via `kwin-screenshot`. This plugin is a launcher and status mirror for it, not a replacement.

## Plugin

| Field | Value |
| --- | --- |
| ID | `snowballons/grabit` |
| Entries | Bar widget: `widget`; panels: `menu`, `settings`; shortcut: `shortcut`; service: `service` |

## Requirements

Install `grabit` (`>= 0.9.0` recommended) from [heliopolis.live/creations/grabit](https://heliopolis.live/creations/grabit), plus `sleep` and `xdg-open`, on `PATH`.

- `grabit` does every capture, recording, OCR, translation, pin, history, and upload. Core capture/recording works on `0.8.0`, while native settings, history, and the upload page require `0.9.0+` (older versions trigger a one-time update notification).
- `sleep` provides the short delay before a capture so a closing panel is not captured.
- `xdg-open` opens the grabit config directory and log file from the settings hub.

[grabit](https://heliopolis.live/creations/grabit) handles the interactive UI (region selector, annotator, recording border/control bar/tray, and native settings). The widget and shortcut are thin clients that mirror the published status and drive grabit through the service.

## Usage

Add the Grabit widget to a bar in Settings → Bar. Left-click runs the configured default action; right-click opens the mode menu.

| Gesture | Action |
| --- | --- |
| Left click | Default action (`copy`, `save`, `upload`, or `pin`) |
| Right click | Open the mode menu |
| Middle click | Capture the last region |
| Scroll up | Window capture |
| Scroll down | Fullscreen capture |

The mode menu offers region copy/save/upload/delayed (3s), window copy/upload, fullscreen, all monitors, last region, annotate, OCR (`--tesseract`, `--show`, `--translate`), pin to desktop, pin window, pin interactivity toggle, unpin all, context-aware recording (start/monitor/no-upload or pause/resume/stop), upload files, history/OCR history, copy/open last, persistent tray toggle, upload test, and the settings hub.

![Mode menu](screenshots/menu.webp)

Both panels can also be opened from the command line:

```sh
noctalia msg panel-toggle snowballons/grabit:menu
noctalia msg panel-toggle snowballons/grabit:settings
```

The control-center shortcut mirrors the widget: left-click captures or stops an active recording, right-click opens the menu. Add it in Settings → Control center → Shortcuts.

![Settings hub](screenshots/settings.webp)

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `record_upload` | `bool` | `true` | Upload a finished recording when an upload service is configured. When off, recordings start with `--no-upload`. |
| `hide_inactive` | `bool` | `false` | Hide the bar widget while no capture or recording is active. |

All grabit configuration (`default_action`, `service`, `capture.*`, `region.*`, `edit.*`, `recording.*`, `uploads`, `ocr.*`, `translate.*`, `history.*`, `keys.*`, `appearance`, `cards`, `plugins`) is managed in grabit's own native settings window (`grabit settings`), opened from the plugin's settings hub.

`default_action` is grabit's key. A plain left-click on the widget or shortcut sends no action flag, so grabit resolves the action itself; the menu's explicit entries pass their own flag.

## IPC

The service accepts events for scripted control:

```sh
noctalia msg plugin snowballons/grabit:service all capture copy
noctalia msg plugin snowballons/grabit:service all record
noctalia msg plugin snowballons/grabit:service all pause
noctalia msg plugin snowballons/grabit:service all resume
noctalia msg plugin snowballons/grabit:service all stop
noctalia msg plugin snowballons/grabit:service all settings-native
noctalia msg plugin snowballons/grabit:service all history
noctalia msg plugin snowballons/grabit:service all history-ocr
noctalia msg plugin snowballons/grabit:service all history-copy
noctalia msg plugin snowballons/grabit:service all history-open
noctalia msg plugin snowballons/grabit:service all upload-file
noctalia msg plugin snowballons/grabit:service all sxcu
noctalia msg plugin snowballons/grabit:service all test-upload
noctalia msg plugin snowballons/grabit:service all tray
```

- `capture` accepts a mode string (`default`, `copy`, `save`, `upload`, `fullscreen`, `fullscreen-all`, `fullscreen-monitor`, `window`, `window-copy`, `window-upload`, `window-save`, `last`, `annotate`, `ocr`, `ocr-show`, `ocr-translate`, `ocr-translate-show`, `ocr-show-nocopy`, `pin`, `pin-window`, `pin-grab`, `pin-release`, `unpin-all`) or a table with `mode` and optional `delay_ms`, `delay_secs`, `service`, `monitor`, `format`, `filename`, `cursor`, `no_last`, `edit`, `chunked`, `show`, `no_copy`.
- `record` accepts a table with optional `delay_ms`, `monitor`, `no_upload`, `no_tray`, `service`, `chunked`.
- `settings` toggles the plugin's settings hub panel; `settings-native` opens `grabit settings [page]`.

## Notes

- **Processes spawned:** `grabit` (captures, recording, pause, pins, OCR, history, settings, tray, upload test), `sleep` (panel-close delay), and `xdg-open` (config folder and log file). The plugin makes no network requests itself; uploads are done by grabit.
- **Files read:** the plugin reads grabit's recording PID file (`$XDG_RUNTIME_DIR/grabit_recording.pid`, falling back to `/tmp/grabit-<uid>/grabit_recording.pid`). It does not read or write grabit's TOML config files; `config.d/*.toml` and `GRABIT_CONFIG` layering are handled natively by `grabit settings`.
- **Tray & recording UI:** grabit 0.9.0 provides its own recording border, on-screen control bar, recording tray icon, and persistent `--tray` mode (`$XDG_RUNTIME_DIR/grabit-tray.pid`).
- **Foreign-recording guard:** the plugin only controls recordings it started. `grabit --record` toggles on the PID file, so starting a recording while one started elsewhere (including via `grabit --tray`) is running would stop that one instead; the service checks for a live `grabit --record` first and refuses, leaving the external recording alone.
