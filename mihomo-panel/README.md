# Mihomo Panel

A quick remote for a [mihomo](https://github.com/MetaCubeX/mihomo) (Clash Meta) core: switch the mode, pick a node with
search, test latency, and see live traffic and the busiest apps.

## Plugin

| Field   | Value                                                  |
| ------- | ------------------------------------------------------ |
| ID      | `nonplayt/mihomo-panel`                                |
| Entries | Bar widget: `widget`; panel: `panel`; service: `service` |

## Requirements

- Noctalia with plugin API 61 (v5.8.0) or newer
- A mihomo core with `external-controller` enabled
- `xdg-open`, only for the Dashboard button

## Usage

```sh
noctalia msg plugins enable nonplayt/mihomo-panel
noctalia msg panel-toggle nonplayt/mihomo-panel:panel
```

Add the widget from the bar editor and set the host, port and secret in the plugin settings.
Opening the panel tests groups whose last latency result is over 10 minutes old. Pinned groups and groups with more
than 100 nodes are skipped; the setting *Test latency on open* turns this off.

Click an app under *Busiest right now* to see each connection's rule, route and address, or to close it. Click the
section title for all connections.

Application names need mihomo's process detection (`find-process-mode`); otherwise the host is shown.

| Key         | Action                                   |
| ----------- | ---------------------------------------- |
| Up / Down   | Move through groups or nodes             |
| Enter       | Open the group / choose the node         |
| Ctrl+T      | Test the open group, or all of them      |
| Alt+Left    | Back to the groups                       |

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `host` | `string` | `127.0.0.1` | Address of the mihomo external controller. |
| `port` | `string` | `9090` | Port of the external controller. |
| `secret` | `string` | empty | The `secret` from the mihomo config, if there is one. |
| `use_https` | `bool` | `false` | Connect to the controller over HTTPS. |
| `allow_insecure_tls` | `bool` | `false` | Skip certificate checks. Only for a self-signed controller you trust. |
| `test_url` | `string` | `https://www.gstatic.com/generate_204` | Latency test URL for groups without one of their own. |
| `auto_test` | `bool` | `true` | Test outdated groups when the panel opens. |
| `dashboard_url` | `string` | `https://metacubex.github.io/metacubexd/` | Address opened by the Dashboard button. |
| `label_content` | `select` | `download` | Widget label: `none`, `download`, `traffic`, `node` or `latency`. The last two describe the first group. |

On a vertical bar the label is shortened to fit: `↓2.3K`, `248 ms` on two lines, or the flag (else the first four
characters) of the node. The tooltip has the full values.

## IPC

```sh
noctalia msg plugin nonplayt/mihomo-panel:service all refresh
noctalia msg plugin nonplayt/mihomo-panel:service all cmd '{"op":"mode","mode":"global"}'
```

## Notes

- Network: only the configured controller. `/traffic` is streamed all the time; `/memory` and `/connections` are used
  only while the panel is open.
- Files: sort order and favourites go to `prefs.json` in the plugin data directory.
- Processes: `xdg-open` with the dashboard address.

## Testing

`lua5.4 tests/run.lua` runs the entries against a fake Noctalia API and a fake controller.
`noctalia plugins lint .` checks the manifest.

## Credits

The bar logo is traced from the logo of the [mihomo](https://github.com/MetaCubeX/mihomo) project.
