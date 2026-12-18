# Resource Monitor

Resource Monitor shows **live CPU, memory, GPU, network and disk activity** with **up to 24 hours of history**. Select a spike to see which apps, processes and CPU threads were busiest at that moment.

- **Apps** · Search by name, PID or process role. Rank apps at a point in time or by their average over the selected range.
- **GPUs** · Track each GPU’s load, VRAM usage and video encoder and decoder activity.
- **Disk and network** · Compare drive totals for the selected range and since boot, inspect individual interfaces and rank apps by bytes transferred.
- **Bottlenecks** · Inspect CPU threads, drive latency and time spent waiting for CPU, memory or I/O.
- **Reports** · Copy a JSON summary or export the full history for analysis by an AI agent.

![Resource Monitor open from the Noctalia bar, showing a CPU spike and the busiest apps with simulated readings](resource-monitor-360fb834.png)

## Requirements

- **Noctalia** with plugin API 52 or later.
- **Go 1.22+** with `go` on Noctalia’s `PATH`. The plugin builds the sampler offline and caches it locally.
- **Linux** with `/proc`, `/sys` and a private, writable `$XDG_RUNTIME_DIR`.

### Optional tools

Newly installed tools are detected automatically.

- `nvtop` with JSON loop mode supplies GPU readings.
- `ss` estimates per-app traffic from visible TCP connections.
- `udevadm` supplies drive names and filesystem labels.
- `docker` groups network traffic by local container.

## Usage

The sampler starts automatically. Either entry opens the same panel.

| Entry | Where to add it |
| --- | --- |
| Bar widget | Settings → Bar → Bar Widgets |
| Resources shortcut | Settings → Control Center → Home → Home Shortcuts |

### Reading the graphs

The panel shows how much history is available when it covers less than the selected range. Zooming into older data expands the selection to whole summaries. System graphs retain peaks. App graphs show averages where individual peaks are unavailable.

Transfer totals estimate bytes over recorded intervals and exclude gaps.

- **Disk** · Process totals cover all drives. Per-drive activity uses Linux cgroup v2 estimates. A group can include several apps.
- **Network** · Total traffic combines physical interfaces, or all non-loopback interfaces when none are physical. Per-app TCP estimates cover all interfaces. Averages exclude intervals when monitoring was unavailable.

## Overhead

Measured with v0.14.0 at 2-second intervals on a Ryzen 7 5700X3D with about 690 processes.

| Configuration | Average CPU | Average RAM |
| --- | ---: | ---: |
| Sampler alone | 0.11% | 21.1 MiB |
| With GPU and per-app TCP monitoring | 0.37% | 53.9 MiB |
| Sampler with proportional memory only | 0.82% | 19.5 MiB |

Each test ran for one minute in the background and one minute streaming a graph. CPU covers all 16 threads. Measurements include `nvtop` when enabled and exclude compilation and Noctalia rendering.

- **Memory** · The sampler budgets **128 MiB** of RAM for history. Total memory use can be higher. Older readings may expire early.
- **History** · The sampler groups readings by minute after one hour and by five-minute interval after six hours. Restarting it clears history.
- **Storage** · Builds use temporary files and a cached executable. History stays in RAM unless you export it.

Resource Monitor sends no telemetry.

## Settings

| Setting | Default | What it controls |
| --- | --- | --- |
| `interval` | 2 seconds | Sample every 1–10 seconds. Longer intervals reduce CPU use but can miss spikes. |
| `pss` | Off | Divide shared memory among processes when permitted. Fall back to resident memory (RSS) for other processes. |
| `gpu` | On | Monitor all GPUs. Polling can keep a discrete GPU awake. |
| `gpu_on_battery` | Off | Continue GPU polling on battery. |
| `tcp` | On | Estimate per-app network traffic. |
| `docker` | Off | Group containers sharing a network namespace and label Docker links when the bridge identifies them. Requires access to `/var/run/docker.sock`. |

## Commands

**Toggle the panel**

```sh
noctalia msg panel-toggle ei-man/resource-monitor:panel
```

**Reports and exports** · Run these from the plugin directory.

```sh
go run . report --since 15m
go run . export
```

The first command prints a 15-minute JSON report. The second saves all retained history to a private `.json.gz` file in Downloads, regardless of panel filters. Add `--output ./history.json.gz` to choose a new file.

## Plugin

| Component | ID |
| --- | --- |
| Plugin | `ei-man/resource-monitor` |
| Bar widget | `bar` |
| Panel | `panel` |
| Control Center shortcut | `resources` |
| Background service | `sampler` |
