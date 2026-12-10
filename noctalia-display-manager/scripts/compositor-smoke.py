#!/usr/bin/env python3
"""Check a compositor adapter in a disposable Wayland VM."""
import argparse
from contextlib import contextmanager
import json
import math
import os
from pathlib import Path
import select
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
import time

CLI = (sys.executable, str(Path(__file__).resolve().parents[1] / "display_manager.py"))
NATIVE = {
    "niri": ("niri", "msg", "--json", "outputs"),
    "hyprland": ("hyprctl", "-j", "monitors", "all"),
    "umbriel": ("umbriel", "outputs", "--json"),
    "sway": ("swaymsg", "-t", "get_outputs", "-r"),
    "scroll": ("scrollmsg", "-t", "get_outputs", "-r"),
    "labwc": ("wlr-randr", "--json"),
    "mango": ("wlr-randr", "--json"),
    "dwl": ("wlr-randr", "--json"),
    "kde": ("kscreen-doctor", "--json"),
}
OPT_IN = {name: f"NOCTALIA_{name.upper()}_EDIT" for name in ("umbriel", "labwc", "mango", "dwl")}
WLROOTS = {"umbriel", "sway", "scroll", "labwc", "mango", "dwl"}
IPC = {
    "niri": ("NIRI_SOCKET", "niri.*.sock"),
    "sway": ("SWAYSOCK", "sway-ipc.*.sock"),
    "scroll": ("SCROLLSOCK", "scroll-ipc.*.sock"),
    "mango": ("MANGO_INSTANCE_SIGNATURE", "mango-*.sock"),
    "umbriel": ("UMBRIEL_SOCKET", "umbriel-{display}.sock"),
    "hyprland": ("HYPRLAND_INSTANCE_SIGNATURE", "hypr/*/.socket.sock"),
}
INHERITED = {
    "DISPLAY", "WAYLAND_DISPLAY", "WAYLAND_SOCKET", "NIRI_CONFIG", "LABWC_PID", "KSCREEN_BACKEND",
    "WLR_BACKENDS", "WLR_WL_OUTPUTS", "WLR_HEADLESS_OUTPUTS", "AQ_BACKENDS",
    "SWAYSOCK", "SCROLLSOCK", "NIRI_SOCKET", "HYPRLAND_INSTANCE_SIGNATURE",
    "MANGO_INSTANCE_SIGNATURE", "UMBRIEL_SOCKET",
    "QT_QPA_PLATFORMTHEME", "QT_STYLE_OVERRIDE",
}


def run(command, env, *, timeout=8):
    result = subprocess.run(command, env=env, capture_output=True, text=True, timeout=timeout)
    if result.returncode:
        raise ValueError(result.stderr.strip() or result.stdout.strip() or f"{command[0]} exited {result.returncode}")
    return result.stdout


def require(condition, message):
    if not condition:
        raise ValueError(message)


def launch_command(name, root, env):
    config = root / "config"
    if name == "niri":
        kdl = config / "niri.kdl"
        kdl.write_text('output "winit" {\n    scale 1.0\n}\n')
        env["NIRI_CONFIG"] = str(kdl)
        return ["niri", "-c", str(kdl)]
    if name in ("sway", "scroll"):
        conf = config / name
        conf.write_text("xwayland disable\n")
        return [name, "-c", str(conf)]
    if name == "labwc":
        return ["labwc", "-C", str(config)]
    if name == "kde":
        return ["kwin_wayland", "--wayland-display", env["WAYLAND_DISPLAY"],
                "--socket", "wayland-test", "--output-count", "2", "--no-lockscreen"]
    if name == "hyprland":
        folder = config / "hypr"
        folder.mkdir()
        (folder / "noctalia-displays.lua").touch()
        lua = folder / "hyprland.lua"
        lua.write_text('hl.config({debug = {enable_stdout_logs = true}})\n'
                       'require("noctalia-displays")\n')
        return ["Hyprland", "--config", str(lua)]
    if name == "mango":
        (config / "mango").mkdir()
        (config / "mango" / "config.conf").touch()
    if name == "umbriel":
        conf = config / "umbriel.toml"
        conf.touch()
        return ["umbriel", "-c", str(conf)]
    return [name]


