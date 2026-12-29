# Compositor setup

Install the plugin from the [README](../README.md) first. Start Noctalia inside the target Wayland session so the plugin and rollback timer use that compositor. Set the opt-in environment variables for the process that launches Noctalia. Setting them in a terminal after Noctalia has started does not enable editing.

## Upgrading from the development plugin

Finish any pending preview and stop duplication before disabling the old plugin. Enable `jonilchan/display-manager` and update bar entries, shortcuts and IPC bindings. The new plugin ID has its own data directory. Recreate saved profiles there or copy the profile files while both services are stopped.

For Hyprland, back up the old generated file and replace its Lua import with the one below. Generate a fresh file and review the output rules before reloading. For Umbriel, back up the dedicated include and update its first line to the marker below. Keep the include path and environment variable in sync. The plugin will not rewrite files with an unrecognized header.

## Choosing an internal display

The internal-only and external-only presets recognize `eDP-`, `LVDS-` and `DSI-` connectors. If none or several match, choose the internal display in the panel. Automatic recovery requires exactly one recognized panel. Wake sleeping displays before switching layouts. A sleeping, mirrored or incompletely reported output cannot serve as the last independent screen.

## Applying saved profiles

Profiles belong to the compositor where you saved them. When you preview a saved profile, the plugin checks its revision and the current layout. If either has changed, review the refreshed information and try again.

The plugin requires a known make and model to match a saved display, even on its original connector. A matching display on the saved connector keeps its settings. A display can move to another connector when the make, model and usable serial number together identify exactly one saved display and one connected display. Missing, placeholder and repeated serials cannot identify a move. Two indistinguishable screens swapped between the same ports retain the settings for those ports.

The confirmation lists missing displays and connected displays outside the profile. The latter keep their current settings. A running duplication group that includes an unmatched display stays intact. If the profile would disable its source, reconfigure a target or replace the group, stop duplication before applying the profile. If no display matches or a duplication group is incomplete, the plugin skips the preview. Moving a display does not rewrite the saved profile or change the connector required for automatic laptop panel recovery.

## Using Duplicate

Niri and writable Umbriel use one `wl-mirror` window per target. Keep the selected screens awake during startup. If a target fails to open, the plugin stops the windows from that launch. After startup you can unplug one target and continue using the others. Disconnecting the source ends the group. Switching workspaces can hide the windows. Hyprland uses its native mirror layout and the timed confirmation instead.

## Laptop panel recovery

The running plugin service checks outputs every two seconds and after supported output events. If all outputs are disabled and exactly one internal panel (eDP, LVDS or DSI) is present, it temporarily enables that panel. Recovery never edits configuration or profiles.

- Niri, Sway and Scroll support recovery by default. Hyprland requires a panel enrolled in the loaded generated Lua file.
- Umbriel and Labwc require their editing opt-ins below. Labwc also requires an observed external disconnect because its output protocol lacks a separate power flag.
- Mango, dwl, KDE and read-only sessions do not run recovery.

If the service saw an external-only layout before unplugging, it switches the recovered panel off once an external display with the same reported identity, including a known make and model, is active again on its original connector. It leaves the panel on if you change its layout, restart the service or plug in a different monitor. A service started after unplugging cannot identify the previous monitor.

Pending previews, sleeping or mirrored outputs, a reported session lock and a running same-user Kanshi instance defer changes. A closed ACPI lid delays panel activation until reopening. With no ACPI lid sensor the service assumes the lid is open. Lock detection relies on the locker updating logind’s `LockedHint` and on `loginctl` being available. No DPMS command is issued.

## Use Niri displays

Use Niri 25.11 or newer. Noctalia needs `NIRI_SOCKET` from the session. If Niri starts with a nondefault configuration, pass `NIRI_CONFIG` to Noctalia too.

The plugin can save to KDL only when it can verify that the connected Niri process is using that configuration and observe a successful reload. It checks the process's configuration log via `journalctl`; if the journal or active-path evidence is unavailable, the panel offers **Keep for this session** instead. A session-only preview does not write KDL. If a verified save needs a new block, the panel shows the destination and asks for approval. The panel shows whether VRR is currently active; it does not change the Niri VRR policy. Use Niri’s configuration to select always-on or on-demand VRR.

