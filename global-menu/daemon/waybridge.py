#!/usr/bin/env python3
"""
waybridge.py - compositor-agnostic window tracking for the Noctalia
global-menu plugin.

Implements a minimal Wayland client for the
zwlr_foreign_toplevel_management_unstable_v1 protocol by hand over the
session Wayland socket where advertised. Optional compositor adapters
supplement workspace occupancy and process-identity proof. The generic
transport itself does not require them.

Wire protocol notes:
  * every message: u32 object id, u32 (size u16 | opcode u16), args
  * string: u32 len (incl. NUL) + bytes + NUL, padded to 4
  * array:  u32 len + raw bytes, padded to 4
  * object ids chosen by the client live in [2, 0xfeffffff]; ids chosen
    by the server are >= 0xff000000
"""

from collections import OrderedDict
from copy import copy
from dataclasses import replace
import os
import random
import select
import socket
import struct
import subprocess
import threading
import time

from ext_toplevel_list import (
    EXT_TOPLEVEL_LIST_IFACE,
    ExtToplevelListTracker,
)
from ext_workspace import (
    EXT_WORKSPACE_MANAGER_IFACE,
    WL_OUTPUT_IFACE,
    ExtWorkspaceTracker,
    parse_wl_args,
)
from hyprland_mapping import (
    HYPR_MAP_MANAGER_IFACE,
    HyprlandToplevelMappingTracker,
)
from providers import (
    ActiveWindowEvidence,
    Capability,
    CapabilityLevel,
    CAPABILITY_LEVEL_MODES,
    ConnectionHealth,
    EpochTracker,
    EvidenceSnapshot,
    EvidenceState,
    HyprlandAdapter,
    IPC_TIMEOUT_SEC,
    LifetimeTable,
    MAX_IPC_BYTES,
    NiriAdapter,
    ObjectLifetime,
    OutputPlacementEvidence,
    ProcessIdentityEvidence,
    ProviderId,
    SwayAdapter,
    ToplevelListSnapshot,
    UmbrielAdapter,
    WindowManagementEvidence,
    WindowRecord,
    WorkspaceOccupancyEvidence,
    WorkspaceTopologySnapshot,
    classify_capability_level,
    hyprland_desktop,
    is_umbriel as _is_umbriel,
    niri_desktop,
    query_workspace_desktop,
    select_adapter,
    sway_desktop,
    umbriel_desktop,
)

# Umbriel ignores foreign-toplevel maximize/fullscreen requests (it only
# handles activate, close and minimize), so on Umbriel those two go through
# its own IPC. Its window actions target the workspace's remembered focus
# while a layer surface such as our popup holds the keyboard.
UMBRIEL_GEOMETRY_ACTIONS = {
    'maximize': 'window-toggle-maximize',
    'fullscreen': 'window-toggle-fullscreen',
}


def query_umbriel_desktop(target=None):
    return UmbrielAdapter().query_occupancy(target=target)


def query_niri_desktop(target=None):
    return NiriAdapter().query_occupancy(target=target)


def query_sway_desktop(target=None):
    return SwayAdapter().query_occupancy(target=target)


def query_hyprland_desktop(target=None):
    return HyprlandAdapter().query_occupancy(target=target)


def is_umbriel():
    return _is_umbriel()


def detect_workspace_provider(exists=os.path.exists):
    """Return the single active optional workspace adapter, or None.

    Delegates to providers.select_adapter() so focus proof and workspace
    occupancy share one conflict-aware provider selection path.
    """
    return select_adapter(
        capability=Capability.WORKSPACE_OCCUPANCY,
        exists=exists,
        require_exists=True,
        strict=False,
        require_present_on_override=False,
    )


# Common optional-adapter contract: each returns True (empty workspace),
# False (occupied workspace), or None (unknown/unavailable).
WORKSPACE_PROVIDERS = {
    'niri': query_niri_desktop,
    'sway': query_sway_desktop,
    'hyprland': query_hyprland_desktop,
    'umbriel': query_umbriel_desktop,
}


EXT_WORKSPACE_IFACE = 'ext_workspace_manager_v1'
EXT_TOPLEVEL_LIST_IFACE = 'ext_foreign_toplevel_list_v1'
MANAGER_IFACE = 'zwlr_foreign_toplevel_manager_v1'

# zwlr_foreign_toplevel_manager_v1 requests
MGR_REQ_STOP = 0

# zwlr_foreign_toplevel_manager_v1 events
MGR_TOPLEVEL = 0
MGR_FINISHED = 1

# zwlr_foreign_toplevel_handle_v1 events
H_TITLE = 0
H_APP_ID = 1
H_OUTPUT_ENTER = 2
H_OUTPUT_LEAVE = 3
H_STATE = 4
H_DONE = 5
H_CLOSED = 6

# zwlr_foreign_toplevel_handle_v1 requests
REQ_SET_MAXIMIZED = 0
REQ_UNSET_MAXIMIZED = 1
REQ_SET_MINIMIZED = 2
REQ_UNSET_MINIMIZED = 3
REQ_ACTIVATE = 4
REQ_CLOSE = 5
REQ_DESTROY = 7
REQ_SET_FULLSCREEN = 8
REQ_UNSET_FULLSCREEN = 9

# state enum values
STATE_MAXIMIZED = 0
STATE_MINIMIZED = 1
STATE_ACTIVATED = 2
STATE_FULLSCREEN = 3

# event argument signatures (after the 8-byte header).
# o = object, n = new id, s = string, u = uint, a = array, f = fixed, i = int
MGR_EVENTS = {MGR_TOPLEVEL: 'n', MGR_FINISHED: ''}
HANDLE_EVENTS = {
    H_TITLE: 's', H_APP_ID: 's', H_OUTPUT_ENTER: 'o', H_OUTPUT_LEAVE: 'o',
    H_STATE: 'a', H_DONE: '', H_CLOSED: '',
}


def socket_path():
    display = os.environ.get('WAYLAND_DISPLAY', 'wayland-0')
    if display.startswith('/'):
        return display
    runtime = os.environ.get('XDG_RUNTIME_DIR')
    if not runtime:
        return None
    return os.path.join(runtime, display)


class WaylandError(Exception):
    pass


class Toplevel(object):
    __slots__ = ('wid', 'app_id', 'title', 'maximized', 'minimized',
                 'fullscreen', 'activated', 'lifetime',
                 'identity_ts', 'activation_ts', 'state_ts', 'observed_ts',
                 'activation_rev', 'wm_rev')

    def __init__(self, wid, lifetime=None):
        self.wid = wid
        self.app_id = ''
        self.title = ''
        self.maximized = False
        self.minimized = False
        self.fullscreen = False
        self.activated = False
        self.lifetime = lifetime
        self.identity_ts = 0.0
        self.activation_ts = 0.0
        self.state_ts = 0.0
        self.observed_ts = 0.0
        self.activation_rev = 0
        self.wm_rev = 0

    def __copy__(self):
        clone = self.__class__.__new__(self.__class__)
        for slot in self.__slots__:
            setattr(clone, slot, getattr(self, slot))
        return clone

    def summary(self):
        return {
            'app_id': self.app_id,
            'title': self.title,
            'maximized': self.maximized,
            'minimized': self.minimized,
        }


