# Medinhibitor

A frankly simplish Noctalia plugin that automatically enables caffeine whenever there're active MPRIS players.

## Plugin

| Field | Value |
| --- | --- |
| ID | `maeromono/medinhibitor` |
| Entries | Shortcut: `toggle`; service: `monitor` |

## Usage

Monitoring is enabled by default once the plugin is installed, therefore no external setup is required.

For convenient toggling, add Medinhibitor's control center shortcut (Settings > Control Center > Home Shortcuts > Add entry > Medinhibtior).

## Settings

<!-- Required when plugin.toml declares settings. Describe behavior and units,
     especially for settings whose effect is not obvious from the label. A
     table like the official plugin READMEs is recommended. -->

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `enable-monitoring` | `bool` | `true` | Enables MPRIS player monitoring for media inhibition. Also can be toggled from the control center shortcut. |
| `interval` | `int` | `3` | How often Medinhibitor checks for active MPRIS players, in seconds. |
| `player-active` | `bool` | `false` | Dummy setting used by the plugin. Do not touch this. |
