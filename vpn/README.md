# VPN

A native Noctalia VPN control panel for Xray TUN and Hysteria2 subscriptions. It imports VLESS, VMess, Trojan, Shadowsocks, and Hysteria2 servers from plain links, base64 subscriptions, or Clash/Mihomo YAML `proxies:` lists, lets you pick servers from the bar widget, checks latency, and manages the tunnel with user-level systemd services.

## Plugin

| Field | Value |
| --- | --- |
| ID | `raijinnn666xd/vpn` |
| Entries | Bar widget: `bar`; panel: `panel`; service: `service` |

## Requirements

The plugin shells out to the following external commands, declared in `plugin.toml`:

- `python3` — runs the subscription, configuration, and service helper in `bin/raijin-vpn.py`.
- `curl` — downloads the subscription and probes HTTPS endpoints through the proxy.
- `systemctl` — starts and stops the user services `raijin-vpn.service` and `raijin-vpn-hysteria.service`.
- `ip` — checks whether the `xray0` TUN interface exists.
- `resolvectl` — switches systemd-resolved DNS to the TUN interface for Xray protocols.
- `journalctl` — reads the last service log lines when a tunnel fails to start.
- `xray` — Xray-core 26.x or newer with TUN inbound support (`RAIJIN_VPN_XRAY` can point to a custom binary path).
- `hysteria` — Hysteria 2.x for Hysteria2 subscriptions (`RAIJIN_VPN_HYSTERIA` can point to a custom binary path).

Additional system requirements:

- Linux with TUN support and a working systemd user manager.
- Both `xray` and `hysteria` binaries must be executable by the desktop user and have `CAP_NET_ADMIN` so the user services can create the TUN interface. Run `sudo ./scripts/setup-privileges.sh` once explicitly; the script uses `setcap` and installs a polkit rule for the invoking user so `resolvectl` does not prompt for a password. The plugin never runs this script automatically.
- Install Xray and Hysteria using your distribution packages, AUR, or official release archives and put them on `PATH`, or pass `RAIJIN_VPN_XRAY` / `RAIJIN_VPN_HYSTERIA`.

## Usage

1. Enable **VPN** in **Settings → Plugins**.
2. Add the bar widget **VPN** (`raijinnn666xd/vpn:bar`) to a bar.
3. Left-click the widget to open the server panel. Right-click toggles the currently selected server.
4. Open the gear in the panel to paste a subscription URL. The list accepts base64-encoded subscriptions, plain links using `vless://`, `vmess://`, `trojan://`, `ss://`, `hysteria2://`, and `hy2://`, and Clash/Mihomo YAML subscriptions with a `proxies:` list.
5. Select a server while the VPN is disconnected, or click **Connect VPN** to connect. Use the activity button to ping servers and the refresh button to update the subscription.

The panel can also be toggled from IPC:

```sh
noctalia msg panel-toggle raijinnn666xd/vpn:panel
```

Supported transports and features:

- VLESS: XHTTP, WebSocket, gRPC, HTTPUpgrade, TCP, legacy HTTP mapped to XHTTP stream-one, TLS, and REALITY.
- VMess: WebSocket, gRPC, HTTPUpgrade, XHTTP, and TCP (including HTTP header obfuscation) with TLS.
- Trojan: TCP, WebSocket, gRPC, HTTPUpgrade, XHTTP with TLS.
- Shadowsocks: SIP002 and legacy links, including `2022-blake3-*` methods.
- Hysteria2: salamander and gecko obfuscation, port hopping with automatic fallback to the advertised port, and configurable QUIC keepalive.
- Optional TLS fragmentation for networks where it happens to help.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `language` | `select` | `ru` | Interface and server display language: `ru`, `en`, `zh-Hans`, `tr`, `ar`, `vi`, `uk-UA`, or `be`. |
| `port_hopping` | `bool` | `false` | Use the `mport` range from the Hysteria2 subscription with a 30-second hop interval. Falls back to the normal port when a node does not forward the range. |
| `keepalive` | `int` | `10` | Hysteria2 QUIC keepalive interval in seconds (2–60). |
| `auto_connect` | `bool` | `false` | Connect the selected server automatically when the shell starts. |
| `hide_label` | `bool` | `false` | Show only the shield icon in the bar and hide the `VPN` label. |
| `tls_fragment` | `bool` | `false` | Split TLS/REALITY handshakes into smaller packets. This is an optional experimental aid, not a guaranteed workaround. |

## Notes

- **Network access:** the helper downloads the subscription URL with `curl`; resolves subscription hosts and passes DNS through Xray; requests `https://www.google.com/generate_204` through each server's local SOCKS proxy during a ping test. No telemetry is sent.
- **Files written:** `~/.config/raijin-vpn/config.json` (mode `0600`, contains the subscription URL and active server), `~/.local/state/raijin-vpn/state.json`, `servers.json`, `pings.json`, `subscription.json` (mode `0600`, cached subscription links), and runtime configs under `~/.local/state/raijin-vpn/runtime/`. User systemd unit files `raijin-vpn.service` and `raijin-vpn-hysteria.service` are generated or refreshed under `~/.config/systemd/user/` before a connection starts.
- **Processes:** the plugin calls `python3 bin/raijin-vpn.py`; the helper starts `xray` and `hysteria` through `systemctl --user`, and runs temporary `xray`/`hysteria` processes during ping tests. All temporary files are removed after ping tests.
- **Privileges:** Xray and Hysteria need `CAP_NET_ADMIN`; no root daemon is used. The optional `scripts/setup-privileges.sh` must be run explicitly by the user.
- **Ping measurement:** one temporary local proxy per server handles up to four keep-alive requests on the same connection, each with a 3-second per-request timeout so a stalled handshake is retried immediately; the first successful request warms up the tunnel and target connection, and the displayed latency is the best of the warmed `GET generate_204` requests, not a raw ICMP ping. A server whose proxy does not answer stays as an em dash; no sibling or ICMP value is substituted.
- **Subscription privacy:** the subscription URL is stored locally with `0600` permissions and is not logged by the plugin.
- **Scope:** Supported protocols and transports are listed above; TUIC, WireGuard, SSR, and KCP/QUIC transports are not imported. Shadowsocks plugin binaries are not bundled and depend on Xray support. Clash/Mihomo support reads common `proxies:` lists; proxy groups, rules, anchors, and external `proxy-providers` are not imported. Unsupported proxy types and subscription formats are ignored. File-based subscription import is intentionally not included in this release; use a subscription URL that can be refreshed.

## Donations

Bitcoin: `bc1qlaac8waddv53yfva25hg4qnjvv0l0cd0swnkg6`
