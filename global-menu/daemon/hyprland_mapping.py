"""Wayland wire state machine for hyprland-toplevel-mapping-v1.

Implements the official hyprland-protocols
protocols/hyprland-toplevel-mapping-v1.xml specification:
  * hyprland_toplevel_mapping_manager_v1 (version 1)
    - request 0: get_window_for_toplevel(new_id, ext_foreign_toplevel_handle_v1)
    - request 1: get_window_for_toplevel_wlr(new_id, zwlr_foreign_toplevel_handle_v1)
    - request 2: destroy()
  * hyprland_toplevel_window_mapping_handle_v1 (version 1)
    - request 0: destroy()
    - event   0: window_address(address_hi: uint, address: uint)
    - event   1: failed()

Never infers associations from titles, app IDs, geometry, or enumeration order.
Mapping handles are destroyed immediately once resolved, failed, retired, or
disconnected. Resolved mappings are scoped strictly to live ObjectLifetimes
and the current manager/connection epoch.
"""
from collections import OrderedDict
from collections.abc import Callable
from dataclasses import dataclass, field
import struct
import time

from ext_workspace import parse_wl_args
from providers import DEFAULT_SNAPSHOT_MAX_AGE_SEC, EpochTracker, EvidenceState, ObjectLifetime

HYPR_MAP_MANAGER_IFACE = 'hyprland_toplevel_mapping_manager_v1'
HYPR_MAP_VERSION = 1

# hyprland_toplevel_mapping_manager_v1 requests
HYPR_MGR_REQ_GET_EXT = 0
HYPR_MGR_REQ_GET_WLR = 1
HYPR_MGR_REQ_DESTROY = 2

# hyprland_toplevel_window_mapping_handle_v1 requests
HYPR_HANDLE_REQ_DESTROY = 0

# hyprland_toplevel_window_mapping_handle_v1 events
HYPR_HANDLE_WINDOW_ADDRESS = 0
HYPR_HANDLE_FAILED = 1

MAX_PENDING_MAPPINGS = 1024
MAX_RESOLVED_MAPPINGS = 2048
MAX_RETIRED_HANDLES = 512
DEFAULT_MAPPING_TIMEOUT_SEC = 5.0


@dataclass(frozen=True)
class HyprlandMappingRecord:
    """Exact protocol-handle -> 64-bit Hyprland window address mapping."""
    source_kind: str  # 'ext' | 'wlr'
    protocol_lifetime: ObjectLifetime
    address: int
    epoch: int
    timestamp: float

    @property
    def address_hex(self):
        return f'0x{self.address:x}'


@dataclass(frozen=True)
class HyprlandMappingSnapshot:
    """Immutable snapshot of live verified Hyprland toplevel mappings."""
    epoch: int
    revision: int
    connected: bool
    state: EvidenceState
    mappings: tuple = ()
    pending_count: int = 0
    conflicted_count: int = 0
    reason: str = ''
    live_revision: Callable[[int, int], bool] | None = field(default=None, repr=False, compare=False)

    def is_fresh(self, rec=None, now=None, max_age=DEFAULT_SNAPSHOT_MAX_AGE_SEC):
        if not self.connected or self.state is not EvidenceState.KNOWN:
            return False
        current = time.monotonic() if now is None else float(now)
        ts = rec.timestamp if rec is not None else (
            min((m.timestamp for m in self.mappings if m.timestamp > 0), default=0.0)
        )
        if ts <= 0 or (current - ts) < -0.001:
            return False
        if self.live_revision is not None:
            return self.live_revision(self.epoch, self.revision)
        return (current - ts) <= max_age

    def by_lifetime(self, lifetime):
        for rec in self.mappings:
            if rec.protocol_lifetime.matches(lifetime):
                return rec
        return None


class _PendingMapping:
    __slots__ = ('hid', 'source_kind', 'lifetime', 'requested_ts', 'deadline')

    def __init__(self, hid, source_kind, lifetime, requested_ts, deadline):
        self.hid = hid
        self.source_kind = source_kind
        self.lifetime = lifetime
        self.requested_ts = requested_ts
        self.deadline = deadline


