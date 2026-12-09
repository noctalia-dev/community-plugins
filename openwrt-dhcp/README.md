# OpenWrt DHCP Monitor

OpenWrt DHCP Monitor watches the DHCPv4 lease file on an OpenWrt router over
SSH. The first time it sees a device join the network, it shows a desktop
notification and lights up a bar indicator. A panel lists the active leases and
lets you refresh the router or reset the known-device history.

## Plugin

| Field | Value |
| --- | --- |
| ID | `kallisti5/openwrt-dhcp` |
| Entries | Service: `monitor`; bar widget: `status`; panel: `devices` |

## Requirements

- **Noctalia** with plugin API 43 support (built and tested against Noctalia 5.4.1).
- **OpenSSH client** (`ssh`) on the machine running Noctalia.
- An OpenWrt router using dnsmasq for DHCPv4, with its lease file at
  `/tmp/dhcp.leases` (the `/var/dhcp.leases` fallback is also tried).
- SSH key authentication from your user to the router. The SSH user must be able
  to read the lease file, so the default `root` works without extra permissions.

Set up the key once and confirm the lease file is readable:

```sh
ssh-keygen -t ed25519 -f ~/.ssh/openwrt-dhcp
ssh-copy-id -i ~/.ssh/openwrt-dhcp.pub root@192.168.1.1
ssh -i ~/.ssh/openwrt-dhcp root@192.168.1.1 'cat /tmp/dhcp.leases'
```

The plugin uses `BatchMode=yes`, so it never prompts for a password or a host-key
confirmation. It does not override your SSH host-key policy: the router's key must
already be trusted, so connect once with `ssh` before enabling the plugin to verify
and pin it, or set your preferred policy (for example `StrictHostKeyChecking accept-new`)
in `~/.ssh/config`. The lease poll also disables agent, X11, and port forwarding plus
connection sharing; local SSH agent authentication still works normally.

## Usage

Install the plugin from this source and enable it:

```sh
noctalia msg plugins source add openwrtmon path ~/Code/openwrtmon
noctalia msg plugins enable kallisti5/openwrt-dhcp
```

Then add the `status` bar widget from **Settings → Bar → Widgets**, and enter your
router's hostname or IP address under **Settings → Plugins → OpenWrt DHCP Monitor**.
The first successful poll records every current lease as known without sending a
notification. After that, each MAC address the monitor has never seen produces one
notification.

Bar widget controls:

| Action | Behavior |
| --- | --- |
| Left click | Open or close the device panel. |
| Right click | Poll the router immediately. Opens the settings when no router is configured. |

The widget is muted until the router is configured, turns accent-colored with an
unread count when new devices arrive, and turns red when the last SSH poll failed.
Opening the panel clears the unread count.

Open the panel directly with:

```sh
noctalia msg panel-toggle kallisti5/openwrt-dhcp:devices
```

The panel shows the active DHCP leases with hostname, IP address and MAC address.
A device seen for the first time in the last ten minutes carries a `NEW` badge.
The search field filters by hostname, IP, or MAC. Clicking a device copies its IP
address and shows a short OSD confirmation. **Refresh** polls immediately, and
**Forget Known Devices** asks for a second click before clearing the history.
After a reset, the next poll records the current devices as known again without
notifying you.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `host` | `string` | empty | Router hostname or IP address. Empty disables monitoring. |
| `user` | `string` | `root` | SSH user. It must be able to read the lease file. |
| `port` | `int` | `22` | SSH port, from 1 to 65535. |
| `identity_file` | `file` | empty | Optional private key. Empty uses your SSH agent or `~/.ssh/config`. |
| `interval` | `int` | `60` | Seconds between polls, from 10 to 3600. |
| `notify_new` | `bool` | `true` | Show a notification for each previously unseen device. |
| `glyph` | `glyph` | `router` | Tabler glyph shown in the bar. |

## IPC

The service is a singleton, so its IPC target is always `all`:

```sh
noctalia msg plugin kallisti5/openwrt-dhcp:monitor all refresh
noctalia msg plugin kallisti5/openwrt-dhcp:monitor all mark-seen
noctalia msg plugin kallisti5/openwrt-dhcp:monitor all forget
```

- `refresh` polls the router now.
- `mark-seen` clears the unread badge without opening the panel.
- `forget` clears the known-device history; the next poll becomes a new silent
  baseline.

## Notes

Every poll runs one SSH command against the configured router and reads only the
DHCP lease file. No other network call is made, and nothing is sent to a cloud
service.

The known-device list is stored as JSON in Noctalia's per-plugin data directory,
keyed to the configured router host. It survives plugin updates and Noctalia
restarts. Changing the router host starts a fresh history for the new host.

Only DHCPv4 leases from dnsmasq are read; static addresses, DHCPv6 leases, and
devices that never request DHCP are not reported. A device is notified once per
MAC address, so renewing a lease or reconnecting later does not notify again. A
new IP address for a known MAC also does not notify.

The service logs its polls, baseline, and new-device detections to the Noctalia
log with an `openwrt-dhcp:` prefix.

## Thanks

If you enjoy this plugin, please consider donating! https://ko-fi.com/kallisti5
