# Net Mounts

Save SMB, SFTP/SSH and NFS connections once, then mount them with a click or when you log in. A mount that drops comes
back by itself, and if it can't, Net Mounts shows which step fails and what to do. Passwords live in your keyring.

![The panel: saved connections with open, SSH, unmount and mount at login](screenshots/list.webp)

## Plugin

| Field | Value |
| --- | --- |
| ID | `jgarza/netmounts` |
| Entries | Bar widget: `widget`; panel: `panel`; launcher provider: `launcher`; service: `service` |
| Launcher Prefix | `/mnt` |

## Requirements

- `mountsctl`, the helper that does the mounting. Its Rust source ships with this plugin in `helper/`; build it once as
  shown below.
- `gio` (package `glib2`) and `gvfs`. SMB also needs `gvfs-smb`, and NFS needs `gvfs-nfs`.
- `secret-tool` (package `libsecret`) and a running keyring, such as GNOME Keyring, KWallet or oo7, for saved passwords.
  SFTP with SSH keys, SMB guest access and NFS work without one.
- `ssh` (OpenSSH client) for SFTP connections and terminals.
- `xdg-open` (package `xdg-utils`) to open folders in your file manager.
- Optional: `sshfs` and `fusermount3` for mounts under `~/Mounts`; `systemctl` (systemd) for mounting at login;
  `notify-send` for the notification after login; `ip` and `ping` to find out why a server can't be reached; `fuser`
  to name what keeps a mount busy; `showmount` to browse NFS exports.

### Building the helper

You need Rust's `cargo` and a C compiler. While the helper is missing, the panel offers **Build in a terminal** and
**Copy command**. Both use this script:

```sh
sh ~/.local/state/noctalia/plugins/materialized/<source>/netmounts/helper/install.sh
```

It runs `cargo install --locked` on the bundled source, which downloads the Rust crates pinned in `Cargo.lock` and puts
`mountsctl` in `~/.cargo/bin`. The plugin looks for it on `PATH`, in `~/.cargo/bin` and in `~/.local/bin`, and never
downloads anything itself.

## Usage

Add `jgarza/netmounts:widget` to a bar section. It shows how many connections are mounted; click it to open the panel,
middle click to refresh. You can also open the panel with a command or a keybind:

```sh
noctalia msg panel-toggle jgarza/netmounts:panel
```

In the launcher, `/mnt` lists your connections, and `/mnt nas` finds the one called NAS. Choosing it mounts or unmounts
it. `/mnt ssh` lists the servers you can open a terminal on. Connections also show up in the normal search.

- **New** opens the form. **Test** tries the connection before you save it.
- **Browse…** and the folder button list the folders, SMB shares or NFS exports on a server, so you can add several at
  once.
- **SSH** opens a terminal on the server, in the connection's folder.
- **Set up key** logs in once with your password and copies this computer's SSH key to the server, so mounting no longer
  needs a password.
- **Why?** checks the way to the server step by step.
- **Mount at login** mounts the connection when you log in.

![Why? names the step that fails and how to fix it](screenshots/why.webp)

![Choosing folders on a server to add as connections](screenshots/browse.webp)

Keys in the panel: `n` new connection, `l` log, `r` refresh, `Ctrl+F` search, `q` or `Esc` close.

**SMB:** put the share name in **Share** (`media`), with an optional subfolder after it (`media/Movies`).

**NFS:** GVfs connects from an unprivileged port, so the export needs the `insecure` option in `/etc/exports`.

**New SSH servers:** Test, Browse and Set up key show the server's key fingerprint and ask before trusting it. If a
known server's key changes, Net Mounts refuses to connect.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `poll_interval` | `int` | `15` | Seconds between checks while the panel is closed, 5 to 300. |
| `auto_reconnect` | `bool` | `true` | Mount a connection again when it drops by itself. |
| `show_count` | `bool` | `true` | Widget: show the number of mounted connections. |
| `hide_when_empty` | `bool` | `false` | Widget: hide the icon until a connection is saved. |

## IPC

`nas` stands for a connection's id: its name in lowercase, with dashes.

```sh
noctalia msg plugin jgarza/netmounts:service all mount nas      # also: unmount, toggle, open, ssh
noctalia msg plugin jgarza/netmounts:service all mount_all      # also: unmount_all, refresh, show
noctalia msg panel-open jgarza/netmounts:panel log              # also: new, "edit nas", or text to search for
```

## Notes

- **Network:** it contacts only the servers you enter: to mount, test, browse, open a terminal or set up a key, and to
  see whether a server answers before reconnecting.
- **Passwords** are stored with `secret-tool`. The panel hands a typed password to `mountsctl` in a file only you can
  read, in `$XDG_RUNTIME_DIR` (kept in memory); `mountsctl` deletes it as it reads it. A password is never part of a
  command line.
- **Files:** connections in `~/.config/netmounts/connections.toml`, the log in `~/.local/state/netmounts/`, state in
  `$XDG_RUNTIME_DIR/netmounts/`, sshfs mounts in `~/Mounts/`, and, for mounting at login,
  `~/.config/systemd/user/jgarza-netmounts-autostart.service`.
- **SSH files:** trusting a server adds its key to `~/.ssh/known_hosts`. Set up key adds your public key to the
  server's `~/.ssh/authorized_keys`, and creates `~/.ssh/id_ed25519` without a passphrase if you have no key yet.
  Anyone who can use your account on this computer can then log in to that server too.
- **Several folders on one server** share one GVfs mount, so they are unmounted together. The panel asks first.
- **Ejecting in a file manager** looks like a lost connection, so it is mounted again. Unmount it in the panel instead.
- **Before you uninstall,** turn off Mount at login and delete your connections, which removes the login service and the
  passwords. `cargo uninstall mountsctl` removes the helper.
- The [project repository](https://github.com/jgarza9788/netmounts) has the integration tests and a version with a GTK
  window.
