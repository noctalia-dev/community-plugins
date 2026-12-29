# Instagram DM (Noctalia Plugin)

A Noctalia bar widget that opens Instagram Direct Messages (`https://www.instagram.com/direct/inbox/`) in a distraction-free floating popup — no Reels, no Explore, no Home feed — and closes automatically when you click outside of it.

## Features
- **DM-only mode:** Hides Reels, Explore, Home, Stories, and Threads links and redirects non-DM Instagram routes back to `/direct/inbox/`.
- **Instant reopen (warm popup):** Clicking outside or toggling hides the popup window on a background workspace without closing the browser, so reopening it is instant. Use **Close Instagram** in the right-click menu to fully quit the browser process and free RAM.
- **Right-click menu:** Open Instagram, Close Instagram, or **Remove Login** (wipes the isolated popup browser profile without touching your main browser).
- **Hide widget & custom shortcut:** Toggle **Hide Widget from Bar** in widget settings and set your own **Shortcut Key (Niri)** (e.g. `Mod+Shift+I`), or trigger via IPC on any compositor.
- **Multi-browser support:** Auto-detects installed browsers (Chromium-based: `brave-origin`, `brave`, `chromium`, `google-chrome`, `vivaldi`, `edge`, `helium`, `ungoogled-chromium`; Firefox-based: `firefox`, `zen-browser`, `librewolf`, `waterfox`, `floorp`). You can also override the binary name in widget settings.

## Requirements
- Noctalia v5 (`plugin_api >= 43`)
- `niri`
- `python3`
- Any supported Chromium-based or Firefox-based browser

## Niri Setup
Add this to your Niri config (e.g. `~/.config/niri/__custom__.kdl`):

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

## IPC
You can also bind this command in any compositor:

```bash
noctalia msg plugin amvzen/instagram-dm:instagram-dm bar toggle
```
(Supported events: `toggle`, `open`, `close`, `logout`.)
