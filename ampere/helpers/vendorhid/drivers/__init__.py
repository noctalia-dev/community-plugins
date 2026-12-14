# SPDX-License-Identifier: GPL-2.0-or-later
"""To add a mouse: new module with a Driver subclass, append an instance to
DRIVERS, add the VID/PID to GROUPS in vendorhid/udev.py.

Order matters: Lamzu takes the VIDs it shares with Compx and tries both
transports itself, so Compx only lists the rest.
"""

from .compx import CompxDriver
from .lamzu import LamzuDriver
from .mchose import MchoseDriver
from .razer import RazerDriver

DRIVERS = [
    LamzuDriver(),
    CompxDriver(),
    MchoseDriver(),
    RazerDriver(),
]


def matching_drivers(device):
    return [driver for driver in DRIVERS if driver.matches(device)]


def find_driver(device):
    drivers = matching_drivers(device)
    return drivers[0] if drivers else None