### Saving external monitor settings

When saving a change to an external monitor, check the proposed file and binding in the confirmation. For example, `HDMI-A-1 → "Vendor Panel 1234"` means that Niri will use the monitor name on any port. Approving a port rule migration assigns the entire existing block, including custom settings, to the **currently connected** monitor. If the block belongs to your previous display, reconnect that display before migrating it. If enabling a screen moves an automatically placed display from its left to its right, the preview can also restore that display’s position. Review any additional monitor binding before saving. Only the position is added for that display.

When manually moving or resizing one of two active Niri displays, the plugin holds the other display in place during preview. Saving can add missing positions for both displays so that reloading the configuration keeps the same arrangement. Review any new binding in the confirmation. Existing mode and scale settings on the unchanged display are preserved. Opening the panel or reconnecting a cable leaves KDL untouched. The plugin backs up changed files alongside the originals.

Niri uses `Unknown` for an absent serial. Approving such a binding lets other monitors with the same make, model and missing serial share the rule on any port. This differs from saved profile matching. Built-in panels, missing make or model, and indistinguishable connected displays keep port rules, which can still affect replacements. Conflicting hardware and port rules or an existing hardware rule matching several displays need manual review before saving.

Optional keybind:

```kdl
binds {
    Mod+Shift+M { spawn "noctalia" "msg" "panel-toggle" "jonilchan/display-manager:panel"; }
}
```

## Enable Hyprland display changes

Use Hyprland 0.57.2 with a Lua configuration. Start Noctalia inside Hyprland so it inherits `WAYLAND_DISPLAY` and `HYPRLAND_INSTANCE_SIGNATURE`. The plugin can list displays before you enable editing. To grant it control over specific outputs, generate a separate file from a terminal inside the Hyprland session. Replace the connector names with the ones shown by `hyprctl monitors all`.

```sh
(
    set -o noclobber
    python3 /path/to/display-manager/display_manager.py hypr-template eDP-1 DP-1 \
        > "${XDG_CONFIG_HOME:-$HOME/.config}/hypr/display-manager.lua"
)
```

Add `require("display-manager")` at the end of your main Hyprland Lua configuration, then run `hyprctl reload`. Give the generated file sole control of the enrolled connectors by removing any other rules that specifically target them. Keep connectors with custom settings such as HDR, ICC or per-output VRR outside the managed file. The plugin reads and writes the generated file and leaves the main Lua configuration under your control.

## Use Umbriel displays

Run Noctalia inside the Umbriel session. Output inventory is read-only by default. To enable edits, install `wlr-randr` and start Noctalia with `NOCTALIA_UMBRIEL_EDIT=1`. Editing requires the standard Umbriel IPC socket for the named `WAYLAND_DISPLAY` in `XDG_RUNTIME_DIR`. Wake sleeping displays before changing the layout. Without a managed include, **Keep for this session** applies only to the running compositor.

For persistence, with Python 3.11 or newer, create a new dedicated `display-manager.toml` containing the following first line:

```toml
# Managed by Display Manager (Umbriel)
```

List it in the active Umbriel configuration's `[include.optional]` files and set `NOCTALIA_UMBRIEL_MANAGED_FILE` to its absolute path before starting Noctalia. Keep other output rules for the managed connectors out of higher-priority files and runtime overrides. The plugin validates the candidate, backs up the designated include and replaces only that file after confirmation. If Umbriel does not read the expected settings back, the plugin restores the file and attempts to restore the live layout. It never rewrites the main config.

On outputs that expose VRR, **Display Settings** can choose Off, Always, Fullscreen on the active workspace, or Fullscreen on any workspace. The current adaptive-sync activity is shown separately. Preview uses only that output's scoped Umbriel runtime override; managed saves validate and persist the policy before removing the temporary override.

