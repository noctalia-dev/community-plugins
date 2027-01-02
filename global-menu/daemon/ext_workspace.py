"""Generic Wayland ext-workspace-v1 wire state machine (protocol v1).

Implements the official wayland-protocols staging/ext-workspace/ext-workspace-v1.xml
specification alongside wl_output (up to v4) identity tracking.

IMPORTANT:
  * Changes are staged across manager/group/workspace events and published
    atomically ONLY on ext_workspace_manager_v1.done.
  * Removal, manager finished, registry global_remove, or malformed wire
    events immediately invalidate affected lifetimes and bump the epoch.
  * ext-workspace-v1 does NOT prove window membership, workspace emptiness,
    focused seat, process identity, or a specific window's output placement.
  * Multiple active workspaces across different outputs are valid and never
    collapsed to an arbitrary single "focused" workspace.
"""
from collections import OrderedDict
from dataclasses import dataclass
import struct
import time

from providers import (
    ConnectionHealth,
    EpochTracker,
    EvidenceState,
    LifetimeTable,
    OutputInfo,
    ProviderId,
    WorkspaceGroupInfo,
    WorkspaceInfo,
    WorkspaceTopologySnapshot,
)

EXT_WORKSPACE_MANAGER_IFACE = 'ext_workspace_manager_v1'
EXT_WORKSPACE_VERSION = 1

WL_OUTPUT_IFACE = 'wl_output'
WL_OUTPUT_MAX_VERSION = 4

# ext_workspace_manager_v1 events
WS_MGR_WORKSPACE_GROUP = 0
WS_MGR_WORKSPACE = 1
WS_MGR_DONE = 2
WS_MGR_FINISHED = 3

# ext_workspace_manager_v1 requests
WS_MGR_REQ_COMMIT = 0
WS_MGR_REQ_STOP = 1

# ext_workspace_group_handle_v1 events
WS_GRP_CAPABILITIES = 0
WS_GRP_OUTPUT_ENTER = 1
WS_GRP_OUTPUT_LEAVE = 2
WS_GRP_WORKSPACE_ENTER = 3
WS_GRP_WORKSPACE_LEAVE = 4
WS_GRP_REMOVED = 5

# ext_workspace_group_handle_v1 requests
WS_GRP_REQ_CREATE_WORKSPACE = 0
WS_GRP_REQ_DESTROY = 1

# ext_workspace_handle_v1 events
WS_ID = 0
WS_NAME = 1
WS_COORDINATES = 2
WS_STATE = 3
WS_CAPABILITIES = 4
WS_REMOVED = 5

# ext_workspace_handle_v1 requests
WS_REQ_DESTROY = 0

# ext_workspace_handle_v1::state bitfield
WS_STATE_ACTIVE = 1
WS_STATE_URGENT = 2
WS_STATE_HIDDEN = 4

# ext_workspace_handle_v1::workspace_capabilities bitfield
WS_CAP_ACTIVATE = 1
WS_CAP_DEACTIVATE = 2
WS_CAP_REMOVE = 4
WS_CAP_ASSIGN = 8

# wl_output events
OUT_GEOMETRY = 0
OUT_MODE = 1
OUT_DONE = 2
OUT_SCALE = 3
OUT_NAME = 4
OUT_DESCRIPTION = 5

# wl_output requests
OUT_REQ_RELEASE = 0

MAX_OUTPUTS = 64
MAX_GROUPS = 256
MAX_WORKSPACES = 1024
MAX_COORD_DIMS = 16
MAX_RETIRED_MANAGERS = 32


