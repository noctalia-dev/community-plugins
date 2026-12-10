"""Hyprland 0.57.2 IPC and opt-in Lua display configuration."""
import hashlib
import json
import math
import os
from pathlib import Path
import re
import socket
import stat
import time

from .config_editor import atomic, read
from .process import SocketBudget, available_timeout, check_deadline, preview_active
from .rollback_session import session_pinned, verify_connected
from .state import validate_plan

VERSION = "0.57.2"
TRANSFORMS = ("Normal", "_90", "_180", "_270", "Flipped", "Flipped90", "Flipped180", "Flipped270")
RULE_TRANSFORMS = ("normal", "90", "180", "270", "flipped", "flipped-90", "flipped-180", "flipped-270")
HEADER = "-- Noctalia Display Manager v1\n"
MODE = re.compile(r"(\d+)x(\d+)@(\d+(?:\.\d+)?)(?:Hz)?$")
NAME = re.compile(r"[A-Za-z0-9_.-]+")


def instance_path():
    signature = os.environ.get("HYPRLAND_INSTANCE_SIGNATURE", "")
    if not NAME.fullmatch(signature) or signature in (".", ".."):
        return None
    path = Path(os.environ["XDG_RUNTIME_DIR"]) / "hypr" / signature
    lock = path / "hyprland.lock"
    if not lock.is_file():
        return None
    lines = read(lock).splitlines()
    display = Path(os.environ.get("WAYLAND_DISPLAY", "")).name
    if len(lines) != 2 or not display or lines[1] != display:
        return None
    return path


def ipc(path, request):
    with socket.socket(socket.AF_UNIX) as connection:
        if preview_active() or session_pinned():
            budget = SocketBudget(connection, 4)
            budget.connect(str(path))
            verify_connected(connection, path)
            budget.sendall(request.encode())
            return budget.read_all().decode().strip()
        connection.settimeout(4)
        connection.connect(str(path))
        connection.sendall(request.encode())
        with connection.makefile("rb") as reply:
            return reply.read().decode().strip()


def parse_mode(text):
    match = MODE.fullmatch(text)
    if not match:
        return None
    width, height, refresh = match.groups()
    return int(width), int(height), round(float(refresh) * 1000)


def normalize(monitors):
    names = {str(row["id"]): row["name"] for row in monitors if not row["disabled"]}
    outputs = {}
    for row in monitors:
        name = row["name"]
        if not NAME.fullmatch(name) or name == "FALLBACK":
            continue
        modes = list(dict.fromkeys(mode for text in row["availableModes"] if (mode := parse_mode(text))))
        active = not row["disabled"]
        index = None
        logical = None
        if active:
            current = row["width"], row["height"], round(row["refreshRate"] * 1000)
            if current not in modes:
                modes.insert(0, current)
            index = modes.index(current)
            scale, angle = row["scale"], row["transform"]
            width, height = current[:2]
            if angle % 2:
                width, height = height, width
            logical = {"x": row["x"], "y": row["y"], "scale": scale, "transform": TRANSFORMS[angle],
                       "width": math.floor(width / scale + .5), "height": math.floor(height / scale + .5)}
        mirror_id = row["mirrorOf"]
        if mirror_id != "none" and mirror_id not in names:
            raise ValueError("Hyprland reported a mirror without a connected source")
        outputs[name] = {"name": name, "make": row["make"], "model": row["model"], "serial": row["serial"] or None,
                         "current_mode": index, "logical": logical, "mirror": names.get(mirror_id, ""),
                         "modes": [{"width": w, "height": h, "refresh_rate": hz, "is_preferred": i == 0}
                                   for i, (w, h, hz) in enumerate(modes)]}
    return outputs


def rule(name, state):
    if not NAME.fullmatch(name):
        raise ValueError(f"Unsupported Hyprland output name: {name}")
    items = [f"output = {json.dumps(name)}"]
    if state["enabled"]:
        if not MODE.fullmatch(state["mode"]):
            raise ValueError(f"Unsupported Hyprland mode: {state['mode']}")
        mirror = state.get("mirror", "")
        if mirror and not NAME.fullmatch(mirror):
            raise ValueError("Invalid Hyprland mirror source")
        scale = state["scale"]
        if type(scale) not in (int, float) or not 0 < scale <= 10:
            raise ValueError("Invalid Hyprland scale")
        items.extend((f'mode = "{state["mode"]}"', f'position = "{int(state["x"])}x{int(state["y"])}"',
                      f"scale = {scale}", f'transform = {RULE_TRANSFORMS.index(state["transform"])}',
                      f"mirror = {json.dumps(mirror)}"))
    else:
        items.append("disabled = true")
    return "hl.monitor({ " + ", ".join(items) + " })"


