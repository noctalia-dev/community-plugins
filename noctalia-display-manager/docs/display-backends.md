# Display backend architecture

1. **Noctalia UI** renders the normalized output model and uses capability flags to choose which controls to show. `ui/service.luau` sends JSON actions through the stable `display_manager.py` CLI.
2. **Transactions** in `backend/display_manager.py` validate drafts against the current layout, serialize preview, Keep, and Restore, and arm the 15-second systemd rollback timer before applying edits. `backend/state.py` defines the normalized layout and the merge used to preserve independent edits during rollback.
3. **Adapters** are selected in `backend/backends.py`. Read-only sessions implement `OutputReader`. Writable sessions implement `DisplayBackend` and own native IPC, layout application, and managed configuration updates.

The timer runs a staged backend copy with the original compositor's endpoints and environment. Endpoint identity guards against a replacement process reusing a socket path. Preview IPC shares one deadline. Rollback runs with its own budget and compares the original, previewed, and live layouts. Niri records planned intermediate writes and the observed state after enabling an output so it can recover from a partially applied change.

Layout profiles use per-compositor files in Noctalia's plugin data directory. `backend/profiles.py` locks updates and checks profile revisions. A profile provides input to a new preview, while adapter persistence controls the compositor's startup layout.

## Adding an adapter

- Register explicit session detection and a stable session key. An unrecognized session must fail closed; do not use only the presence of a CLI binary. Keep the existing keys and profile filenames when adding other adapters.
- Normalize endpoints in `outputs()`: connector name, hardware identity fields, advertised modes (refresh rate in millihertz), selected mode index and logical geometry. Report disabled or unavailable modes explicitly. Use per-output VRR and custom-mode fields rather than assuming features from the compositor name.
- Separate preflight from mutation. `stage_config` validates destinations and captures fingerprints without writing. `apply` changes live output state; `persist` revalidates the fingerprint and records each backup before replacing a file. The shared service verifies the observed result and rolls back on failure.
- Declare duplication as `none`, `window` (runtime only), or `native` (part of the preview). Do not claim support or persist settings before the adapter can independently restore them. Include every compositor environment value needed by the rollback process in `timer_env`, and register every socket used for writes in `rollback_session.py`.
- Keep runtime code in the flat `backend/` package so it is included in the rollback copy. Add fixtures for output mapping and command differences, then test preview, cancel, timeout, persistence and hotplug on a real session.

Umbriel defaults to the read-only `OutputReader` contract. The opt-in writable adapter uses `wlr-randr` to test and apply a batch, and the [Umbriel IPC](https://docs.noctalia.dev/umbriel/ipc/) for inventory, events and read-back. Editing is exposed only when the IPC socket refers to the active standard Wayland session. Confirmed writes are session-only unless a dedicated managed TOML include has been explicitly enrolled. That include is validated, backed up, and verified against effective configuration; runtime overrides and the main configuration are not changed. VRR uses Umbriel policy overrides and a distinct instantaneous adaptive-sync status. Window duplication shares the scoped mirror lifecycle and verifies fullscreen target placement using Umbriel window inventory.

Sway uses its native IPC through `swaymsg` for inventory and output events. It verifies replacement heads before disabling an existing output; the common transaction handles confirmation and rollback. Files are not persisted; saved profiles live in Noctalia data. Scroll reuses the Sway transaction code through its distinct `scrollmsg` client and socket detection. Profile filenames and rollback identity stay separate, even with a reused custom socket path.

Labwc is the first `wlr-randr` adapter. `backend/wlr_randr.py` is the reusable output schema and batch argument layer. Detection uses the Labwc session marker, not generic wlroots presence. Since the CLI does not provide a change stream, the adapter polls with de-duplication. Writes are opt-in and use protocol dry-run followed by inventory verification and the shared timer. Configuration is session-only; Kanshi is never stopped or edited by the plugin.

Mango reuses the wlr-randr session backend, but binds its rollback identity to both the Wayland socket and its compositor IPC signature. Its [output-manager implementation](https://github.com/mangowm/mango/blob/main/src/manage/monitor.c) handles sleep bookkeeping even for a test request, so this adapter refuses batches with any inactive output and leaves enable/disable to Mango. No setting is written to the compositor config.

dwl uses [the stock output-management protocol](https://codeberg.org/dwl/dwl/src/branch/main/dwl.c) through the awake-only wlroots transaction backend. Select it only in an explicitly identified dwl session. No config source, binary or optional dwl IPC is changed.

KDE Plasma Wayland uses the inventory from [KScreen](https://github.com/KDE/libkscreen/blob/master/src/doctor/doctor.cpp) and a native settings handoff. [KWin stores an accepted configuration during apply](https://github.com/KDE/kwin/blob/master/src/workspace.cpp), so this adapter never uses KScreen for plugin-side mutations or claims to offer a temporary no-write preview.
