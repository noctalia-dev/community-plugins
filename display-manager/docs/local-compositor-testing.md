# Local compositor testing

Run the regression suite from the repository root in an environment that allows local Unix sockets. Put the Luau CLI on PATH to include the service and confirmation tests.

```sh
python3 -m unittest discover -s tests -v
noctalia plugins lint .
```

## Nested smoke tests

Use a disposable VM with a working Wayland desktop, a systemd user session, and `dbus-daemon`. Install the compositor and its native client **in the VM**. Run one smoke test at a time so its logs and session lifecycle can be attributed to one process. Use a VM snapshot for destructive display tests and recovery.

```sh
python3 scripts/compositor-smoke.py niri --test-vm --require-preview
python3 scripts/compositor-smoke.py sway --test-vm --keep
python3 scripts/compositor-smoke.py kde --test-vm
```

The script starts a nested compositor with temporary XDG paths and a private session bus without service activation. It waits up to 30 seconds for inventory and compares the connector names with native IPC. For writable backends with a usable mode, it checks a scale preview, explicit Restore, and the 15-second timer. While waiting for the timer, it queries native IPC only. After recovery, it verifies that the plugin reports the original layout for every output.

The runner checks the read-only default where applicable. If a known unadvertised mode blocks preview, it verifies that native output state stayed the same and reports `SKIP` for preview and rollback. Use `--require-preview` to make skipped write coverage fail the run for writable backends.

`--outputs 1` or `--outputs 2` sets the minimum number of outputs. The wlroots launchers also use it as their nested output count. `--keep` retains the temporary directory after a successful run. A failed run prints its compositor log path. Add `--launch COMMAND ARG...` as the last option to override the launch command for a local build.

Install these commands before running the corresponding case.

- `niri` uses Niri's IPC and a temporary KDL file. Its nested backend supplies one Winit output.
- `hyprland` uses `Hyprland` and `hyprctl` 0.57.2 with Lua configuration. The runner enrolls the nested outputs in a temporary managed file and chooses a scale compatible with the output dimensions. A DRM-backed Niri parent worked in the Fedora VM.
- `umbriel` uses `umbriel` and `wlr-randr`. It checks the default inventory and then enables edits for the CLI.
- `sway` uses `sway` and `swaymsg`. `scroll` uses `scroll` and `scrollmsg`. Verify each independently, including custom Scroll sockets when relevant.
- `labwc`, `mango`, and `dwl` use the named compositor and `wlr-randr` 0.5 or newer. Mango edits require the compositor's IPC socket.
- `kde` uses `kwin_wayland` and `kscreen-doctor`. The smoke test covers read-only inventory. Test the native display settings shortcut in a full Plasma Wayland VM with the KScreen module installed.

## DRM smoke tests

Some nested wlroots outputs report a custom mode or a refresh rate of zero. To exercise the write paths they skip, give the VM a virtual GPU that supports DRM mode setting. The Fedora test VM used VirtIO GPU with VirGL. Log in through the VM's active text console, before starting another compositor on that seat. The runner uses the guest's logind session to obtain DRM access.

```sh
for compositor in sway scroll labwc dwl mango umbriel; do
    python3 scripts/compositor-smoke.py "$compositor" --test-vm --drm --require-preview
done
```

From a guest SSH session, `loginctl` can report an active session without a local seat. Use the VM console for `--drm`. Use `--outputs 2` when the guest exposes two connected outputs.

If the target compositor is already running on a disposable guest seat, run the smoke test from a terminal inside it with `--test-vm --current-session`. For Hyprland, first prepare the guest's managed Lua file using the [Hyprland setup](setup.md#enable-hyprland-display-changes).

Use a separate test seat with physical outputs for hardware checks. See the [backend-specific checklists](verification.md) for persistence, profiles, hotplug, DPMS, VRR and mirroring.

## Noctalia panel checks

In the disposable guest session, start Noctalia with the guest compositor's environment. Register the checkout as a local plugin source and open its panel using the [installation commands](../README.md#install). Apply the opt-ins from [compositor setup](setup.md) before launching Noctalia.

On a writable backend with advertised modes, change the scale, verify the native state, and select **Restore**. Repeat the preview and close Noctalia. Use native IPC to verify the old scale returns after 15 seconds. Check **Keep** and reload the compositor only on the backend's disposable configuration. On a read-only backend, compare the detected displays with the native tool and check that the panel offers the documented actions.

## Session isolation

A separate Wayland socket alone still permits side effects through the user service manager. A local Mango build included an exit command that stopped `graphical-session.target`. A trial that shared the desktop's systemd user socket ended the running Niri session. Keep the graphical test in a disposable VM. Launch the compositor with private runtime and D-Bus paths. The runner gives only the plugin's timer commands access to the guest user manager.