def ready(name, runtime, env, process):
    last_error = "Waiting for Wayland and compositor IPC sockets"
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline:
        require(process.poll() is None, f"Compositor exited with code {process.returncode}")
        displays = [path for path in runtime.glob("wayland-*") if path.is_socket() and not path.is_symlink()]
        require(len(displays) <= 1, "Ambiguous inner Wayland display")
        if displays:
            display = displays[0].name
            client = {**env, "WAYLAND_DISPLAY": display, "QT_QPA_PLATFORM": "wayland"}
            if name == "labwc":
                client["LABWC_PID"] = str(process.pid)
            if name in IPC:
                variable, pattern = IPC[name]
                paths = [p for p in runtime.glob(pattern.format(display=display))
                         if p.is_socket() and p.resolve().is_relative_to(runtime)]
                require(len(paths) <= 1, f"Ambiguous {name} IPC socket")
                if not paths and name != "mango":
                    time.sleep(.2)
                    continue
                if paths:
                    client[variable] = paths[0].parent.name if name == "hyprland" else str(paths[0])
            try:
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    break
                view = json.loads(run((*CLI, "view"), client, timeout=min(8, remaining)))
                require(view["compositor"] == name, f"Expected {name}, got {view['compositor']}")
                if view["detected"]:
                    return client, view
                last_error = f"{name} did not report any outputs"
            except (ValueError, subprocess.TimeoutExpired) as error:
                last_error = str(error)
        time.sleep(.2)
    raise ValueError(f"{name} startup timed out: {last_error}")


def native_outputs(name, env):
    data = json.loads(run(NATIVE[name], env))
    if name == "niri":
        return {key: row.get("logical") for key, row in data.items()}
    if name == "kde":
        data = [row for row in data["outputs"] if row["connected"]]
    elif name == "umbriel" and isinstance(data, dict):
        data = data["ok"]
    return {row["name"]: row for row in data if row["name"] != "FALLBACK"}


