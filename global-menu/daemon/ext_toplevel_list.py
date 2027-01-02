"""Generic Wayland ext-foreign-toplevel-list-v1 wire state machine (v1).

Implements the official wayland-protocols
staging/ext-foreign-toplevel-list/ext-foreign-toplevel-list-v1.xml spec.

IMPORTANT:
  * Supplies window enumeration ONLY. Does NOT prove active-window identity,
    process identity (PID), workspace membership, output placement, or window
    management.
  * Property changes (identifier, title, app_id) are staged per handle and
    published atomically ONLY on ext_foreign_toplevel_handle_v1.done.
  * Closed events immediately retire the handle lifetime and publish removal.
  * Finished, registry global_remove, duplicate identifiers, or malformed wire
    events immediately invalidate this tracker without touching unrelated
    protocol managers.
  * Identifiers are scoped to the live mapped toplevel lifetime per spec and
    must never be treated as globally permanent. Raw titles are ephemeral.
"""
from collections import OrderedDict
from dataclasses import dataclass
import struct
import time

from ext_workspace import parse_wl_args
from providers import (
    ConnectionHealth,
    EpochTracker,
    EvidenceState,
    LifetimeTable,
    ProviderId,
    ToplevelListEntry,
    ToplevelListSnapshot,
)

EXT_TOPLEVEL_LIST_IFACE = 'ext_foreign_toplevel_list_v1'
EXT_TOPLEVEL_LIST_VERSION = 1

# ext_foreign_toplevel_list_v1 events
LIST_TOPLEVEL = 0
LIST_FINISHED = 1

# ext_foreign_toplevel_list_v1 requests
LIST_REQ_STOP = 0
LIST_REQ_DESTROY = 1

# ext_foreign_toplevel_handle_v1 events
TL_CLOSED = 0
TL_DONE = 1
TL_TITLE = 2
TL_APP_ID = 3
TL_IDENTIFIER = 4

# ext_foreign_toplevel_handle_v1 requests
TL_REQ_DESTROY = 0

MAX_TOPLEVELS = 1024
MAX_IDENTIFIER_LEN = 32
MAX_RETIRED_IDENTIFIERS = 4096
MAX_RETIRED_MANAGERS = 32


def _valid_identifier(value):
    if not isinstance(value, str) or not (1 <= len(value) <= MAX_IDENTIFIER_LEN):
        return False
    return all(0x20 <= ord(ch) <= 0x7e for ch in value)


@dataclass(frozen=True)
class ToplevelListDelta:
    """Summary of what changed on a committed ext-foreign-toplevel-list update."""
    changed: bool
    added: bool = False
    removed: bool = False
    disconnected: bool = False
    reason: str = ''


class _StagedToplevel:
    __slots__ = ('hid', 'lifetime', 'identifier', 'app_id', 'title',
                 'pending_identifier', 'pending_app_id', 'pending_title',
                 'committed')

    def __init__(self, hid, lifetime):
        self.hid = hid
        self.lifetime = lifetime
        self.identifier = None
        self.app_id = None
        self.title = None
        self.pending_identifier = None
        self.pending_app_id = None
        self.pending_title = None
        self.committed = False


