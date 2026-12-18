# Verification

See [local compositor testing](local-compositor-testing.md) for smoke test commands and [compositor support](../README.md#compositor-support) for the features available on each backend.

## Niri dual-display resolution and save (issue #1) on 2026-12-17

- Seven fixture tests cover an initially automatic eDP-1 at (0, 0) and HDMI-A-1 at (1920, 0) switching from 3840 × 2160 to 1920 × 1080 at 60 Hz. A second case starts with eDP-1 at (3840, 0) and moves it back to (0, 0). The simulated reload reads both positions and the HDMI mode from the saved KDL. Niri 26.04 validated the temporary candidates.
- Fixtures also exercised a delayed readback, rejected reload, an explicit position, a newer independent edit, and a stable automatic move to (3840, 0) that would overlap a restored 4K HDMI display. Rollback recovered the latter pair and original KDL. The simulated failure is a plausible reproduction, not a trace from the reporter.
- No disposable VM was available. No nested or physical preview, native IPC readback or live timed rollback ran for this change. Repeat the two cases in a disposable DRM session with a 4K HDMI sink and internal panel. Compare native positions and modes after preview, Keep, reload, cancellation and timeout.

## Niri auto-placement on 2026-12-17

- On Niri 26.04, the original desktop journal showed eDP-1 at (1920, 0) and HDMI-A-1 moving to (3840, 0) on enable, followed by rollback. Later read-only native IPC showed Dell HDMI-A-1 at (0, 0), 1920 × 1080 @ 60 Hz and eDP-1 at (1920, 0), 1920 × 1200 @ 60.001 Hz. Both were already enabled before the fix.
- The simulated preview reproduced the shift, corrected HDMI, staged a position-only KDL edit with approval, and restored the original layout. Separate fixtures covered stationary HDMI and an independent move to (4200, 0). Niri 26.04 validated a temporary candidate during development. The portable tests mock validation.
- No nested or physical preview ran with the patch. In a disposable DRM session, repeat with an unconfigured HDMI monitor and a disabled, positioned panel. Verify both positions after enable, Keep and reload, then test cancellation and timed restore separately.

## Partial profiles and duplication on 2026-12-14

Display Manager 0.7.1 passed 218 automated tests with Luau and local Unix sockets. A three-output Hyprland fixture preserved an unrelated native mirror and its position. A simulated Niri preview and Keep left an unmatched window group alone. Conflicting profiles were rejected before arming the timer. No nested or physical displays were used, and no native IPC readback or live rollback was tested for this change. Live checks remain open on Hyprland 0.57.2, Niri 26.04 and Umbriel 1.0.0 nightly.

## Display Manager 0.7.0 rename on 2026-12-14

All 215 tests passed with Luau and local Unix sockets, including the service IPC panel target. Plugin lint passed. These are fixture checks. No nested compositor, physical output or native IPC readback was exercised for the rename. The earlier Hyprland 0.57.2 and Umbriel 1.0.0 nightly results below predate the new managed file names and markers. Live enrollment and timed rollback with the new names remain unverified.

## Monitor replacement on 2026-12-14

- Fixtures passed for profile matching, panel recovery, replacing and reconnecting monitors on one port, conflicting selectors, included-file backup, and hardware changes before KDL replacement and after reload. Niri 26.04 validated temporary KDL candidates. The suite includes Luau service and confirmation tests.
- Physical laptop, Niri 26.04 and Noctalia 5.7.0. The user authorized testing on the current desktop. HDMI-A-1 KTC H27T13 reported 2560 × 1440 @ 99.965 Hz with null serial in JSON and `Unknown` in the native name. The internal eDP-1 started disabled.
- Explicit Restore passed. The CLI preview enabled eDP-1 at 1920 × 1200 @ 60.001 Hz at (2560, 0) while HDMI stayed active. Restore disabled eDP-1 and preserved HDMI. A user click interrupted the first timer attempt. The KDL contents were restored but Niri switched the unpinned HDMI mode to 60 Hz on reload. After restoring 99.965 Hz, a fresh preview timed out. The systemd rollback service ran, and native IPC at 18 seconds matched the original inventory with unchanged KDL.
- The active-path check needed to decode journalctl's JSON byte array for an ANSI-colored log message. After the fix the live path was verified. With user approval the CLI previewed 99.965 Hz from a temporary 60 Hz baseline and saved the KTC rule in the included KDL. The original file matched the backup byte for byte. Reload verification passed and native IPC still reported 99.965 Hz with eDP-1 off.
- With eDP-1 temporarily enabled, unplugging HDMI left the internal panel active. The USB-C dock exposed USB devices but DRM reported all external connectors disconnected and Niri listed only eDP-1. Cross-port matching remains unverified. HDMI-A-1 subsequently reappeared at 2560 × 1440 @ 99.965 Hz. With both screens on, the existing eDP-1 position (1920, 0) overlapped the requested KTC position, so the live KTC position was (3840, 0). After the user confirmed a picture on direct HDMI, disabling the temporary panel restored KTC to (0, 0) at scale 1 and 99.965 Hz.
- No nested run, compositor restart or different-model replacement on the same connector in this test. To cover the latter, swap models on one connector, check that the replacement avoids the previous rule, then reconnect the original.

## Niri hotplug replay and physical verification on 2026-12-14

- All 208 tests passed with Luau and local Unix sockets. All six UI modules compiled and the English and Simplified Chinese translation keys matched.
- An isolated Unix socket simulated Niri output state for the CLI and watcher. Starting with both outputs enabled, the external-only profile preview and session confirmation disabled eDP-1. Removing HDMI-A-1 triggered On within one polling interval (about two seconds). Returning the same monitor triggered Off. After another disconnect and a manual panel position change, reconnect left the panel enabled. Closing the watch pipe stopped the process.
- Explicit restore passed. With systemd commands stubbed, the staged timeout command ran after 15 seconds and restored the panel position while preserving an independent HDMI position change. The test KDL file stayed unchanged. Actual timer activation remains unverified for this build.
- Read-only desktop inspection on Niri 26.04 and Noctalia 5.7.0 found the development plugin enabled and its watcher running. Native IPC and the adapter agreed on HDMI-A-1 at 1920 × 1080 @ 60 Hz (0, 0) and eDP-1 at 1920 × 1200 @ 60.001 Hz (1920, 0), both at scale 1.
- On the same laptop with the lid open and only HDMI-A-1 enabled, the user confirmed that unplugging HDMI lit the internal panel and reconnecting the same monitor turned the panel off again. After reconnection, `niri msg -j outputs` reported HDMI-A-1 at 1920 × 1080 @ 60 Hz (0, 0), scale 1, and null current mode and logical geometry for eDP-1. No IPC sample or timing was captured during disconnection.
- No disposable VM was available. Nested checks and physical rollback remain open for this build.

## Window duplication and adapter capabilities on 2026-12-14

All 208 tests passed with Luau and local Unix sockets. Plugin lint passed. Fixtures covered the nine backend capability combinations, VRR profile serialization, pinned direct window launches, interrupted startup, partial multi-target failure and cleanup isolated by unit prefix. Mock Niri workspace readback and Umbriel window readback exercised their separate placement checks.

No nested or physical testing ran for this change. In separate disposable sessions on Niri 26.04 and Umbriel 1.0.0 nightly, use a source and two targets. Record the actual compositor and wl-mirror versions, connector types, window inventory and user units before launch, after successful placement, after one target disconnects and after stopping. Repeat with a failed second target. Verify Hyprland 0.57.2 native duplication and its timed rollback separately.

## Profile matching and IPC verification on 2026-12-14

All 198 tests passed with Luau and local Unix sockets. Plugin lint passed. Fixtures covered connector swaps, ambiguous serials, duplication remapping, partial coverage, stale revisions, profile preview and restore, delayed IPC results, session replacement, preview deadlines and independent mirror cleanup after a failed layout restore.

No nested or physical session ran for this change. In a disposable session, save a layout with the internal panel and an external display. Move the external display to another connector and inspect both the proposed mapping and native readback after preview and timer rollback. Repeat with two identical displays lacking unique serials. Check that no ambiguous cross-port move occurs and that the original profile remains unchanged.

## Output state and laptop recovery on 2026-12-14

All 184 automated tests passed with Luau and local Unix sockets available. Plugin lint passed.

- Output fixtures cover internal connector selection in Luau, missing mode data, sleeping and mirrored replacements, deferred enablement, rollback with a sleeping original screen, and sleep during a dry run. In a disposable hardware session, repeat an output switch with a sleeping replacement, then wake it and check preview and timer rollback independently.
- Fixtures exercise Niri IPC and delayed readback, Hyprland version and managed enrollment, Sway and Scroll power state and commands, and Umbriel and Labwc dry runs. Shared cases cover lid reopening, lock hints, Kanshi, pending previews, independent edits and a second disconnect during restoration.
- Physical observation before the patch on Niri 26.04 with HDMI-A-1 and eDP-1 showed a logged HDMI disconnect and no panel activation on lid open. After manual On, Niri reported eDP-1 at 1920 × 1200 @ 60.001 Hz and the user confirmed a lit panel.
- The open-lid Niri hardware result is recorded above. Nested checks and hardware tests on other compositors remain open. Target the versions from the VM retest below (Niri 26.04, Hyprland 0.57.2, Sway 1.12, Scroll package 1.12.22, Labwc 0.20.2 and Umbriel 1.0.0 nightly). Record the actual versions and native output inventories for each run.
- Check external-only unplug, closed-lid unplug followed by resume and open, and same-monitor reconnect. Read back modes using `niri msg outputs`, `hyprctl -j monitors all`, `swaymsg -t get_outputs`, `scrollmsg -t get_outputs`, Umbriel outputs IPC or `wlr-randr --json` as appropriate. Verify unchanged configuration. Repeat with a manual panel edit and during a timed preview to check ownership and rollback.

## Regression suite on 2026-12-10

All 150 automated tests passed with Luau 0.749 on PATH and local Unix sockets available.
`noctalia plugins lint .` passed with Noctalia 5.6.0. No compositor was run for this check.

## Release candidate install on 2026-12-10

The 0.6.7 candidate archive passed the community policy validator and Noctalia plugin lint.
All 150 automated tests also passed from a fresh extraction of the archive.

- In a fresh Fedora 45 VM with Niri 26.04 and Noctalia 5.6.0, a local source using the
  extracted candidate discovered and enabled the plugin. The panel opened through IPC,
  the bar widget, and the Control Center shortcut. Both UI entries were clicked.
- With the connected VirtIO DRM output at 1280 × 800, **Apply** in the panel previewed
  125% scale. After Noctalia exited, native Niri IPC reported scale 1.25 → 1.0 and
  logical size 1024 × 640 → 1280 × 800 after about 15 seconds. The user journal
  recorded the independent rollback service starting.
- The updated smoke runner passed inventory, Restore, and timer rollback in the same
  VM with `--current-session --require-preview`. Both cycles read back scale 1.0 → 1.25 → 1.0.
- A follow-up in the same VM verified that all four English tab labels fit at the
  default panel width. Clicking between Arrangement and Display Settings changed the
  active tab and kept both labels fully visible.

## Local smoke test on 2026-12-09

The Fedora 45 host was running Niri 26.04. A standalone nested Niri check verified scale 1.0 → 1.25 and native readback of 1.0 after the 15-second timer.

- Sway 1.12 and the Scroll Fedora package 1.12.22 (reports 1.13-dev) listed two nested outputs. The edit was refused because the current mode was custom.
- Labwc 0.20.2, Mango 0.19.13 and Umbriel 1.0.0 (nightly build from 2026-12-08) listed two nested outputs and reported read-only by default. With editing enabled, each refused the nested mode. The Sway, Labwc and Mango reruns also confirmed unchanged native state after refusal. See the VM retest below for advertised-mode preview and rollback.
- KWin started, but its KScreen client aborted. This run did not verify KDE inventory or the settings shortcut. Hyprland and dwl were not run in this round. The earlier Hyprland results are recorded below.
- The batch ended the host session while it had access to the host user manager. The runner now requires a disposable VM, uses private compositor sockets and bus, and limits access to the guest user manager to the plugin timer commands.

The local run exercised the CLI. Panel, persistence and physical-display checks retain their separate coverage below.

## Disposable Fedora 45 VM retest on 2026-12-09

- Niri 26.04 passed inventory, explicit Restore, and the 15-second systemd rollback on its nested Winit output. Native IPC returned 1.0 → 1.25 → 1.0 for both preview cycles.
- Hyprland 0.57.2 passed inventory, explicit Restore, and timer rollback inside a nested Niri session. Native IPC returned 2.0 → 1.0 → 2.0 for both cycles. With Weston as the parent, Aquamarine could not create an allocator. The Niri parent let it initialize and use the managed Lua fixture.
- Sway 1.12, Scroll (1.12.22 package), Labwc 0.20.2, stock dwl 0.9, Mango 0.19.13, and Umbriel 1.0.0 (2026-12-08 nightly) each passed two-output nested inventory. An edit to an unadvertised mode was refused, with unchanged native output state and no pending transaction. Labwc, dwl, Mango, and Umbriel also passed the default read-only check.
- KWin and KScreen 6.8.4 passed two-output nested inventory and read-only capability. Noctalia 5.6.0 reported the plugin panel open, and the native KDE display settings launcher returned success.
- The six wlroots backends also passed manual Restore and the independent 15-second timer on the connected VirtIO DRM output. Native IPC returned 1.0 → 1.25 → 1.0 for both cycles. This run used VirGL and a logind session on the VM's active text console. Earlier runs launched from SSH reached inventory but failed at the first mode or buffer commit. The successful DRM check used one connected output.

## Niri two-display hardware testing

On 2026-12-10, Niri 26.04 was tested through the plugin CLI on a physical laptop panel
(`eDP-1`) and HDMI monitor (`HDMI-A-1`).

- **Manual Restore and timer:** Native IPC showed HDMI-only (1920 × 1080, scale 1.0),
  then eDP-only (1920 × 1200, scale 1.0), then the original HDMI-only layout.
  The timer case returned to the baseline after about 15.6 seconds. The systemd journal
  recorded the rollback service start, and native IPC confirmed recovery before the next
  plugin CLI call.
- **Independent change during preview:** With both outputs active, the preview moved eDP
  from (1920, 0) to (1920, 64). Native IPC then moved HDMI from (0, 0) to (0, 64).
  Restore returned eDP to (1920, 0) and kept HDMI at (0, 64). The test then restored
  the original HDMI-only layout.
- **HDMI unplug during preview:** After switching from HDMI-only to eDP-only, the HDMI cable
  was unplugged before recovery. Native IPC showed eDP remained the only active output.
  The plugin reported that HDMI was disconnected and that eDP was kept active because no
  replacement was available. After reconnecting HDMI, native IPC confirmed the original
  HDMI-only layout was restored.

Panel interaction and closing Noctalia during a physical-display preview remain untested in this run.
The nested panel and timer results are recorded separately below.

### Hardware regression checklist

Use a separate test seat with an internal panel (A), an external display (B), and an available TTY.
For each test, record the Niri and Noctalia versions, both connector names, and the output of
`niri msg --json outputs` before the preview, during it, and after recovery.

- Start from A-only with B connected. Preview B-only and use **Restore**. Verify that A is active again
  and B returns to its original disabled state. Repeat without confirming, close Noctalia, and query only
  native IPC until the 15-second timer restores the layout.
- Start from B-only. Preview A-only and unplug B before the timer expires. A must stay active,
  and the plugin must report that it could not restore B.
- Start with both displays active. Preview a move on A and move B through native IPC before selecting
  **Restore**. Verify that A returns to its original position and B retains its new position.

## Rollback and hotplug regression checks

- Start Noctalia with the compositor client available only on the session PATH, not on the user manager PATH.
  Open a preview, close Noctalia, and verify that the timer restores the layout even if the user manager has environment from another compositor.
- In a disposable Sway or Scroll session, replace the compositor at the same custom IPC socket during a preview.
  Old timers must not send layout commands to the new process.
- During a multi-step Niri preview or rollback, replace the compositor between two commands. The next
  write must be rejected on the connected socket even if the path was reused. Repeat for Niri's config reload,
  Hyprland IPC and Umbriel native IPC. External clients (Sway/Scroll messages, wlr-randr and wl-mirror)
  are checked at command boundaries; the plugin does not own those clients' socket connections.
- Apply a saved layout with one known display unplugged and a different display connected. The floating
  confirmation must separately show the missing saved display and the unmatched current one before Keep.
- After a retryable restore failure, leave the panel open past the retry deadline. The retry button must
  disappear on its own; changes to the other displays must not renew that deadline.
- Interrupt the original socket probe once when the timeout helper starts. The helper must not issue
  a layout write; if the same session becomes reachable, Retry can finish restoring within the original
  two-minute recovery window. A changed socket identity must still refuse the write and end the retry.
- On Niri, preview 90°, 180° and 270° and compare the IPC readback with the displayed angle; cancel each.
  Then enable a previously disabled output and interrupt later placement steps. Rollback may disable
  that output only if its live state still matches a recorded intermediate state and another output is active.
- Start Niri with a separate active configuration. When the plugin is given a different KDL path or cannot verify
  the path, it must not write that file. For a verified save, check both the new reload and the result after restart.
- On Labwc, Mango, or dwl, start Kanshi after applying a preview. If it prevents the plugin from restoring the
  previous layout, the panel must report that Kanshi is managing the outputs, not that restoration succeeded.
- Fail or interrupt Niri after it parks both displays during a position swap. Verify both displays return
  to usable positions and a newer independent edit survives.
- With Niri's on-demand VRR enabled, preview then cancel a scale change. Confirm the policy still works,
  and that the plugin only displays instantaneous VRR activity.
- Save different profiles in two Noctalia sessions sharing the same profile data. Each profile should
  survive; attempts to rename or delete a concurrently edited profile should report a conflict.
- Edit a layout without applying it. Replace a display on the same connector, or change the layout from
  outside the plugin. The old draft must be discarded or refused. A refresh with no layout change must retain it.

The automated tests use simulated compositor responses for these paths; repeat them on physical displays
before treating the results as hardware verification.

## Niri nested panel and persistence

- Niri 26.04 on Linux Wayland, with a nested Winit output and a separate KDL tree.
- Noctalia 5.6.0 in the nested session, with separate configuration, state, and plugin directories.
- The panel screenshot harness uses a private D-Bus without service auto-activation, separate XDG paths, and disabled theme synchronization.
- The host's eDP and HDMI outputs were queried read-only.

| Check | Result |
| --- | --- |
| Discover the plugin as a local source and open its Noctalia panel | Passed |
| Preview scale 1.25 and leave the included KDL unchanged | Passed |
| Wait for the systemd user unit after closing the panel and stopping nested Noctalia | Passed. The direct Niri IPC readback showed scale 1 before invoking the helper again |
| Keep scale 1.25, update the included output block and restart nested Niri | Passed. The restarted compositor reported scale 1.25 |
| Click Apply followed by Keep and save in the panel | Passed with pointer input on nested Niri. Apply changed the live position and left the included KDL unchanged. Keep and save wrote the position into the included file |
| Open the separate Display Settings tab on a two-output fixture | Passed. All monitor controls fit above Apply, and a pointer click toggled VRR in the draft |
| Confirm a profile preview after the original panel closes | Passed in nested Niri. The native confirmation layer remained visible, accepted a pointer click, saved the included configuration, and closed |
| Animate the profile confirmation countdown between full seconds | Passed. Pixel samples taken during the same displayed second showed the progress bar shrinking. Restore and Keep and save both responded during animation |
| Return to Arrangement after visiting Display Settings | Passed. After a nine-second tab switch, the canvas retained its socket and displayed the same pixels on the first capture after returning |
| Start and stop display duplication from the panel | Passed in nested Noctalia using a two-output Niri fixture and a real user-level systemd unit. The target and source arguments matched the selection, Stop stopped the unit, and the Niri configuration stayed unchanged |
| Apply and roll back a profile with two duplication targets | Passed with a three-output Niri fixture and two real user-level systemd units running a test executable. Confirming the group started both targets, canceling an extend-only preview retained them, a failed replacement restored the original group, and confirming an extend-only profile stopped both units |
| Review how the Extend profile affects a running duplication group | Passed in nested Noctalia. The Duplicate tab listed both active targets and the confirmation layer showed that saving would stop duplication |
| Run wl-mirror against two physical displays | Pending. Fedora wl-mirror 0.18.5 was installed and its executable and fullscreen-target options checked |
| Add the status-bar widget and click its monitor icon | Passed in nested Noctalia. One click opened the panel and a second click closed it |
| Show the pending preview and countdown in Noctalia | Passed. See the linked countdown screenshot in the README |
| Render the arrangement with two numbered outputs | Passed in nested Noctalia using fixture IPC data |
| Drag a display into another display and release | Passed. The overlapping drop left the draft unchanged |
| Drag the right display below the left display | Passed. A virtual pointer exercised the actual Noctalia control, and the tiles snapped top-to-bottom in the draft |
| Identify an enabled output | Passed. The native layer displayed the canvas number on the nested Niri output and disappeared after the timeout |
| Validate a candidate with an output containing both `off` and `scale` | Passed |
| Apply multi-output commands and resolve profile matches on real hardware | Pending |
| Exercise monitor hotplug during rollback | Passed for HDMI unplug during an HDMI-only to eDP-only preview on physical Niri 26.04 |
| Exercise VRR hardware and Niri 25.11 | Pending |

The automated tests cover fractional geometry, exact refresh formatting, overlap, the last-output guard, multi-output command ordering, rollback failure isolation, stale timers, top-level includes, ambiguous identifiers, byte-preserving edits, backups, and invalid or concurrently changed configurations.

## Hyprland 0.57.2

Verified in an isolated compositor with a nested Wayland output and two Hyprland headless outputs. Noctalia 5.6.0 ran with separate configuration and state during panel testing.

- Previewed a three-output arrangement including 125% scale, checked compositor readback and restored the original layout on cancel.
- Started and saved a native group with two mirror targets. Both targets returned after restarting the compositor and recreating the virtual outputs.
- Let the 15-second systemd timer fire without the panel. Direct IPC readback confirmed the original mirror group was restored before the helper was queried.
- Removed a mirror target during a preview. The helper restored the surviving target and closed the transaction.
- Forced a conflicting monitor rule during reload. Confirmation failed, the original managed file was recovered byte for byte, and the previous live layout returned.
- Opened Profiles in Noctalia, previewed Extend and verified the floating confirmation remained visible after the panel closed.

Physical Hyprland displays and releases other than 0.57.2 remain untested.

Run from the plugin directory:

```sh
python3 -m unittest discover -s tests -v
noctalia plugins lint .
```

Run the official community validator from a staging directory whose immediate child is this plugin checkout.

## Umbriel hardware testing (pending)

Use a throwaway Umbriel configuration and keep a TTY available. Write access is opt-in (see the README). Use the laptop panel plus one external display; record the Umbriel, Noctalia and `wlr-randr` versions.

| Test | Expected result |
| --- | --- |
| Read both outputs; unplug and reconnect the external display; let its DPMS sleep | Inventory refreshes; asleep and disabled are distinct |
| Preview resolution/refresh, fractional scale, rotation and a negative coordinate; cancel | Umbriel reports the chosen preview, then the exact pre-preview layout |
| Preview disabling one output; try disabling the last one | The first is recoverable; the last-output change is rejected before apply |
| Close the panel and stop Noctalia during preview; wait 15 seconds | An independent timer restores the layout; verify with `umbriel outputs --json` |
| Confirm without a managed include | The layout is kept only for this session; no TOML changes |
| With a managed include, confirm and restart Umbriel | Only the dedicated include is changed; the layout survives the restart |
| Edit the managed include externally, arrange a higher-priority conflict, or unplug a display during preview | No silent overwrite or false “saved”; restore surviving displays where possible |
| On a VRR-capable screen, preview each policy, open fullscreen, cancel, then save and restart | Policy and current adaptive-sync activity are distinct; cancel restores the prior override and a managed save persists the selected policy |
| Duplicate to one or more targets, switch workspaces, close one mirror, and unplug source/target | Copies appear fullscreen on the requested outputs; unrelated windows and mirror units are not stopped; visible-workspace limitations are expected |
| Save a profile and apply it after changing layout | The saved layout is previewed; the existing layout can still be restored |

Automated tests use fixtures and simulated commands; this matrix is not a live pass record.


## Sway hardware testing (pending)

Use an isolated Sway session or keep a TTY available. The first implementation is session-only; keep a copy of the Sway configuration for a byte-for-byte check.

| Test | Expected result |
| --- | --- |
| Read laptop and external displays, then unplug/reconnect and wake from DPMS | The inventory refreshes; asleep and disabled are separate |
| Preview a supported fractional scale, rotation, negative position and non-integer refresh rate | Readback matches; Restore returns to the previous layout |
| Preview swapping internal-only to external-only | The replacement is verified on before the other display is turned off |
| Disable the final output, try a user-defined custom mode, or unplug the replacement during preview | The unsafe change is rejected or rolled back; no silent success |
| Stop Noctalia mid-preview and wait 15 seconds | The timer restores the layout without needing the panel; verify through `swaymsg -t get_outputs` |
| Reapply a profile after a restart and toggle VRR on a capable output | Session settings and advertised capability are correct; the Sway config remains unchanged |

The disposable VM retest verified command execution, Restore, and timer rollback on one VirtIO DRM output.


## Scroll hardware testing (pending)

Follow the Sway runtime checklist in a separate Scroll session using `scrollmsg -t get_outputs`. Check that the panel uses the Scroll profile list and that the timer restores the layout after the panel closes. Test with the standard socket and a custom `SCROLLSOCK` where applicable. After restart, compare the config byte for byte and reapply a saved profile. The disposable VM retest exercised Scroll separately from Sway on one VirtIO DRM output.


## Labwc hardware testing (pending)

Use `wlr-randr` 0.5 or newer, a laptop panel plus external monitor, and a spare TTY. Check both default read-only and opt-in edit mode.

| Test | Expected result |
| --- | --- |
| Plug and unplug the external monitor | Inventory updates within a poll; no invented DPMS state |
| Preview advertised refresh, negative position, rotation and fractional scale | The dry run succeeds before changing outputs; readback agrees |
| Close Noctalia or wait 15 seconds without keeping the preview | The independent timer restores the previous layout |
| Try editing with own Kanshi instance running, or unplug during a preview | Refuses concurrent ownership; reports interruption instead of silently keeping new settings |
| Keep the layout, restart Labwc, then reapply a saved profile | Compositor config files are unchanged; the Noctalia preset remains available |

The disposable VM retest verified nested inventory and single-output VirtIO DRM rollback. Physical hardware testing is pending.


## Mango hardware testing (pending)

Use a Mango session with `wlr-randr` 0.5+ and a separate external monitor. Verify the default inventory with no opt-in, then exercise edits with `NOCTALIA_MANGO_EDIT=1`.

- Preview geometry, rotation, scale, mode and fractional refresh on two awake heads; cancel and repeat with a 15-second timeout.
- Confirm a layout and verify the Mango config and monitor rules remain unchanged; after restarting Mango, check that the saved Noctalia layout profile still exists.
- Repeat with an asleep or disabled head and with Kanshi running: the plugin must decline before sending a protocol test. Confirm the panel does not offer output toggles or built-in switch presets.
- Disconnect during a preview, then verify that the timer never crosses into a replacement Mango session. Inspect live modes with `wlr-randr --json`.

The disposable VM retest verified nested inventory and single-output VirtIO DRM rollback. Physical hardware testing, including hotplug, is pending.


## dwl hardware testing (pending)

Use a stock build with its output-management protocol and `wlr-randr` 0.5+. If testing a patched build too, record which source revision and output patches were used.

- Start Noctalia in dwl and verify the separate inventory/profile namespace. With no dwl marker and only a generic wlroots environment, the adapter must not claim the session.
- With `NOCTALIA_DWL_EDIT=1`, preview position, scale, rotation and an advertised mode on awake outputs. Cancel, then repeat while closing Noctalia and verify a timeout with `wlr-randr --json`.
- Sleep or disable one connected display before another preview. The plugin must refuse the batch before asking the compositor to test it.
- Confirm a layout and restart dwl. Noctalia retains its own preset, but dwl still starts from its existing compiled configuration; no source file or binary changes.

The disposable VM retest used stock dwl 0.9 for nested inventory and single-output VirtIO DRM rollback. Physical hardware and patched builds remain untested.


## KDE Plasma Wayland hardware testing (pending)

Use Plasma 6 Wayland with `kscreen-doctor`, and install the KScreen settings module to test the shortcut. Compare the panel with `kscreen-doctor --json` while changing scale, rotation, or mode from KDE System Settings. Verify unplug/connect, existing duplication, and the configured VRR policy. A disabled display should be retained, a disconnected one excluded, and X11 should not activate this adapter. The shortcut must open native Display Settings; the plugin must not send output set commands or touch `kwinoutputconfig.json`.

## Adapter capability matrix

See the [compositor support matrix](../README.md#compositor-support) for preview, persistence, duplication, and VRR capabilities.
