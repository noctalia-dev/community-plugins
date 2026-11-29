# SPDX-License-Identifier: GPL-2.0-or-later

from .drivers import find_driver
from .hidraw import enumerate_nodes, group_nodes, log


def read_devices():
    """Matched devices plus fresh readings keyed by device key."""
    devices = group_nodes(enumerate_nodes())
    matched = []
    fresh = {}
    for device in devices:
        driver = find_driver(device)
        if driver is None:
            continue
        matched.append(device)
        try:
            battery = driver.read(device)
        except OSError as e:
            # unplugged mid-sweep, EIO, ...: carry on with the rest
            log(f"{device.name}: read failed: {e}")
            continue
        if not battery:
            continue
        level, state = battery
        fresh[device.key] = {
            "key": device.key,
            "name": device.name,
            "kind": driver.kind,
            "pct": level,
            "state": state,
        }
    return matched, fresh
