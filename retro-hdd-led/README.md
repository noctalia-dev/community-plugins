# Retro HDD LED

The HDD light from the front of old PC cases, in your bar: a small LED that
blinks while your disks read or write. Use one LED for all disks or one per
disk, each either shared for reading and writing or split into a read and a
write LED. Hover it to see the current rate per disk, click it to see your
disks with their stable IDs.

![Bar widget with one read and one write LED per disk](screenshots/bar.webp)

![The disks panel with model, kernel name, serial number and WWID per disk](screenshots/panel.webp)

## Plugin

| Field | Value |
| --- | --- |
| ID | `dmopp/retro-hdd-led` |
| Entries | Bar widget: `led`, panel: `disks` |

## Usage

Add the bar widget `dmopp/retro-hdd-led:led` in **Settings → Bar**, or in your
configuration:

```toml
[widget.hdd_led]
type = "dmopp/retro-hdd-led:led"
```

Then put `hdd_led` into one of the bar's `start`, `center` or `end` lists.

An LED lights for one poll interval whenever its disks read or write, and dims
again when they are idle. Hovering the widget shows the read and write rate of
each watched disk, averaged over the last second.

Clicking the widget opens the `disks` panel. It lists every physical disk with
its model, current kernel name, serial number and WWID, and a button that
copies the disk's ID (the serial number, else the WWID, else the kernel name)
to the clipboard for pasting into `disks`, `disk_order` or `disk_colors`.
Plugins cannot write their own settings, so the panel copies instead of saving
a choice. Middle-click the widget to open its settings (Noctalia's built-in
gesture for every bar widget). The panel can also be opened over IPC:

```sh
noctalia msg panel-toggle dmopp/retro-hdd-led:disks
```

## Settings

All settings belong to the widget instance.

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `mode` | `select` | `combined` | `combined`: one shared LED for reading and writing. `split`: a read LED and a write LED. |
| `per_disk` | `bool` | `false` | One LED (or read/write pair) for every watched disk instead of one for all of them, in the order of `disks`, or of `disk_order` followed by the other disks sorted by serial number. |
| `disks` | `string_list` | `[]` | Disks by serial number, WWID (with or without the `eui.`/`uuid.`/`naa.` prefix) or model, or by device name as listed in `/proc/diskstats`, for example a partition such as `sda1`. Empty watches every physical disk. |
| `disk_order` | `string_list` | `[]` | Disks to show first, in this order, by serial number, WWID, model or device name, for example `CT2000T705SSD3` to put that drive first. All other physical disks follow sorted by serial number, including drives plugged in later. Not used when `disks` is set. |
| `read_color` | `color` | `primary` | Color of the shared LED, or of the read LED. A palette role or a `#RRGGBB` value. |
| `auto_write_color` | `bool` | `true` | In `split` mode, color the write LED with a variant of the LED color, mixed toward `on_surface`: lighter on dark themes, darker on light ones. |
| `write_color` | `color` | `primary` | Write LED color when `auto_write_color` is off. |
| `disk_colors` | `string_map` | `{}` | Colors per disk with `per_disk`: the disk (serial number, WWID, model or device name) maps to one color (read or shared LED) or `read,write`, for example `primary,#FF8800`. A disk with only its own read color gets the variant of it as write color. |
| `size` | `int` | `8` | LED diameter in pixels (4-24). |
| `off_brightness` | `int` | `20` | Brightness of an idle LED in percent. `0` hides it until there is activity; its space stays reserved. |
| `glow` | `bool` | `true` | Soft edge on a lit LED. |
| `poll_ms` | `int` | `100` | How often activity is checked, in milliseconds (30-1000, advanced). Lower values catch shorter bursts. |

## Notes

- The widget reads `/proc/diskstats` once per poll interval and lists
  `/sys/block` every 10 seconds to pick up hot-plugged drives. The panel
  reads the same sysfs files when it opens and writes to the clipboard only
  when you press a copy button. The plugin writes no files, starts no
  processes and makes no network requests.
- "Physical disk" means a block device with a backing device
  (`/sys/block/<name>/device`). Partitions, loop, zram and device-mapper
  devices are skipped by default, so the same I/O is not counted twice. Name
  them in `disks` to watch them anyway.
- Cost: one plain read of `/proc/diskstats` per poll interval for all disks
  together, and only the lines of the watched disks are looked at, so the
  number of disks hardly matters. Measured with `perf` in the running shell at
  the default 100 ms, the widget costs about 1 ms of CPU time per second (about
  0.1% of one core), most of it Noctalia's own work around each update; the
  widget's Lua code takes a few µs per poll. Earlier versions split every
  line of the file and read it asynchronously, which cost about 7 ms per
  second.
- Derived colors follow theme changes on the next poll.
- Kernel names such as `nvme0n1` are not guaranteed to stay the same across
  reboots. Name disks by serial number, WWID or model in `disks`,
  `disk_order` and `disk_colors` to keep the order and colors fixed. The
  `disks` panel shows and copies them; `lsblk -d -o NAME,MODEL,SERIAL,WWN`
  lists them too. The IDs are read from `/sys/block/<name>/device/serial`,
  `wwid` and `device/model` on each rescan and when the panel opens.
  Without an order, disks are sorted by serial number, which is also stable.
- The kernel only updates the counters when a request completes, so very short
  bursts between two polls show as one blink.
