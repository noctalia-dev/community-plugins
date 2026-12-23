# Selection Toy

Draw a soft, glowing rectangle on the desktop by dragging the pointer. The
rectangle fades after release and is purely decorative: it does not select,
move, or modify files.

## Plugin

| Field | Value |
| --- | --- |
| ID | `pingvin320tb/selection-toy` |
| Entries | Layer surface: `selection`; service: `canvas` |

## Requirements

Install Python 3 and make sure `python3` is available on `PATH`:

| Distribution | Command |
| --- | --- |
| Arch Linux | `sudo pacman -S python` |
| Fedora | `sudo dnf install python3` |
| Ubuntu | `sudo apt install python3` |

## Usage

Install and enable **Selection Toy** from the Noctalia plugin store. The
transparent background layer starts automatically. Drag on an exposed area of
the desktop to draw a rectangle; release the pointer to let it fade.

Open **Settings → Plugins → Selection Toy** to change the appearance and target
output. For a single monitor, enter its connector name (for example, `DP-1` or
`eDP-1`); use `all` to show the effect on every output, or `focused` to use the
focused output.

## Screenshots

![A selection rectangle on the desktop with the weather widget above it.](screenshots/selection-toy-desktop.png)

![A second selection rectangle drawn across the desktop.](screenshots/selection-toy-dragging.png)

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `corner_radius` | `int` | `14` | Corner radius in pixels. |
| `fade_ms` | `int` | `900` | Fade duration in milliseconds; `0` clears the rectangle immediately. |
| `border_color` | `color` | `#88CDFF` | Outline color; Noctalia palette roles are supported. |
| `fill_color` | `color` | `#489DFF` | Interior fill color; Noctalia palette roles are supported. |
| `border_width` | `int` | `3` | Outline thickness in pixels. |
| `fill_opacity` | `double` | `0.18` | Interior opacity from `0.0` to `0.8`. |
| `glow_enabled` | `bool` | `true` | Enables the soft outline glow. |
| `glow_radius` | `int` | `12` | Glow width in pixels. |
| `glow_opacity` | `double` | `0.24` | Glow intensity from `0.0` to `0.8`. |
| `output` | `string` | `all` | Use `all`, `focused`, or an output connector name. |

## Notes

The service starts the bundled `companion.py` process with `python3`. It
provides pixel frames to Noctalia's `ui.pixelStream` layer using local Unix
sockets and shared-memory buffers. The plugin writes temporary output metadata
and pointer/appearance state under Noctalia's plugin data directory. It does
not make network requests or access desktop files. The helper requires Linux
features `memfd_create` and `AF_UNIX` `SOCK_SEQPACKET`.