Install `wl-mirror` for **Duplicate**. The plugin verifies a visible fullscreen copy on each selected target before keeping its process. Changing workspaces may hide the copy. See the [Umbriel hardware checklist](verification.md#umbriel-hardware-testing-pending) for remaining checks.

## Use Sway or Scroll displays

Run Noctalia inside Sway with `swaymsg`, or inside Scroll with `scrollmsg`. The adapter uses `SWAYSOCK` or `SCROLLSOCK` respectively and previews advertised modes, scale, rotation, position, and VRR on supported outputs. Scroll’s standard socket advertised through `SWAYSOCK` also works; profiles and rollback state are separate. **Keep for this session** does not modify or reload either compositor’s config. After a session restarts, a saved profile can be reapplied from the panel.

Configuration persistence, duplication, custom modes and DPMS edits are not supported by either adapter in this stage.

## Use Labwc displays

Start Noctalia inside Labwc with `wlr-randr` 0.5 or newer installed. Outputs are read-only by default and refresh when a five-second poll detects a change. With `NOCTALIA_LABWC_EDIT=1` in Noctalia's environment, the plugin tests the whole layout before applying it and uses the same 15-second preview/rollback. Confirming keeps the layout only for the running session. No `rc.xml` or Kanshi file is edited.

Pause Kanshi before enabling display changes. The plugin refuses to write while it sees a same-user Kanshi process rather than trying to take over. This adapter does not expose DPMS, VRR editing, custom modes, or duplication.

## Use Mango displays

Start Noctalia inside Mango with `wlr-randr` 0.5 or newer. The plugin lists displays by default. To edit mode, refresh rate, scale, rotation, and position for active displays, set `NOCTALIA_MANGO_EDIT=1` in Noctalia's Mango session. Edit mode also requires Mango's inherited `MANGO_INSTANCE_SIGNATURE`. Confirmation keeps changes only for that session and does not rewrite `monitor_rule` entries.

Wake and enable all connected outputs before previewing. Mango reports both a sleeping output and a disabled one as disabled in this output protocol, so the plugin does not change enablement or use the built-in screen-switch presets. Saved layout profiles are separate from Labwc. Kanshi blocks edits, and the adapter does not manage mirror, VRR, DPMS, or custom modes.

## Use dwl displays

Start Noctalia inside dwl with `wlr-randr` 0.5 or newer. The session must identify itself as `dwl` through `XDG_CURRENT_DESKTOP` or `XDG_SESSION_DESKTOP`. If the launcher does not set either, set `XDG_CURRENT_DESKTOP=dwl` when starting Noctalia in that session. The stock output-management protocol is used; no dwl window IPC patch is needed.

Inventory is read-only unless `NOCTALIA_DWL_EDIT=1`. With editing enabled you can preview mode, refresh rate, scale, rotation, and position for already-active displays. Wake or enable every connected display first: the stock output apply can reset sleep bookkeeping even for other heads. Confirmation applies only to the session and leaves `config.h` untouched. Output on/off, DPMS, mirroring, VRR edits and custom modes are not exposed.

## Use KDE Plasma Wayland

Start Noctalia inside a Plasma 6 Wayland session with `kscreen-doctor` available. The plugin reads connected outputs, advertised modes, configured VRR policy and existing display duplication. Use **Open KDE Display Settings** when `kcmshell6` and the KScreen settings module are installed. The plugin does not edit KDE output settings: KWin saves an accepted layout as part of applying it, so the plugin cannot provide its own no-write preview for this route. KDE on X11 is not selected.

## Where configuration is stored

- Noctalia keeps saved profiles separately per writable compositor. Reapplying a profile starts a new preview; a saved profile does not change compositor start-up settings on a session-only backend.
- Where saving to a configuration file is supported, the plugin backs up the managed file before replacing it. It leaves the main Hyprland Lua file and main Umbriel TOML file alone.
- Preview and rollback use a private session directory in `XDG_RUNTIME_DIR`. The timer is bound to the compositor instance that started the preview. If the original compositor is gone, it will not change its replacement. On the original compositor, rollback preserves independent layout changes made after preview. If a driver or compositor stops responding, recovery may require a TTY.

If rollback reports a retryable failure, reopen the panel and use **Retry rollback** when offered. The two-minute retry window applies to the original compositor instance. Retry preserves unrelated layout changes. Starting a new preview supersedes it.

See [verification](verification.md) for the hardware checklist.
