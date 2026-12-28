# USB Manager

USB drives, SD cards and optical media in the bar: see what is plugged in and
mounted, open it, unlock encrypted volumes, and **remove a drive safely with one
click** — the plugin powers off a USB drive and ejects a card or a disc, so the
button always does what that hardware supports.

Drive state is read straight from the kernel and the udev database; no helper
process runs in the background.

## Plugin

| Field | Value |
| --- | --- |
| ID | `rylos/usb-manager` |
| Entries | Bar widget: `bar`; panel: `panel`; service: `service` |

## Requirements

| Dependency | Needed for |
| --- | --- |
| `udisks2` | Mount, unmount, unlock, lock and power off, through its `udisksctl` command. The udisks daemon also decides, through polkit, what your user may do without a password. |
| `gdbus` | Ejecting a card or a disc (`Drive.Eject` over the system bus, which `udisksctl` has no command for). It ships with `glib2`. |
| `xdg-open` | Opening a mounted folder when `file_manager` is empty (`xdg-utils`). |
| `find` | Optional: naming the processes that keep a busy drive in use (`findutils`, part of every base install). Without it the notification only says the drive is in use. |
| `journalctl` | Optional: telling a drive pulled while mounted from one a file manager unmounted and powered off between two scans (part of systemd). Without it, or when the journal cannot be read, the warning is shown in both cases. |

Nothing else is needed to show the drives: they come from sysfs, procfs and
`/run/udev/data`.

## Usage

Add the **USB Manager** widget (`bar`) to a bar in Settings. It shows a USB
glyph with the number of drives and hides itself while nothing is plugged in
(see `hide_when_empty`). The glyph is:

- lit (primary color) while a volume is mounted;
- tertiary while a drive is being written or prepared for removal;
- plain while drives are plugged in but nothing is mounted.

The tooltip lists each drive with its volumes and where they are mounted.

- **Left click** opens the panel.
- **Right click** safely removes every drive: all volumes are unmounted,
  encrypted ones are locked, then each drive is powered off or ejected. A
  notification says when they can be unplugged, or which one is still in use.

```sh
noctalia msg panel-toggle rylos/usb-manager:panel
```

The panel shows one card per drive: name, capacity, USB link speed (for
example `USB 3 · 5 Gbps`, read from the USB device in sysfs) and a **Remove
safely** button. Its tooltip says what it will do:

| Drive | Remove safely |
| --- | --- |
| USB drive, USB card reader | Unmounts everything, locks encrypted volumes, powers the drive off. |
| Optical drive, other drives with removable media | Unmounts everything, then ejects the medium. |
| SD card in a built-in reader, anything else | Unmounts everything; the card can then be pulled. |

Under each drive, one row per volume shows its label, filesystem, mount point
and a usage bar, with these actions:

- **Open** the folder in the file manager, **copy** the mount path;
- **Mount** / **Unmount**. When the kernel refuses a read-write mount, for
  example an NTFS volume that Windows left dirty, the volume is mounted
  read-only and a notification says so;
- for LUKS volumes, **Unlock**, which asks for the passphrase inline and mounts
  the volume, and **Lock**, which unmounts it and closes the container.

The header holds **Mount all**, **Remove all safely**, the plugin settings and
**Refresh**.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `notifications` | `bool` | `true` | Notify when a drive can be removed safely. Errors, and a drive unplugged while a volume was still mounted, are always shown. |
| `auto_mount` | `bool` | `false` | Mount the filesystems of a drive as soon as it is plugged in. Encrypted volumes still wait for their passphrase. |
| `open_after_mount` | `bool` | `false` | Open the folder in the file manager after mounting a volume. |
| `file_manager` | `string` | `""` | Command that opens a folder, which is passed as the last argument (e.g. `nautilus`). Empty uses `xdg-open`. Advanced. |
| `scan_interval` | `int` | `2` | Seconds between two reads of the kernel's device list (1–30). Advanced. |
| `hide_when_empty` | `bool` | `true` | Widget setting: hide the widget while no removable drive is plugged in. |
| `show_count` | `bool` | `true` | Widget setting: show the number of drives next to the glyph when there are two or more. |

## IPC

```sh
noctalia msg plugin rylos/usb-manager:service all <event> [device]
```

| Event | Device | Effect |
| --- | --- | --- |
| `refresh` | — | Rescan now. |
| `mount_all` | — | Mount every unmounted, unencrypted volume. |
| `remove_all` | — | Safely remove every drive (the widget's right click). |
| `mount` | volume, e.g. `sdc1` | Mount the volume. |
| `unmount` | volume | Unmount the volume. |
| `lock` | LUKS volume | Unmount and lock it. |
| `open` | volume | Open its mount point in the file manager. |
| `remove` | drive, e.g. `sdc` | Safely remove the drive. |

The device can be given as `sdc1` or `/dev/sdc1`. Unlocking has no IPC event,
so that a passphrase never ends up in a command line or in shell history.

## Notes

- **What counts as removable**: disks on the USB bus, SD cards (`mmcblk` with
  device type `SD`; eMMC storage is left out), optical drives, and anything the
  kernel flags as removable. A drive that holds `/`, `/boot`, `/efi`, `/home`,
  `/usr`, `/var` or an active swap partition is never listed, and udev's
  `UDISKS_IGNORE` is honored.
- **What is read**: `/sys/block`, `/run/udev/data/b<major>:<minor>`,
  `/proc/self/mountinfo` and `/proc/swaps`, every `scan_interval` seconds.
  Mounts are matched by device number, so encrypted volumes are followed to
  their cleartext device. The snapshot is only republished when something
  changed.
- **Processes spawned**: `udisksctl` (`mount`, `unmount`, `unlock`, `lock`,
  `power-off`, `info`), `gdbus` for ejecting, and the file manager or
  `xdg-open`, plus `sh` and `find` to look up who holds a busy drive (only
  after an unmount fails). All of them get their arguments as an argument
  array: the busy lookup runs a fixed `sh -c` script and passes the mount
  points as positional parameters, never inside the script text. A custom
  `file_manager` command runs through `/bin/sh` with the folder shell-quoted.
- **Passphrases**: the passphrase typed in the panel is written to an
  owner-only file in `$XDG_RUNTIME_DIR` (a tmpfs), passed to `udisksctl unlock
  --key-file`, and deleted as soon as `udisksctl` returns, so it never shows up
  in a process list. It is not stored anywhere else.
- **Permissions**: whether mounting or powering off asks for a password is up
  to udisks and polkit; on a normal desktop session removable drives need none.
- **Notifications**: plugging and unplugging a drive is not notified: the
  widget appears and disappears, and most desktops already announce USB
  devices. The plugin notifies when a drive can be removed safely (setting
  `notifications`), when an action fails, and when a drive is pulled while a
  volume is still mounted. A file manager (Dolphin, `udisksctl power-off`…)
  can unmount and power off a drive faster than the scan interval, so the
  drive goes from mounted to gone between two scans: before warning, the
  plugin looks in the udisks2 journal for a power-off of that drive since it
  was last seen mounted, and stays silent if there is one. It looks a few
  seconds after the drive drops out of the scan, because the drive can vanish
  while udisks2 is still powering it off, before the power-off is logged; a
  drive that is back by then is not reported.
- **Busy drives**: when a volume is in use, unmounting fails and the
  notification names the processes that hold it (for example
  `zsh (PID 4242)`, a terminal still sitting in a folder of the drive); close
  them and try again. They are found with one `find` over `/proc/<pid>`,
  looking for a working directory, root, executable or open file on the
  drive; only your own processes are readable, so a system process holding
  the drive falls back to the generic message.
