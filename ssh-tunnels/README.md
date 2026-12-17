# SSH Tunnels

Open local TCP forwards from Control Center. Save a profile once, then connect when you need it. Nothing connects on login, on save or after a drop.

## Plugin

| Field | Value |
| --- | --- |
| ID | `rez1ce/ssh-tunnels` |
| Entries | Shortcut: `ssh`; panel: `panel` |

## Requirements

Linux with a graphical systemd user session, a desktop notification service and access to `/proc` for your own processes. Install OpenSSH `ssh`, `python3` (3.10 or later), `systemd-run`, `systemctl` and `notify-send` in `/usr/bin`. No Python packages or external dialog tools are needed. The SSH server must allow local TCP forwarding.

## Usage

Add **SSH Tunnels** (`rez1ce/ssh-tunnels:ssh`) to the Home shortcuts in **Settings → Control Center**, or open the panel directly:

```sh
noctalia msg panel-toggle rez1ce/ssh-tunnels:panel
```

1. Click **Add**. Use an SSH alias, a hostname with an optional port (`dev:2222`) or a bracketed IPv6 address (`[::1]:22`). Leave user and key blank for OpenSSH defaults and `~/.ssh/config`. Enter a filename relative to `~/.ssh` or an absolute path, never key contents.
2. Enter ports separated by commas. `5432, 8080:80` forwards local 5432 to server port 5432 and local 8080 to server port 80. Both ends use `127.0.0.1`. Click **Save**.
3. Click **Connect** and keep the panel open for authentication. Check the server fingerprint before trusting a new key. Enter the password or key passphrase when asked. An unencrypted key needs no passphrase. Closing a visible prompt cancels it; unanswered prompts expire after 90 seconds.
4. **Connected** means the SSH session and listeners are up, not that the remote application is healthy. Unexpected drops trigger a desktop notification after SSH detects the failure. Click **Disconnect** before editing or deleting a profile.

## Notes

- Profiles (host, ports, username, key path) live in `profiles.json` with mode 0600 in the plugin data directory. Host and port information can appear in notifications. SSH diagnostics may appear in the user journal.
- The plugin runs a local Python worker in a transient user service for each connection. Its `askpass` helper publishes prompt metadata in a private runtime directory. The panel sends answers through a short-lived anonymous pipe via `/proc`, not through command arguments, environment variables or regular files. The plugin does not store passwords or use the agent for direct login.
- Only use trusted SSH configuration. On manual connect, `ssh -G` checks effective settings before SSH starts. `Match exec` can therefore run twice. OpenSSH can run a configured `ProxyCommand`, contact jump hosts and update `known_hosts`. Strict checking stays strict; permissive settings are raised to confirmation. Configured forwards are cleared before the requested ports are added over a private control socket.
- Closing the panel after authentication does not stop a tunnel. **Disconnect before disabling or uninstalling the plugin.** To list its units, run `systemctl --user list-units 'noctalia-tunnel-*.service'`.
