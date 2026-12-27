# Plugins Tray

Plugins Tray adds a compact bar button for launching pinned plugin panels and selected built-in Noctalia tools. It includes a searchable catalogue, usage-based sorting, and automatic cleanup of pins that are no longer available.

## Plugin

| Field | Value |
| --- | --- |
| ID | `spont-427/plugins-tray` |
| Entries | Bar widget: `drawer`; panel: `panel` |

## Requirements

- `python3` must be installed and available on `PATH`. The bundled `scan.py` helper uses only the Python standard library; no pip packages are required.

## Usage

1. Enable **Plugins Tray** and add its **drawer** widget to your Noctalia bar.
2. Open the tray. On first use, choose **Add plugins**.
3. Browse or search the available actions. Select the plus button (or the row) to pin an action.
4. Return to the pinned view and select an item to open it. Use the **x** button to unpin an item.
5. Use the search button to filter pinned items. Press Enter to open the first matching result.
6. Use the sort button to switch between the default alphabetical order and most-used-first order.

The catalogue includes the built-in Clipboard, Control Center, Wallpaper, and Session panels. For enabled plugins, discovery prefers a panel entry (the panel named `panel` when present, otherwise the first panel). If a plugin has no panel, the scanner can offer its first widget, service, or shortcut entry whose source file appears to implement an IPC `toggle` handler.

Unavailable pins are pruned when the catalogue is refreshed, including when the corresponding plugin is disabled or removed.

You can open the panel directly with:

```sh
noctalia msg panel-toggle spont-427/plugins-tray:panel
```

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `glyph` | `glyph` | `chevron-down` | The icon shown by the bar widget. The default chevron changes to `chevron-up` while the tray is open. A custom glyph is shown as-is. |

## IPC

The `drawer` widget entry accepts these events:

```sh
noctalia msg plugin spont-427/plugins-tray:drawer all toggle
noctalia msg plugin spont-427/plugins-tray:drawer all refresh
```

`toggle` opens or closes the tray. `refresh` rescans enabled plugins and reconciles the pinned list.

## Notes

- **Filesystem reads:** the scanner reads enabled plugin manifests and relevant entry source files from Noctalia's materialized plugin directory, the local plugin directory, and configured `path` plugin sources. It also checks the legacy `spont-427/plugin_menu/menu.json` file once for migration of an existing pinned list, if that file exists.
- **Filesystem writes:** the plugin stores `catalog.json`, `pins.json`, and `usage.json` in its own Noctalia plugin data directory. It does not modify other plugins' files.
- **Processes:** the plugin launches the bundled `scan.py` helper with `python3` through `noctalia.runAsync`. When an item is activated, it may also invoke Noctalia's own `noctalia msg` CLI to toggle a built-in panel or send an IPC event to another plugin.
- **Network:** the plugin makes no network requests.
- The scanner reads local plugin manifests to build a catalogue; installing Plugins Tray means trusting it to access those local plugin source paths as described above.