class HyprlandToplevelMappingTracker:
    """Stateful wire decoder for hyprland-toplevel-mapping-v1."""

    def __init__(self, send, alloc_id, clock=time.monotonic, id_in_use=None,
                 mapping_timeout=DEFAULT_MAPPING_TIMEOUT_SEC):
        self._send = send
        self._alloc_id = alloc_id
        self._clock = clock
        self._id_in_use = id_in_use
        self._mapping_timeout = float(mapping_timeout)

        self._epochs = EpochTracker(initial_epoch=1)
        self.manager_global = None
        self.manager_id = None
        self.manager_version = 0
        self._health_state = EvidenceState.UNKNOWN
        self._health_reason = ''

        self._pending = {}       # mapping handle oid -> _PendingMapping
        self._pending_by_life = {}  # (source_kind, lifetime) -> mapping handle oid
        self._by_life = {}       # (source_kind, lifetime) -> HyprlandMappingRecord
        self._by_addr = {}       # (source_kind, address) -> HyprlandMappingRecord
        self._conflicted_addrs = {}  # (source_kind, address) -> set[ObjectLifetime]
        self._retired_handles = OrderedDict()  # retired handle oid -> True

    @property
    def bound(self):
        return self.manager_id is not None

    @property
    def epoch(self):
        return self._epochs.epoch

    @property
    def health_state(self):
        return self._health_state

    def owns_object(self, obj_id):
        return obj_id == self.manager_id or obj_id in self._pending

    def next_deadline(self):
        if not self._pending:
            return None
        return min(p.deadline for p in self._pending.values())

    def expire_pending(self, now=None):
        """Cancel and destroy mapping requests that exceeded their deadline."""
        if not self._pending:
            return 0
        current = float(self._clock()) if now is None else float(now)
        expired = [hid for hid, pend in list(self._pending.items()) if pend.deadline <= current]
        for hid in expired:
            pend = self._pending.pop(hid, None)
            if pend is None:
                continue
            self._pending_by_life.pop((pend.source_kind, pend.lifetime), None)
            self._remember_retired(hid)
            self._send(hid, HYPR_HANDLE_REQ_DESTROY, b'')
        if expired:
            self._health_reason = 'mapping_timeout'
            self._epochs.next_revision()
        return len(expired)

    def snapshot(self, *, live_revision=None):
        connected = self.manager_id is not None and self._health_state is EvidenceState.KNOWN
        return HyprlandMappingSnapshot(
            epoch=self._epochs.epoch,
            revision=self._epochs.revision,
            connected=connected,
            state=self._health_state if self.manager_id is not None else EvidenceState.DISCONNECTED,
            mappings=tuple(self._by_life.values()),
            pending_count=len(self._pending),
            conflicted_count=len(self._conflicted_addrs),
            reason=self._health_reason,
            live_revision=live_revision,
        )

    # ------------------------------------------------------------ registry

    def bind_manager(self, registry_id, global_name, version):
        if self.manager_id is not None or version < 1:
            return False
        negotiated = min(int(version), HYPR_MAP_VERSION)
        oid = self._alloc_id()
        payload = (
            struct.pack('<I', int(global_name))
            + self._pack_string(HYPR_MAP_MANAGER_IFACE)
            + struct.pack('<II', negotiated, oid)
        )
        if not self._send(registry_id, 0, payload):
            return False
        self.manager_global = int(global_name)
        self.manager_id = oid
        self.manager_version = negotiated
        self._health_state = EvidenceState.KNOWN
        self._health_reason = ''
        self._epochs.next_revision()
        return True

    def on_global_remove(self, global_name):
        if self.manager_global is not None and int(global_name) == self.manager_global:
            return self.disconnect('global_removed', send_destroy=True)
        return None

    # ------------------------------------------------------------ requests

    def request_for_ext(self, ext_oid, ext_lifetime):
        return self._request('ext', HYPR_MGR_REQ_GET_EXT, ext_oid, ext_lifetime)

    def request_for_wlr(self, wlr_oid, wlr_lifetime):
        return self._request('wlr', HYPR_MGR_REQ_GET_WLR, wlr_oid, wlr_lifetime)

    def _request(self, source_kind, opcode, toplevel_oid, lifetime):
        if self.manager_id is None or not isinstance(lifetime, ObjectLifetime):
            return False
        if type(toplevel_oid) is not int or toplevel_oid <= 0:
            return False
        key = (source_kind, lifetime)
        if key in self._pending_by_life or key in self._by_life:
            return False
        if len(self._pending) >= MAX_PENDING_MAPPINGS:
            return False
        hid = self._alloc_id()
        if (hid in (0, 1, self.manager_id)
                or hid in self._pending
                or (self._id_in_use is not None and self._id_in_use(hid))):
            return False
        payload = struct.pack('<II', hid, toplevel_oid)
        if not self._send(self.manager_id, opcode, payload):
            return False
        now_ts = float(self._clock())
        self._pending[hid] = _PendingMapping(
            hid, source_kind, lifetime, now_ts, now_ts + self._mapping_timeout)
        self._pending_by_life[key] = hid
        return True

    def retire_handle(self, lifetime):
        """Immediately drop mappings and cancel pending lookup for a retired handle."""
        if not isinstance(lifetime, ObjectLifetime):
            return False
        changed = False
        for source_kind in ('ext', 'wlr'):
            key = (source_kind, lifetime)
            hid = self._pending_by_life.pop(key, None)
            if hid is not None:
                self._pending.pop(hid, None)
                self._remember_retired(hid)
                self._send(hid, HYPR_HANDLE_REQ_DESTROY, b'')
                changed = True
            rec = self._by_life.pop(key, None)
            if rec is not None:
                owner = self._by_addr.get((source_kind, rec.address))
                if owner is not None and owner.protocol_lifetime.matches(lifetime):
                    self._by_addr.pop((source_kind, rec.address), None)
                changed = True
            # Clear conflict tracking only once ALL conflicting claimants retire.
            for addr_key in list(self._conflicted_addrs):
                if addr_key[0] != source_kind:
                    continue
                claimants = self._conflicted_addrs[addr_key]
                if lifetime in claimants:
                    claimants.discard(lifetime)
                    changed = True
                    if not claimants:
                        self._conflicted_addrs.pop(addr_key, None)
        if changed:
            self._epochs.next_revision()
        return changed

    def _remember_retired(self, hid):
        self._retired_handles.pop(hid, None)
        self._retired_handles[hid] = True
        while len(self._retired_handles) > MAX_RETIRED_HANDLES:
            self._retired_handles.popitem(last=False)

    # ------------------------------------------------------------ lookups

    def wlr_for_ext(self, ext_lifetime):
        rec = self._by_life.get(('ext', ext_lifetime))
        if rec is None:
            return None
        wlr = self._by_addr.get(('wlr', rec.address))
        if wlr is None or wlr.epoch != rec.epoch:
            return None
        return wlr.protocol_lifetime

    def ext_for_wlr(self, wlr_lifetime):
        rec = self._by_life.get(('wlr', wlr_lifetime))
        if rec is None:
            return None
        ext = self._by_addr.get(('ext', rec.address))
        if ext is None or ext.epoch != rec.epoch:
            return None
        return ext.protocol_lifetime

    def mapping_for(self, source_kind, lifetime):
        return self._by_life.get((source_kind, lifetime))

    # ------------------------------------------------------------ shutdown

    def disconnect(self, reason='disconnected', *, send_destroy=False):
        had = bool(self._by_life or self._pending)
        mgr_id = self.manager_id
        pending_ids = list(self._pending)
        if send_destroy:
            for hid in pending_ids:
                self._send(hid, HYPR_HANDLE_REQ_DESTROY, b'')
            if mgr_id is not None:
                self._send(mgr_id, HYPR_MGR_REQ_DESTROY, b'')
        self.manager_global = None
        self.manager_id = None
        self.manager_version = 0
        self._pending.clear()
        self._pending_by_life.clear()
        self._by_life.clear()
        self._by_addr.clear()
        self._conflicted_addrs.clear()
        self._retired_handles.clear()
        self._epochs.next_epoch()
        self._health_state = EvidenceState.DISCONNECTED
        self._health_reason = str(reason or 'disconnected')
        return had

    # ------------------------------------------------------------ dispatch

    def dispatch_retired(self, obj_id, opcode, payload):
        if obj_id not in self._retired_handles:
            return False
        self._retired_handles.pop(obj_id, None)
        return True

    def dispatch(self, obj_id, opcode, payload):
        """Process one hyprland_toplevel_window_mapping_handle_v1 event.

        Returns HyprlandMappingRecord on valid window_address, else None.
        """
        pend = self._pending.pop(obj_id, None)
        if pend is None:
            return None
        self._pending_by_life.pop((pend.source_kind, pend.lifetime), None)
        try:
            if opcode == HYPR_HANDLE_WINDOW_ADDRESS:
                hi, lo = parse_wl_args('uu', payload)
                address = (hi << 32) | lo
                self._send(obj_id, HYPR_HANDLE_REQ_DESTROY, b'')
                if address == 0:
                    return None
                addr_key = (pend.source_kind, address)
                # Once an address is contested by multiple live handles, keep it
                # unusable until every conflicting claimant retires.
                if addr_key in self._conflicted_addrs:
                    self._conflicted_addrs[addr_key].add(pend.lifetime)
                    self._health_reason = 'address_conflict'
                    self._epochs.next_revision()
                    return None
                existing = self._by_addr.get(addr_key)
                if existing is not None and not existing.protocol_lifetime.matches(pend.lifetime):
                    self._by_life.pop((pend.source_kind, existing.protocol_lifetime), None)
                    self._by_addr.pop(addr_key, None)
                    self._conflicted_addrs[addr_key] = {existing.protocol_lifetime, pend.lifetime}
                    self._health_reason = 'address_conflict'
                    self._epochs.next_revision()
                    return None
                if len(self._by_life) >= MAX_RESOLVED_MAPPINGS:
                    return None
                rec = HyprlandMappingRecord(
                    source_kind=pend.source_kind,
                    protocol_lifetime=pend.lifetime,
                    address=address,
                    epoch=self._epochs.epoch,
                    timestamp=float(self._clock()),
                )
                self._by_life[(pend.source_kind, pend.lifetime)] = rec
                self._by_addr[addr_key] = rec
                if not self._conflicted_addrs:
                    self._health_reason = ''
                self._epochs.next_revision()
                return rec
            if opcode == HYPR_HANDLE_FAILED:
                parse_wl_args('', payload)
                self._send(obj_id, HYPR_HANDLE_REQ_DESTROY, b'')
                return None
            # Unknown event opcode: fail closed.
            self.disconnect('malformed_event', send_destroy=True)
            return None
        except (ValueError, struct.error):
            self.disconnect('malformed_event', send_destroy=True)
            return None

    @staticmethod
    def _pack_string(text):
        raw = text.encode('utf-8') + b'\x00'
        pad = (-len(raw)) % 4
        return struct.pack('<I', len(raw)) + raw + b'\x00' * pad
