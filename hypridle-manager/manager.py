"""Edit an explicitly managed suffix of hypridle.conf and reload its user service."""
import fcntl
import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys
import tempfile
import time
import tomllib

DIRECTORY = Path.home() / ".config/hypr"
CONFIG = DIRECTORY / "hypridle.conf"
DISPLAY = Path.home() / ".local/bin/lock-dpms"
MARKER = "# Hypridle Manager v1\n"
DEFAULTS = dict(lock=5, screen=60, action="disabled", minutes=600,
                dim=False, brightness=10, respect=True)
GENERAL = """general {
    lock_cmd = ~/.local/bin/lock-dpms lock
    before_sleep_cmd = loginctl lock-session
    after_sleep_cmd = ~/.local/bin/lock-dpms wake
    on_unlock_cmd = ~/.local/bin/lock-dpms unlock
    inhibit_sleep = 3
}

"""


def validate(policy):
    if not isinstance(policy, dict) or policy.keys() != DEFAULTS.keys():
        raise ValueError("Invalid policy fields")
    for key, low, high in (("lock", 1, 120), ("screen", 10, 600),
                           ("minutes", 1, 1440), ("brightness", 0, 100)):
        if type(policy[key]) is not int or not low <= policy[key] <= high:
            raise ValueError(f"{key} must be an integer from {low} to {high}")
    if any(type(policy[key]) is not bool for key in ("dim", "respect")):
        raise ValueError("Invalid switch value")
    if policy["action"] not in ("disabled", "suspend", "hibernate"):
        raise ValueError("Unknown power action")
    if policy["action"] != "disabled" and policy["minutes"] <= policy["lock"]:
        raise ValueError("Choose a power delay longer than the lock delay")


def listener(seconds, command, ignore, resume=None):
    lines = ["listener {", f"    timeout = {seconds}"]
    if ignore:
        lines.append("    ignore_inhibit = true")
    lines.append(f"    on-timeout = {command}")
    if resume:
        lines.append(f"    on-resume = {resume}")
    return "\n".join(lines + ["}", ""])


def render(policy):
    validate(policy)
    screen = policy["screen"]
    brightness = policy["brightness"] if policy["dim"] else "off"
    # The display helper reads these values even for a manual lock.
    header = MARKER + "# " + json.dumps(policy, sort_keys=True) + "\n"
    header += f"# idle-display {screen} {brightness}\n"
    ignore = not policy["respect"]
    blocks = [header, listener(screen, "~/.local/bin/lock-dpms idle", True,
                               "~/.local/bin/lock-dpms wake"),
              listener(policy["lock"] * 60, "loginctl lock-session", ignore)]
    if policy["action"] != "disabled":
        blocks.append(listener(policy["minutes"] * 60, "systemctl " + policy["action"], ignore))
    return "\n".join(blocks)


def read_config():
    if CONFIG.is_symlink() or not CONFIG.is_file():
        raise ValueError("A regular ~/.config/hypr/hypridle.conf is required. See Setup.")
    text = CONFIG.read_bytes().decode()
    if text.count(MARKER) != 1:
        raise ValueError("Unmanaged config. Follow Setup in the README first.")
    prefix, suffix = text.split(MARKER)
    policy = json.loads(suffix.partition("\n")[0].removeprefix("# "))
    if MARKER + suffix != render(policy):
        raise ValueError("Managed rules were edited externally. Review the file first.")
    return prefix, policy


def atomic_write(path, data, mode):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as handle:
        temp = Path(handle.name)
        try:
            os.fchmod(handle.fileno(), mode)
            handle.write(data)
            handle.flush()
            os.fsync(handle.fileno())
            os.replace(temp, path)
        finally:
            temp.unlink(missing_ok=True)


def initialize():
    if CONFIG.exists() or CONFIG.is_symlink() or DISPLAY.exists() or DISPLAY.is_symlink():
        raise ValueError("Move existing files aside after review. Setup requires two free paths.")
    DISPLAY.parent.mkdir(parents=True, exist_ok=True)
    helper = Path(__file__).with_name("display.py").read_bytes()
    created = []
    try:
        for path, data, mode in ((DISPLAY, helper, 0o700),
                                 (CONFIG, (GENERAL + render(DEFAULTS)).encode(), 0o600)):
            with path.open("xb") as target:
                created.append(path)
                os.fchmod(target.fileno(), mode)
                target.write(data)
    except OSError:
        for path in reversed(created):
            path.unlink(missing_ok=True)
        raise