def verify(name, env, view, count, require_preview, *, enroll_hyprland=False):
    native = native_outputs(name, env)
    require(len(native) >= count, f"Expected at least {count} outputs, found {sorted(native)}")
    require(set(native) == set(view["detected"]), "Plugin and native output names differ")
    print(f"PASS {name} inventory ({', '.join(sorted(native))})", flush=True)
    if name == "kde" or name in OPT_IN:
        require(not view["capabilities"]["edit"], "Expected read-only inventory by default")
        print(f"PASS {name} default read-only capability", flush=True)
    if name == "kde":
        require(view["capabilities"].get("nativeSettings") == "kde", "Missing KDE settings capability")
        print(f"INFO {name} settings launcher available: {view['capabilities']['nativeSettingsAvailable']}",
              flush=True)
        return
    if name in OPT_IN:
        env = {**env, OPT_IN[name]: "1"}
        view = json.loads(run((*CLI, "view"), env))
    require(view["capabilities"]["edit"], "Backend did not enable editing")
    if name == "hyprland" and enroll_hyprland:
        managed = Path(env["XDG_CONFIG_HOME"]) / "hypr" / "noctalia-displays.lua"
        managed.write_text(run((*CLI, "hypr-template"), env))
        run(("hyprctl", "reload"), env)
        view = json.loads(run((*CLI, "view"), env))
    require(not view["pending"], "Finish the existing display preview before running a smoke test")

    current = view["current"]
    enabled = [key for key, state in current.items() if state["enabled"]]
    require(len(enabled) >= count, f"Expected at least {count} active outputs")
    output = max(enabled, key=lambda key: current[key]["x"] + current[key]["width"])
    before = current[output]["scale"]
    detected = view["detected"][output]
    mode = detected["current_mode"]
    after = 1.25 if before != 1.25 else 1
    if name == "hyprland" and mode is not None:
        # Hyprland requires the scaled mode dimensions to be whole pixels.
        size = detected["modes"][mode]
        after = next(scale for scale in (1.25, 1, 2, .5)
                     if scale != before and all((size[axis] / scale).is_integer()
                                                for axis in ("width", "height")))
    edit = json.dumps({output: {"scale": after}})

    def at_scale(scale):
        row = native_outputs(name, env)[output]
        return math.isclose(float(row["scale"]), scale, abs_tol=.01)

    require(at_scale(before), "Plugin and native initial scales differ")
    unadvertised = (mode is None or detected.get("is_custom_mode")
                    or detected["modes"][mode]["refresh_rate"] == 0)
    pending_id = None
    try:
        for action in ("restore", "timeout"):
            try:
                reply = json.loads(run((*CLI, "preview", edit), env))
            except ValueError as error:
                nested_mode_guard = (unadvertised and action == "restore" and name in WLROOTS
                                     and str(error).startswith(("Cannot safely ", "Cannot reliably restore ")))
                if not nested_mode_guard:
                    raise
                require(native_outputs(name, env) == native, "Refused preview changed native outputs")
                status = json.loads(run((*CLI, "view"), env))
                require(not status["pending"], "Refused preview left a pending transaction")
                print(f"PASS {name} refused an unadvertised mode ({error})", flush=True)
                print(f"SKIP {name} preview and rollback require an advertised mode", flush=True)
                require(not require_preview, "Preview and rollback were required")
                return
            pending = reply.get("pending")
            require(pending, "Preview did not create a transaction")
            pending_id = pending["id"]
            require(at_scale(after), "Native readback did not match the preview")
            if action == "restore":
                run((*CLI, "restore", json.dumps({"id": pending_id})), env)
            # In the timeout case only native IPC runs while we wait, so the
            # plugin's foreground overdue-preview recovery cannot pass the test.
            deadline = time.monotonic() + (23 if action == "timeout" else 3)
            while not at_scale(before):
                require(time.monotonic() < deadline, f"{action} did not restore the native scale")
                time.sleep(.25)
            status = json.loads(run((*CLI, "view"), env))
            require(not status["pending"] and status["status"] == "restored",
                    f"Unexpected status after {action}: {status['status']}")
            restored = status["current"]
            changed = sorted(key for key in current.keys() | restored.keys()
                             if current.get(key) != restored.get(key))
            require(not changed, f"{action} did not restore the original layout on {', '.join(changed)}")
            pending_id = None
            print(f"PASS {name} {action} ({output} scale {before:g} -> {after:g} -> {before:g})", flush=True)
    finally:
        if pending_id is not None:
            try:
                run((*CLI, "restore", json.dumps({"id": pending_id})), env)
            except (OSError, ValueError, subprocess.TimeoutExpired):
                pass


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("compositor", choices=NATIVE)
    parser.add_argument("--outputs", type=int, choices=(1, 2), help="Minimum number of outputs")
    parser.add_argument("--launch", nargs=argparse.REMAINDER, help="Override the compositor launch command, last option")
    parser.add_argument("--keep", action="store_true", help="Keep logs and test state after a successful run")
    parser.add_argument("--require-preview", action="store_true", help="Fail when a writable backend skips preview")
    parser.add_argument("--test-vm", action="store_true", help="Confirm this is a disposable VM session")
    session_mode = parser.add_mutually_exclusive_group()
    session_mode.add_argument("--current-session", action="store_true",
                              help="Use the current disposable VM compositor")
    session_mode.add_argument("--drm", action="store_true",
                              help="Launch a wlroots compositor from an active guest text console")
    args = parser.parse_args()
    name = args.compositor
    require(args.test_vm and subprocess.call(("systemd-detect-virt", "--quiet", "--vm")) == 0,
            "Run this test in a disposable Wayland VM with --test-vm")
    if args.drm:
        require(name in WLROOTS, "--drm is available for wlroots backends")
        session = os.environ.get("XDG_SESSION_ID")
        require(session, "Log into an active text console in the VM")
        properties = run(("loginctl", "show-session", session, "-p", "Active",
                          "-p", "Seat", "-p", "Type"), os.environ)
        state = dict(line.split("=", 1) for line in properties.splitlines() if "=" in line)
        require(state.get("Active") == "yes" and state.get("Seat") and state.get("Type") == "tty",
                "Log into an active text console in the VM")
    else:
        parent = Path(os.environ["XDG_RUNTIME_DIR"]) / os.environ["WAYLAND_DISPLAY"]
        require(parent.is_socket(), "Run from a Wayland desktop with a named parent socket")
    if args.current_session:
        require(not args.launch and not args.keep, "--current-session cannot be combined with --launch or --keep")
        client = {**os.environ, "QT_QPA_PLATFORM": "wayland"}
        for variable in OPT_IN.values():
            client.pop(variable, None)
        view = json.loads(run((*CLI, "view"), client))
        require(view["compositor"] == name, f"Expected {name}, got {view['compositor']}")
        verify(name, client, view, args.outputs or 1, args.require_preview)
        return 0
    root = Path(tempfile.mkdtemp(prefix="ndm-", dir="/tmp"))
    runtime = root / "run"
    runtime.mkdir(mode=0o700)
    env = {key: value for key, value in os.environ.items()
           if key not in INHERITED and not key.startswith("NOCTALIA_")}
    for kind in ("config", "cache", "data", "state"):
        (root / kind).mkdir()
        env[f"XDG_{kind.upper()}_HOME"] = str(root / kind)
    env.update(XDG_RUNTIME_DIR=str(runtime), XDG_SESSION_TYPE="wayland",
               XDG_SESSION_DESKTOP=name, XDG_CURRENT_DESKTOP=name,
               RUST_LOG="niri=info")
    count = args.outputs or (1 if args.drm or name in ("niri", "hyprland") else 2)
    if args.drm:
        env.update(LIBSEAT_BACKEND="logind", WLR_BACKENDS="drm,libinput")
        env.setdefault("WLR_RENDERER", "gles2")
    else:
        env["WAYLAND_DISPLAY"] = str(parent)
        if name in WLROOTS:
            env.update(WLR_BACKENDS="wayland", WLR_WL_OUTPUTS=str(count))
    launch = args.launch or launch_command(name, root, env)
    log = root / "compositor.log"
    try:
        with log.open("w") as stream, private_bus(root, env, stream) as address:
            env["DBUS_SESSION_BUS_ADDRESS"] = address
            process = subprocess.Popen(launch, env=env, stdout=stream, stderr=subprocess.STDOUT,
                                       start_new_session=True)
            try:
                client, view = ready(name, runtime, env, process)
                if name != "kde":
                    client["PATH"] = client_path(root, client)
                verify(name, client, view, count, args.require_preview, enroll_hyprland=True)
            finally:
                stop(process)
    except (KeyError, OSError, ValueError, subprocess.TimeoutExpired) as error:
        print(f"FAIL {name}: {error}\nLog: {log}", file=sys.stderr)
        return 1
    if args.keep:
        print(f"Logs: {root}")
    else:
        shutil.rmtree(root)
    return 0


