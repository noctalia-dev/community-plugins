# SPDX-License-Identifier: GPL-2.0-or-later

from ..udev import product_ids


class Driver:
    name = "Unknown"
    kind = "mouse"
    vids = frozenset()
    products = None  # None = any product of the vendor
    preferred_interfaces = ()

    def matches(self, device):
        known = product_ids()
        for node in device.nodes:
            if node.vendor not in self.vids:
                continue
            if self.products is not None and node.product not in self.products:
                continue
            # VIDs are shared with keyboards and headsets, only trust the udev table
            if (node.vendor, node.product) in known:
                return True
        return False

    def read(self, device):
        """(percent, state) or None. State: 0 discharging, 1 charging, 2 full."""
        raise NotImplementedError
