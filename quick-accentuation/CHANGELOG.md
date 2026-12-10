# Changelog

## [0.4.3] - 2026-12-10

### Fixed
- Config panel add trigger, scrolling, and translations.
- Helper cleanup on disable or uninstall.
- Accent insertion now happens in one action.

## [0.4.2] - 2026-12-10

### Added
- Activator key label on the panel's Next key.
- Backspace shortcut to open trigger settings from the accent panel.

### Changed
- Redesigned the accent panel hints with keycap styling.
- Accent insertion now removes activator presses immediately.

### Fixed
- Stray spaces while cycling accents.
- Uppercase accents with case-sensitive triggers.
- Helper recovery after suspend or a failed start.

## [0.4.1] - 2026-12-09

### Fixed
- Added translations: es, pt, fr, de, it.

## [0.4.0] - 2026-12-09

### Changed
- The selector panel is now a passive overlay (`keyboard_focus = "none"`): it never takes keyboard focus, so releasing the trigger injects the accent immediately with no focus delay.
- The helper injects first and closes the panel afterwards, with no acknowledgement waits.
- Every trigger press, trigger auto-repeat and activator press reaches the app, so the helper counts them exactly and deletes exactly that many characters in the same `wtype` call as the replacement.
- Config panel handlers are closures; removed the fixed slot cap and the 72 generated global handlers.
- Removed the `focus_delay_ms` setting.

### Notes
- `Escape` cancels the gesture through the helper; the app also receives it because the panel never captures keys.

## [0.3.1] - 2026-12-09

### Fixed
- Helper logs no longer contain trigger or chosen characters (event types/counts only).
- Backspaces are sent only after the panel acked open and closed; the deletion and replacement run in one `wtype` call and are never retried.
- The helper is a `noctalia.runStream` child, so Noctalia stops it on reload/disable/uninstall/shutdown; removed `pkill` and process matching.
- All helper/log paths are shell-quoted, and `exec` makes python the direct stream child.
- Shipped accent defaults are embedded in the daemon, so a missing `variants.json` cannot break a fresh install.
- Removed the silent `ydotool`/`dotool`/clipboard fallbacks; `wtype` is the only injection backend.
- Unplugged input devices are dropped instead of spinning `select()` at 100% CPU.
- The config panel saves one whole UTF-8 trigger character instead of truncating a multi-byte one.
- Missing keyboard permissions now show a notification instead of only a log line.

## [0.3.0] - 2026-12-05

### Added
- Selector panel (`fagdev07/quick-accentuation:selector`): centered accent menu.
- Config panel (`fagdev07/quick-accentuation:config`): add triggers, set accent options, delete/reset.
- Helper service (`fagdev07/quick-accentuation:helper`): auto-start/stop of the Python helper.
- Single-instance lock and helper log.
- Workshop packaging: README (template-compliant), CHANGELOG, `thumbnail.webp`, English `translations/en.json`.

### Fixed
- Multi-byte corruption on save (ASCII-safe `\uXXXX` escapes).
- Bar widget leftovers removed.

### Notes
- No network access.
- No `EVIOCGRAB`: reads `/dev/input` without grabbing.
- Panel instead of layer: Escape/outside click always close it.

## [0.2.0] - 2026-12-04
- Strict activation window, latch, repeat filtering.

## [0.1.0] - 2026-12-02
- First working version of the gesture + injection.
