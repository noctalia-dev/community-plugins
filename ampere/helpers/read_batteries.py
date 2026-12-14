# SPDX-License-Identifier: GPL-2.0-or-later
"""Battery readings for vendor-HID mice.

    once    print JSON, exit
    watch   print a JSON line whenever something changed
    rules   print the udev rules

Devices that didn't answer (asleep) and ones we can't open are listed too, so
the bar can keep the old level and say why a mouse is missing. SIGUSR1 forces
a read in watch mode. One request per device, nothing written to disk.
"""

import json
import os
import select
import signal
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from vendorhid.hidraw import (  # noqa: E402
    can_access,
    wait_for_activity,
    warn_permission,
)
from vendorhid.sweep import read_devices  # noqa: E402
from vendorhid.udev import render_rules  # noqa: E402

# a moving mouse reports constantly, don't query on every report
WATCH_MIN_READ_SECONDS = 90
# read at least this often even if nothing happens
WATCH_MAX_WAIT_SECONDS = 120
# how often to look for devices while none is readable
WATCH_RESCAN_SECONDS = 15


def permission_problems(silent):
    problems = []
    for device in silent:
        nodes = [node for node in device.nodes if not can_access(node)]
        if not nodes:
            continue
        node = nodes[0]
        problems.append({
            "name": device.name,
            "vendor_product": f"{node.vendor:04x}:{node.product:04x}"
            if node.vendor is not None and node.product is not None
            else "",
            "reason": "no_rule",
        })
    return problems


def build_payload(matched, fresh):
    silent = [device for device in matched if device.key not in fresh]
    payload = {
        "devices": list(fresh.values()),
        "silent": [
            {"key": device.key, "name": device.name} for device in silent
        ],
        "problems": permission_problems(silent),
    }
    return payload, silent


def report_permission(device, warned):
    if device.key in warned:
        return
    warned.add(device.key)
    for node in device.nodes:
        if not can_access(node):
            warn_permission(node)
            break


def read_once():
    matched, fresh = read_devices()
    payload, silent = build_payload(matched, fresh)
    warned = set()
    for device in silent:
        report_permission(device, warned)
    print(json.dumps(payload, separators=(",", ":")))
    if matched and not fresh:
        print("[ampere] supported device found, no battery answer (asleep?)",
              file=sys.stderr, flush=True)
        return 1
    return 0


def watch():
    wake_r, wake_w = os.pipe()
    for fd in (wake_r, wake_w):
        os.set_blocking(fd, False)
    forced = [False]

    def on_signal(_signum, _frame):
        forced[0] = True
        try:
            os.write(wake_w, b"r")
        except OSError:
            pass

    def drain():
        # otherwise the pipe stays readable
        try:
            while os.read(wake_r, 4096):
                pass
        except OSError:
            pass

    signal.signal(signal.SIGUSR1, on_signal)

    last_line = None
    last_read = float("-inf")
    paths = []
    warned = set()

    while True:
        elapsed = time.monotonic() - last_read
        interval = WATCH_MIN_READ_SECONDS if paths else WATCH_RESCAN_SECONDS

        # cooldown, only SIGUSR1 cuts it short
        if not forced[0] and elapsed < interval:
            select.select([wake_r], [], [], interval - elapsed)
            continue

        if not forced[0]:
            if paths:
                wait_for_activity(
                    paths,
                    max(1.0, WATCH_MAX_WAIT_SECONDS - elapsed),
                    wake_fd=wake_r,
                )

        forced[0] = False
        drain()
        try:
            matched, fresh = read_devices()
        except Exception as error:
            print(f"[ampere] read failed: {error}", file=sys.stderr, flush=True)
            time.sleep(WATCH_RESCAN_SECONDS)
            continue
        payload, silent = build_payload(matched, fresh)
        for device in silent:
            report_permission(device, warned)
        line = json.dumps(payload, separators=(",", ":"))
        if line != last_line:
            print(line, flush=True)
            last_line = line
        last_read = time.monotonic()
        paths = [
            node.path
            for device in matched
            for node in device.nodes
            if can_access(node)
        ]


def main(argv):
    command = argv[0] if argv else "once"
    if command in ("-h", "--help"):
        print(__doc__.strip())
        return 0
    if command == "once":
        return read_once()
    if command == "watch":
        watch()
        return 0
    if command == "rules":
        sys.stdout.write(render_rules())
        return 0
    print(f"unknown command: {command}", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
