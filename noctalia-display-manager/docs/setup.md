# Compositor setup

Install the plugin from the [README](../README.md) first. Start Noctalia inside the target Wayland session so the plugin and rollback timer use that compositor. Set the opt-in environment variables for the process that launches Noctalia. Setting them in a terminal after Noctalia has started does not enable editing.

## Use Niri displays

Use Niri 25.11 or newer. Noctalia needs `NIRI_SOCKET` from the session. If Niri starts with a nondefault configuration, pass `NIRI_CONFIG` to Noctalia too.

The plugin can save to KDL only when it can verify that the connected Niri process is using that configuration and observe a successful reload. It checks the process's configuration log via `journalctl`; if the journal or active-path evidence is unavailable, the panel offers **Keep for this session** instead. A session-only preview does not write KDL. If a verified save needs a new block, the panel shows the destination and asks for approval. The panel shows whether VRR is currently active; it does not change the Niri VRR policy. Use Niri’s configuration to select always-on or on-demand VRR.

Optional keybind:

```kdl
binds {
    Mod+Shift+M { spawn "noctalia" "msg" "panel-toggle" "jonilchan/noctalia-display-manager:panel"; }
}
```

## Enable Hyprland display changes

Use Hyprland 0.57.2 with a Lua configuration. Start Noctalia inside Hyprland so it inherits `WAYLAND_DISPLAY` and `HYPRLAND_INSTANCE_SIGNATURE`. The plugin can list displays before you enable editing. To grant it control over specific outputs, generate a separate file from a terminal inside the Hyprland session. Replace the connector names with the ones shown by `hyprctl monitors all`.

```sh
(
    set -o noclobber
    python3 /path/to/noctalia-display-manager/display_manager.py hypr-template eDP-1 DP-1 \
        > "${XDG_CONFIG_HOME:-$HOME/.config}/hypr/noctalia-displays.lua"
)
```

Add `require("noctalia-displays")` at the end of your main Hyprland Lua configuration, then run `hyprctl reload`. Give the generated file sole control of the enrolled connectors by removing any other rules that specifically target them. Keep connectors with custom settings such as HDR, ICC or per-output VRR outside the managed file. The plugin reads and writes the generated file and leaves the main Lua configuration under your control.

## Use Umbriel displays

Run Noctalia inside the Umbriel session. Output inventory is read-only by default. To enable edits, install `wlr-randr` and start Noctalia with `NOCTALIA_UMBRIEL_EDIT=1`. Editing requires the standard Umbriel IPC socket for the named `WAYLAND_DISPLAY` in `XDG_RUNTIME_DIR`. Wake sleeping displays before changing the layout. Without a managed include, **Keep for this session** applies only to the running compositor.

For persistence, with Python 3.11 or newer, create a new dedicated `noctalia-displays.toml` containing the following first line:

```toml
# Managed by Noctalia Display Manager (Umbriel)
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
