# Instagram DM

A Noctalia bar widget that opens Instagram Direct Messages (`https://www.instagram.com/direct/inbox/`) in a distraction-free floating popup — no Reels, Explore, Stories, or Home feed. Clicking outside closes the popup window, while right-clicking opens a quick menu to open, close, or remove your saved login.

## Plugin

| Field | Value |
| --- | --- |
| ID | `amvzen/instagram-dm` |
| Entries | Bar widget: `instagram-dm`; panel: `menu` |

## Requirements

- `python3` on `PATH` (used to run `dm_ctl.py` if the optional Rust helper `dm_ctl` is not compiled).
- `niri` compositor (used for window management, focus event stream, closing the popup on focus loss, and optional keybind reload).
- Any supported Chromium-based browser (`brave-origin`, `brave`, `brave-browser`, `chromium`, `google-chrome-stable`, `google-chrome`, `vivaldi-stable`, `vivaldi`, `microsoft-edge-stable`, `helium`, `ungoogled-chromium`) or Firefox-based browser (`firefox`, `zen-browser`, `librewolf`, `waterfox`, `floorp`).

## Usage

Add the `instagram-dm` widget to your bar in Noctalia Settings (or in your config under `[bar.<name>]`).

- **Left-click** the bar icon to toggle the floating Instagram DM popup.
- **Right-click** the bar icon to open the attached `menu` panel with **Open Instagram**, **Close Instagram**, and **Remove Login** buttons.
- **Click outside** the popup window to close it immediately.

Toggle the right-click menu panel directly via IPC:

```sh
noctalia msg panel-toggle amvzen/instagram-dm:menu
```

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `glyph` | `glyph` | `"brand-instagram"` | Icon glyph displayed on the bar widget. |
| `width` | `int` | `460` | Popup window width in pixels (`320`–`1200`, step `10`). |
| `height` | `int` | `680` | Popup window height in pixels (`400`–`1200`, step `10`). |
| `browser` | `string` | `"auto"` | Browser binary name to launch, or `"auto"` to detect an installed supported browser. |
| `hide_widget` | `bool` | `false` | Hide the bar icon and control Instagram DM using the shortcut key or IPC. |
| `shortcut` | `string` | `""` | Optional Niri keybind (e.g. `Mod+Shift+I`) written to `~/.config/niri/instagram-dm-bind.kdl`. Leave empty to disable. |

## IPC

Control the popup from any keybind or script:

```sh
noctalia msg plugin amvzen/instagram-dm:instagram-dm bar toggle
```

Supported events: `toggle`, `open`, `close`, `logout`.

## Notes

- **Niri setup:** Add a floating window rule and optional keybind include in `~/.config/niri/__custom__.kdl`:

```kdl
window-rule {
    match app-id=r#"^(instagram-dm-popup|brave-www\.instagram\.com__direct_inbox.*)$"#
    open-floating true
    default-column-width { fixed 460; }
    default-window-height { fixed 680; }
    default-floating-position x=14 y=14 relative-to="top-right"
}

include optional=true "instagram-dm-bind.kdl"
```

- **Optional native Rust helper:** For lower IPC latency, compile `dm_ctl.rs` locally with `rustc -O -o dm_ctl dm_ctl.rs`. Both `widget.luau` and `menu.luau` automatically prefer `./dm_ctl` and fall back to `python3 ./dm_ctl.py`.
- **Isolated profile & warm launch:** Login cookies are stored separately under `~/.local/share/noctalia-instagram-dm/` so your main browser is untouched. On Chromium-based browsers, a headless `--no-startup-window` process stays warm after closing the popup window so reopening is fast; use **Close Instagram** to fully quit it, or **Remove Login** to delete the isolated profile.