def client_path(root, env):
    # Only the plugin subprocesses get the real guest user manager. The
    # compositor and its exit hooks keep their private runtime and bus.
    folder = root / "client-bin"
    folder.mkdir()
    user_runtime = shlex.quote(os.environ["XDG_RUNTIME_DIR"])
    for program in ("systemd-run", "systemctl"):
        binary = shutil.which(program, path=env["PATH"])
        require(binary, f"{program} is required for rollback")
        wrapper = folder / program
        wrapper.write_text(f'#!/bin/sh\nunset DBUS_SESSION_BUS_ADDRESS\n'
                           f'export XDG_RUNTIME_DIR={user_runtime}\nexec {shlex.quote(binary)} "$@"\n')
        wrapper.chmod(0o700)
    return f'{folder}:{env["PATH"]}'


@contextmanager
def private_bus(root, env, log):
    config = root / "dbus.conf"
    config.write_text(f"""<busconfig>
  <type>session</type>
  <listen>unix:tmpdir={root}</listen>
  <policy context="default">
    <allow send_destination="*" eavesdrop="true"/>
    <allow eavesdrop="true"/>
    <allow own="*"/>
  </policy>
</busconfig>
""")
    daemon = subprocess.Popen(("dbus-daemon", "--nofork", "--print-address=1",
                               f"--config-file={config}"), env=env, stdout=subprocess.PIPE,
                              stderr=log, text=True, start_new_session=True)
    try:
        require(select.select([daemon.stdout], [], [], 5)[0], "Timed out starting the private D-Bus")
        address = daemon.stdout.readline().strip()
        require(address, "Could not start the private D-Bus")
        yield address
    finally:
        daemon.stdout.close()
        stop(daemon)


def stop(process):
    try:
        os.killpg(process.pid, signal.SIGTERM)
    except ProcessLookupError:
        pass
    try:
        process.wait(timeout=4)
    except subprocess.TimeoutExpired:
        os.killpg(process.pid, signal.SIGKILL)
        process.wait()


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (KeyError, OSError, ValueError, subprocess.TimeoutExpired) as error:
        sys.exit(f"FAIL: {error}")
