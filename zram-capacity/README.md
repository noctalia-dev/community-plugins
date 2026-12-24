# Zram Capacity

A Noctalia bar widget for zram. Hover to see how much RAM zram saves and an estimate of what you could fit in memory if zram filled up.

![Zram Capacity in the Noctalia bar](bar.png)

![Estimated capacity and compression details on hover](preview.png)

## Plugin

| Field | Value |
| --- | --- |
| ID | `usfese/zram-capacity` |
| Entries | Bar widget: `capacity` (`usfese/zram-capacity:capacity`) |

## Requirements

Noctalia v5 (plugin API 31 or newer) on Linux. You need active zram swap for the capacity estimate. No extra programs to install.

## Usage

Enable **Zram Capacity** in **Settings → Plugins**, then add it from **Settings → Bar → Add widget**.

The number in the bar is memory use with the pages in zram counted at their uncompressed size. The gauge and its color show that number as a share of the estimated total, using Noctalia's RAM thresholds. The gauge stays empty until there's a compression sample. The widget follows your bar's capsule settings.

## Settings

Middle-click the widget to change `refresh_seconds`. The default is 5 seconds; you can set it from 1 to 60.

## Notes

Net savings are `orig_data_size − mem_used_total`. The widget adds those savings to `MemTotal − MemAvailable` for the number in the bar. For the estimated total, it adds the expected savings at full zram usage to physical RAM, using the current compression ratio and each device's RAM limit. Disk swap doesn't count. The estimate changes when the data compresses differently; it isn't a limit an app can count on.

The widget reads `/proc/meminfo`, `/proc/swaps`, and `/sys/block/zram*/mm_stat` asynchronously. It doesn't write files, start processes, or use the network.