def parse_wl_args(signature, payload, *, errors='strict'):
    """Strict bounds-checked Wayland wire argument decoder."""
    values = []
    offset = 0
    total = len(payload)
    for kind in signature:
        if kind in 'ounf':
            if offset + 4 > total:
                raise ValueError('truncated wayland uint/object argument')
            (raw,) = struct.unpack_from('<I', payload, offset)
            values.append(raw)
            offset += 4
        elif kind == 'i':
            if offset + 4 > total:
                raise ValueError('truncated wayland int argument')
            (raw,) = struct.unpack_from('<i', payload, offset)
            values.append(raw)
            offset += 4
        elif kind == 's':
            if offset + 4 > total:
                raise ValueError('truncated wayland string length')
            (length,) = struct.unpack_from('<I', payload, offset)
            offset += 4
            if length == 0 or offset + length > total:
                raise ValueError('truncated wayland string')
            raw = payload[offset:offset + length]
            if raw[-1] != 0 or 0 in raw[:-1]:
                raise ValueError('invalid wayland string terminator')
            values.append(raw[:-1].decode('utf-8', errors))
            offset += length
            offset += (-offset) % 4
        elif kind == 'a':
            if offset + 4 > total:
                raise ValueError('truncated wayland array length')
            (length,) = struct.unpack_from('<I', payload, offset)
            offset += 4
            if offset + length > total:
                raise ValueError('truncated wayland array')
            values.append(payload[offset:offset + length])
            offset += length
            offset += (-offset) % 4
        else:
            raise ValueError('unsupported wayland signature char')
    if offset != total:
        raise ValueError('invalid wayland argument length')
    return values


@dataclass(frozen=True)
class TopologyDelta:
    """Summary of what changed on a committed ext-workspace-v1 update."""
    initial: bool
    changed: bool
    active_set_changed: bool
    groups_changed: bool
    outputs_changed: bool
    disconnected: bool = False
    reason: str = ''


class _StagedOutput:
    __slots__ = ('oid', 'global_name', 'version', 'lifetime',
                 'name', 'description', 'scale',
                 'pending_name', 'pending_description', 'pending_scale')

    def __init__(self, oid, global_name, version, lifetime):
        self.oid = oid
        self.global_name = global_name
        self.version = version
        self.lifetime = lifetime
        self.name = None
        self.description = None
        self.scale = None
        self.pending_name = None
        self.pending_description = None
        self.pending_scale = None


class _StagedGroup:
    __slots__ = ('gid', 'lifetime', 'capabilities_bits', 'outputs', 'workspaces')

    def __init__(self, gid, lifetime):
        self.gid = gid
        self.lifetime = lifetime
        self.capabilities_bits = 0
        self.outputs = set()      # wl_output object ids
        self.workspaces = set()   # ext_workspace_handle_v1 object ids


class _StagedWorkspace:
    __slots__ = ('wid', 'lifetime', 'workspace_id', 'name', 'coordinates',
                 'state_bits', 'capabilities_bits', 'group_id')

    def __init__(self, wid, lifetime):
        self.wid = wid
        self.lifetime = lifetime
        self.workspace_id = None
        self.name = None
        self.coordinates = ()
        self.state_bits = 0
        self.capabilities_bits = 0
        self.group_id = None


