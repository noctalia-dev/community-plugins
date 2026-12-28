# SPDX-License-Identifier: GPL-2.0-or-later
"""MCHOSE mice, RealTek chip (VIDs 0x5253 and 0x3837).

Same protocol on both. 0x5253 is the L7/M7 receivers, 0x3837 the newer A7 V2
and K7. Battery comes from a feature report, ID 0x11 (20 byte payload) or 0x12
(64 byte payload), command 0x06, every payload byte inverted (^ 0xFF), padding
too. So the request is

    report ID 0x12, then F9 FF FF FF ...

The reply has cmd ^ 0xFF in byte 1 and the payload inverted from byte 2:

    vid:u16  model:u16  firmware:u32  flags:u8  level:u8  charging:u8  ...

The receiver only relays a value while the mouse is awake, otherwise zeros.
Send the request again before every read, a second read just returns the
request.

Some receivers also push a device-info report (input report 0x13, subtype
0x1d) where byte 5 ^ 0xFF is the same level. Used as fallback.

Based on HeyOkay/HaloBattery (confirmed on an M7 Ultra) and
alexfrih/mchose-linux. Tested on an A7 V2 Pro (3837:100a).
"""

import time

from ..hidraw import HidHandle, can_access, warn_permission
from .base import Driver

VENDOR_IDS = {0x5253, 0x3837}

SHORT_REPORT = 0x11
LONG_REPORT = 0x12
SHORT_LEN = 20   # payload bytes behind the report id
LONG_LEN = 64
CMD_STATUS = 0x06
CHANNELS = ((SHORT_REPORT, SHORT_LEN), (LONG_REPORT, LONG_LEN))

# ask again on every attempt, the real answer usually comes a round later
ATTEMPTS = 3
ATTEMPT_GAP = 0.12
# the push comes every ~2 s, but waiting that long per node made sweeps slow
# while the mouse sleeps
PUSH_TIMEOUT = 0.6

PUSH_REPORT = 0x13
PUSH_SUBTYPE = 0x1D
PUSH_LEVEL_OFFSET = 5


def invert(data):
    return bytes(b ^ 0xFF for b in data)


def build_request(cmd, report=LONG_REPORT, length=LONG_LEN):
    body = bytes([cmd]).ljust(length, b"\x00")[:length]
    return bytes([report]) + invert(body)


def parse_status_response(resp):
    # counts only if it echoes cmd ^ 0xFF, has a MCHOSE vendor id and a level
    # <= 100. Between real answers the buffer holds zeros or the request itself.
    if not resp or len(resp) < 13:
        return None
    r = bytes(resp)
    if r[0] not in (SHORT_REPORT, LONG_REPORT) or r[1] != (CMD_STATUS ^ 0xFF):
        return None

    payload = invert(r[2:])
    if len(payload) < 11:
        return None
    if int.from_bytes(payload[0:2], "little") not in VENDOR_IDS:
        return None

    level, charge = payload[9], payload[10]
    if level > 100:
        return None
    if charge:
        return level, 2 if level >= 100 else 1
    return level, 0


def parse_push_report(data):
    if not data or len(data) <= PUSH_LEVEL_OFFSET:
        return None
    if data[0] != PUSH_REPORT or data[1] != PUSH_SUBTYPE:
        return None
    level = data[PUSH_LEVEL_OFFSET] ^ 0xFF
    if level > 100:
        return None
    return level, 0


def query_feature(hid, channels):
    for report, length in channels:
        request = build_request(CMD_STATUS, report, length)
        for _ in range(ATTEMPTS):
            if not hid.send_feature(request):
                break  # this collection does not take the report
            time.sleep(ATTEMPT_GAP)
            parsed = parse_status_response(hid.read_feature(length + 1, report))
            if parsed:
                return parsed, (report, length)
    return None, None


def read_push(hid):
    deadline = time.time() + PUSH_TIMEOUT
    while time.time() < deadline:
        parsed = parse_push_report(hid.read_input(timeout=0.2))
        if parsed:
            return parsed
    return None


class MchoseDriver(Driver):
    name = "MCHOSE"
    kind = "mouse"
    vids = frozenset(VENDOR_IDS)
    preferred_interfaces = (2, 1, 0)

    def __init__(self):
        # node and report that answered last
        self._node = {}
        self._channel = {}

    def _channels(self, key):
        known = self._channel.get(key)
        if known is None:
            return CHANNELS
        return (known,) + tuple(c for c in CHANNELS if c != known)

    def read(self, device):
        key = device.key
        nodes = device.sorted_nodes(self.preferred_interfaces)
        known = self._node.get(key)
        if known:
            nodes.sort(key=lambda node: node.path != known)

        first = None
        for node in nodes:
            if not can_access(node):
                warn_permission(node)
                continue
            if first is None:
                first = node

            with HidHandle(node.path) as hid:
                hid.flush()
                battery, channel = query_feature(hid, self._channels(key))
            if battery:
                self._node[key] = node.path
                self._channel[key] = channel
                return battery

        # no answer to the query, listen for the push on the first openable node
        if first is not None:
            with HidHandle(first.path) as hid:
                hid.flush()
                return read_push(hid)
        return None
