# SPDX-License-Identifier: GPL-2.0-or-later
"""Compx / Nordic 52840 mice (ATK, VXE, VGN, Zaopin, Scyrox, Dareu, ...).

Same chip behind lots of brands. 17 byte reports with ID 8, byte 1 is the
sub-command, 4 is battery:

    write   08 04 00 00 00 00 00 00 00 00 00 00 00 00 00 00 49
    read    08 04 00 00 00 02 23 00 0e 94 00 00 00 00 00 00 82

    byte 0     report ID
    byte 1     sub-command (4 = battery)
    byte 5     status (unused)
    byte 6     battery percent (0x23 = 35)
    byte 7     wired/charging flag
    bytes 8-9  voltage in mV (0x0e94 = 3732)
    byte 16    checksum, all 17 bytes add up to 0x55

Layout from Fan4Metal/mouse_tray, same as the hid-vxe-r1 kernel module.
Tested on an ATK A9 Max Ultra 2.0 (373b:11fe).
"""

import time

from ..hidraw import HidHandle, can_access, warn_permission
from .base import Driver

# Lamzu takes 3554 and 37b0 and tries Compx itself, so they're not here
VENDOR_IDS = {0x373B, 0x260D, 0x33E4}

REPORT_ID = 0x08
BATTERY_CMD = 0x04
TIMEOUT = 0.3
# silent receivers are slow: shorter windows after a few misses, full probe
# every 5th sweep
FAST_TIMEOUT = 0.12
FAILURES_BEFORE_FAST = 2
FULL_PROBE_EVERY = 5


def checksum(data):
    return (85 - (sum(data[:15]) & 0xFF)) & 0xFF


def build_battery_packet():
    t = bytearray(16)
    t[0] = BATTERY_CMD
    t[15] = (checksum(t) - REPORT_ID) & 0xFF
    return bytes([REPORT_ID]) + bytes(t)


def parse_battery_response(resp):
    if not resp:
        return None
    # report ID may or may not be there
    if resp[0] != REPORT_ID:
        if resp[0] != BATTERY_CMD:
            return None
        resp = bytes([REPORT_ID]) + resp
    if len(resp) < 8 or resp[1] != BATTERY_CMD:
        return None

    level, state = resp[6], resp[7]
    if level > 100:
        return None
    # an echoed request has a valid checksum and would read as 0 %
    if len(resp) >= 17 and resp[:17] == build_battery_packet():
        return None
    return level, state


def read_node(node, timeout=TIMEOUT):
    with HidHandle(node.path) as hid:
        hid.flush()
        # the vendor tool sends both
        if not hid.send(build_battery_packet()):
            return None

        deadline = time.time() + timeout
        while time.time() < deadline:
            parsed = parse_battery_response(hid.read_input(timeout=0.05))
            if parsed:
                return parsed
            time.sleep(0.01)

        return parse_battery_response(hid.read_feature(17, REPORT_ID))


class CompxDriver(Driver):
    name = "Compx"
    kind = "mouse"
    vids = frozenset(VENDOR_IDS)
    preferred_interfaces = (2, 1, 0)

    def __init__(self):
        # node that answered last, failed sweeps in a row
        self._node = {}
        self._failures = {}

    def read(self, device):
        key = device.key
        failures = self._failures.get(key, 0)
        quick = failures >= FAILURES_BEFORE_FAST and failures % FULL_PROBE_EVERY != 0

        nodes = device.sorted_nodes(self.preferred_interfaces)
        known = self._node.get(key)
        if known:
            nodes.sort(key=lambda node: node.path != known)

        for node in nodes:
            if not can_access(node):
                warn_permission(node)
                continue
            battery = read_node(node, timeout=FAST_TIMEOUT if quick else TIMEOUT)
            if battery:
                self._node[key] = node.path
                self._failures[key] = 0
                return battery

        self._failures[key] = failures + 1
        return None
