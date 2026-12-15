# NetBird

Shows the state of the [NetBird](https://netbird.io) VPN in the bar with NetBird's own logo and lets you manage the
client without a terminal: connect and disconnect, browse peers, pick an exit node, select networks, change client
settings and switch profiles, from a panel, a Control Center tile or the launcher.

## Plugin

| Field | Value |
| --- | --- |
| ID | `tensae8/netbird` |
| Entries | Bar widget: `status`; panel: `manager`; service: `service`; shortcut: `toggle`; launcher provider: `nb` |
| Launcher Prefix | `/nb` |

## Requirements

- `netbird`: the NetBird client on `PATH`, with its daemon running (`netbird service install` / your distribution's
  service). The machine must already be registered, or able to log in through `netbird up`.
- `xdg-open`: opens the NetBird dashboard and the SSO login page.
- `ping`: used by the peer "Ping" action.
- A terminal emulator for "Ping" and "SSH": the `terminal` setting, otherwise Noctalia's own terminal launcher (which honours `$TERMINAL`).

## Usage

### Bar widget

Add **NetBird** (`tensae8/netbird:status`) to a bar in Settings → Bar. The logo changes with the daemon state:

| State | Icon |
| --- | --- |
| Connected | logo with a green check, plus `connected/total` peers and a globe while an exit node is in use |
| Connecting | logo with a spinner badge |
| Disconnected | plain logo |
| Login required | plain logo with a red lock next to it (`NeedsLogin`, `LoginFailed`, `SessionExpired`) |
| Unavailable | logo with an error badge (`netbird` failed, e.g. the daemon is not running) |

Left click opens the panel, right click connects or disconnects (the `left_click` setting swaps them). The tooltip
shows the IP, the name, the peers, the exit node and any connection problem.

### Panel

Open it from the widget or bind this command to a key:

```sh
noctalia msg panel-toggle tensae8/netbird:manager
```

The header shows the device, its state and an on/off switch for the VPN. Four tabs:

- **Status**: this device (name, IPv4/IPv6 with copy buttons, profile), the connection (peers, exit node,
  management/signal servers, relays), the client (interface, SSH server, version, available update) and recent
  warnings. Buttons to extend the SSO session (`netbird login --extend`) and open the dashboard.
- **Peers**: one row per peer with a status dot, connection type (P2P / relayed) and latency. Click a peer to expand
  its IPs, traffic, relay and routes, with Ping, SSH, Copy IP and Copy name buttons. Right click a peer for the same
  actions in a context menu. The filter accepts several words and `!word` to exclude, e.g. `p2p !idle`.
- **Networks**: exit nodes (networks with a default route) and other networks from `netbird networks`. "Use" selects
  an exit node and drops the previous one, "Clear exit node" removes it, and each other network has an on/off switch.
  "Select all" turns on the remaining ordinary networks and never touches exit nodes.
- **Settings**: switches for the client options (block inbound connections, NetBird DNS, accept routes, act as router,
  block LAN access, SSH server, IPv6, Rosenpass, connect automatically) and the profile list. The NetBird CLI only
  applies these options when it connects, so a change runs `netbird down && netbird up --<flag>=<value>`: it needs an
  active connection and drops the VPN for a few seconds.

### Control Center tile

Add **NetBird** (`tensae8/netbird:toggle`) from Settings → Control Center shortcuts. The tile is lit while NetBird is
connected or connecting; click connects or disconnects (or starts the login when one is required), right click opens
the panel. Its label is "NetBird", or the state when something needs attention ("Login required", "Unavailable").

### Launcher

Type `/nb` in the launcher:

- `/nb` lists status, connect, disconnect, open panel, dashboard and refresh.
- `/nb peers [text]` (or `/nb p`) searches peers; activating one shows Ping, SSH, Copy IP and Copy name.
- `/nb exit [text]` (or `/nb networks`) lists exit nodes and networks; activating an exit node selects it, activating a
  network toggles it.
- `/nb profiles` switches profiles.
- Any other text, e.g. `/nb laptop`, searches peers and the commands above.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `refresh_interval` | `int` | `5` | Seconds between status reads (2–120). Networks, client config and profiles are read every 30 s and after each action. |
| `notify_on_change` | `bool` | `true` | Notify when the VPN connects, disconnects or needs a login. |
| `notify_on_peer_change` | `bool` | `true` | Notify when a peer goes from connected to not connected or back. Peers with lazy connections that stay in "Connecting" do not count. |
| `left_click` | `select` | `panel` | What a left click on the widget does (`panel` or `toggle`); right click does the other one. |
| `netbird_bin` | `string` | `netbird` | Advanced. Name or path of the NetBird CLI. |
| `admin_url` | `string` | empty | Advanced. Dashboard URL. Empty: `https://app.netbird.io` for NetBird Cloud, otherwise the management server's host. |
| `ssh_user` | `string` | empty | Advanced. User for `netbird ssh`; empty uses the CLI default. |
| `terminal` | `string` | empty | Advanced. Terminal for Ping and SSH, started as `<terminal> -e <command>`. Empty: Noctalia's launcher (`$TERMINAL`, then its list). |

Bar widget settings (per widget instance):

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `show_peers` | `bool` | `true` | Show `connected/total` peers next to the logo while connected. |
| `hide_when_healthy` | `bool` | `false` | Hide the widget while the VPN is connected; it comes back when it is down or needs attention. |
| `flag_problem` | `bool` | `false` | Show a red dot while the VPN is neither connected nor connecting. |

## IPC

The service accepts these events:

```sh
noctalia msg plugin tensae8/netbird:service all refresh
noctalia msg plugin tensae8/netbird:service all up
noctalia msg plugin tensae8/netbird:service all down
noctalia msg plugin tensae8/netbird:service all toggle
noctalia msg plugin tensae8/netbird:service all clear-exit
noctalia msg plugin tensae8/netbird:service all exit "Exit Node (VPS)"
```

`exit` takes the network id shown in the Networks tab (the `ID` of `netbird networks list`).

## Notes

- Processes: the service runs `netbird status --json` every `refresh_interval` seconds, and `netbird networks list`,
  `netbird debug config` and `netbird profile list` every 30 seconds and after each action. Actions run `netbird up`,
  `down`, `login --extend`, `networks select/deselect`, `profile select`, `ssh`, `ping`, `xdg-open` and the terminal.
- `netbird debug config` also prints the WireGuard pre-shared key; the plugin only reads the boolean options out of it
  and keeps nothing else.
- No network calls of its own and no files written: everything goes through the NetBird CLI, and the only shared state
  is Noctalia's in-memory plugin state.
- `netbird up` waits while the SSO page is open in the browser; disconnecting stays possible meanwhile. Commands that
  may wait for a sign-in (`up`, `login --extend`, option changes, profile switches) run through `noctalia.runStream`,
  which has no time limit, because `runAsync` stops at 60 seconds and killing `netbird up` cancels the sign-in. If
  Noctalia drops the line that reports the exit code, the service sees on its next polls that the command is gone
  (`noctalia.processMatches`), releases the controls and refreshes the status instead of staying busy. Results of the
  short commands (`runAsync`) can be lost the same way when Noctalia's event queue is full: each one has a deadline
  (its timeout plus 5 seconds), after which polling and the controls carry on as if it had come back empty.
- A network whose id is literally `all` cannot be selected or deselected from the plugin: the NetBird CLI reads a lone
  `all` argument as "every network" (and resets the exit nodes), so the plugin refuses it and says why.
- Network ids, profile names, hosts and SSH users that start with `-` are refused, because `netbird` and `ping` would
  read them as options.
- Not offered on purpose: deregistering the peer, debug bundles and `netbird expose`.
- The icons in `assets/` are NetBird's tray icons under the BSD 3-Clause license (see `assets/LICENSE`); NetBird and its
  logo are trademarks of their owners. The rest of the plugin is MIT.
