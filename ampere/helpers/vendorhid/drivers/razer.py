# SPDX-License-Identifier: GPL-2.0-or-later
"""Razer mice that answer with a battery feature report.

The receiver exposes a 90 byte feature report on the mouse interface. The
request is a Razer control report: class 0x07, command 0x80, transaction 0x1f,
CRC over bytes 2..87; the level comes back in arguments[1] as 0-255. Layout
and values follow openrazer's razermouse driver.

AA powered mice report no charging state, so the state is always discharging.
Tested on a DeathAdder V2 X HyperSpeed (1532:009c).
"""

import time

from ..hidraw import HidHandle, can_access, warn_permission
from .base import Driver

VENDOR_ID = 0x1532
PRODUCT_ID = 0x009C

REPORT_SIZE = 90
BUFFER_SIZE = REPORT_SIZE + 1

REPORT_STATUS = 0
REPORT_TRANSACTION_ID = 1
REPORT_DATA_SIZE = 5
REPORT_COMMAND_CLASS = 6
REPORT_COMMAND_ID = 7
REPORT_ARGUMENTS = 8
REPORT_CRC = 88

BATTERY_CLASS = 0x07
BATTERY_COMMAND = 0x80
BATTERY_DATA_SIZE = 0x02
BATTERY_TRANSACTION_ID = 0x1F
BATTERY_LEVEL_ARGUMENT = 1

CMD_BUSY = 0x01
CMD_SUCCESSFUL = 0x02

ATTEMPTS = 5
READS_PER_ATTEMPT = 8
READ_DELAY = 0.02


def calculate_crc(report):
    crc = 0
    for byte in report[2:REPORT_CRC]:
        crc ^= byte
    return crc


def build_battery_request():
    report = bytearray(REPORT_SIZE)
    report[REPORT_TRANSACTION_ID] = BATTERY_TRANSACTION_ID
    report[REPORT_DATA_SIZE] = BATTERY_DATA_SIZE
    report[REPORT_COMMAND_CLASS] = BATTERY_CLASS
    report[REPORT_COMMAND_ID] = BATTERY_COMMAND
    report[REPORT_CRC] = calculate_crc(report)
    return bytes([0x00]) + bytes(report)


def parse_battery_response(response):
    if response is None or len(response) < BUFFER_SIZE:
        return None
    report = response[1:]
    if report[REPORT_STATUS] not in (CMD_SUCCESSFUL, CMD_BUSY):
        return None
    if report[REPORT_COMMAND_CLASS] != BATTERY_CLASS:
        return None
    if report[REPORT_COMMAND_ID] != BATTERY_COMMAND:
        return None
    raw = report[REPORT_ARGUMENTS + BATTERY_LEVEL_ARGUMENT]
    if raw == 0:
        return None
    return min(100, round(raw * 100 / 255)), 0


class RazerDriver(Driver):
    name = "Razer"
    kind = "mouse"
    vids = frozenset({VENDOR_ID})
    products = frozenset({PRODUCT_ID})
    preferred_interfaces = (0,)

    def read(self, device):
        packet = build_battery_request()
        for node in device.sorted_nodes(self.preferred_interfaces):
            if not can_access(node):
                warn_permission(node)
                continue
            battery = self._query(node, packet)
            if battery:
                return battery
        return None

    def _query(self, node, packet):
        try:
            with HidHandle(node.path) as hid:
                hid.flush()
                for _ in range(ATTEMPTS):
                    if not hid.send_feature(packet):
                        return None
                    for _ in range(READS_PER_ATTEMPT):
                        time.sleep(READ_DELAY)
                        battery = parse_battery_response(
                            hid.read_feature(BUFFER_SIZE, 0x00)
                        )
                        if battery:
                            return battery
        except OSError:
            return None
        return None
