# System Card

Open a compact hardware summary from Control Center. See which GPU is in use for the readout, how much RAM and dedicated video memory are occupied, and when your optional Codex allowances reset.

![System Card with example hardware and synthetic usage values](screenshot.png)

## Plugin

| Field | Value |
| --- | --- |
| ID | `rez1ce/system-card` |
| Entries | Control Center shortcut: `open`; panel: `card` |

## Requirements

- Noctalia with plugin API 52 or newer, on Linux. Tested with Noctalia 5.8.0 on Umbriel.
- `python3` (3.11 or newer, standard library only) and `fastfetch` (2.x with JSON support) on the shell's PATH.
- **Optional:** `hermes` from Hermes Agent, on PATH or in `~/.local/bin`, with an existing OpenAI Codex login. Leave Codex disabled to use the hardware panel offline.

## Usage

Enable System Card in Settings → Plugins. In Settings → Control Center, add the **System Card** shortcut (`rez1ce/system-card:open`) to a visible slot. Click the CPU icon to open the panel. This does not replace the built-in profile.

To open or close the same panel from a key binding, run:

```sh
noctalia msg panel-toggle rez1ce/system-card:card
```

RAM and VRAM show used / total. Storage shows available / total on `/` and, when the figures differ, the home filesystem. A discrete GPU is preferred; integrated graphics are listed separately when present. Hardware and driver support determine which fields are available. A dash means no reading, not zero.

## Settings

Open the gear next to System Card in Settings → Plugins.

| Setting | Default | Description |
| --- | --- | --- |
| `codex` | `false` | Allow Hermes Agent to fetch remaining session and weekly percentages and local reset times (day.month, 24-hour time). |
| `background` | `#000000` | Background color. Use a dark color for contrast with the light labels. |
| `photo` | empty | Local PNG, JPEG or WebP to place behind the labels. Clear the path for solid color. |
| `strength` | `30` | Image opacity over the background color, 0–100%. |
| `opacity` | `100` | Background opacity, 0–100%. Does not fade text. |

## Notes

The open panel runs `python3 -I` with the bundled `metrics.py`. The helper calls `fastfetch` with the bundled `system.json` every ten seconds and reads filesystem statistics without scanning directories. No persistent service is installed. No files are written by the plugin. Noctalia persists preferences and reads the selected local image.

With Codex enabled, the helper also runs `hermes usage --provider openai-codex --json` on open and at 120-second intervals while visible. This lets Hermes contact OpenAI using its own authentication and normal cache or session handling. The helper returns only display fields to the panel. It does not read credential files, start a model turn or purchase credits. Closing the panel stops scheduling requests; an in-flight call may finish. Expired or missing allowances are not treated as full. This is not a token counter, ChatGPT message limit or API balance.

The screenshot uses demonstration values. The plugin is MIT licensed; copyright 2026 Rez1ce.