class WaylandBridge(object):
    """Tracks toplevels and the focused window over wlr-foreign-toplevel.

    One reader owns the transport across retries. It commits protocol state
    before waking GLib through a self-pipe. No reconnect work runs on GLib.
    """

    def __init__(self, on_focus=None, on_update=None, log=None, on_disconnect=None,
                 on_topology=None, on_toplevel_list=None):
        self.on_focus = on_focus          # cb(app_id, title)
        self.on_update = on_update        # cb() any toplevel list change
        self.on_disconnect = on_disconnect  # cb() compositor socket died
        self.on_topology = on_topology    # cb(snapshot, delta) ext-workspace-v1 commit/loss
        self.on_toplevel_list = on_toplevel_list  # cb(snapshot, delta) ext-foreign-toplevel-list-v1
        self._log = log or (lambda msg: None)

        self._sock = None
        self._lock = threading.RLock()
        self._stop = threading.Event()
        self.state = 'disconnected'
        self.connection_epoch = 0
        self._ready_since = None
        self._globals = {}
        self._recover = {}
        self._recover_attempts = {}
        self._manager_healthy_since = {}
        self._manager_deadlines = {}
        self._retired_wlr_managers = OrderedDict()
        self._connection_healthy_since = None
        self._wlr_sync_id = None
        self._sync_deadline = None
        self._next_id = 2
        self._initial_sync_id = None
        self._registry_id = None
        self._list_sync_id = None
        self._running = False
        self._thread = None
        self._close_on_exit = False

        self.toplevels = {}          # object id -> committed Toplevel
        self._pending = {}           # object id -> staged property dict until H_DONE
        self.focused_wid = None
        self.manager_global = None
        self.manager_id = None
        self.manager_version = 0
        self.protocols = {}          # advertised Wayland protocol -> max version
        self.workspace_provider = detect_workspace_provider()
        self.umbriel = is_umbriel()
        self._epochs = EpochTracker(initial_epoch=1)
        self._lifetimes = LifetimeTable('wlr-foreign-toplevel', epoch=self._epochs.epoch)
        self._health_state = EvidenceState.UNKNOWN
        self._health_reason = ''
        self._last_snapshot_ts = 0.0
        self._last_health_ts = 0.0
        self._last_wm_ts = 0.0
        self._initial_messages = []
        self._initial_buf = b''
        self._ext_ws = ExtWorkspaceTracker(
            lambda oid, op, payload=b'': self._send(oid, op, payload),
            self._alloc_id,
            id_in_use=self._external_id_in_use_by_ws,
        )
        self._ext_list = ExtToplevelListTracker(
            lambda oid, op, payload=b'': self._send(oid, op, payload),
            self._alloc_id,
            id_in_use=self._external_id_in_use_by_list,
        )
        self._hypr_map = HyprlandToplevelMappingTracker(
            lambda oid, op, payload=b'': self._send(oid, op, payload),
            self._alloc_id,
            id_in_use=self._external_id_in_use_by_hypr,
        )
        self._topology_snapshot = self._ext_ws.snapshot
        self._toplevel_list_snapshot = self._ext_list.snapshot

        self._rfd, self._wfd = os.pipe()
        self._pipe_lock = threading.Lock()
        # drain() is called from the GLib main loop and must never block:
        # a blocking read here would stall heartbeats and SIGTERM handling.
        os.set_blocking(self._rfd, False)
        os.set_blocking(self._wfd, False)
        self._queue = []
        self._lost_pending = False
        self._disconnect_events = {}  # kind -> (connection_epoch, payload)
        self._queue_lock = threading.Lock()

    # ------------------------------------------------------------------ pipe

    def get_watch_fd(self):
        """File descriptor that becomes readable when events are pending."""
        return self._rfd

    def drain(self):
        """Called from the GLib loop when the watch fd is readable."""
        try:
            while True:
                if not os.read(self._rfd, 4096):
                    break
        except (BlockingIOError, InterruptedError):
            pass
        except OSError:
            pass

        with self._queue_lock:
            events, self._queue = self._queue, []
            lost_pending = self._lost_pending
            self._lost_pending = False
            disc_events, self._disconnect_events = self._disconnect_events, {}

        # State is committed by the sole reader, never replayed from the
        # notification queue. A delayed GLib drain cannot resurrect objects.
        current_epoch = self.connection_epoch
        has_lost = lost_pending or any(kind == 'lost' for _, kind, _ in events)
        if has_lost and self.on_disconnect:
            self.on_disconnect()
        # Deliver any overflow-protected disconnect notifications before live commits.
        for kind, (ep, payload) in disc_events.items():
            if ep != current_epoch:
                continue
            if kind == 'topology' and self.on_topology:
                self.on_topology(*payload)
            elif kind == 'toplevel_list' and self.on_toplevel_list:
                self.on_toplevel_list(*payload)
        for epoch, kind, payload in events:
            if epoch != current_epoch:
                continue
            if kind == 'topology' and self.on_topology:
                if payload[1].disconnected or payload[0].epoch == self._ext_ws.epoch:
                    self.on_topology(*payload)
            elif kind == 'toplevel_list' and self.on_toplevel_list:
                if payload[1].disconnected or payload[0].epoch == self._ext_list.epoch:
                    self.on_toplevel_list(*payload)
        if (any(ep == current_epoch and kind == 'focus' for ep, kind, _ in events)
                and self.on_focus and self.has_toplevels()):
            self.on_focus(*self.focused_summary())
        if (has_lost or disc_events
                or any(ep == current_epoch for ep, _kind, _ in events)) and self.on_update:
            self.on_update()

    def _shared_reserved_ids(self):
        return (0, 1, self._registry_id, self.manager_id,
                self._initial_sync_id, self._wlr_sync_id, self._list_sync_id)

    def _external_id_in_use_by_ws(self, oid):
        return (oid in self._shared_reserved_ids()
                or oid in self.toplevels
                or self._ext_list.owns_object(oid)
                or self._hypr_map.owns_object(oid))

    def _external_id_in_use_by_list(self, oid):
        return (oid in self._shared_reserved_ids()
                or oid in self.toplevels
                or self._ext_ws.owns_object(oid)
                or self._hypr_map.owns_object(oid))

    def _external_id_in_use_by_hypr(self, oid):
        return (oid in self._shared_reserved_ids()
                or oid in self.toplevels
                or self._ext_ws.owns_object(oid)
                or self._ext_list.owns_object(oid))

    def _retire_wlr(self, reason, *, send_destroy=False, send_stop=False):
        old_global = self.manager_global
        old_mgr_id = self.manager_id
        if send_destroy and self._sock is not None:
            for tid in list(self.toplevels):
                try:
                    self._send(tid, REQ_DESTROY)
                except WaylandError:
                    break
        if send_stop and old_mgr_id is not None and self._sock is not None:
            try:
                self._send(old_mgr_id, MGR_REQ_STOP)
            except WaylandError:
                pass
            self._retired_wlr_managers.pop(old_mgr_id, None)
            self._retired_wlr_managers[old_mgr_id] = True
            while len(self._retired_wlr_managers) > 32:
                self._retired_wlr_managers.popitem(last=False)
        for tid, win in list(self.toplevels.items()):
            if win.lifetime is not None:
                self._hypr_map.retire_handle(win.lifetime)
        self._lifetimes.reset(self._epochs.next_epoch())
        self._pending.clear()
        self.toplevels.clear()
        self.focused_wid = self.manager_global = self.manager_id = None
        self.manager_version = 0
        self._wlr_sync_id = None
        self._manager_deadlines.pop('wlr', None)
        if old_global is not None:
            self._manager_healthy_since.pop(old_global, None)
        self._health_state = EvidenceState.DISCONNECTED
        self._health_reason = reason
        self._last_health_ts = time.monotonic()
        self.protocols.pop(MANAGER_IFACE, None)

    def _invalidate(self, reason, *, notify_loss=True):
        with self._lock:
            self._retire_wlr(reason)
            self._retired_wlr_managers.clear()
            self._globals.clear()
            self._recover.clear()
            self._recover_attempts.clear()
            self._manager_healthy_since.clear()
            self._manager_deadlines.clear()
            self._connection_healthy_since = None
            self.protocols.clear()
            self._registry_id = self._list_sync_id = self._sync_deadline = None
            self._initial_sync_id = None
            self._initial_messages.clear()
            self._initial_buf = b''
            self._next_id = 2
            ws = self._ext_ws.disconnect(reason)
            tl = self._ext_list.disconnect(reason)
            self._hypr_map.disconnect(reason)
            with self._queue_lock:
                notify_loss |= (self._lost_pending
                                or any(kind == 'lost' for _, kind, _ in self._queue))
                self._queue.clear()
                self._lost_pending = False
                self._disconnect_events.clear()
            if notify_loss:
                self._notify('lost', None)
            self._topology_snapshot, self._toplevel_list_snapshot = ws[0], tl[0]
            if notify_loss:
                self._notify('topology', ws)
                self._notify('toplevel_list', tl)

    def focused_summary(self):
        with self._lock:
            win = self.focused_window()
            if win is None:
                return None, None
            return win.app_id, win.title

    def focused_window(self):
        with self._lock:
            if self.connection_epoch and not self.has_toplevels():
                return None
            if self._pending.get(self.focused_wid, {}).get('_revoked'):
                return None
            return self.toplevels.get(self.focused_wid)

    # ----------------------------------------------------------------- start

    def start(self):
        with self._lock:
            if self._stop.is_set():
                return False
            if not self._running:
                self._running = True
                self._thread = threading.Thread(target=self._run, name='wayland-bridge', daemon=True)
                self._thread.start()
            return True

    def _close_pipe(self):
        with self._pipe_lock:
            if self._rfd is not None:
                try:
                    os.close(self._rfd)
                except OSError:
                    pass
                try:
                    os.close(self._wfd)
                except OSError:
                    pass
                self._rfd = self._wfd = None

    def stop(self):
        self._stop.set()
        with self._lock:
            self._running = False
            self.state = 'stopping'
            sock = self._sock
            thread = self._thread
        if sock is not None:
            try:
                sock.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
        if thread is not None:
            thread.join(timeout=1.5)
            alive = thread.is_alive()
            if alive:
                # Guarantee eventual FD cleanup once the blocked reader exits.
                with self._pipe_lock:
                    self._close_on_exit = True
                    alive = thread.is_alive()
            if not alive:
                with self._lock:
                    if self._thread is thread:
                        self._thread = None
        else:
            alive = False
        if not alive and sock is not None:
            with self._lock:
                if self._sock is sock:
                    self._sock = None
                try:
                    sock.close()
                except OSError:
                    pass
        if not alive:
            self._close_pipe()

    # ------------------------------------------------------------------ wire

    def _alloc_id(self):
        with self._lock:
            reserved = self._shared_reserved_ids()
            for _ in range(4096):
                wid = self._next_id
                self._next_id += 1
                if self._next_id > 0xfeffffff:
                    self._next_id = 2
                if (wid in reserved
                        or wid in self.toplevels
                        or self._ext_ws.owns_object(wid)
                        or self._ext_list.owns_object(wid)
                        or self._hypr_map.owns_object(wid)):
                    continue
                return wid
            raise WaylandError('object_id_exhausted')

    def _send(self, obj_id, opcode, payload=b''):
        header = struct.pack('<II', obj_id, (len(payload) + 8) << 16 | opcode)
        with self._lock:
            try:
                if self._sync_deadline is not None:
                    self._sock.settimeout(self._remaining())
                # Never block GLib on compositor backpressure. A partial
                # frame makes the stream unusable, so fail the connection.
                frame = header + payload
                if self._sync_deadline is None and self._running:
                    if self._sock.send(frame, socket.MSG_DONTWAIT) != len(frame):
                        raise OSError('short write')
                else:
                    self._sock.sendall(frame)
                return True
            except (OSError, AttributeError):
                if self._running:
                    self._health_state = EvidenceState.DISCONNECTED
                    try:
                        self._sock.shutdown(socket.SHUT_RDWR)
                    except (OSError, AttributeError):
                        pass
                    if threading.current_thread() is self._thread:
                        raise WaylandError('send failed')
                self._log('wayland send failed')
                return False

    @staticmethod
    def _pack_string(text):
        raw = text.encode('utf-8') + b'\x00'
        pad = (-len(raw)) % 4
        return struct.pack('<I', len(raw)) + raw + b'\x00' * pad

    @staticmethod
    def _pack_uint(value):
        return struct.pack('<I', value)

    # ------------------------------------------------------ reader thread

    @staticmethod
    def _delay(failures):
        return min(8.0, .25 * 2 ** min(failures, 6)) * random.uniform(.75, 1.)

    def _transition(self, state):
        with self._lock:
            self.state = state
        self._notify('update', None)

    def _run(self):
        failures = 0
        while not self._stop.is_set():
            with self._lock:
                self.connection_epoch += 1
            self._ready_since = None
            try:
                self._transition('connecting')
                path = socket_path()
                if not path:
                    raise WaylandError('missing runtime directory')
                sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                with self._lock:
                    self._sock = sock
                sock.settimeout(.5)
                sock.connect(path)
                if self._stop.is_set():
                    break
                self._transition('synchronizing')
                self._handshake()
                self._read_loop()
            except Exception as exc:
                self._log('wayland connection failed (%s)' % type(exc).__name__)
            finally:
                healthy_since = self._connection_healthy_since
                if healthy_since is not None and time.monotonic() - healthy_since >= 30:
                    failures = 0
                self._invalidate('socket_lost', notify_loss=self._ready_since is not None)
                with self._lock:
                    self.state = 'disconnected'
                    sock, self._sock = self._sock, None
                    if sock is not None:
                        sock.close()
            if self._stop.is_set():
                break
            self._transition('retry_scheduled')
            self._stop.wait(self._delay(failures))
            failures = min(6, failures + 1)
        with self._lock:
            self.state = 'stopping'
        with self._pipe_lock:
            should_close = self._close_on_exit
        if should_close:
            with self._lock:
                if self._thread is threading.current_thread():
                    self._thread = None
            self._close_pipe()

    def _remaining(self):
        remaining = self._sync_deadline - time.monotonic()
        if remaining <= 0:
            raise WaylandError('sync timeout')
        return remaining

    def _manager_sync(self, role):
        self._manager_deadlines[role] = time.monotonic() + 5
        return self._sync()

    def _sync(self):
        callback = self._alloc_id()
        self._send(1, 0, self._pack_uint(callback))
        return callback

    def _handshake(self):
        self._sync_deadline = time.monotonic() + 5
        self._registry_id = self._alloc_id()
        self._send(1, 1, self._pack_uint(self._registry_id))
        callback = self._sync()
        buf = b''
        while not self._stop.is_set():
            self._sock.settimeout(self._remaining())
            chunk = self._sock.recv(65536)
            if not chunk:
                raise WaylandError('connection closed during handshake')
            messages, buf = self._split_messages(buf + chunk)
            for idx, (oid, op, payload) in enumerate(messages):
                self._remaining()
                if oid == callback and op == 0:
                    self._parse_args('u', payload)
                    # Registry sync precedes bind responses. Keep permissions
                    # disabled through a second, post-bind round trip.
                    self._initial_sync_id = self._sync()
                    self._initial_messages = messages[idx + 1:]
                    self._initial_buf = buf
                    return
                self._dispatch(oid, op, payload)

    @staticmethod
    def _split_messages(buf):
        messages = []
        while len(buf) >= 8:
            obj_id, word = struct.unpack_from('<II', buf, 0)
            size = word >> 16
            opcode = word & 0xffff
            if obj_id == 0 or size < 8 or size % 4 != 0:
                raise ValueError('malformed wayland message header')
            if len(buf) < size:
                break
            messages.append((obj_id, opcode, buf[8:size]))
            buf = buf[size:]
        return messages, buf

    def _bind_registry_id(self):
        return self._registry_id if self._registry_id is not None else 2

    def _on_global(self, payload):
        # wl_registry.global(name: uint, interface: string, version: uint)
        name, interface, version = self._parse_args('usu', payload)
        if interface in (MANAGER_IFACE, EXT_WORKSPACE_IFACE, EXT_TOPLEVEL_LIST_IFACE,
                         WL_OUTPUT_IFACE, HYPR_MAP_MANAGER_IFACE):
            if version < 1 or len(self._globals) >= 512:
                raise WaylandError('invalid registry')
            self._globals[name] = payload
        if interface in (MANAGER_IFACE, EXT_WORKSPACE_IFACE, EXT_TOPLEVEL_LIST_IFACE,
                         HYPR_MAP_MANAGER_IFACE):
            prev = self.protocols.get(interface, 0)
            if version > prev:
                self.protocols[interface] = version
        reg_id = self._bind_registry_id()
        if interface == HYPR_MAP_MANAGER_IFACE:
            if self._hypr_map.bind_manager(reg_id, name, version):
                for wid, win in list(self.toplevels.items()):
                    if win.lifetime is not None:
                        self._hypr_map.request_for_wlr(wid, win.lifetime)
                for entry in self._ext_list.snapshot.toplevels:
                    self._hypr_map.request_for_ext(entry.lifetime.handle, entry.lifetime)
                self._log('bound %s v%d' % (HYPR_MAP_MANAGER_IFACE, self._hypr_map.manager_version))
            return
        if interface == WL_OUTPUT_IFACE:
            self._ext_ws.bind_output(reg_id, name, version)
            return
        if interface == EXT_WORKSPACE_MANAGER_IFACE:
            if self._ext_ws.bind_manager(reg_id, name, version):
                self._manager_healthy_since.pop(name, None)
                if self._running:
                    self._manager_deadlines['ext_ws'] = time.monotonic() + 5
                # Recreate bindings discarded by malformed output events.
                for data in self._globals.values():
                    output, iface, ver = self._parse_args('usu', data)
                    if iface == WL_OUTPUT_IFACE:
                        self._ext_ws.bind_output(reg_id, output, ver)
                self._log('bound %s v%d' % (EXT_WORKSPACE_MANAGER_IFACE, self._ext_ws.manager_version))
            return
        if interface == EXT_TOPLEVEL_LIST_IFACE:
            if self._ext_list.bind_manager(reg_id, name, version):
                self._manager_healthy_since.pop(name, None)
                self._list_sync_id = self._manager_sync('ext_list') if self._running else None
                self._log('bound %s v%d' % (EXT_TOPLEVEL_LIST_IFACE, self._ext_list.manager_version))
            return
        if interface != MANAGER_IFACE or self.manager_id is not None:
            return
        self.manager_global = name
        self.manager_version = min(version, 2)
        wid = self._alloc_id()
        self.manager_id = wid
        payload = (self._pack_uint(name) + self._pack_string(MANAGER_IFACE) +
                   self._pack_uint(self.manager_version) + self._pack_uint(wid))
        self._send(reg_id, 0, payload)                        # registry.bind
        if self._running:
            self._manager_healthy_since.pop(name, None)
            self._health_state = EvidenceState.UNKNOWN
            self._wlr_sync_id = self._manager_sync('wlr')
        self._log('bound %s v%d' % (MANAGER_IFACE, self.manager_version))

    def _on_global_remove(self, payload):
        (name,) = self._parse_args('u', payload)
        self._globals.pop(name, None)
        self._recover.pop(name, None)
        self._recover_attempts.pop(name, None)
        self._manager_healthy_since.pop(name, None)
        if self.manager_global is not None and name == self.manager_global:
            self._enqueue('wlr_lost', 'toplevel_global_removed', send_stop=True)
            return
        tl_result = self._ext_list.on_global_remove(name)
        if tl_result is not None:
            for entry in self._toplevel_list_snapshot.toplevels:
                self._hypr_map.retire_handle(entry.lifetime)
            self._list_sync_id = None
            self._manager_deadlines.pop('ext_list', None)
            self.protocols.pop(EXT_TOPLEVEL_LIST_IFACE, None)
            self._enqueue('toplevel_list', tl_result)
            return
        if self._hypr_map.on_global_remove(name) is not None:
            self.protocols.pop(HYPR_MAP_MANAGER_IFACE, None)
            return
        result = self._ext_ws.on_global_remove(name)
        if result is not None:
            if result[1].disconnected:
                self._manager_deadlines.pop('ext_ws', None)
                self.protocols.pop(EXT_WORKSPACE_IFACE, None)
            self._enqueue('topology', result)

    def _capability_set(self):
        caps = set()
        if self.has_toplevels():
            caps.update((
                Capability.WINDOW_ENUMERATION,
                Capability.ACTIVE_WINDOW,
                Capability.WINDOW_MANAGEMENT,
                Capability.CONNECTION_HEALTH,
            ))
            if self.manager_version >= 2:
                caps.add(Capability.FULLSCREEN)
        if (self._ext_list.bound
                and self._ext_list.health_state is EvidenceState.KNOWN):
            # ext-foreign-toplevel-list-v1 supplies enumeration ONLY.
            caps.update((
                Capability.WINDOW_ENUMERATION,
                Capability.TOPLEVEL_LIST,
                Capability.CONNECTION_HEALTH,
            ))
        if (self._ext_ws.bound
                and self._ext_ws.health_state is EvidenceState.KNOWN):
            # ext-workspace-v1 supplies topology and events ONLY. Never
            # advertise WORKSPACE_OCCUPANCY or OUTPUT_PLACEMENT from it.
            caps.update((
                Capability.WORKSPACE_TOPOLOGY,
                Capability.WORKSPACE_EVENTS,
                Capability.CONNECTION_HEALTH,
            ))
        return frozenset(caps)

    def _supported_window_actions(self):
        if not self.has_toplevels():
            return frozenset()
        actions = {'minimize', 'unminimize', 'maximize', 'unmaximize',
                   'close', 'unminimize_all', 'restore'}
        if self.manager_version >= 2:
            actions.update(('fullscreen', 'unset_fullscreen'))
        return frozenset(actions)

    def _ext_snapshot(self, attr, tracker):
        snapshot = getattr(self, attr)
        if not self._running or self.state != 'ready':
            return snapshot
        connection = self.connection_epoch

        def current(epoch, revision):
            with self._lock:
                return (not self._stop.is_set() and self._running and self.state == 'ready'
                        and self.connection_epoch == connection and tracker.bound
                        and tracker.health_state is EvidenceState.KNOWN
                        and getattr(self, attr) is snapshot
                        and tracker.epoch == epoch and snapshot.revision == revision)

        return replace(snapshot, live_revision=current)

    def workspace_topology(self):
        """Return the latest atomically committed ext-workspace-v1 snapshot."""
        with self._lock:
            return self._ext_snapshot('_topology_snapshot', self._ext_ws)

    def toplevel_list(self):
        """Return the independent ext-foreign-toplevel-list-v1 snapshot."""
        with self._lock:
            return self._ext_snapshot('_toplevel_list_snapshot', self._ext_list)

    def hyprland_mappings(self):
        """Return immutable snapshot of verified Hyprland toplevel mappings."""
        with self._lock:
            connection = self.connection_epoch
            snap = self._hypr_map.snapshot()
            if not self._running or self.state != 'ready' or not snap.connected:
                return snap

            def current(epoch, revision):
                with self._lock:
                    return (not self._stop.is_set() and self._running and self.state == 'ready'
                            and self.connection_epoch == connection and self._hypr_map.bound
                            and self._hypr_map.health_state is EvidenceState.KNOWN
                            and self._hypr_map.epoch == epoch
                            and self._hypr_map.snapshot().revision == revision)

            return self._hypr_map.snapshot(live_revision=current)

    def capabilities(self):
        """Explicit protocol-first capability report for the active session."""
        with self._lock:
            protos = getattr(self, 'protocols', {})
            cap_set = self._capability_set()
            ws_snap = self._topology_snapshot
            tl_snap = self._toplevel_list_snapshot
            tl_known = (self._ext_list.bound
                        and self._ext_list.health_state is EvidenceState.KNOWN)
            return {
                'connectionState': self.state,
                'connectionEpoch': self.connection_epoch,
                'toplevels': self.has_toplevels(),
                'wlrToplevels': self.has_toplevels(),
                'windowManagement': self.has_toplevels(),
                'fullscreen': self.has_toplevels() and self.manager_version >= 2,
                'extWorkspace': EXT_WORKSPACE_IFACE in protos,
                'extToplevelList': EXT_TOPLEVEL_LIST_IFACE in protos,
                'hyprlandToplevelMapping': self._hypr_map.bound,
                'hyprlandMappingHealth': self._hypr_map.health_state.value,
                'hyprlandMappingEpoch': self._hypr_map.epoch,
                'hyprlandMappingPending': len(self._hypr_map._pending),
                'hyprlandMappingConflicts': len(self._hypr_map._conflicted_addrs),
                'toplevelList': tl_known,
                'toplevelListInitialComplete': bool(tl_snap.initial_complete),
                'toplevelListHealth': tl_snap.health.state.value,
                'toplevelListEpoch': tl_snap.epoch,
                'workspaceTopology': (self._ext_ws.bound
                                      and self._ext_ws.health_state is EvidenceState.KNOWN),
                'workspaceTopologyHealth': ws_snap.health.state.value,
                'workspaceTopologyEpoch': ws_snap.epoch,
                'protocols': dict(protos),
                'workspaceAdapter': getattr(self, 'workspace_provider', None),
                'capabilitySet': sorted(c.value for c in cap_set),
                'capabilityLevel': classify_capability_level(cap_set).value,
                'capabilityMode': CAPABILITY_LEVEL_MODES[classify_capability_level(cap_set)],
                'epoch': self._epochs.epoch,
                'revision': self._epochs.revision,
                'health': self._health_state.value,
            }

    def _focus_pending(self):
        # H_DONE publishes properties atomically. Until then a withdrawal
        # or competing activation suspends dispatch, even for pinned handles.
        return any(batch.get('_focus_changed') for batch in self._pending.values())

    def _current_revision(self, epoch, revision):
        with self._lock:
            return (self.has_toplevels() and self._health_state is EvidenceState.KNOWN
                    and not self._focus_pending()
                    and self._epochs.epoch == epoch and self._epochs.revision == revision)

    def evidence_snapshot(self, now=None):
        with self._lock:
            return self._snapshot(now)

    def _snapshot(self, now):
        """Build an immutable EvidenceSnapshot for wlr-foreign-toplevel only.

        Does not fabricate PID proof, workspace occupancy, or output placement.
        """
        health_ts = self._last_health_ts if self._last_health_ts > 0 else (
            self._last_snapshot_ts if self._last_snapshot_ts > 0 else (0.0 if now is None else float(now))
        )
        epoch = self._epochs.epoch
        revision = self._epochs.revision
        connected = self.has_toplevels() and self._health_state is EvidenceState.KNOWN
        provider = ProviderId('wlr-foreign-toplevel', 'wayland-protocol', self.manager_version)
        health_state = (self._health_state if self._health_state is EvidenceState.DISCONNECTED
                        else (EvidenceState.KNOWN if connected else EvidenceState.UNKNOWN))
        health = ConnectionHealth(provider, epoch, revision, connected, health_state,
                                  health_ts, self._health_reason)
        if not connected:
            # In list-only environments, expose verified enumeration WITHOUT
            # claiming active window, PID, occupancy, placement, or actions.
            tl_snap = self._toplevel_list_snapshot
            if (tl_snap is not None and tl_snap.health.connected
                    and tl_snap.health.state is EvidenceState.KNOWN):
                records = tuple(
                    WindowRecord(
                        lifetime=entry.lifetime,
                        provider=entry.provider,
                        app_id=entry.app_id,
                        title=entry.title,
                        activated=None,
                        maximized=None,
                        minimized=None,
                        fullscreen=None,
                        outputs=frozenset(),
                        output_state=EvidenceState.UNSUPPORTED,
                        timestamp=entry.timestamp,
                    )
                    for entry in tl_snap.toplevels
                )
                return EvidenceSnapshot(
                    provider=tl_snap.provider,
                    live_revision=self.toplevel_list().live_revision,
                    epoch=tl_snap.epoch,
                    revision=tl_snap.revision,
                    timestamp=tl_snap.timestamp,
                    seat=None,
                    serial=None,
                    capabilities=self._capability_set(),
                    health=tl_snap.health,
                    active_window=ActiveWindowEvidence(
                        EvidenceState.UNSUPPORTED, tl_snap.provider,
                        tl_snap.epoch, tl_snap.revision, tl_snap.timestamp,
                        reason='list_has_no_activation',
                    ),
                    process_identity=ProcessIdentityEvidence(
                        EvidenceState.UNSUPPORTED, tl_snap.provider,
                        tl_snap.epoch, tl_snap.revision, tl_snap.timestamp,
                        reason='protocol_has_no_pid',
                    ),
                    workspace_occupancy=WorkspaceOccupancyEvidence(
                        EvidenceState.UNSUPPORTED, tl_snap.provider,
                        tl_snap.epoch, tl_snap.revision, tl_snap.timestamp,
                        reason='protocol_has_no_workspace',
                    ),
                    output_placement=OutputPlacementEvidence(
                        EvidenceState.UNSUPPORTED, tl_snap.provider,
                        tl_snap.epoch, tl_snap.revision, tl_snap.timestamp,
                        reason='protocol_has_no_placement',
                    ),
                    window_management=WindowManagementEvidence(
                        EvidenceState.UNSUPPORTED, tl_snap.provider,
                        tl_snap.epoch, tl_snap.revision, tl_snap.timestamp,
                        reason='list_has_no_window_management',
                    ),
                    windows=records,
                    source_health=((tl_snap.provider.name, tl_snap.epoch, tl_snap.health),),
                )
            return EvidenceSnapshot.unknown(
                provider=provider,
                epoch=epoch,
                revision=revision,
                health_state=health_state,
                connected=False,
                capabilities=frozenset(),
                reason=self._health_reason or 'no_toplevel_manager',
                timestamp=health_ts,
            )
        win = self.focused_window()
        auth_revs = []
        if any(other.activated and other is not win for other in self.toplevels.copy().values()):
            active = ActiveWindowEvidence(EvidenceState.CONFLICT, provider, epoch, revision,
                                          health_ts, reason='focus_conflict')
        elif win is not None and win.activated:
            act_ts = win.activation_ts or win.observed_ts or health_ts
            act_rev = win.activation_rev if win.activation_rev > 0 else revision
            active = ActiveWindowEvidence(
                EvidenceState.KNOWN, provider, epoch, act_rev, act_ts,
                lifetime=win.lifetime, app_id=win.app_id or None, title=win.title or None,
            )
            auth_revs.append((provider.name, epoch, 'active_window', act_rev))
        else:
            act_ts = (win.activation_ts or win.observed_ts) if win is not None else health_ts
            active = ActiveWindowEvidence(
                EvidenceState.UNKNOWN, provider, epoch, revision, act_ts,
                lifetime=win.lifetime if win is not None else None,
                app_id=win.app_id or None if win is not None else None,
                reason='inactive' if win is not None else 'no_focused_window',
            )
        actions = self._supported_window_actions()
        wm_ts = (win.observed_ts if (win is not None and win.observed_ts > 0)
                 else (self._last_wm_ts or health_ts))
        wm_rev = (win.wm_rev if (win is not None and win.wm_rev > 0) else revision)
        wm = WindowManagementEvidence(
            EvidenceState.KNOWN if (win is not None and actions) else EvidenceState.UNKNOWN,
            provider, epoch, wm_rev, wm_ts,
            lifetime=win.lifetime if win is not None else None,
            supported_actions=actions,
        )
        if win is not None and actions:
            auth_revs.append((provider.name, epoch, 'window_management', wm_rev))
        records = tuple(
            WindowRecord(
                lifetime=t.lifetime,
                provider=provider,
                app_id=t.app_id or None,
                title=t.title or None,
                activated=bool(t.activated),
                maximized=bool(t.maximized),
                minimized=bool(t.minimized),
                fullscreen=bool(t.fullscreen) if self.manager_version >= 2 else None,
                outputs=frozenset(),
                output_state=EvidenceState.UNKNOWN,
                timestamp=t.observed_ts or health_ts,
            )
            for t in list(self.toplevels.values())
            if t.lifetime is not None
        )
        return EvidenceSnapshot(
            provider=provider,
            epoch=epoch,
            revision=revision,
            timestamp=active.timestamp if active.timestamp > 0 else health_ts,
            seat=None,
            serial=None,
            capabilities=self._capability_set(),
            health=health,
            active_window=active,
            process_identity=ProcessIdentityEvidence(
                EvidenceState.UNSUPPORTED, provider, epoch, revision, health_ts,
                reason='protocol_has_no_pid',
            ),
            workspace_occupancy=WorkspaceOccupancyEvidence(
                EvidenceState.UNSUPPORTED, provider, epoch, revision, health_ts,
                reason='protocol_has_no_workspace',
            ),
            output_placement=OutputPlacementEvidence(
                EvidenceState.UNSUPPORTED, provider, epoch, revision, health_ts,
                reason='protocol_has_no_placement',
            ),
            window_management=wm,
            windows=records,
            source_health=((provider.name, epoch, health),),
            authoritative_revisions=tuple(auth_revs),
            live_revision=self._current_revision,
        )

    def _read_loop(self):
        pending_msgs, self._initial_messages = self._initial_messages, []
        buf, self._initial_buf = self._initial_buf, b''
        for message in pending_msgs:
            with self._lock:
                self._dispatch(*message)
        while self._running:
            if self._sync_deadline is not None:
                self._sock.settimeout(self._remaining())
            else:
                now = time.monotonic()
                for name, deadline in list(self._recover.items()):
                    if deadline <= now:
                        del self._recover[name]
                        with self._lock:
                            self._on_global(self._globals[name])
                for role, deadline in list(self._manager_deadlines.items()):
                    if now >= deadline:
                        self._expire_manager(role)
                with self._lock:
                    self._hypr_map.expire_pending(now)
                    hypr_deadline = self._hypr_map.next_deadline()
                deadlines = list(self._recover.values()) + list(self._manager_deadlines.values())
                if hypr_deadline is not None:
                    deadlines.append(hypr_deadline)
                if deadlines:
                    timeout = max(0, min(deadlines) - time.monotonic())
                    if not select.select([self._sock], [], [], timeout)[0]:
                        continue
            chunk = self._sock.recv(65536)
            if not chunk:
                break
            messages, buf = self._split_messages(buf + chunk)
            for message in messages:
                if self._stop.is_set():
                    return
                with self._lock:
                    self._dispatch(*message)

    def _expire_manager(self, role):
        """Time out only the stalled manager without tearing down healthy siblings."""
        with self._lock:
            self._manager_deadlines.pop(role, None)
            if role == 'wlr' and self._wlr_sync_id is not None:
                name = self.manager_global
                self._retry_manager(name)
                self._retire_wlr('sync_timeout', send_destroy=True, send_stop=True)
                self._notify('lost', None)
            elif role == 'ext_list' and self._list_sync_id is not None:
                name = self._ext_list.manager_global
                self._list_sync_id = None
                result = self._ext_list.disconnect('sync_timeout', send_destroy=True, track_retired=True)
                self._retry_manager(name)
                self.protocols.pop(EXT_TOPLEVEL_LIST_IFACE, None)
                self._notify('toplevel_list', result)
            elif role == 'ext_ws' and self._ext_ws.bound and self._ext_ws.health_state is not EvidenceState.KNOWN:
                name = self._ext_ws.manager_global
                result = self._ext_ws.disconnect('sync_timeout', keep_outputs=True,
                                                   send_destroy=True, send_stop=True)
                self._retry_manager(name)
                self.protocols.pop(EXT_WORKSPACE_IFACE, None)
                self._notify('topology', result)
            self._update_connection_health()

    def _update_connection_health(self):
        any_healthy = (
            (self.manager_id is not None and self._health_state is EvidenceState.KNOWN)
            or (self._ext_list.bound and self._ext_list.health_state is EvidenceState.KNOWN)
            or (self._ext_ws.bound and self._ext_ws.health_state is EvidenceState.KNOWN)
        )
        if any_healthy and self.state == 'ready':
            if self._connection_healthy_since is None:
                self._connection_healthy_since = time.monotonic()
        else:
            self._connection_healthy_since = None

    def _dispatch(self, obj_id, opcode, payload):
        if self._sync_deadline is not None:
            self._remaining()
        if obj_id == 1:
            if opcode == 0:
                raise WaylandError('wl_display.error')
            return
        if obj_id == self._initial_sync_id and opcode == 0:
            self._parse_args('u', payload)
            self._initial_sync_id = self._sync_deadline = None
            self._sock.settimeout(None)
            self._ready_since = time.monotonic()
            self._transition('ready')
            self._update_connection_health()
            self._enqueue('focus', None)
            return
        if obj_id == self._wlr_sync_id and opcode == 0:
            self._parse_args('u', payload)
            self._wlr_sync_id = None
            self._manager_deadlines.pop('wlr', None)
            self._health_state = EvidenceState.KNOWN
            self._health_reason = ''
            now_ts = time.monotonic()
            self._last_health_ts = self._last_wm_ts = now_ts
            if self.manager_global is not None:
                self._manager_healthy_since[self.manager_global] = now_ts
            self._update_connection_health()
            self._epochs.next_revision()
            self._enqueue('focus', None)
            return
        if self._list_sync_id is not None and obj_id == self._list_sync_id and opcode == 0:
            self._parse_args('u', payload)
            self._list_sync_id = None
            self._manager_deadlines.pop('ext_list', None)
            synced = self._ext_list.mark_synced()
            if self._ext_list.manager_global is not None and self._ext_list.health_state is EvidenceState.KNOWN:
                self._manager_healthy_since[self._ext_list.manager_global] = time.monotonic()
            self._update_connection_health()
            if synced is not None:
                self._enqueue('toplevel_list', synced)
            return
        if self._registry_id is not None and obj_id == self._registry_id:
            if opcode == 0:
                self._on_global(payload)
            elif opcode == 1:
                self._on_global_remove(payload)
            return
        if self._ext_ws.owns_object(obj_id):
            name = self._ext_ws.manager_global
            result = self._ext_ws.dispatch(obj_id, opcode, payload)
            if result is not None:
                if result[1].disconnected:
                    self._manager_deadlines.pop('ext_ws', None)
                    self._retry_manager(name)
                    self.protocols.pop(EXT_WORKSPACE_IFACE, None)
                    self._update_connection_health()
                elif result[0].health.state is EvidenceState.KNOWN:
                    self._manager_deadlines.pop('ext_ws', None)
                    if name is not None and name not in self._manager_healthy_since:
                        self._manager_healthy_since[name] = time.monotonic()
                    self._update_connection_health()
                self._enqueue('topology', result)
            return
        if self._ext_list.owns_object(obj_id):
            name = self._ext_list.manager_global
            prev_entries = {e.lifetime for e in self._ext_list.snapshot.toplevels}
            result = self._ext_list.dispatch(obj_id, opcode, payload)
            if result is not None:
                if result[1].disconnected:
                    for life in prev_entries:
                        self._hypr_map.retire_handle(life)
                    self._manager_deadlines.pop('ext_list', None)
                    self._retry_manager(name)
                    self._list_sync_id = None
                    self.protocols.pop(EXT_TOPLEVEL_LIST_IFACE, None)
                    self._update_connection_health()
                elif self._hypr_map.bound:
                    curr_entries = {e.lifetime for e in result[0].toplevels}
                    for life in prev_entries - curr_entries:
                        self._hypr_map.retire_handle(life)
                    for life in curr_entries - prev_entries:
                        self._hypr_map.request_for_ext(life.handle, life)
                self._enqueue('toplevel_list', result)
            return
        if self._ext_ws.dispatch_retired(obj_id, opcode, payload):
            return
        if self._ext_list.dispatch_retired(obj_id, opcode, payload):
            return
        if self._hypr_map.dispatch_retired(obj_id, opcode, payload):
            return
        if self._hypr_map.owns_object(obj_id):
            was_bound = self._hypr_map.bound
            name = self._hypr_map.manager_global
            self._hypr_map.dispatch(obj_id, opcode, payload)
            if was_bound and not self._hypr_map.bound and name is not None:
                self._retry_manager(name)
                self.protocols.pop(HYPR_MAP_MANAGER_IFACE, None)
            return
        if obj_id in self._retired_wlr_managers:
            if opcode == MGR_TOPLEVEL and len(payload) == 4:
                new_id = struct.unpack_from('<I', payload, 0)[0]
                if (new_id not in self._shared_reserved_ids()
                        and new_id not in self.toplevels
                        and not self._ext_ws.owns_object(new_id)
                        and not self._ext_list.owns_object(new_id)):
                    self._send(new_id, REQ_DESTROY)
            elif opcode == MGR_FINISHED:
                self._retired_wlr_managers.pop(obj_id, None)
            return
        if obj_id == self.manager_id:
            if opcode == MGR_TOPLEVEL:
                if len(payload) != 4 or len(self.toplevels) >= 4096:
                    raise ValueError('truncated toplevel event')
                new_id = struct.unpack_from('<I', payload, 0)[0]
                if (new_id in (0, 1, self._registry_id, self.manager_id,
                               self._initial_sync_id, self._wlr_sync_id, self._list_sync_id)
                        or self._ext_ws.owns_object(new_id)
                        or self._ext_list.owns_object(new_id)):
                    raise ValueError('invalid_object_id')
                self._pending.pop(new_id, None)
                if new_id in self.toplevels:
                    old_win = self.toplevels[new_id]
                    if old_win.lifetime is not None:
                        self._hypr_map.retire_handle(old_win.lifetime)
                    self._lifetimes.retire(new_id)
                    if self.focused_wid == new_id:
                        self.focused_wid = None
                        self._enqueue('focus', None)
                lifetime = self._lifetimes.register(new_id)
                self.toplevels[new_id] = Toplevel(new_id, lifetime=lifetime)
                if self._hypr_map.bound:
                    self._hypr_map.request_for_wlr(new_id, lifetime)
                self._epochs.next_revision()
                now_ts = time.monotonic()
                self._last_snapshot_ts = now_ts
                self._last_health_ts = now_ts
                self._enqueue('update', None)
            elif opcode == MGR_FINISHED:
                self._retry_manager(self.manager_global)
                self._enqueue('wlr_lost', 'manager_finished')
            return
        win = self.toplevels.get(obj_id)
        if win is None:
            return
        staged = self._pending.setdefault(obj_id, {})
        if opcode == H_TITLE:
            staged['title'] = self._parse_args('s', payload, errors='replace')[0]
        elif opcode == H_APP_ID:
            staged['app_id'] = self._parse_args('s', payload, errors='replace')[0]
            # Revoke immediately, but publish properties only at done. A
            # second app_id in this batch must not resurrect an old pin.
            if (staged['app_id'] != win.app_id and not staged.get('_revoked')
                    and (win.observed_ts or self.focused_wid == obj_id)):
                self._renew_pin(win)
                self._epochs.next_revision()
                staged['_revoked'] = True
        elif opcode == H_STATE:
            states = self._parse_args('a', payload)[0]
            if len(states) % 4 != 0:
                raise ValueError('malformed state array')
            values = struct.unpack('<%dI' % (len(states) // 4), states) if states else ()
            staged['maximized'] = STATE_MAXIMIZED in values
            staged['minimized'] = STATE_MINIMIZED in values
            staged['fullscreen'] = STATE_FULLSCREEN in values
            staged['activated'] = STATE_ACTIVATED in values
            if (staged['activated'] != win.activated
                    and (obj_id == self.focused_wid or staged['activated'])
                    and not staged.get('_focus_changed')):
                staged['_focus_changed'] = True
                self._epochs.next_revision()
        elif opcode == H_DONE:
            # Copy-on-write immutable Toplevel snapshot; never mutate in place.
            # Preserve per-evidence observation timestamps on empty commits.
            staged = self._pending.pop(obj_id, {})
            was_activated = win.activated
            was_app_id = win.app_id
            was_state = (win.maximized, win.minimized, win.fullscreen)
            staged.pop('_focus_changed', None)
            revoked = staged.pop('_revoked', False)
            if not staged and win.observed_ts > 0 and not revoked:
                return
            next_win = copy(win)
            for attr, val in staged.items():
                setattr(next_win, attr, val)
            _ep, rev = self._epochs.next_revision()
            now_ts = time.monotonic()
            next_win.observed_ts = now_ts
            next_win.wm_rev = rev
            if next_win.app_id != was_app_id or ('app_id' in staged and next_win.identity_ts == 0.0):
                next_win.identity_ts = now_ts
            if next_win.activated != was_activated or ('activated' in staged and next_win.activation_ts == 0.0):
                next_win.activation_ts = now_ts
                next_win.activation_rev = rev
            elif next_win.activation_rev == 0:
                next_win.activation_rev = rev
            if (next_win.maximized, next_win.minimized, next_win.fullscreen) != was_state or next_win.state_ts == 0.0:
                next_win.state_ts = now_ts
            self.toplevels[obj_id] = next_win
            self._last_snapshot_ts = now_ts
            if (revoked or next_win.app_id != was_app_id) and self.focused_wid == obj_id:
                self._enqueue('focus', None)
            if next_win.activated and (not was_activated or self.focused_wid != next_win.wid):
                self._maybe_focus(next_win)
            self._enqueue('update', None)
        elif opcode == H_CLOSED:
            # Immediately invalidate and retire handle on closure; never wait for H_DONE.
            self._pending.pop(obj_id, None)
            if win.lifetime is not None:
                self._hypr_map.retire_handle(win.lifetime)
            self._lifetimes.retire(obj_id)
            self._epochs.next_revision()
            now_ts = time.monotonic()
            self._last_snapshot_ts = now_ts
            self._last_health_ts = now_ts
            self._enqueue('update', None)
            if self.focused_wid == obj_id:
                self.focused_wid = None
                self._enqueue('focus', None)
            self.toplevels.pop(obj_id, None)
            self._send(obj_id, REQ_DESTROY)

    def _renew_pin(self, win):
        # A handle is still mapped, but old commands must never become current
        # again after A -> B -> A, even when GLib coalesces both notifications.
        old_lifetime = win.lifetime
        replacement = copy(win)
        new_lifetime = self._lifetimes.register(win.wid)
        replacement.lifetime = new_lifetime
        self.toplevels[win.wid] = replacement
        if old_lifetime is not None:
            self._hypr_map.retire_handle(old_lifetime)
        if self._hypr_map.bound:
            self._hypr_map.request_for_wlr(win.wid, new_lifetime)
        return replacement

    def _maybe_focus(self, win):
        # Only follow activation. Opening the plugin's own popup takes
        # keyboard focus away from the app, so clearing focus on
        # deactivation would hide the menus while the user is using them.
        if win.activated and self.focused_wid != win.wid:
            old = self.toplevels.get(self.focused_wid)
            if old is not None:
                self._renew_pin(old)
            self.focused_wid = win.wid
            self._enqueue('focus', None)

    # ------------------------------------------------------------- helpers

    @staticmethod
    def _parse_args(signature, payload, *, errors='strict'):
        return parse_wl_args(signature, payload, errors=errors)

    def _retry_manager(self, name):
        if name in self._globals:
            now = time.monotonic()
            healthy_since = self._manager_healthy_since.pop(name, None)
            attempt, _last_failure = self._recover_attempts.get(name, (0, 0.0))
            # Reset backoff ONLY after actual synchronized healthy uptime >= 30s.
            if healthy_since is not None and now - healthy_since >= 30.0:
                attempt = 0
            delay = min(8.0, .25 * 2 ** min(attempt, 5)) * random.uniform(.75, 1.)
            self._recover_attempts[name] = (attempt + 1, now)
            self._recover[name] = now + delay
            self._update_connection_health()

    def _enqueue(self, kind, payload, *, send_stop=False):
        if kind == 'lost':
            self._invalidate(payload or 'socket_lost')
            return
        if kind == 'wlr_lost':
            self._retire_wlr(payload, send_destroy=True, send_stop=send_stop)
            self._update_connection_health()
            kind = 'lost'
        self._notify(kind, payload)

    def _notify(self, kind, payload):
        if kind == 'topology':
            self._topology_snapshot = payload[0]
        elif kind == 'toplevel_list':
            self._toplevel_list_snapshot = payload[0]
        epoch = self.connection_epoch
        is_disc = kind in ('topology', 'toplevel_list') and payload[1].disconnected

        def _is_loss_entry(k, pl):
            return k == 'lost' or (k in ('topology', 'toplevel_list') and pl[1].disconnected)

        def _append_bounded():
            if len(self._queue) >= 128:
                drop = next((i for i, (_, k, pl) in enumerate(self._queue)
                             if not _is_loss_entry(k, pl)), None)
                if drop is None:
                    return False
                del self._queue[drop]
            self._queue.append((epoch, kind, payload))
            return True

        with self._queue_lock:
            if kind in ('update', 'focus'):
                if any(ep == epoch and k == kind for ep, k, _ in self._queue):
                    return
                _append_bounded()
            elif kind == 'lost':
                for idx in range(len(self._queue) - 1, -1, -1):
                    if self._queue[idx][1] == 'lost':
                        self._queue[idx] = (epoch, 'lost', payload)
                        break
                else:
                    if not _append_bounded():
                        # Never lose authorization revocation even when all 128 slots hold loss entries.
                        self._lost_pending = True
            elif is_disc:
                for idx in range(len(self._queue) - 1, -1, -1):
                    _ep, k, pl = self._queue[idx]
                    if k == kind and pl[1].disconnected:
                        self._queue[idx] = (epoch, kind, payload)
                        break
                else:
                    if not _append_bounded():
                        self._disconnect_events[kind] = (epoch, payload)
            elif kind in ('topology', 'toplevel_list'):
                # Coalesce intermediate non-disconnect snapshots per connection epoch.
                for idx in range(len(self._queue) - 1, -1, -1):
                    ep, k, pl = self._queue[idx]
                    if ep == epoch and k == kind and not pl[1].disconnected:
                        self._queue[idx] = (epoch, kind, payload)
                        return
                _append_bounded()
            else:
                _append_bounded()
        with self._pipe_lock:
            if self._wfd is None:
                return
            try:
                os.write(self._wfd, b'\x01')
            except OSError:
                pass

    # ------------------------------------------------------ window actions

    def _focused_id(self):
        return self.focused_wid

    def window_state(self):
        """Snapshot of the focused window's live state, or None."""
        with self._lock:
            win = self.focused_window()
            if win is None:
                return None
            return {'appId': win.app_id, 'title': win.title,
                    'maximized': win.maximized, 'minimized': win.minimized,
                    'fullscreen': win.fullscreen}

    def any_activated(self):
        """False when no toplevel holds activation (e.g. an empty workspace)."""
        with self._lock:
            return any(t.activated for t in self.toplevels.values())

    def window_action(self, action, expected=None, *, pinned=None):
        with self._lock:
            if not self.has_toplevels() or action not in self._supported_window_actions():
                return False
            # The desktop-wide restore operation deliberately has no focus
            # prerequisite. It still needs a synchronized manager and live IDs.
            if action != 'unminimize_all':
                if self._focus_pending():
                    return False
                win = self.focused_window()
                if win is None or any(t.activated and t is not win for t in self.toplevels.values()):
                    return False
            return self._window_action(action, expected, pinned)

    def _window_action(self, action, expected, pinned):
        def _same_ref(live, ref):
            ref_life = getattr(ref, 'lifetime', None)
            if not isinstance(ref_life, ObjectLifetime):
                return live is ref
            live_life = getattr(live, 'lifetime', None)
            return isinstance(live_life, ObjectLifetime) and live_life.matches(ref_life)

        if expected is not None:
            win = self.focused_window()
            if (action not in ('maximize', 'minimize') or not _same_ref(win, expected)
                    or not win.activated or self.toplevels.get(win.wid) is not win):
                return False
            # Preserve Phase 6's pinned reversible action path.
            opcode = (REQ_SET_MINIMIZED if action == 'minimize' else
                      REQ_UNSET_MAXIMIZED if win.maximized else REQ_SET_MAXIMIZED)
            return bool(self._send(win.wid, opcode))
        if action == 'unminimize_all':
            # "Bring All to Front": needs no focused window (an empty desktop
            # has none); every compositor speaking the protocol restores them
            restored = False
            for other_id, other in list(self.toplevels.items()):
                if other.minimized and self._lifetimes.is_live(other.lifetime):
                    restored = bool(self._send(other_id, REQ_UNSET_MINIMIZED)) or restored
            return restored
        win = self.focused_window()
        if win is None or (pinned is not None and
                           (not _same_ref(win, pinned) or not win.activated)):
            return False
        wid = win.wid
        if self.umbriel:
            toggles = {
                'maximize': ['maximize'],
                'unmaximize': ['maximize'] if win.maximized else [],
                'fullscreen': ['fullscreen'],
                'unset_fullscreen': ['fullscreen'] if win.fullscreen else [],
                'restore': ((['maximize'] if win.maximized else []) +
                            (['fullscreen'] if win.fullscreen else [])),
            }.get(action)
            if toggles is not None:
                return bool(toggles) and all(
                    self._umbriel_msg(UMBRIEL_GEOMETRY_ACTIONS[toggle])
                    for toggle in toggles)
        if action == 'minimize':
            ok = self._send(wid, REQ_SET_MINIMIZED)
        elif action == 'unminimize':
            ok = self._send(wid, REQ_UNSET_MINIMIZED)
        elif action == 'maximize':
            ok = self._send(wid, REQ_UNSET_MAXIMIZED if win.maximized else REQ_SET_MAXIMIZED)
        elif action == 'unmaximize':
            ok = self._send(wid, REQ_UNSET_MAXIMIZED)
        elif action == 'fullscreen':
            # fullscreen requests exist since protocol version 2; sending
            # them to a v1-only compositor would kill the connection
            if self.manager_version < 2:
                return False
            if win.fullscreen:
                ok = self._send(wid, REQ_UNSET_FULLSCREEN)
            else:
                # null wl_output object: fullscreen on the current output
                ok = self._send(wid, REQ_SET_FULLSCREEN, self._pack_uint(0))
        elif action == 'unset_fullscreen':
            if self.manager_version < 2:
                return False
            ok = self._send(wid, REQ_UNSET_FULLSCREEN)
        elif action == 'restore':
            ok = self._send(wid, REQ_UNSET_MAXIMIZED)
            if ok and self.manager_version >= 2:
                ok = self._send(wid, REQ_UNSET_FULLSCREEN)
        elif action == 'close':
            if (not _same_ref(win, pinned) or self.toplevels.get(wid) is not win
                    or not self._lifetimes.is_live(win.lifetime)):
                return False
            return bool(self._send(wid, REQ_CLOSE))
        else:
            return False
        return bool(ok) and self.has_toplevels()

    def _umbriel_msg(self, action):
        # fire-and-forget: this runs on the GLib loop and must not block;
        # finished children are reaped by the next Popen
        try:
            subprocess.Popen(['umbriel', 'msg', action],
                             stdin=subprocess.DEVNULL,
                             stdout=subprocess.DEVNULL,
                             stderr=subprocess.DEVNULL)
            return True
        except OSError as exc:
            self._log('umbriel msg %s failed: %s' % (action, exc))
            return False

    def has_toplevels(self):
        with self._lock:
            return (not self._stop.is_set() and self.manager_id is not None
                    and (not self.connection_epoch or
                         (self.state == 'ready' and self._health_state is EvidenceState.KNOWN)))
