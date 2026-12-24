# Strata

Start and stop Strata inference profiles from the bar, and watch the running
instance in one panel: model state, GPU and RAM use, request rates and the most
recent requests, with no terminal window.

![Strata panel](thumbnail.webp)

[Watch the runtime demo](runtime.mp4)

## Plugin

| Field | Value |
| --- | --- |
| ID | `nakedlittlezombie/strata` |
| Entries | Bar widget: `bar`; panel: `panel`; service: `engine` |

| Entry | Purpose |
| --- | --- |
| `bar` | Bar icon with the model name; its color carries the instance state |
| `panel` | Instance dashboard plus the profile selector with Start, Stop and delete |
| `engine` | Polls `strata status`, keeps the profile list fresh and runs the start, stop and delete commands |

## Usage

1. Enable **Strata** in **Settings → Plugins**.
2. Add the **Strata** widget to a bar.
3. Click the icon to open the panel.

Open the panel without the bar:

```sh
noctalia msg panel-toggle nakedlittlezombie/strata:panel
```

### Panel

- The header shows the **Strata** title with its three-bar mark, the API address
  and the profile that owns the running instance. The mark and the title colors
  come from the desktop palette.
- **Model state** shows the state chips and a bar; while a start reads the model,
  a **Loading** card shows an indeterminate bar, the elapsed time and a
  **Cancel** button. The Strata CLI reports no load percentage, so no number is
  faked. **Cancel** runs `strata runtime stop` for that profile, so the load ends
  and its memory is freed; the start's own result is then ignored.
- The tiles show the model, context length, VRAM and system RAM, each with a
  usage bar where Strata reports one. Utilization bars ramp from white at no load
  to the theme accent color at full load; the loading bar uses the same ramp.
- **Recent requests** lists the last served requests with time, state, token
  counts, tokens per second and duration.
- The **Profile** card is the selector: pick a saved profile, then **Start** or
  **Stop**. A profile that owns the running instance shows **Stop**.
- Launch presets are listed under the name they were saved with, in the case
  Strata stores (`UD-Q4_K_XL 128K`), not the lower-case profile id.

### Deleting

The trash button asks once more before it deletes anything: the row changes to
`Delete preset <name>?` or `Delete profile <id>?` with **Cancel** and **Delete**.
The trash is disabled for the profile that is running; stop it first.

- A launch preset is deleted with `strata launch --delete-preset <slug>`, and its
  saved profile file is removed as well, so it leaves the list.
- Any other profile (for example `app-1`) only has its profile file removed,
  because `strata profile` has no delete subcommand.

Model files and tuning results are never deleted.

## Requirements

- Noctalia plugin API 43 or newer.
- The `strata` command line tool. The plugin looks for `~/.local/bin/strata`
  first, then `strata` on `PATH`.
- A Strata server for the dashboard. With nothing running, the panel shows the
  stopped state and the profile list; that is not an error.

## Settings

| Setting | Default | Effect |
| --- | --- | --- |
| Default profile | Empty | Profile preselected in the panel, and the one the `toggle` IPC event starts when nothing runs |
| Hide model name | Off | Bar shows the icon only; the icon color still shows the state |
| Refresh interval (seconds) | 5 | How often `strata status` is polled. Range 2 to 60. |

## IPC

Send events to the service entry:

```sh
noctalia msg plugin nakedlittlezombie/strata:engine all refresh
noctalia msg plugin nakedlittlezombie/strata:engine all toggle
noctalia msg plugin nakedlittlezombie/strata:engine all start <profile-id>
noctalia msg plugin nakedlittlezombie/strata:engine all stop <profile-id>
noctalia msg plugin nakedlittlezombie/strata:engine all cancel <profile-id>
```

- `refresh` polls the status and the profile list once.
- `toggle` stops the running profile, or starts the default profile when nothing
  runs.
- `start` and `stop` take a profile id from `strata profile list`.
- `cancel` stops a profile whose model is still loading. It is accepted while a
  start is in flight, which the other events are not.

## Notes

- **Processes:** the service runs `strata status --json` every refresh interval
  and `strata profile list --output json` once a minute. A start or stop runs
  `strata runtime start|stop`, and a preset delete runs
  `strata launch --delete-preset`.
- **No background actions:** the plugin never starts or stops an instance on its
  own. Only a click or an IPC event does that. Disabling the plugin leaves a
  running server alone.
- **Files read:** `~/.config/strata/profiles` for the profile list and
  `~/.config/strata/launch-presets` for the preset display names.
- **Files written or removed:** a delete removes
  `~/.config/strata/profiles/<id>.json` and, for a launch preset, the preset file
  it was made from. Nothing else is written.
- **Network:** none. The plugin only talks to the Strata CLI on this machine.
- **Bar icon:** drawn from `assets/strata.png` at 16 px, with the theme color for
  the state on the fallback glyph.
- **Theme:** headings, chips, buttons and bars use the palette roles `primary`,
  `on_surface` and `on_surface_variant`, so a palette change recolors the panel
  without a plugin update. The title mark is drawn from three rounded boxes in the
  accent color, not from a glyph, so it keeps its shape at any palette.
- **Buttons:** every button in the panel uses the same default style. Start, Stop,
  Cancel, delete and the icon buttons share one look; no action is styled as a
  separate danger button.

## License

The plugin is released under the MIT License.

Third-party software: this plugin controls [Strata](https://github.com/Niko1221/Strata),
which is licensed under the MIT License. Strata is a separate program that the
plugin starts as a process; no Strata code is copied into this plugin.
