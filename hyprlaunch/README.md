# Hyprlaunch

Hyprlaunch is a Hyprland startup workflow orchestrator for Noctalia. It lets you organize desktop applications, shell scripts, delays, window readiness checks, notifications, and Hyprland dispatches into reusable workflows with a bar widget, launcher search, background runner, and visual pipeline editor.

## Plugin

| Field | Value |
| --- | --- |
| ID | `lehkost16/hyprlaunch` |
| Entries | Bar widget: `status`; panel: `manager`; launcher provider: `workflows`; service: `runner` |
| Launcher Prefix | `/wf` |

## Requirements

- Hyprland 0.56+ (Lua IPC) with `hyprctl` available on `PATH`.
- Optional: a terminal emulator (`ghostty`, `kitty`, `alacritty`, `wezterm`, `foot`, `konsole`, `gnome-terminal`, `kgx`, `ptyxis`, `xfce4-terminal`, `xterm`, or configured via `terminal_command` / `$TERMINAL`) when running steps with the Terminal option enabled. Steps without workspace placement use `noctalia.runInTerminal` by default; if no terminal emulator is available, the step reports an error instead of running headlessly.

## Usage

1. Enable `lehkost16/hyprlaunch` in Noctalia Settings under Plugins.
2. Add the `status` bar widget to your bar to see the active default workflow and live execution progress:
   - Left-click opens the `manager` panel.
   - Right-click runs the active default workflow, or cancels it if a run is already in progress.
3. Open the visual workflow manager panel directly via IPC or bind it to a Hyprland keybind:

```sh
noctalia msg panel-toggle lehkost16/hyprlaunch:manager
```

Inside the `manager` panel, you can create blank workflows or starter presets, capture your currently open Hyprland windows into a new workflow with the Snapshot button, add or reorder steps, edit per-step guard conditions (battery/AC power, process not running, time window), toggle failure policy (`Continue` or `Stop on Error`), test individual steps, and run health diagnostics.

4. Launch any workflow quickly from the Noctalia launcher using the `/wf` prefix, for example:

```text
/wf coding
```

Activating a matching workflow immediately runs it through the background `runner` service.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `config_path` | `string` | `""` | Optional override path for the workflow JSON file. When empty, workflows are stored at `config.json` inside Noctalia's per-plugin data directory (`noctalia.pluginDataDir()`). |
| `auto_run_on_startup` | `bool` | `false` | When enabled, automatically runs the active default workflow once when the `runner` service starts. |
| `show_osd` | `bool` | `true` | Show Noctalia OSD notifications when workflows start, finish, or are cancelled. |
| `terminal_command` | `string` | `""` | Custom terminal binary used for terminal steps. When empty, falls back to `$TERMINAL` and common Wayland terminals on `PATH`. |
| `show_label` | `bool` | `true` | Bar widget setting: display the active workflow name beside the icon on horizontal bars. |

## IPC

Trigger or cancel workflow runs from scripts or Hyprland keybinds via the `runner` service:

```sh
# Run a named workflow
noctalia msg plugin lehkost16/hyprlaunch:runner all run coding

# Run the active default workflow
noctalia msg plugin lehkost16/hyprlaunch:runner all run-default

# Cancel an in-progress workflow run
noctalia msg plugin lehkost16/hyprlaunch:runner all cancel
```

## Notes

- **Processes spawned:** Runs `hyprctl clients -j` to detect running windows and capture session snapshots; launches `.desktop` entries directly via `noctalia.runAsync` argument arrays or `hyprctl dispatch` with Hyprland 0.56+ Lua (`hl.dsp.*`) when workspace/silent placement is configured; uses `noctalia.runInTerminal` (or the configured terminal emulator with terminal-specific argument separators) for terminal steps; and runs `sh -c` for user-configured script steps and explicit custom commands.
- **Compositor events:** `wait_window` steps subscribe to Hyprland's native `openwindow` event stream through `noctalia.compositor.subscribe` for low-latency window detection.
- **Filesystem access:** Reads `.desktop` files from standard XDG application directories, reads `/sys/class/power_supply/BAT*/status` for battery guard checks, and reads/writes `config.json` inside Noctalia's per-plugin data directory (or the user-configured `config_path`) via atomic temp-file replacement.
- **Network access:** None. All operations are strictly local.
