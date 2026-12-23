# Active VPNs

Shows all active NetworkManager VPN and WireGuard connections in the bar, matching the style of the built-in network widget (shield icon + optional label, truncated to 3 characters on vertical bars). Left-clicking opens the Control Center Network tab.

## Plugin

| Field | Value |
| --- | --- |
| ID | `banderlog/active-vpns` |
| Entries | Bar widget: `active-vpns` |

## Requirements

| Command | Needed | Purpose |
| --- | --- | --- |
| `nmcli` | Required | Lists active VPN/WireGuard connections and monitors NetworkManager state changes. |

## Usage

1. Enable **Active VPNs** in **Settings → Plugins**.
2. Add the **Active VPNs** widget to your bar in **Settings → Bar** (or reference `banderlog/active-vpns:active-vpns` in `config.toml`).
3. Optional: hide the single VPN icon on the built-in `network` widget so it is not duplicated:

```toml
[widget.network]
vpn_status = "hidden"
```

Left-click the widget to open the Control Center Network tab (`panel-toggle control-center network`).

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `show_label` | `bool` | `true` | Show each VPN connection name next to its shield glyph. |
| `glyph` | `glyph` | `"shield-check"` | Bar glyph shown for each active VPN connection. |
| `hide_when_empty` | `bool` | `true` | Hide the widget capsule when no matching VPN connections are active. |
| `include_tun` | `bool` | `false` | Also show NetworkManager connections of type `tun` (e.g. Tailscale, sing-box, OpenVPN 3). |
| `exclude` | `string_list` | `[]` | Exact VPN connection names to hide from the bar. |
| `interval_ms` | `int` | `3000` | Fallback poll interval in milliseconds (500–60000) in addition to `nmcli monitor`. |

## Notes

- **Processes spawned:** `nmcli -t -f NAME,UUID,TYPE,STATE,DEVICE connection show --active` and `nmcli monitor`.
- **Network calls:** none.
- **Files written:** none.
