# dGPU Monitor

Monitor a hybrid laptop discrete GPU's runtime power state (`D3cold` / `D0`)
without waking it. Background polling reads only sysfs power-state files;
telemetry and active-process inspection run strictly while the panel is open and
the GPU is already active.

## Plugin

| Field | Value |
| --- | --- |
| ID | `ineron/dgpu-monitor` |
| Entries | Bar widget: `widget`; panel: `panel`; service: `service` |

## Requirements

- Linux with sysfs PCI power management (`/sys/bus/pci/devices/*/power/runtime_status` and `power_state`).
- Optional runtime tools (invoked only while the panel is open and the dGPU is `active`):
  - `nvidia-smi` for proprietary `nvidia` temperature, power draw, VRAM, utilization, GPU name, and active GPU processes (`-q -d PIDS`).
  - `fuser` (falling back to `lsof` on error or timeout) to detect processes holding `/dev/dri/renderD*`, `/dev/dri/card*`, or `/dev/nvidia*` device nodes (`/dev/nvidiactl` is checked only on single-NVIDIA systems or when `Device Minor` is unavailable).
  - `lspci` (optional) for resolving readable model names on non-NVIDIA GPUs or when `/proc/driver/nvidia/gpus/<pci>/information` and `nvidia-smi` do not provide one.
- `amdgpu` reads `hwmon` and sysfs metrics directly; `nouveau`, `i915`, and `xe` read `hwmon` temperature/power when available. Cards bound to `vfio-pci` or `pci-stub` are recognized as VM passthrough and left untouched.

## Usage

Add the `widget` entry to your bar. The indicator shows:
- `D3` (muted) when the dGPU is suspended, or `…` while `suspending` / `resuming`.
- `D0` or the active duration (accented, turning red after the on-battery alert delay) when active.
- Disabled states matching the panel badge: `iGPU` (`no_gpu`), `1 GPU` (`single_gpu`), `VFIO` (`passthrough`), `—` (`no_driver`), or `!` with an alert icon (`invalid_pci` / `pci_not_found` / `not_display_pci`).

Click the bar widget, or toggle the panel via IPC:

```sh
noctalia msg panel-toggle ineron/dgpu-monitor:panel
```

While the panel is open and the GPU is active, it displays live metrics
(temperature, power draw, VRAM, utilization), an idle-pause banner with elapsed
time since the last reading, the active process list sorted by VRAM usage, a
warning banner when active past the battery threshold, and a manual refresh
button. Clicking Refresh when disabled triggers a PCI rescan.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `pollIntervalMs` | `int` | `3000` | Background sysfs polling interval in milliseconds (`1000`–`30000`). |
| `panelPollIntervalMs` | `int` | `2000` | Metrics and process refresh interval in milliseconds while the panel is open and the dGPU is active (`1000`–`10000`). |
| `batteryAlertMinutes` | `int` | `5` | Minutes the dGPU may stay active on battery before sending one notification per active episode (`0`–`60`, `0` disables). |
| `pciAddress` | `string` | `""` | Optional manual PCI address (for example `0000:01:00.0`). Leave empty for automatic detection across display classes `0x030000`, `0x030200`, and `0x038000`. |
| `showTextInBar` | `bool` | `true` | Show short status text (`D3`, `D0`, or active duration) next to the bar icon. |

## Notes

- **Zero-wakeup design:** the background service reads only `power/runtime_status`, `power_state`, `uevent` (for hot driver-change detection every 30s), and `/sys/class/power_supply/*` (fast-path: checks `Mains` `online == "1"` first and returns AC immediately without touching ACPI EC `Battery/status`; falls back to `Battery` status with `scope != "Device"` / `BAT*` only when no `Mains` supply is online or none exists, treating `Unknown` as battery when `Mains` exists and is offline). It spawns zero subprocesses and never opens `hwmon` attributes while the panel is closed or the GPU is suspended.
- **Multi-GPU auto-detection:** excludes integrated Intel (`00:02.x`) when a discrete GPU is present, allows discrete NVIDIA/AMD GPUs even in PEG-boot (`boot_vga == 1`) when an iGPU is detected, and falls back to the highest-scoring non-Intel-iGPU card.
- **TOCTOU protection:** `inspect.luau` re-checks `runtime_status` and `power_state` from sysfs after `fuser`/`lsof` completes and before calling `lspci`.
- **Atomic state:** `service.luau` publishes two atomic tables (`snapshot` and `inspectData`) to `noctalia.state`, emitting `snapshot` only when a field actually changes.
- **Idle sensor pause:** while the panel is open on an active dGPU (when `runtime_status ~= "unsupported"`), sensor polling pauses only when `fuser`/`lsof` succeeds (`driOk == true`) and either zero processes hold the device nodes with no active compute/VRAM usage (above the `200 MiB` threshold on NVIDIA and `amdgpu`) and no non-zero GPU utilization, or utilization is explicitly `0`, no compute/VRAM apps are active above `200 MiB`, and both the PID signature and VRAM total are unchanged for 3 ticks.
- **No shell execution:** external tools (`nvidia-smi`, `fuser`, `lsof`, `lspci`) are invoked directly with explicit argv tables via `noctalia.runAsync`.
- **No disk writes:** the plugin does not write files or store persistent state. The resolved GPU name is cached in memory across `D3cold` transitions.
- **Disabled diagnostics:** single-GPU systems, VM passthrough, missing drivers, invalid manual PCI addresses, missing sysfs devices, and non-display PCI devices each display a dedicated explanation in the panel.
- **Localized units:** durations use localized `units.h`, `units.m`, and `units.s` strings.