class ExtToplevelListTracker:
    """Stateful wire decoder for ext_foreign_toplevel_list_v1."""

    def __init__(self, send, alloc_id, clock=time.monotonic, id_in_use=None):
        self._send = send
        self._alloc_id = alloc_id
        self._clock = clock
        self._id_in_use = id_in_use

        self._epochs = EpochTracker(initial_epoch=1)
        self._lifetimes = LifetimeTable('ext-foreign-toplevel-list', epoch=self._epochs.epoch)

        self.manager_global = None
        self.manager_id = None
        self.manager_version = 0
        self._health_state = EvidenceState.UNKNOWN
        self._health_reason = ''
        self._stopped = False

        self._handles = {}     # handle oid -> _StagedToplevel
        self._entries = {}     # handle oid -> committed ToplevelListEntry
        self._ident_owner = {} # identifier str -> handle oid (live uniqueness)
        self._retired_idents = OrderedDict()  # bounded retired IDs for current epoch
        self._retired_managers = OrderedDict()  # retired mgr oid -> True (for in-flight events)
        self._initial_synced = False

        self._committed = ToplevelListSnapshot.unknown(
            ProviderId('ext-foreign-toplevel-list', 'wayland-protocol', 0),
            epoch=self._epochs.epoch, revision=0, timestamp=0.0,
            health_state=EvidenceState.UNKNOWN, reason='unbound',
        )

    @property
    def bound(self):
        return self.manager_id is not None

    @property
    def snapshot(self):
        return self._committed

    @property
    def epoch(self):
        return self._epochs.epoch

    @property
    def health_state(self):
        return self._health_state

    def owns_object(self, obj_id):
        return obj_id == self.manager_id or obj_id in self._handles

    # ------------------------------------------------------------ registry

    def bind_manager(self, registry_id, global_name, version):
        if self.manager_id is not None or version < 1:
            return False
        negotiated = min(int(version), EXT_TOPLEVEL_LIST_VERSION)
        oid = self._alloc_id()
        payload = (
            struct.pack('<I', int(global_name))
            + self._pack_string(EXT_TOPLEVEL_LIST_IFACE)
            + struct.pack('<II', negotiated, oid)
        )
        if not self._send(registry_id, 0, payload):
            return False
        self.manager_global = int(global_name)
        self.manager_id = oid
        self.manager_version = negotiated
        self._stopped = False
        self._health_state = EvidenceState.UNKNOWN
        self._health_reason = 'awaiting_initial_sync'
        return True

    def mark_synced(self):
        """Mark initial enumeration complete after the post-bind wl_display.sync."""
        if self.manager_id is not None and not self._initial_synced:
            self._initial_synced = True
            return self._publish(reason='synced')
        return None

    def _retire_identifier(self, ident):
        if not ident:
            return
        self._retired_idents.pop(ident, None)
        self._retired_idents[ident] = True
        while len(self._retired_idents) > MAX_RETIRED_IDENTIFIERS:
            self._retired_idents.popitem(last=False)

    def on_global_remove(self, global_name):
        if self.manager_global is not None and int(global_name) == self.manager_global:
            return self.disconnect('global_removed', send_destroy=True, track_retired=True)
        return None

    # ------------------------------------------------------------ shutdown

    def stop(self):
        if self.manager_id is not None and not self._stopped:
            self._stopped = True
            self._send(self.manager_id, LIST_REQ_STOP, b'')

    def disconnect(self, reason='disconnected', send_destroy=False, track_retired=False):
        had_entries = bool(self._entries)
        mgr_id = self.manager_id
        handle_ids = list(self._handles)
        if send_destroy:
            for hid in handle_ids:
                self._send(hid, TL_REQ_DESTROY, b'')
            if mgr_id is not None:
                self._send(mgr_id, LIST_REQ_DESTROY, b'')
        if track_retired and mgr_id is not None:
            self._retired_managers.pop(mgr_id, None)
            self._retired_managers[mgr_id] = True
            while len(self._retired_managers) > MAX_RETIRED_MANAGERS:
                self._retired_managers.popitem(last=False)
        elif not track_retired:
            self._retired_managers.clear()
        self.manager_global = None
        self.manager_id = None
        self.manager_version = 0
        self._stopped = False
        self._handles.clear()
        self._entries.clear()
        self._ident_owner.clear()
        self._retired_idents.clear()
        self._initial_synced = False
        new_epoch = self._epochs.next_epoch()
        self._lifetimes.reset(new_epoch)
        self._health_state = EvidenceState.DISCONNECTED
        self._health_reason = str(reason or 'disconnected')
        ts = float(self._clock())
        prov = ProviderId('ext-foreign-toplevel-list', 'wayland-protocol', 0)
        snap = ToplevelListSnapshot.unknown(
            prov, epoch=new_epoch, revision=0,
            health_state=EvidenceState.DISCONNECTED,
            connected=False, reason=self._health_reason, timestamp=ts,
        )
        self._committed = snap
        return snap, ToplevelListDelta(
            changed=had_entries,
            removed=had_entries,
            disconnected=True,
            reason=self._health_reason,
        )

    # ------------------------------------------------------------ dispatch

    def dispatch_retired(self, obj_id, opcode, payload):
        """Destroy any in-flight handle events from a retired list manager."""
        if obj_id not in self._retired_managers:
            return False
        try:
            if opcode == LIST_TOPLEVEL:
                (hid,) = parse_wl_args('n', payload)
                if (hid not in (0, 1, self.manager_id)
                        and hid not in self._handles
                        and (self._id_in_use is None or not self._id_in_use(hid))):
                    self._send(hid, TL_REQ_DESTROY, b'')
            elif opcode == LIST_FINISHED:
                self._retired_managers.pop(obj_id, None)
        except (ValueError, struct.error):
            self._retired_managers.pop(obj_id, None)
        return True

    def dispatch(self, obj_id, opcode, payload):
        try:
            if obj_id == self.manager_id:
                return self._dispatch_manager(opcode, payload)
            handle = self._handles.get(obj_id)
            if handle is not None:
                return self._dispatch_handle(handle, opcode, payload)
        except (ValueError, struct.error) as exc:
            msg = str(exc)
            reason = msg if msg in ('duplicate_identifier', 'invalid_identifier',
                                    'identifier_changed', 'identifier_reused',
                                    'invalid_object_id', 'toplevel_limit_exceeded') else 'malformed_event'
            return self.disconnect(reason, send_destroy=True, track_retired=True)
        return None

    def _dispatch_manager(self, opcode, payload):
        if opcode == LIST_TOPLEVEL:
            (hid,) = parse_wl_args('n', payload)
            if (hid in (0, 1, self.manager_id)
                    or (self._id_in_use is not None and self._id_in_use(hid))):
                raise ValueError('invalid_object_id')
            if hid not in self._handles and len(self._handles) >= MAX_TOPLEVELS:
                raise ValueError('toplevel_limit_exceeded')
            if hid in self._handles:
                old = self._handles.pop(hid)
                if old.identifier is not None and self._ident_owner.get(old.identifier) == hid:
                    self._ident_owner.pop(old.identifier, None)
                    self._retire_identifier(old.identifier)
                if old.pending_identifier is not None and self._ident_owner.get(old.pending_identifier) == hid:
                    self._ident_owner.pop(old.pending_identifier, None)
                    self._retire_identifier(old.pending_identifier)
                self._entries.pop(hid, None)
                self._lifetimes.retire(hid)
            life = self._lifetimes.register(hid)
            self._handles[hid] = _StagedToplevel(hid, life)
            return None
        if opcode == LIST_FINISHED:
            return self.disconnect('manager_finished', send_destroy=True, track_retired=False)
        return None

    def _dispatch_handle(self, handle, opcode, payload):
        if opcode == TL_TITLE:
            (title,) = parse_wl_args('s', payload, errors='replace')
            handle.pending_title = title
            return None
        if opcode == TL_APP_ID:
            (app_id,) = parse_wl_args('s', payload, errors='replace')
            handle.pending_app_id = app_id
            return None
        if opcode == TL_IDENTIFIER:
            (ident,) = parse_wl_args('s', payload)
            if not _valid_identifier(ident):
                raise ValueError('invalid_identifier')
            if ident in self._retired_idents:
                raise ValueError('identifier_reused')
            if handle.identifier is not None and handle.identifier != ident:
                raise ValueError('identifier_changed')
            if handle.pending_identifier is not None and handle.pending_identifier != ident:
                raise ValueError('identifier_changed')
            owner = self._ident_owner.get(ident)
            if owner is not None and owner != handle.hid:
                raise ValueError('duplicate_identifier')
            handle.pending_identifier = ident
            self._ident_owner[ident] = handle.hid
            return None
        if opcode == TL_DONE:
            was_committed = handle.committed
            dirty = (handle.pending_identifier is not None
                     or handle.pending_app_id is not None
                     or handle.pending_title is not None)
            if not dirty and was_committed:
                return None
            if handle.pending_identifier is not None:
                handle.identifier = handle.pending_identifier
                handle.pending_identifier = None
            if handle.pending_app_id is not None:
                handle.app_id = handle.pending_app_id
                handle.pending_app_id = None
            if handle.pending_title is not None:
                handle.title = handle.pending_title
                handle.pending_title = None
            handle.committed = True
            ts = float(self._clock())
            prov = ProviderId('ext-foreign-toplevel-list', 'wayland-protocol', self.manager_version)
            self._entries[handle.hid] = ToplevelListEntry(
                lifetime=handle.lifetime,
                provider=prov,
                identifier=handle.identifier,
                app_id=handle.app_id,
                title=handle.title,
                timestamp=ts,
            )
            return self._publish(added=not was_committed, timestamp=ts)
        if opcode == TL_CLOSED:
            hid = handle.hid
            was_committed = handle.committed
            if handle.identifier is not None and self._ident_owner.get(handle.identifier) == hid:
                self._ident_owner.pop(handle.identifier, None)
                self._retire_identifier(handle.identifier)
            if handle.pending_identifier is not None and self._ident_owner.get(handle.pending_identifier) == hid:
                self._ident_owner.pop(handle.pending_identifier, None)
                self._retire_identifier(handle.pending_identifier)
            self._handles.pop(hid, None)
            self._entries.pop(hid, None)
            self._lifetimes.retire(hid)
            self._send(hid, TL_REQ_DESTROY, b'')
            if was_committed:
                return self._publish(removed=True)
            return None
        return None

    def _publish(self, *, added=False, removed=False, reason='', timestamp=None):
        epoch, rev = self._epochs.next_revision()
        ts = float(self._clock()) if timestamp is None else float(timestamp)
        synced = self._initial_synced
        self._health_state = EvidenceState.KNOWN if synced else EvidenceState.UNKNOWN
        self._health_reason = '' if synced else 'initial_enumeration_incomplete'
        prov = ProviderId('ext-foreign-toplevel-list', 'wayland-protocol', self.manager_version)
        health = ConnectionHealth(
            prov, epoch, rev, synced, self._health_state, ts,
            reason or self._health_reason,
        )
        entries = tuple(self._entries[k] for k in sorted(self._entries))
        snap = ToplevelListSnapshot(
            provider=prov,
            epoch=epoch,
            revision=rev,
            timestamp=ts,
            health=health,
            toplevels=entries,
            initial_complete=synced,
            reason=reason or self._health_reason,
        )
        self._committed = snap
        return snap, ToplevelListDelta(
            changed=True, added=added, removed=removed, reason=reason or self._health_reason,
        )

    @staticmethod
    def _pack_string(text):
        raw = text.encode('utf-8') + b'\x00'
        pad = (-len(raw)) % 4
        return struct.pack('<I', len(raw)) + raw + b'\x00' * pad
