# Umbriel Screens

Extend or duplicate your screens, arrange them by drag and drop, and set
resolution, refresh rate, scale and rotation from a Noctalia panel.

## Plugin

| Field | Value |
| --- | --- |
| ID | `wiizzl/umbriel-screens` |
| Entries | Bar widget: `bar`; panel: `panel`; service: `service` |

## Requirements

- `umbriel` on `PATH`, in an Umbriel session.
- `wl-mirror` for **Duplicate**, and `pkill` to stop it.
- `~/.config/umbriel/outputs.toml` included from the Umbriel config:

```toml
[include.optional]
files = ["outputs.toml"]
```

## Usage

Click the bar widget, or:

```sh
noctalia msg panel-toggle wiizzl/umbriel-screens:panel
```

Drop a screen onto a side of another to place it there, then fine-tune the
selected screen with the arrows or X/Y fields and press **Apply**.
**Duplicate** shows the selected screen on the others through `wl-mirror`.

## Notes

- **Files written.** On **Apply**, the change is written to
  `~/.config/umbriel/outputs.toml.new`, checked with `umbriel config validate`,
  then renamed to `outputs.toml`; Umbriel reloads it by itself. Only the
  `enabled`, `mode`, `position`, `scale` and `transform` lines are written;
  other keys and comments are kept.
- **Processes spawned.** `umbriel outputs --json` when the panel opens and when
  outputs change, `umbriel config validate` on **Apply**, one `wl-mirror` per
  target screen on **Duplicate**, and `pkill -f umbriel-screens-mirror` to stop
  them. No network access.