class ExtWorkspaceTracker:
    """Stateful wire decoder for ext_workspace_manager_v1 + wl_output.

    Callers supply send(obj_id, opcode, payload) and alloc_id() so this state
    machine runs identically over a live Wayland socket or fake wire fixtures.
    """

    def __init__(self, send, alloc_id, clock=time.monotonic, id_in_use=None):
        self._send = send
        self._alloc_id = alloc_id
        self._clock = clock
        self._id_in_use = id_in_use

        self._epochs = EpochTracker(initial_epoch=1)
        self._group_lifetimes = LifetimeTable('ext-workspace-group', epoch=self._epochs.epoch)
        self._ws_lifetimes = LifetimeTable('ext-workspace', epoch=self._epochs.epoch)
        self._out_lifetimes = LifetimeTable('wl-output', epoch=self._epochs.epoch)

        self.manager_global = None
        self.manager_id = None
        self.manager_version = 0
        self._health_state = EvidenceState.UNKNOWN
        self._health_reason = ''
        self._stopped = False

        self._outputs = {}        # wl_output oid -> _StagedOutput
        self._output_globals = {} # registry global name -> wl_output oid
        self._groups = {}         # group oid -> _StagedGroup
        self._workspaces = {}     # workspace oid -> _StagedWorkspace
        self._retired_managers = OrderedDict()  # retired mgr oid -> True (awaiting finished)

        self._committed = WorkspaceTopologySnapshot.unknown(
            ProviderId('ext-workspace', 'wayland-protocol', 0),
            epoch=self._epochs.epoch, revision=0, timestamp=0.0,
            health_state=EvidenceState.UNKNOWN, reason='unbound',
        )
        self._has_committed = False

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
        return (obj_id == self.manager_id
                or obj_id in self._groups
                or obj_id in self._workspaces
                or obj_id in self._outputs)

    # ------------------------------------------------------------ registry

    def bind_manager(self, registry_id, global_name, version):
        if self.manager_id is not None or version < 1:
            return False
        negotiated = min(int(version), EXT_WORKSPACE_VERSION)
        oid = self._alloc_id()
        payload = (
            struct.pack('<I', int(global_name))
            + self._pack_string(EXT_WORKSPACE_MANAGER_IFACE)
            + struct.pack('<II', negotiated, oid)
        )
        if not self._send(registry_id, 0, payload):
            return False
        self.manager_global = int(global_name)
        self.manager_id = oid
        self.manager_version = negotiated
        self._stopped = False
        self._health_state = EvidenceState.UNKNOWN
        self._health_reason = 'awaiting_initial_done'
        return True

    def bind_output(self, registry_id, global_name, version):
        gname = int(global_name)
        if gname in self._output_globals or version < 1:
            return False
        if len(self._outputs) >= MAX_OUTPUTS:
            return False
        negotiated = min(int(version), WL_OUTPUT_MAX_VERSION)
        oid = self._alloc_id()
        payload = (
            struct.pack('<I', gname)
            + self._pack_string(WL_OUTPUT_IFACE)
            + struct.pack('<II', negotiated, oid)
        )
        if not self._send(registry_id, 0, payload):
            return False
        life = self._out_lifetimes.register(oid)
        self._outputs[oid] = _StagedOutput(oid, gname, negotiated, life)
        self._output_globals[gname] = oid
        return True

    def on_global_remove(self, global_name):
        """Handle wl_registry.global_remove(name). Returns (snapshot, delta) or None."""
        gname = int(global_name)
        if self.manager_global is not None and gname == self.manager_global:
            return self.disconnect('global_removed', keep_outputs=True,
                                   send_destroy=True, send_stop=True)
        oid = self._output_globals.pop(gname, None)
        if oid is None:
            return None
        out = self._outputs.pop(oid, None)
        removed_life = out.lifetime if out is not None else None
        if out is not None:
            if out.version >= 3:
                self._send(oid, OUT_REQ_RELEASE, b'')
            self._out_lifetimes.retire(oid)
        for group in self._groups.values():
            group.outputs.discard(oid)
        if self._has_committed and self.manager_id is not None and removed_life is not None:
            return self._patch_committed_output_removed(removed_life)
        return None

    # ------------------------------------------------------------ shutdown

    def stop(self):
        if self.manager_id is not None and not self._stopped:
            self._stopped = True
            self._send(self.manager_id, WS_MGR_REQ_STOP, b'')

    def disconnect(self, reason='disconnected', *, keep_outputs=False,
                   send_destroy=False, send_stop=False, release_outputs=False):
        """Immediately retire all live objects, bump epoch, and publish DISCONNECTED."""
        old_mgr_id = self.manager_id
        was_stopped = self._stopped
        if send_destroy:
            for gid in list(self._groups):
                self._send(gid, WS_GRP_REQ_DESTROY, b'')
            for wid in list(self._workspaces):
                self._send(wid, WS_REQ_DESTROY, b'')
        if send_stop and old_mgr_id is not None and not was_stopped:
            self._send(old_mgr_id, WS_MGR_REQ_STOP, b'')
        if keep_outputs and send_stop and old_mgr_id is not None:
            self._retired_managers.pop(old_mgr_id, None)
            self._retired_managers[old_mgr_id] = True
            while len(self._retired_managers) > MAX_RETIRED_MANAGERS:
                self._retired_managers.popitem(last=False)
        if release_outputs and not keep_outputs:
            for oid, out in list(self._outputs.items()):
                if out.version >= 3:
                    self._send(oid, OUT_REQ_RELEASE, b'')
        self.manager_global = None
        self.manager_id = None
        self.manager_version = 0
        self._stopped = False
        self._groups.clear()
        self._workspaces.clear()
        # wl_output is a separate registry global. Keep its binding on
        # manager-only loss so rebind does not leak duplicate output objects.
        if not keep_outputs:
            self._outputs.clear()
            self._output_globals.clear()
            self._retired_managers.clear()
        new_epoch = self._epochs.next_epoch()
        self._group_lifetimes.reset(new_epoch)
        self._ws_lifetimes.reset(new_epoch)
        if not keep_outputs:
            self._out_lifetimes.reset(new_epoch)
        self._health_state = EvidenceState.DISCONNECTED
        self._health_reason = str(reason or 'disconnected')
        ts = float(self._clock())
        had_committed = self._has_committed
        self._has_committed = False
        prov = ProviderId('ext-workspace', 'wayland-protocol', 0)
        snap = WorkspaceTopologySnapshot.unknown(
            prov, epoch=new_epoch, revision=0,
            health_state=EvidenceState.DISCONNECTED,
            connected=False, reason=self._health_reason, timestamp=ts,
        )
        self._committed = snap
        delta = TopologyDelta(
            initial=False,
            changed=had_committed,
            active_set_changed=had_committed,
            groups_changed=had_committed,
            outputs_changed=had_committed,
            disconnected=True,
            reason=self._health_reason,
        )
        return snap, delta

    # ------------------------------------------------------------ dispatch

    def dispatch_retired(self, obj_id, opcode, payload):
        """Consume late events for a stopped manager awaiting finished.

        Destroys any in-flight child objects without touching live state.
        Returns True if obj_id belonged to a retired manager.
        """
        if obj_id not in self._retired_managers:
            return False
        try:
            if opcode == WS_MGR_WORKSPACE_GROUP:
                (gid,) = parse_wl_args('n', payload)
                if not self._external_id_in_use(gid) and gid not in self._groups and gid not in self._workspaces:
                    self._send(gid, WS_GRP_REQ_DESTROY, b'')
            elif opcode == WS_MGR_WORKSPACE:
                (wid,) = parse_wl_args('n', payload)
                if not self._external_id_in_use(wid) and wid not in self._groups and wid not in self._workspaces:
                    self._send(wid, WS_REQ_DESTROY, b'')
            elif opcode == WS_MGR_FINISHED:
                self._retired_managers.pop(obj_id, None)
        except (ValueError, struct.error):
            self._retired_managers.pop(obj_id, None)
        return True

    def dispatch(self, obj_id, opcode, payload):
        """Process one Wayland event.

        Returns (WorkspaceTopologySnapshot, TopologyDelta) only when a
        coherent snapshot is committed (manager.done) or invalidated
        (manager.finished); otherwise returns None.
        """
        try:
            if obj_id == self.manager_id:
                return self._dispatch_manager(opcode, payload)
            if obj_id in self._groups:
                self._dispatch_group(self._groups[obj_id], opcode, payload)
                return None
            if obj_id in self._workspaces:
                self._dispatch_workspace(self._workspaces[obj_id], opcode, payload)
                return None
            if obj_id in self._outputs:
                updated_out = self._dispatch_output(self._outputs[obj_id], opcode, payload)
                if updated_out is not None and self._has_committed and self.manager_id is not None:
                    return self._patch_committed_output(updated_out)
                return None
        except (ValueError, struct.error) as exc:
            msg = str(exc)
            reason = msg if msg == 'invalid_object_id' else 'malformed_event'
            return self.disconnect(reason, keep_outputs=True, send_destroy=True, send_stop=True)
        return None

    def _external_id_in_use(self, oid):
        if oid in (0, 1, self.manager_id) or oid in self._outputs:
            return True
        if self._id_in_use is not None and self._id_in_use(oid):
            return True
        return False

    def _dispatch_manager(self, opcode, payload):
        if opcode == WS_MGR_WORKSPACE_GROUP:
            (gid,) = parse_wl_args('n', payload)
            if self._external_id_in_use(gid) or gid in self._workspaces:
                raise ValueError('invalid_object_id')
            if gid not in self._groups and len(self._groups) >= MAX_GROUPS:
                raise ValueError('workspace group limit exceeded')
            if gid in self._groups:
                old = self._groups.pop(gid)
                for wid in list(old.workspaces):
                    ws = self._workspaces.get(wid)
                    if ws is not None and ws.group_id == gid:
                        ws.group_id = None
                self._group_lifetimes.retire(gid)
            life = self._group_lifetimes.register(gid)
            self._groups[gid] = _StagedGroup(gid, life)
            return None
        if opcode == WS_MGR_WORKSPACE:
            (wid,) = parse_wl_args('n', payload)
            if self._external_id_in_use(wid) or wid in self._groups:
                raise ValueError('invalid_object_id')
            if wid not in self._workspaces and len(self._workspaces) >= MAX_WORKSPACES:
                raise ValueError('workspace limit exceeded')
            if wid in self._workspaces:
                old = self._workspaces.pop(wid)
                if old.group_id is not None and old.group_id in self._groups:
                    self._groups[old.group_id].workspaces.discard(wid)
                self._ws_lifetimes.retire(wid)
            life = self._ws_lifetimes.register(wid)
            self._workspaces[wid] = _StagedWorkspace(wid, life)
            return None
        if opcode == WS_MGR_DONE:
            return self._commit()
        if opcode == WS_MGR_FINISHED:
            return self.disconnect('manager_finished', keep_outputs=True, send_destroy=True)
        return None

    def _dispatch_group(self, group, opcode, payload):
        if opcode == WS_GRP_CAPABILITIES:
            (caps,) = parse_wl_args('u', payload)
            group.capabilities_bits = caps
        elif opcode == WS_GRP_OUTPUT_ENTER:
            (oid,) = parse_wl_args('o', payload)
            if oid in self._outputs:
                group.outputs.add(oid)
        elif opcode == WS_GRP_OUTPUT_LEAVE:
            (oid,) = parse_wl_args('o', payload)
            group.outputs.discard(oid)
        elif opcode == WS_GRP_WORKSPACE_ENTER:
            (wid,) = parse_wl_args('o', payload)
            ws = self._workspaces.get(wid)
            if ws is not None:
                # A workspace belongs to at most one group at a time.
                if ws.group_id is not None and ws.group_id != group.gid:
                    prev = self._groups.get(ws.group_id)
                    if prev is not None:
                        prev.workspaces.discard(wid)
                ws.group_id = group.gid
                group.workspaces.add(wid)
        elif opcode == WS_GRP_WORKSPACE_LEAVE:
            (wid,) = parse_wl_args('o', payload)
            group.workspaces.discard(wid)
            ws = self._workspaces.get(wid)
            if ws is not None and ws.group_id == group.gid:
                ws.group_id = None
        elif opcode == WS_GRP_REMOVED:
            for wid in list(group.workspaces):
                ws = self._workspaces.get(wid)
                if ws is not None and ws.group_id == group.gid:
                    ws.group_id = None
            self._groups.pop(group.gid, None)
            self._group_lifetimes.retire(group.gid)
            self._send(group.gid, WS_GRP_REQ_DESTROY, b'')

    def _dispatch_workspace(self, ws, opcode, payload):
        if opcode == WS_ID:
            (ws_id,) = parse_wl_args('s', payload)
            if ws.workspace_id is not None and ws.workspace_id != ws_id:
                raise ValueError('workspace id changed during lifetime')
            ws.workspace_id = ws_id
        elif opcode == WS_NAME:
            (name,) = parse_wl_args('s', payload, errors='replace')
            ws.name = name
        elif opcode == WS_COORDINATES:
            (raw,) = parse_wl_args('a', payload)
            if len(raw) % 4 != 0 or (len(raw) // 4) > MAX_COORD_DIMS:
                raise ValueError('malformed workspace coordinates')
            ws.coordinates = struct.unpack('<%dI' % (len(raw) // 4), raw) if raw else ()
        elif opcode == WS_STATE:
            (state_bits,) = parse_wl_args('u', payload)
            ws.state_bits = state_bits
        elif opcode == WS_CAPABILITIES:
            (caps_bits,) = parse_wl_args('u', payload)
            ws.capabilities_bits = caps_bits
        elif opcode == WS_REMOVED:
            if ws.group_id is not None:
                group = self._groups.get(ws.group_id)
                if group is not None:
                    group.workspaces.discard(ws.wid)
                ws.group_id = None
            self._workspaces.pop(ws.wid, None)
            self._ws_lifetimes.retire(ws.wid)
            self._send(ws.wid, WS_REQ_DESTROY, b'')

    def _dispatch_output(self, out, opcode, payload):
        if opcode == OUT_GEOMETRY:
            parse_wl_args('iiiiissi', payload, errors='replace')
        elif opcode == OUT_MODE:
            parse_wl_args('uiii', payload)
        elif opcode == OUT_SCALE:
            (scale,) = parse_wl_args('i', payload)
            out.pending_scale = scale
        elif opcode == OUT_NAME:
            (name,) = parse_wl_args('s', payload)
            out.pending_name = name
        elif opcode == OUT_DESCRIPTION:
            (desc,) = parse_wl_args('s', payload, errors='replace')
            out.pending_description = desc
        elif opcode == OUT_DONE:
            changed = False
            if out.pending_name is not None:
                changed = changed or (out.name != out.pending_name)
                out.name = out.pending_name
                out.pending_name = None
            if out.pending_description is not None:
                out.description = out.pending_description
                out.pending_description = None
            if out.pending_scale is not None:
                changed = changed or (out.scale != out.pending_scale)
                out.scale = out.pending_scale
                out.pending_scale = None
            return out if changed else None
        return None

    # ------------------------------------------------------------ commit

    def _patch_committed_output(self, out):
        """Update only already-committed output metadata without committing
        pending workspace/group mutations staged before manager.done."""
        prev = self._committed
        if not any(o.lifetime.matches(out.lifetime) for o in prev.outputs):
            return None
        updated = OutputInfo(
            lifetime=out.lifetime,
            global_name=out.global_name,
            name=out.name,
            description=out.description,
            scale=out.scale,
            state=EvidenceState.KNOWN,
        )
        epoch, rev = self._epochs.next_revision()
        ts = float(self._clock())
        health = ConnectionHealth(prev.provider, epoch, rev, True, EvidenceState.KNOWN, ts, 'output_updated')
        outputs = tuple(updated if o.lifetime.matches(out.lifetime) else o for o in prev.outputs)
        groups = tuple(
            WorkspaceGroupInfo(
                lifetime=g.lifetime,
                capabilities_bits=g.capabilities_bits,
                outputs=tuple(updated if o.lifetime.matches(out.lifetime) else o for o in g.outputs),
                workspace_lifetimes=g.workspace_lifetimes,
            )
            for g in prev.groups
        )
        snap = WorkspaceTopologySnapshot(
            provider=prev.provider, epoch=epoch, revision=rev, timestamp=prev.timestamp,
            health=health, groups=groups, workspaces=prev.workspaces, outputs=outputs,
            reason='output_updated',
        )
        self._committed = snap
        outputs_changed = tuple((o.lifetime, o.name) for o in prev.outputs) != tuple((o.lifetime, o.name) for o in outputs)
        return snap, TopologyDelta(
            initial=False, changed=outputs_changed,
            active_set_changed=False, groups_changed=False,
            outputs_changed=outputs_changed, reason='output_updated',
        )

    def _patch_committed_output_removed(self, removed_life):
        """Remove a gone output from the committed snapshot without committing
        pending workspace/group mutations staged before manager.done."""
        prev = self._committed
        if not any(o.lifetime.matches(removed_life) for o in prev.outputs):
            return None
        epoch, rev = self._epochs.next_revision()
        ts = float(self._clock())
        health = ConnectionHealth(prev.provider, epoch, rev, True, EvidenceState.KNOWN, ts, 'output_removed')
        outputs = tuple(o for o in prev.outputs if not o.lifetime.matches(removed_life))
        groups = tuple(
            WorkspaceGroupInfo(
                lifetime=g.lifetime,
                capabilities_bits=g.capabilities_bits,
                outputs=tuple(o for o in g.outputs if not o.lifetime.matches(removed_life)),
                workspace_lifetimes=g.workspace_lifetimes,
            )
            for g in prev.groups
        )
        snap = WorkspaceTopologySnapshot(
            provider=prev.provider, epoch=epoch, revision=rev, timestamp=prev.timestamp,
            health=health, groups=groups, workspaces=prev.workspaces, outputs=outputs,
            reason='output_removed',
        )
        self._committed = snap
        return snap, TopologyDelta(
            initial=False, changed=True,
            active_set_changed=False, groups_changed=True,
            outputs_changed=True, reason='output_removed',
        )

    def _commit(self, reason=''):
        prev = self._committed
        had = self._has_committed
        epoch, rev = self._epochs.next_revision()
        ts = float(self._clock())
        self._health_state = EvidenceState.KNOWN
        self._health_reason = ''
        self._has_committed = True

        prov = ProviderId('ext-workspace', 'wayland-protocol', self.manager_version)
        health = ConnectionHealth(prov, epoch, rev, True, EvidenceState.KNOWN, ts, reason)

        out_infos = {
            oid: OutputInfo(
                lifetime=o.lifetime,
                global_name=o.global_name,
                name=o.name,
                description=o.description,
                scale=o.scale,
                state=EvidenceState.KNOWN,
            )
            for oid, o in sorted(self._outputs.items())
        }
        ws_infos = tuple(
            WorkspaceInfo(
                lifetime=w.lifetime,
                workspace_id=w.workspace_id,
                name=w.name,
                coordinates=w.coordinates,
                state_bits=w.state_bits,
                capabilities_bits=w.capabilities_bits,
                group_lifetime=(self._groups[w.group_id].lifetime
                                if w.group_id in self._groups else None),
            )
            for _, w in sorted(self._workspaces.items())
        )
        ws_by_oid = {oid: w for oid, w in self._workspaces.items()}
        group_infos = tuple(
            WorkspaceGroupInfo(
                lifetime=g.lifetime,
                capabilities_bits=g.capabilities_bits,
                outputs=tuple(out_infos[oid] for oid in sorted(g.outputs) if oid in out_infos),
                workspace_lifetimes=tuple(
                    ws_by_oid[wid].lifetime for wid in sorted(g.workspaces) if wid in ws_by_oid
                ),
            )
            for _, g in sorted(self._groups.items())
        )

        snap = WorkspaceTopologySnapshot(
            provider=prov,
            epoch=epoch,
            revision=rev,
            timestamp=ts,
            health=health,
            groups=group_infos,
            workspaces=ws_infos,
            outputs=tuple(out_infos.values()),
            reason=reason,
        )
        self._committed = snap

        if not had:
            delta = TopologyDelta(
                initial=True,
                changed=True,
                active_set_changed=False,
                groups_changed=bool(group_infos),
                outputs_changed=bool(out_infos),
                reason=reason,
            )
        else:
            prev_active = frozenset(
                (w.lifetime, w.workspace_id, w.group_lifetime, w.active)
                for w in prev.workspaces
                if w.active
            )
            curr_active = frozenset(
                (w.lifetime, w.workspace_id, w.group_lifetime, w.active)
                for w in snap.workspaces
                if w.active
            )
            prev_groups = frozenset(
                (g.lifetime, tuple(o.lifetime for o in g.outputs), g.workspace_lifetimes)
                for g in prev.groups
            )
            curr_groups = frozenset(
                (g.lifetime, tuple(o.lifetime for o in g.outputs), g.workspace_lifetimes)
                for g in snap.groups
            )
            prev_outputs = frozenset((o.lifetime, o.name) for o in prev.outputs)
            curr_outputs = frozenset((o.lifetime, o.name) for o in snap.outputs)
            groups_changed = prev_groups != curr_groups
            outputs_changed = prev_outputs != curr_outputs
            active_changed = prev_active != curr_active
            changed = (active_changed or groups_changed or outputs_changed
                       or prev.workspaces != snap.workspaces)
            delta = TopologyDelta(
                initial=False,
                changed=changed,
                active_set_changed=active_changed,
                groups_changed=groups_changed,
                outputs_changed=outputs_changed,
                reason=reason,
            )
        return snap, delta

    @staticmethod
    def _pack_string(text):
        raw = text.encode('utf-8') + b'\x00'
        pad = (-len(raw)) % 4
        return struct.pack('<I', len(raw)) + raw + b'\x00' * pad