def systemctl(*args):
    return subprocess.run(["systemctl", "--user", *args], capture_output=True,
                          text=True, timeout=5, check=False)


def active_unit():
    units = ("hypridle.service", "hypridle-manager.service")
    running = [unit for unit in units if systemctl("is-active", "--quiet", unit).returncode == 0]
    if len(running) != 1:
        raise ValueError("Run one Hypridle user service. See Setup.")
    return running[0]


def check_environment(policy):
    if not os.access(DISPLAY, os.X_OK):
        raise ValueError("Install the lock-dpms helper first")
    if policy["dim"] and not shutil.which("ddcutil"):
        raise ValueError("Dimming requires ddcutil")
    result = subprocess.run(["noctalia", "config", "export", "full", "--credentials", "omit"],
                            capture_output=True, text=True, timeout=5, check=True)
    config = tomllib.loads(result.stdout)
    rules = config.get("idle", {}).get("behavior", {})
    if any(rule.get("enabled", True) for rule in rules.values()):
        raise ValueError("Disable competing Noctalia idle rules first")
    if not config["lockscreen"]["enabled"]:
        raise ValueError("Enable the Noctalia lock screen first")


def restart(unit):
    result = systemctl("restart", unit)
    time.sleep(0.45)
    if result.returncode or systemctl("is-active", "--quiet", unit).returncode:
        raise RuntimeError("Hypridle failed to restart")


def apply(policy, revision):
    validate(policy)
    unit = active_unit()
    check_environment(policy)
    prefix, current = read_config()
    if current != revision:
        raise ValueError("Settings changed elsewhere. Reload before saving.")
    if policy == current:
        return
    original = (prefix + render(current)).encode()
    updated = (prefix + render(policy)).encode()
    mode = stat.S_IMODE(CONFIG.stat().st_mode)
    atomic_write(DIRECTORY / "hypridle.conf.previous", original, 0o600)
    if CONFIG.read_bytes() != original:
        raise ValueError("File changed during save. Reload first.")
    atomic_write(CONFIG, updated, mode)
    try:
        restart(unit)
    except (OSError, RuntimeError, subprocess.SubprocessError) as error:
        if CONFIG.read_bytes() != updated:
            raise RuntimeError("Restart failed and file changed. Check Hypridle.") from error
        atomic_write(CONFIG, original, mode)
        try:
            restart(unit)
        except (OSError, RuntimeError, subprocess.SubprocessError) as recovery:
            raise RuntimeError("File restored. Check the Hypridle service manually.") from recovery
        raise RuntimeError("Restart failed. Previous rules restored.") from error


def decode_request(text):
    # Luau has one number type. Some encoders serialize whole values as 5.0.
    policy = json.loads(text)
    if isinstance(policy, dict):
        for key, value in policy.items():
            if isinstance(value, float) and value.is_integer():
                policy[key] = int(value)
    validate(policy)
    return policy


def main(args):
    if args == ["init"]:
        DIRECTORY.mkdir(parents=True, exist_ok=True)
    elif not DIRECTORY.is_dir():
        raise ValueError("Follow Setup in the README first.")
    # Lock the directory inode because the config itself is replaced atomically.
    directory = os.open(DIRECTORY, os.O_RDONLY | os.O_DIRECTORY)
    try:
        fcntl.flock(directory, fcntl.LOCK_EX | fcntl.LOCK_NB)
        match args:
            case ["init"]:
                initialize()
            case ["read"]:
                pass
            case ["apply", values, revision]:
                apply(decode_request(values), decode_request(revision))
            case _:
                raise ValueError("Expected init, read or apply")
        print(json.dumps(read_config()[1]))
    finally:
        os.close(directory)


if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except (OSError, ValueError, RuntimeError, KeyError, subprocess.SubprocessError) as error:
        print(str(error), file=sys.stderr)
        sys.exit(1)
