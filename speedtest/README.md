# Speed Test

Native internet speed test plugin for Noctalia Shell featuring dual logarithmic
download/upload gauges, real-time directional animations, latency and jitter
measurements, and a persistent measurement history.

## Plugin

| Field | Value |
| --- | --- |
| ID | `archguima/speedtest` |
| Entries | Bar widget: `widget`; panel: `panel`; shortcut: `toggle`; service: `service` |

## Requirements

- `python3` available on `PATH`. Uses only the Python standard library
  (`http.client`, `ssl`, `json`, `threading`, `statistics`); no pip packages,
  proprietary CLIs, or elevated privileges are required.

## Usage

- **Bar widget (`widget`)**: Add **Speed Test** to your bar in Noctalia
  Settings. Left-click opens or closes the floating panel; middle-click starts
  or stops a test directly in the background. While a test is running, the gauge
  icon pulses and its tooltip displays live throughput.
- **Control Center shortcut (`toggle`)**: Add the **Speed Test** shortcut tile
  under **Settings → Control Center** to launch the panel and view live
  download/upload speeds at a glance.
- **Panel (`panel`)**: Press `Space` or `Enter` (or click **Start** / **Stop** /
  **Again**) to run or cancel a measurement. Click the gear button in the top
  right to switch between the live gauges and the scrollable measurement history
  table (with pinned averages and two-click clear confirmation).
- **Background service (`service`)**: Runs automatically while the plugin is
  enabled so measurements continue and save to history even if you close the
  panel.

Toggle the panel via IPC:

```sh
noctalia msg panel-toggle archguima/speedtest:panel
```

You can also pass an optional context string to open the panel directly in
history view or start a measurement immediately:

```sh
noctalia msg panel-toggle archguima/speedtest:panel history
noctalia msg panel-toggle archguima/speedtest:panel start
```

## Notes

- **Network access**: Measurements run over TLS 1.2+ against Cloudflare's public
  speed test endpoints on `https://speed.cloudflare.com` (`/meta` for edge PoP
  and ISP metadata, `/cdn-cgi/trace` for unloaded ping and jitter, `/__down` for
  download throughput, and `/__up` for upload throughput).
- **Files written**: Persists up to 100 completed measurements in `history.json`
  and tracks the active helper PID in `runner.pid` inside the plugin data
  directory (`noctalia.pluginDataDir()`). `runner.pid` is removed when a test
  finishes or is stopped.
- **Spawned processes**: The background service runs
  `python3 -u scripts/speedtest-runner.py` and streams newline-delimited JSON
  events. A 45-second inactivity watchdog and explicit user cancellation stop
  the helper cleanly via `kill -TERM`.