def render(states):
    data = json.dumps(states, sort_keys=True, ensure_ascii=True, separators=(",", ":"))
    token = hashlib.sha256(data.encode()).hexdigest()
    rendered = [HEADER.rstrip(), "-- " + data,
                'noctalia_display_config_path = debug.getinfo(1, "S").source:sub(2)',
                f'noctalia_display_config_token = "{token}"']
    ordered = sorted(states, key=lambda name: (not states[name]["enabled"], bool(states[name].get("mirror")), name))
    rendered.extend(rule(name, states[name]) for name in ordered)
    return "\n".join(rendered) + "\n", token


class Hyprland:
    def __init__(self, instance):
        self.instance = instance
        config = Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config")
        self.path = (config / "hypr/noctalia-displays.lua").absolute()

    def request(self, request):
        return ipc(self.instance / ".socket.sock", request)

    def verify_version(self):
        build = json.loads(self.request("j/version"))
        version = build.get("version", "").removeprefix("v")
        if version != VERSION:
            raise ValueError(f"Experimental Hyprland support requires {VERSION} (found {version or 'unknown'})")

    def outputs(self):
        return normalize(json.loads(self.request("j/monitors all")))

    def event_lines(self):
        with socket.socket(socket.AF_UNIX) as connection:
            connection.connect(str(self.instance / ".socket2.sock"))
            with connection.makefile("r", encoding="utf-8") as events:
                for line in events:
                    if line.startswith(("monitoradded>>", "monitorremoved>>", "configreloaded>>")):
                        yield "outputs"

    def group(self, detected):
        targets = {name: output["mirror"] for name, output in detected.items() if output["mirror"]}
        if len(set(targets.values())) > 1:
            raise ValueError("Multiple independent Hyprland mirror groups are outside the managed layout")
        return {"source": next(iter(targets.values())), "targets": sorted(targets)} if targets else None

    def check_group(self, plan, enabled):
        return validate_plan(plan, enabled) if plan else None

    def config(self):
        try:
            if self.path.is_symlink() or (self.path.exists() and not self.path.is_file()):
                raise ValueError("The Hyprland display configuration must be a regular generated file")
            text = read(self.path)
        except FileNotFoundError as exc:
            raise ValueError("Enable the generated Hyprland display configuration before changing outputs") from exc
        if not text.startswith(HEADER):
            raise ValueError("The Hyprland display configuration was not generated by this plugin")
        states = json.loads(text.splitlines()[1][3:])
        expected, token = render(states)
        if text != expected or self.errors() or self.loaded_config() != f"{self.path}\n{token}":
            raise ValueError("The managed Hyprland display configuration changed or is not loaded")
        return states, text

    def loaded_config(self):
        return self.request('/repl return tostring(noctalia_display_config_path) .. "\\n" .. tostring(noctalia_display_config_token)')

    def errors(self):
        return [message for message in json.loads(self.request("j/configerrors")) if message.strip()]

    def apply(self, wanted, touched):
        commands = [rule(name, wanted[name]) for name in sorted(touched, key=lambda name: (
            not wanted[name]["enabled"], bool(wanted[name].get("mirror")), name))]
        if commands:
            reply = self.request("/eval " + "\n".join(commands))
            if reply != "ok":
                raise ValueError(f"Hyprland rejected the display preview: {reply}")

    def reload(self):
        reply = self.request("/reload")
        if reply != "ok":
            raise ValueError(f"Hyprland could not reload: {reply}")

    def wait_for(self, condition, error):
        for _ in range(14):
            if condition():
                return
            time.sleep(available_timeout(.15))
            check_deadline()
        raise ValueError(error)

    def write(self, states, expected_source, transaction, record, verify):
        _, old = self.config()
        if old != expected_source:
            raise ValueError("The managed Hyprland display configuration changed before saving")
        new, token = render(states)
        if new != old:
            permissions = stat.S_IMODE(self.path.stat().st_mode)
            backup = self.path.with_name(f"{self.path.name}.display-manager-{transaction}.bak")
            atomic(backup, old, permissions)
            record({str(self.path): {"backup": str(backup), "permissions": permissions, "new": new}})
            if read(self.path) != old or self.path.is_symlink():
                raise ValueError("The managed Hyprland display configuration changed before saving")
            atomic(self.path, new, permissions)
        self.reload()
        self.wait_for(lambda: not self.errors()
                      and self.loaded_config() == f"{self.path}\n{token}" and verify(),
                      "Hyprland did not reload the saved configuration with the requested outputs")
