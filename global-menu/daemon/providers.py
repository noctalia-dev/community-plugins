"""Compositor-independent capability model, immutable evidence snapshots,
unified optional-adapter selection, and bounded Unix socket IPC.

Phase 7C.1 keeps five concerns strictly independent:
  * window enumeration      (WindowRecord)
  * active-window evidence  (ActiveWindowEvidence)
  * process identity proof  (ProcessIdentityEvidence)
  * workspace occupancy     (WorkspaceOccupancyEvidence)
  * dispatch permission     (DispatchPermission)

Output placement (OutputPlacementEvidence), window management
(WindowManagementEvidence), and connection health (ConnectionHealth) are
modeled separately with explicit unknown states. No compositor adapter is
required; generic Wayland protocol evidence is preferred when sufficient.
"""
from collections.abc import Callable
from contextlib import contextmanager
from dataclasses import dataclass, field
from enum import Enum
import json
import os
import shutil
import select
import socket
import struct
import subprocess
import threading
import time

MAX_IPC_BYTES = 4 * 1024 * 1024
IPC_TIMEOUT_SEC = 2.0
MAIN_THREAD_IPC_TIMEOUT_SEC = 0.35
WORKER_IPC_TIMEOUT_SEC = 3.0
DEFAULT_SNAPSHOT_MAX_AGE_SEC = 10.0

PROVIDER_OVERRIDE_ENV = 'GLOBAL_MENU_FOCUS_PROVIDER'

_WORKER_PROCESS = False
_DEADLINE_LOCAL = threading.local()


class Refused(Exception):
    """Only fixed, non-sensitive reason strings belong here."""


def require(condition, reason='Refresh required'):
    if not condition:
        raise Refused(reason)


def set_worker_process(enabled=True):
    """Mark a dedicated helper subprocess as allowed the worker IPC budget."""
    global _WORKER_PROCESS
    _WORKER_PROCESS = bool(enabled)


def is_worker_process():
    return _WORKER_PROCESS


def ipc_timeout(worker_process=None):
    worker = _WORKER_PROCESS if worker_process is None else bool(worker_process)
    if worker or threading.current_thread() is not threading.main_thread():
        return WORKER_IPC_TIMEOUT_SEC
    return MAIN_THREAD_IPC_TIMEOUT_SEC


@contextmanager
def deadline_scope(timeout_sec):
    """Share one monotonic deadline across nested IPC calls on the same thread."""
    proposed = time.monotonic() + float(timeout_sec)
    prev = getattr(_DEADLINE_LOCAL, 'deadline', None)
    _DEADLINE_LOCAL.deadline = proposed if prev is None else min(prev, proposed)
    try:
        yield _DEADLINE_LOCAL.deadline
    finally:
        _DEADLINE_LOCAL.deadline = prev


def current_deadline(timeout_sec=None):
    scoped = getattr(_DEADLINE_LOCAL, 'deadline', None)
    if scoped is not None:
        return scoped
    span = ipc_timeout() if timeout_sec is None else float(timeout_sec)
    return time.monotonic() + span


def remaining_timeout(deadline, label='ipc'):
    left = deadline - time.monotonic()
    require(left > 0, 'ipc_unavailable')
    return left


# ----------------------------------------------------------------- taxonomy


class EvidenceState(str, Enum):
    KNOWN = 'known'
    UNKNOWN = 'unknown'
    UNSUPPORTED = 'unsupported'
    STALE = 'stale'
    CONFLICT = 'conflict'
    DISCONNECTED = 'disconnected'


class Capability(str, Enum):
    WINDOW_ENUMERATION = 'window_enumeration'
    ACTIVE_WINDOW = 'active_window'
    PROCESS_IDENTITY = 'process_identity'
    WORKSPACE_OCCUPANCY = 'workspace_occupancy'
    WORKSPACE_TOPOLOGY = 'workspace_topology'
    OUTPUT_PLACEMENT = 'output_placement'
    WINDOW_MANAGEMENT = 'window_management'
    FULLSCREEN = 'fullscreen'
    WORKSPACE_EVENTS = 'workspace_events'
    TOPLEVEL_LIST = 'toplevel_list'
    CONNECTION_HEALTH = 'connection_health'


class CapabilityLevel(str, Enum):
    """Progressive compositor-independent degradation levels."""
    A = 'A'  # Full automatic: active focus + PID + placement + window controls
    B = 'B'  # Protocol automatic: active focus + generic menus/window controls
    C = 'C'  # Manual exporter: explicit user-selected native D-Bus exporter
    D = 'D'  # System only: system menus, Finder/HUD and diagnostics


CAPABILITY_LEVEL_MODES = {
    CapabilityLevel.A: 'full',
    CapabilityLevel.B: 'protocol',
    CapabilityLevel.C: 'manual',
    CapabilityLevel.D: 'system',
}


def classify_capability_level(capabilities=(), *, has_process_identity=False,
                              has_output_placement=False, has_manual_exporter=False,
                              has_accessible_focus=False):
    """Classify runtime capability level purely from verified capabilities.

    Never inspects compositor names or desktop branding.
    """
    caps = frozenset(capabilities or ())
    has_active = Capability.ACTIVE_WINDOW in caps
    has_pid = bool(has_process_identity or Capability.PROCESS_IDENTITY in caps)
    has_plc = bool(has_output_placement or Capability.OUTPUT_PLACEMENT in caps)
    has_wm = Capability.WINDOW_MANAGEMENT in caps
    has_enum = Capability.WINDOW_ENUMERATION in caps or Capability.TOPLEVEL_LIST in caps
    if has_active and has_pid and has_plc and has_wm:
        return CapabilityLevel.A
    if has_manual_exporter:
        return CapabilityLevel.C
    if has_active and (has_wm or has_enum):
        return CapabilityLevel.B
    if has_accessible_focus:
        # Accessibility focus alone is distinct from compositor/seat focus and
        # never promotes to automatic seat-level keyboard injection.
        return CapabilityLevel.C
    return CapabilityLevel.D


# -------------------------------------------------------- immutable records


@dataclass(frozen=True)
class ProviderId:
    name: str
    kind: str  # 'wayland-protocol' | 'compositor-adapter' | 'reconciled' | 'none'
    version: int = 0


NONE_PROVIDER = ProviderId('none', 'none', 0)


@dataclass(frozen=True)
class ObjectLifetime:
    """Monotonic identity distinguishing recycled numeric compositor handles."""
    provider: str
    epoch: int
    handle: int
    generation: int

    def matches(self, other):
        return (isinstance(other, ObjectLifetime)
                and self.provider == other.provider
                and self.epoch == other.epoch
                and self.handle == other.handle
                and self.generation == other.generation)


@dataclass(frozen=True)
class ConnectionHealth:
    provider: ProviderId
    epoch: int
    revision: int
    connected: bool
    state: EvidenceState
    timestamp: float
    reason: str = ''


@dataclass(frozen=True)
class WindowRecord:
    """Enumerated window entry. Grants no focus, PID, workspace, or action rights."""
    lifetime: ObjectLifetime
    provider: ProviderId
    app_id: str | None = None
    title: str | None = field(default=None, repr=False)
    activated: bool | None = None
    maximized: bool | None = None
    minimized: bool | None = None
    fullscreen: bool | None = None
    outputs: frozenset = frozenset()
    output_state: EvidenceState = EvidenceState.UNKNOWN
    timestamp: float = 0.0


@dataclass(frozen=True)
class ActiveWindowEvidence:
    """Active-window evidence alone never proves PID or grants dispatch."""
    state: EvidenceState
    provider: ProviderId
    epoch: int
    revision: int
    timestamp: float
    lifetime: ObjectLifetime | None = None
    app_id: str | None = None
    title: str | None = field(default=None, repr=False)
    seat: str | None = None
    serial: int | None = None
    reason: str = ''


@dataclass(frozen=True)
class ProcessIdentityEvidence:
    """Verified host PID + /proc/<pid>/stat start-time proof from an adapter."""
    state: EvidenceState
    provider: ProviderId
    epoch: int
    revision: int
    timestamp: float
    window_id: int | None = None
    app_id: str | None = None
    pid: int | None = None
    start_time: str = ''
    lifetime: ObjectLifetime | None = None
    unique_window: bool | None = None
    reason: str = ''

    def as_target(self):
        if (self.state is not EvidenceState.KNOWN
                or type(self.window_id) is not int or self.window_id <= 0
                or not isinstance(self.app_id, str) or not self.app_id.strip()
                or type(self.pid) is not int or self.pid <= 0
                or not isinstance(self.start_time, str) or not self.start_time):
            return None
        return (self.window_id, self.app_id, self.pid, self.start_time)


@dataclass(frozen=True)
class WorkspaceOccupancyEvidence:
    """Occupancy never grants focus, process identity, or action permission."""
    state: EvidenceState
    provider: ProviderId
    epoch: int
    revision: int
    timestamp: float
    empty: bool | None = None
    target_present: bool | None = None
    workspace_id: str | int | None = None
    output: str | None = None
    group_id: str | None = None
    reason: str = ''


TRUSTWORTHY_BINDING_METHODS = frozenset({
    'compositor_window_id',
    'ext_foreign_toplevel_identifier',
    'hyprland_toplevel_mapping_v1',
})


@dataclass(frozen=True)
class ToplevelWindowAssociation:
    """Verified protocol-handle <-> compositor-IPC-window association.

    Never constructed from titles, app IDs, geometry, or enumeration order.
    """
    protocol_lifetime: ObjectLifetime
    identifier: str
    adapter_provider: str
    adapter_epoch: int
    adapter_window_id: int
    method: str
    pid: int | None = None
    workspace_id: int | str | None = None
    app_id: str | None = None
    timestamp: float = 0.0

    def to_identity_binding(self, start_time):
        if (type(self.pid) is not int or self.pid <= 0
                or not isinstance(start_time, str) or not start_time):
            return None
        binding = IdentityBinding(
            protocol_lifetime=self.protocol_lifetime,
            adapter_provider=self.adapter_provider,
            adapter_epoch=self.adapter_epoch,
            adapter_window_id=self.adapter_window_id,
            pid=self.pid,
            start_time=start_time,
            method=self.method,
        )
        return binding if binding.is_trustworthy() else None


@dataclass(frozen=True)
class IdentityBinding:
    """Explicit trustworthy join between a protocol handle and adapter target.

    Only methods in TRUSTWORTHY_BINDING_METHODS are accepted. Arbitrary strings
    and title/app_id heuristics are always rejected.
    """
    protocol_lifetime: ObjectLifetime
    adapter_provider: str
    adapter_epoch: int
    adapter_window_id: int
    pid: int
    start_time: str
    method: str

    def is_trustworthy(self):
        return (isinstance(self.protocol_lifetime, ObjectLifetime)
                and bool(self.adapter_provider)
                and type(self.adapter_epoch) is int and self.adapter_epoch > 0
                and type(self.adapter_window_id) is int and self.adapter_window_id > 0
                and type(self.pid) is int and self.pid > 0
                and isinstance(self.start_time, str) and bool(self.start_time)
                and isinstance(self.method, str)
                and self.method in TRUSTWORTHY_BINDING_METHODS)


@dataclass(frozen=True)
class ToplevelListEntry:
    """Single ext_foreign_toplevel_handle_v1 entry (enumeration ONLY).

    Titles are ephemeral and omitted from repr and persistent caches.
    `identifier` is scoped to the live mapped toplevel lifetime per spec.
    """
    lifetime: ObjectLifetime
    provider: ProviderId
    identifier: str | None = None
    app_id: str | None = None
    title: str | None = field(default=None, repr=False)
    timestamp: float = 0.0


@dataclass(frozen=True)
class ToplevelListSnapshot:
    """Immutable ext-foreign-toplevel-list-v1 enumeration snapshot.

    Does NOT prove active-window identity, PID, workspace membership, or
    window management capability.
    """
    provider: ProviderId
    epoch: int
    revision: int
    timestamp: float
    health: ConnectionHealth
    toplevels: tuple = ()
    initial_complete: bool = False
    reason: str = ''

    live_revision: Callable[[int, int], bool] | None = field(default=None, repr=False, compare=False)

    def is_fresh(self, now=None, max_age=DEFAULT_SNAPSHOT_MAX_AGE_SEC):
        if self.health.state is not EvidenceState.KNOWN or not self.health.connected:
            return False
        if not self.initial_complete or self.timestamp <= 0:
            return False
        current = time.monotonic() if now is None else float(now)
        age = current - self.timestamp
        if self.live_revision is not None:
            return (self.timestamp > 0 and age >= -0.001
                    and self.live_revision(self.epoch, self.revision))
        return age >= -0.001 and age <= max_age

    @classmethod
    def unknown(cls, provider=NONE_PROVIDER, epoch=0, revision=0, *,
                health_state=EvidenceState.UNKNOWN, connected=False,
                reason='', timestamp=None, initial_complete=False):
        ts = 0.0 if timestamp is None else float(timestamp)
        return cls(
            provider=provider,
            epoch=epoch,
            revision=revision,
            timestamp=ts,
            health=ConnectionHealth(provider, epoch, revision, connected, health_state, ts, reason),
            toplevels=(),
            initial_complete=initial_complete,
            reason=reason,
        )


@dataclass(frozen=True)
class OutputPlacementEvidence:
    """Verified workspace + output placement required for mandatory shields."""
    state: EvidenceState
    provider: ProviderId
    epoch: int
    revision: int
    timestamp: float
    workspace_id: str | int | None = None
    output: str | None = None
    window_id: int | None = None
    pid: int | None = None
    start_time: str = ''
    app_id: str | None = None
    reason: str = ''

    def as_tuple(self):
        if (self.state is not EvidenceState.KNOWN
                or self.workspace_id is None
                or not isinstance(self.output, str) or not self.output):
            return None
        return (self.workspace_id, self.output)


@dataclass(frozen=True)
class OutputInfo:
    """Bound wl_output identity. Descriptions are ephemeral and omitted from repr."""
    lifetime: ObjectLifetime
    global_name: int
    name: str | None = None
    description: str | None = field(default=None, repr=False)
    scale: int | None = None
    state: EvidenceState = EvidenceState.KNOWN


@dataclass(frozen=True)
class WorkspaceInfo:
    """Single ext_workspace_handle_v1 snapshot entry.

    Duplicate names across groups/outputs are valid; identify workspaces by
    lifetime (or optional persistent workspace_id), never by name alone.
    """
    lifetime: ObjectLifetime
    workspace_id: str | None = None
    name: str | None = None
    coordinates: tuple = ()
    state_bits: int = 0
    capabilities_bits: int = 0
    group_lifetime: ObjectLifetime | None = None

    @property
    def active(self):
        return bool(self.state_bits & 1)

    @property
    def urgent(self):
        return bool(self.state_bits & 2)

    @property
    def hidden(self):
        return bool(self.state_bits & 4)


@dataclass(frozen=True)
class WorkspaceGroupInfo:
    """Single ext_workspace_group_handle_v1 snapshot entry."""
    lifetime: ObjectLifetime
    capabilities_bits: int = 0
    outputs: tuple = ()
    workspace_lifetimes: tuple = ()


@dataclass(frozen=True)
class WorkspaceTopologySnapshot:
    """Immutable ext-workspace-v1 topology committed atomically on manager.done.

    Does NOT prove window membership, workspace emptiness, focused seat,
    process identity, or output placement of any specific application window.
    """
    provider: ProviderId
    epoch: int
    revision: int
    timestamp: float
    health: ConnectionHealth
    groups: tuple = ()
    workspaces: tuple = ()
    outputs: tuple = ()
    reason: str = ''

    @property
    def active_workspaces(self):
        return tuple(w for w in self.workspaces if w.active and not w.hidden)

    @property
    def active_by_output(self):
        """Map known output names to active workspaces in groups on each output.

        Multiple outputs may each have an active workspace simultaneously.
        """
        ws_by_life = {w.lifetime: w for w in self.workspaces}
        out = {}
        for group in self.groups:
            active_in_group = tuple(
                ws_by_life[life]
                for life in group.workspace_lifetimes
                if life in ws_by_life and ws_by_life[life].active and not ws_by_life[life].hidden
            )
            for output in group.outputs:
                key = output.name if output.name else f'output:{output.global_name}'
                if key in out:
                    out[key] = out[key] + active_in_group
                else:
                    out[key] = active_in_group
        return out

    live_revision: Callable[[int, int], bool] | None = field(default=None, repr=False, compare=False)

    def is_fresh(self, now=None, max_age=DEFAULT_SNAPSHOT_MAX_AGE_SEC):
        if self.health.state is not EvidenceState.KNOWN or not self.health.connected:
            return False
        current = time.monotonic() if now is None else float(now)
        age = current - self.timestamp
        if self.live_revision is not None:
            return (self.timestamp > 0 and age >= -0.001
                    and self.live_revision(self.epoch, self.revision))
        return age >= -0.001 and age <= max_age

    @classmethod
    def unknown(cls, provider=NONE_PROVIDER, epoch=0, revision=0, *,
                health_state=EvidenceState.UNKNOWN, connected=False,
                reason='', timestamp=None):
        ts = 0.0 if timestamp is None else float(timestamp)
        return cls(
            provider=provider,
            epoch=epoch,
            revision=revision,
            timestamp=ts,
            health=ConnectionHealth(provider, epoch, revision, connected, health_state, ts, reason),
            groups=(),
            workspaces=(),
            outputs=(),
            reason=reason,
        )


@dataclass(frozen=True)
class WindowManagementEvidence:
    """Explicit actions advertised by a window-management provider."""
    state: EvidenceState
    provider: ProviderId
    epoch: int
    revision: int
    timestamp: float
    lifetime: ObjectLifetime | None = None
    supported_actions: frozenset = frozenset()
    reason: str = ''


@dataclass(frozen=True)
class DispatchPermission:
    """Derived authorization decision, kept strictly separate from evidence."""
    allowed: bool
    state: EvidenceState
    reason: str
    epoch: int
    revision: int
    timestamp: float
    can_activate_native: bool = False
    can_send_input: bool = False
    can_discover_cold: bool = False
    can_manage_window: bool = False


class OperationKind(str, Enum):
    NATIVE_DBUSMENU = 'native_dbusmenu'
    GTK_ACTION = 'gtk_action'
    KEYBOARD_SHORTCUT = 'keyboard_shortcut'
    ACCESSIBILITY_ACTION = 'accessibility_action'
    WINDOW_MANAGEMENT = 'window_management'
    COLD_DISCOVERY = 'cold_discovery'


COMPOSITOR_ASSOCIATION_MATRIX = {
    'wlr-foreign-toplevel': {
        'protocol_identifier': False,
        'cross_protocol_join': 'unknown',
        'window_to_workspace': 'unknown',
        'pid_proof': False,
        'window_management': True,
    },
    'ext-foreign-toplevel-list': {
        'protocol_identifier': True,
        'cross_protocol_join': 'unknown',
        'window_to_workspace': 'unknown',
        'pid_proof': False,
        'window_management': False,
    },
    'ext-workspace': {
        'protocol_identifier': False,
        'cross_protocol_join': 'unknown',
        'window_to_workspace': 'unknown',
        'pid_proof': False,
        'window_management': False,
    },
    'niri': {
        'protocol_identifier': True,
        'cross_protocol_join': 'ext_foreign_toplevel_identifier',
        'wlr_to_ext_join': 'unknown',
        'adapter_internal_join': 'compositor_window_id',
        'window_to_workspace': 'adapter_ipc',
        'pid_proof': True,
        'output_placement': True,
    },
    'hyprland': {
        'protocol_identifier': False,
        'cross_protocol_join': 'hyprland_toplevel_mapping_v1',
        'wlr_to_ext_join': 'hyprland_toplevel_mapping_v1',
        'protocol_mapping': 'hyprland-toplevel-mapping-v1',
        'adapter_internal_join': 'compositor_window_id',
        'window_to_workspace': 'adapter_ipc',
        'pid_proof': True,
        'output_placement': False,
    },
    'sway': {
        'protocol_identifier': True,
        'cross_protocol_join': 'ext_foreign_toplevel_identifier',
        'wlr_to_ext_join': 'unknown',
        'adapter_internal_join': 'compositor_window_id',
        'window_to_workspace': 'adapter_ipc',
        'pid_proof': True,
        'output_placement': False,
    },
    'umbriel': {
        'protocol_identifier': False,
        'cross_protocol_join': 'unknown',
        'wlr_to_ext_join': 'unknown',
        'ordered_ipc_events': True,
        'ipc_window_id_format': 'internal_hex_unmapped',
        'window_to_workspace': 'occupancy_only',
        'pid_proof': False,
        'output_placement': False,
    },
}


@dataclass(frozen=True)
class EvidenceSnapshot:
    """Immutable, epoch- and revision-bound provider evidence snapshot."""
    provider: ProviderId
    epoch: int
    revision: int
    timestamp: float
    seat: str | None
    serial: int | None
    capabilities: frozenset
    health: ConnectionHealth
    active_window: ActiveWindowEvidence
    process_identity: ProcessIdentityEvidence
    workspace_occupancy: WorkspaceOccupancyEvidence
    output_placement: OutputPlacementEvidence
    window_management: WindowManagementEvidence
    windows: tuple = ()
    reason: str = ''
    association_state: EvidenceState = EvidenceState.UNKNOWN
    association_method: str = ''
    source_health: tuple = ()  # tuple[(provider_name, epoch, ConnectionHealth), ...]
    authoritative_revisions: tuple = ()  # tuple[(provider_name, epoch, kind, valid_since_rev), ...]

    # Only a live reader can attest that this exact revision is still current.
    # Detached snapshots and one-shot IPC observations retain their age limit.
    live_revision: Callable[[int, int], bool] | None = field(default=None, repr=False, compare=False)

    def is_fresh(self, now=None, max_age=DEFAULT_SNAPSHOT_MAX_AGE_SEC):
        if self.health.state is not EvidenceState.KNOWN or not self.health.connected:
            return False
        current = time.monotonic() if now is None else float(now)
        age = current - self.timestamp
        if self.live_revision is not None:
            return (self.timestamp > 0 and age >= -0.001
                    and self.live_revision(self.epoch, self.revision))
        return age >= -0.001 and age <= max_age

    def component_fresh(self, ev, now, max_age):
        if (self.live_revision is not None and ev.provider.name == self.provider.name
                and ev.provider.kind == 'wayland-protocol' and ev.epoch == self.epoch):
            return (ev.state is EvidenceState.KNOWN and 0 < ev.timestamp <= now + .001
                    and self.live_revision(self.epoch, self.revision))
        return _evidence_fresh(ev, now, max_age)

    def matches_epoch(self, epoch, revision=None):
        if self.epoch != epoch:
            return False
        if revision is not None and self.revision != revision:
            return False
        return True

    @classmethod
    def unknown(cls, provider=NONE_PROVIDER, epoch=0, revision=0, *,
                health_state=EvidenceState.UNKNOWN, connected=False,
                capabilities=frozenset(), reason='', timestamp=None):
        ts = 0.0 if timestamp is None else float(timestamp)
        ev_state = (EvidenceState.DISCONNECTED if health_state is EvidenceState.DISCONNECTED
                    else EvidenceState.UNKNOWN)
        return cls(
            provider=provider,
            epoch=epoch,
            revision=revision,
            timestamp=ts,
            seat=None,
            serial=None,
            capabilities=frozenset(capabilities),
            health=ConnectionHealth(provider, epoch, revision, connected, health_state, ts, reason),
            active_window=ActiveWindowEvidence(ev_state, provider, epoch, revision, ts, reason=reason),
            process_identity=ProcessIdentityEvidence(EvidenceState.UNSUPPORTED, provider, epoch, revision, ts, reason=reason),
            workspace_occupancy=WorkspaceOccupancyEvidence(EvidenceState.UNSUPPORTED, provider, epoch, revision, ts, reason=reason),
            output_placement=OutputPlacementEvidence(EvidenceState.UNSUPPORTED, provider, epoch, revision, ts, reason=reason),
            window_management=WindowManagementEvidence(EvidenceState.UNSUPPORTED, provider, epoch, revision, ts, reason=reason),
            windows=(),
            reason=reason,
            association_state=EvidenceState.UNKNOWN,
            association_method='',
            source_health=(),
        )


# ---------------------------------------------- epoch and lifetime tracking


class EpochTracker:
    """Thread-safe connection epoch and snapshot revision counter."""

    def __init__(self, initial_epoch=1):
        self._lock = threading.Lock()
        self._epoch = int(initial_epoch)
        self._revision = 0

    @property
    def epoch(self):
        with self._lock:
            return self._epoch

    @property
    def revision(self):
        with self._lock:
            return self._revision

    def next_revision(self):
        with self._lock:
            self._revision += 1
            return self._epoch, self._revision

    def next_epoch(self):
        with self._lock:
            self._epoch += 1
            self._revision = 0
            return self._epoch


class LifetimeTable:
    """Tracks live ObjectLifetime records so recycled numeric IDs never alias."""

    def __init__(self, provider, epoch=1):
        self._lock = threading.Lock()
        self._provider = provider
        self._epoch = int(epoch)
        self._seq = 0
        self._live = {}

    def reset(self, epoch):
        with self._lock:
            self._epoch = int(epoch)
            self._live.clear()

    def register(self, handle):
        with self._lock:
            self._seq += 1
            lifetime = ObjectLifetime(self._provider, self._epoch, int(handle), self._seq)
            self._live[int(handle)] = lifetime
            return lifetime

    def get(self, handle):
        with self._lock:
            return self._live.get(int(handle))

    def retire(self, handle):
        with self._lock:
            return self._live.pop(int(handle), None)

    def is_live(self, lifetime):
        if not isinstance(lifetime, ObjectLifetime):
            return False
        with self._lock:
            if lifetime.provider != self._provider or lifetime.epoch != self._epoch:
                return False
            current = self._live.get(lifetime.handle)
            return current is not None and current.matches(lifetime)


# -------------------------------------- conservative reconciliation & guard


def _evidence_fresh(ev, now, max_age):
    if ev.state is not EvidenceState.KNOWN:
        return False
    if ev.timestamp <= 0:
        return False
    age = now - ev.timestamp
    return age >= -0.001 and age <= max_age


def _binding_matches(binding, proto_active, adapter_pid):
    if not isinstance(binding, IdentityBinding) or not binding.is_trustworthy():
        return False
    if (proto_active.state is not EvidenceState.KNOWN
            or proto_active.lifetime is None
            or not binding.protocol_lifetime.matches(proto_active.lifetime)):
        return False
    if (adapter_pid.state is not EvidenceState.KNOWN
            or adapter_pid.as_target() is None
            or adapter_pid.provider.name != binding.adapter_provider
            or adapter_pid.epoch != binding.adapter_epoch
            or adapter_pid.window_id != binding.adapter_window_id
            or adapter_pid.pid != binding.pid
            or adapter_pid.start_time != binding.start_time):
        return False
    if (proto_active.app_id and adapter_pid.app_id
            and proto_active.app_id != adapter_pid.app_id):
        return False
    return True


def _placement_matches_target(placement, pid_ev):
    """Ensure placement belongs to the exact same verified window and target."""
    if placement.state is not EvidenceState.KNOWN or placement.as_tuple() is None:
        return False
    if pid_ev.state is not EvidenceState.KNOWN or pid_ev.as_target() is None:
        return False
    if placement.window_id is None or placement.window_id != pid_ev.window_id:
        return False
    if placement.pid is not None and placement.pid != pid_ev.pid:
        return False
    if placement.start_time and placement.start_time != pid_ev.start_time:
        return False
    if placement.app_id and placement.app_id != pid_ev.app_id:
        return False
    return True


def _workspace_conflict(occupancy, placement):
    if occupancy.state is not EvidenceState.KNOWN or placement.state is not EvidenceState.KNOWN:
        return False
    if (occupancy.workspace_id is not None and placement.workspace_id is not None
            and occupancy.workspace_id != placement.workspace_id):
        return True
    if occupancy.output and placement.output and occupancy.output != placement.output:
        return True
    return False


def _oldest_timestamp(*timestamps):
    valid = [t for t in timestamps if isinstance(t, (int, float)) and t > 0]
    return min(valid) if valid else 0.0


def reconcile_evidence(protocol_snapshot, adapter_snapshot=None, *,
                       binding=None, now=None, max_age=DEFAULT_SNAPSHOT_MAX_AGE_SEC):
    """Conservatively combine independent protocol and optional-adapter evidence.

    Rules:
      * Preserve every original observation timestamp; never refresh timestamps
        during reconciliation.
      * Never establish a verified cross-provider window association merely
        because app IDs or titles match. Require an explicit IdentityBinding.
      * Detect and surface conflicting focus, app/process mismatches,
        placement/window mismatches, and conflicting workspace evidence.
      * Never inflate capabilities beyond what live, healthy sources provide.
    """
    current = time.monotonic() if now is None else float(now)
    if protocol_snapshot is None:
        return (adapter_snapshot if adapter_snapshot is not None
                else EvidenceSnapshot.unknown(reason='no_provider'))

    proto_ok = protocol_snapshot.is_fresh(current, max_age)
    adap_ok = (adapter_snapshot is not None
               and adapter_snapshot.is_fresh(current, max_age))
    epoch = protocol_snapshot.epoch
    revision = protocol_snapshot.revision

    source_health = [(protocol_snapshot.provider.name, protocol_snapshot.epoch, protocol_snapshot.health)]
    if adapter_snapshot is not None:
        source_health.append((adapter_snapshot.provider.name, adapter_snapshot.epoch, adapter_snapshot.health))
    auth_revs = tuple(protocol_snapshot.authoritative_revisions) + (
        tuple(adapter_snapshot.authoritative_revisions) if adapter_snapshot is not None else ()
    )

    if not proto_ok and not adap_ok:
        state = (EvidenceState.DISCONNECTED
                 if protocol_snapshot.health.state is EvidenceState.DISCONNECTED
                 else EvidenceState.STALE)
        return EvidenceSnapshot.unknown(
            provider=protocol_snapshot.provider,
            epoch=epoch,
            revision=revision,
            health_state=state,
            connected=protocol_snapshot.health.connected,
            capabilities=frozenset(),
            reason=protocol_snapshot.reason or 'stale_snapshot',
            timestamp=protocol_snapshot.timestamp,
        )

    # Active window: prefer fresh generic protocol evidence; detect conflict.
    p_act = protocol_snapshot.active_window
    a_act = adapter_snapshot.active_window if adap_ok else None
    p_act_known = proto_ok and protocol_snapshot.component_fresh(p_act, current, max_age)
    a_act_known = a_act is not None and _evidence_fresh(a_act, current, max_age)
    if p_act_known and a_act_known:
        if p_act.app_id and a_act.app_id and p_act.app_id != a_act.app_id:
            active_window = ActiveWindowEvidence(
                EvidenceState.CONFLICT,
                ProviderId('reconciled', 'reconciled', 1),
                epoch, revision, _oldest_timestamp(p_act.timestamp, a_act.timestamp),
                reason='focus_conflict',
            )
        else:
            active_window = p_act
    elif p_act_known:
        active_window = p_act
    elif a_act_known and p_act.state in (EvidenceState.UNKNOWN, EvidenceState.UNSUPPORTED, EvidenceState.STALE):
        # Supplementary adapter focus does not fabricate protocol lifetime/seat.
        active_window = a_act
    else:
        active_window = p_act if proto_ok else ActiveWindowEvidence(
            EvidenceState.STALE, protocol_snapshot.provider, epoch, revision,
            p_act.timestamp, reason='stale_snapshot')

    # Process identity: NEVER infer cross-provider association from matching
    # app_id or title alone. Require an explicit trustworthy IdentityBinding.
    a_pid = adapter_snapshot.process_identity if adap_ok else None
    association_state = EvidenceState.UNKNOWN
    association_method = ''
    if a_pid is not None and _evidence_fresh(a_pid, current, max_age):
        if active_window.state is EvidenceState.CONFLICT:
            process_identity = ProcessIdentityEvidence(
                EvidenceState.CONFLICT, a_pid.provider, a_pid.epoch, a_pid.revision,
                a_pid.timestamp, reason='focus_conflict',
            )
            association_state = EvidenceState.CONFLICT
        elif (active_window.state is EvidenceState.KNOWN and active_window.app_id
                and a_pid.app_id and active_window.app_id != a_pid.app_id):
            process_identity = ProcessIdentityEvidence(
                EvidenceState.CONFLICT, a_pid.provider, a_pid.epoch, a_pid.revision,
                a_pid.timestamp, reason='process_app_mismatch',
            )
            association_state = EvidenceState.CONFLICT
        elif proto_ok and active_window.lifetime is not None:
            if _binding_matches(binding, active_window, a_pid):
                process_identity = a_pid
                association_state = EvidenceState.KNOWN
                association_method = binding.method
            else:
                # Keep adapter PID separate without claiming it joins the
                # foreign-toplevel handle.
                process_identity = a_pid
                association_state = EvidenceState.UNKNOWN
                association_method = ''
        else:
            process_identity = a_pid
    elif a_pid is not None:
        process_identity = a_pid
    else:
        process_identity = protocol_snapshot.process_identity

    # Workspace occupancy: prefer fresh protocol evidence, then fresh adapter.
    p_occ = protocol_snapshot.workspace_occupancy
    a_occ = adapter_snapshot.workspace_occupancy if adap_ok else None
    if proto_ok and _evidence_fresh(p_occ, current, max_age):
        occupancy = p_occ
    elif a_occ is not None and _evidence_fresh(a_occ, current, max_age):
        occupancy = a_occ
    elif a_occ is not None and a_occ.state in (EvidenceState.STALE, EvidenceState.CONFLICT, EvidenceState.UNKNOWN):
        occupancy = a_occ
    else:
        occupancy = p_occ

    # Output placement: prefer fresh protocol placement, else fresh adapter.
    p_plc = protocol_snapshot.output_placement
    a_plc = adapter_snapshot.output_placement if adap_ok else None
    if proto_ok and _evidence_fresh(p_plc, current, max_age) and p_plc.as_tuple() is not None:
        placement = p_plc
    elif a_plc is not None and _evidence_fresh(a_plc, current, max_age) and a_plc.as_tuple() is not None:
        placement = a_plc
    elif a_plc is not None and a_plc.state in (EvidenceState.CONFLICT, EvidenceState.STALE, EvidenceState.UNKNOWN):
        placement = a_plc
    else:
        placement = p_plc

    # Fail closed if placement does not match target or conflicts with occupancy.
    if (process_identity.state is EvidenceState.KNOWN
            and placement.state is EvidenceState.KNOWN
            and not _placement_matches_target(placement, process_identity)):
        placement = OutputPlacementEvidence(
            EvidenceState.CONFLICT, placement.provider, placement.epoch, placement.revision,
            placement.timestamp, reason='placement_window_mismatch',
        )
    if _workspace_conflict(occupancy, placement):
        occupancy = WorkspaceOccupancyEvidence(
            EvidenceState.CONFLICT, occupancy.provider, occupancy.epoch, occupancy.revision,
            occupancy.timestamp, reason='workspace_conflict',
        )
        placement = OutputPlacementEvidence(
            EvidenceState.CONFLICT, placement.provider, placement.epoch, placement.revision,
            placement.timestamp, reason='workspace_conflict',
        )

    # Window management: strictly from a protocol/provider that actually supports it.
    p_wm = protocol_snapshot.window_management
    a_wm = adapter_snapshot.window_management if adap_ok else None
    if proto_ok and protocol_snapshot.component_fresh(p_wm, current, max_age):
        window_management = p_wm
    elif a_wm is not None and _evidence_fresh(a_wm, current, max_age):
        window_management = a_wm
    else:
        window_management = p_wm

    caps = set()
    if proto_ok:
        caps.update(protocol_snapshot.capabilities)
    if adap_ok:
        caps.update(adapter_snapshot.capabilities)
    if process_identity.state is not EvidenceState.KNOWN:
        caps.discard(Capability.PROCESS_IDENTITY)
    if placement.state is not EvidenceState.KNOWN or placement.as_tuple() is None:
        caps.discard(Capability.OUTPUT_PLACEMENT)
    if window_management.state is not EvidenceState.KNOWN or not window_management.supported_actions:
        caps.discard(Capability.WINDOW_MANAGEMENT)

    health = (protocol_snapshot.health if proto_ok
              else adapter_snapshot.health)

    # Preserve oldest contributing observation timestamp; never refresh.
    snap_ts = _oldest_timestamp(
        protocol_snapshot.timestamp if proto_ok else 0.0,
        adapter_snapshot.timestamp if adap_ok else 0.0,
    )

    reason = (active_window.reason or process_identity.reason or
              placement.reason or occupancy.reason or '')
    if not reason and association_state is EvidenceState.UNKNOWN and adap_ok and proto_ok:
        if a_pid is not None and a_pid.state is EvidenceState.KNOWN and active_window.lifetime is not None:
            reason = 'unverified_cross_provider_join'

    return EvidenceSnapshot(
        provider=ProviderId('reconciled', 'reconciled', 1) if adapter_snapshot is not None else protocol_snapshot.provider,
        epoch=epoch,
        revision=revision,
        timestamp=snap_ts,
        seat=active_window.seat,
        serial=active_window.serial,
        capabilities=frozenset(caps),
        health=health,
        active_window=active_window,
        process_identity=process_identity,
        workspace_occupancy=occupancy,
        output_placement=placement,
        window_management=window_management,
        windows=protocol_snapshot.windows if proto_ok else (),
        reason=reason,
        association_state=association_state,
        association_method=association_method,
        source_health=tuple(source_health),
        authoritative_revisions=auth_revs,
        live_revision=protocol_snapshot.live_revision if proto_ok else None,
    )


def _revision_authoritative(snapshot, ev, health, kind):
    if ev.revision == health.revision:
        return True
    if ev.revision > health.revision:
        return False
    for prov_name, prov_epoch, comp_kind, valid_since in snapshot.authoritative_revisions:
        if (prov_name == ev.provider.name and prov_epoch == ev.epoch
                and comp_kind == kind and valid_since <= ev.revision):
            return True
    return False


def _source_healthy(snapshot, ev, kind=''):
    """Fail closed if a component lacks a matching healthy provider record.

    Also verifies component epoch matches its authoritative record and rejects
    stale or future revisions unless an explicit authoritative_revisions entry
    attests the component remained unchanged at health.revision.
    """
    reconciled = snapshot.provider.kind == 'reconciled'
    if not snapshot.source_health:
        if reconciled:
            return False
        if ev.provider.name != snapshot.provider.name or ev.epoch != snapshot.epoch:
            return False
        if not _revision_authoritative(snapshot, ev, snapshot.health, kind):
            return False
        return snapshot.health.connected and snapshot.health.state is EvidenceState.KNOWN
    for prov_name, prov_epoch, health in snapshot.source_health:
        if prov_name == ev.provider.name and prov_epoch == ev.epoch:
            if health.epoch != ev.epoch:
                return False
            if not _revision_authoritative(snapshot, ev, health, kind):
                return False
            return health.connected and health.state is EvidenceState.KNOWN
    return False


def dispatch_permission(snapshot, *, expected_epoch=None, expected_revision=None,
                        expected_lifetime=None, expected_target=None,
                        expected_adapter_epoch=None, expected_adapter_revision=None,
                        allow_native_stale_activation=False,
                        now=None, max_age=DEFAULT_SNAPSHOT_MAX_AGE_SEC):
    """Derive explicit dispatch permissions from an immutable EvidenceSnapshot.

    Validates freshness, provider health, epoch, revision, and identity for
    every individual evidence component required by each permission bit.
    """
    current = time.monotonic() if now is None else float(now)

    def deny(state, reason):
        return DispatchPermission(
            allowed=False, state=state, reason=reason,
            epoch=snapshot.epoch if snapshot else 0,
            revision=snapshot.revision if snapshot else 0,
            timestamp=current,
        )

    if snapshot is None:
        return deny(EvidenceState.UNKNOWN, 'no_provider')
    if not snapshot.health.connected or snapshot.health.state is EvidenceState.DISCONNECTED:
        return deny(EvidenceState.DISCONNECTED, 'provider_disconnected')
    if snapshot.health.state is not EvidenceState.KNOWN:
        return deny(EvidenceState.STALE if snapshot.health.state is EvidenceState.STALE else snapshot.health.state,
                    snapshot.health.reason or 'provider_unhealthy')
    if expected_epoch is not None and snapshot.epoch != expected_epoch:
        return deny(EvidenceState.STALE, 'epoch_changed')
    if expected_revision is not None and snapshot.revision != expected_revision:
        return deny(EvidenceState.STALE, 'revision_changed')
    if not snapshot.is_fresh(current, max_age):
        return deny(EvidenceState.STALE, 'stale_snapshot')

    act = snapshot.active_window
    pid_ev = snapshot.process_identity
    occ = snapshot.workspace_occupancy
    plc = snapshot.output_placement
    wm = snapshot.window_management
    reconciled = snapshot.provider.kind == 'reconciled'

    # Any conflict in focus, process, occupancy, placement, or association fails closed.
    if act.state is EvidenceState.CONFLICT:
        return deny(EvidenceState.CONFLICT, act.reason or 'focus_conflict')
    if pid_ev.state is EvidenceState.CONFLICT:
        return deny(EvidenceState.CONFLICT, pid_ev.reason or 'process_conflict')
    if occ.state is EvidenceState.CONFLICT:
        return deny(EvidenceState.CONFLICT, occ.reason or 'workspace_conflict')
    if plc.state is EvidenceState.CONFLICT:
        return deny(EvidenceState.CONFLICT, plc.reason or 'placement_conflict')
    if snapshot.association_state is EvidenceState.CONFLICT:
        return deny(EvidenceState.CONFLICT, 'association_conflict')
    if _workspace_conflict(occ, plc):
        return deny(EvidenceState.CONFLICT, 'workspace_conflict')
    if occ.state is EvidenceState.KNOWN and _evidence_fresh(occ, current, max_age) and occ.empty is True:
        return deny(EvidenceState.UNKNOWN, 'empty_workspace')

    # Component-level checks.
    act_ok = (Capability.ACTIVE_WINDOW in snapshot.capabilities
              and act.state is EvidenceState.KNOWN
              and snapshot.component_fresh(act, current, max_age)
              and _source_healthy(snapshot, act, 'active_window'))
    pid_ok = (pid_ev.state is EvidenceState.KNOWN
              and pid_ev.as_target() is not None
              and _evidence_fresh(pid_ev, current, max_age)
              and _source_healthy(snapshot, pid_ev, 'process_identity')
              and (expected_adapter_epoch is None or pid_ev.epoch == expected_adapter_epoch)
              and (expected_adapter_revision is None or pid_ev.revision == expected_adapter_revision))
    plc_ok = (plc.state is EvidenceState.KNOWN
              and plc.as_tuple() is not None
              and _evidence_fresh(plc, current, max_age)
              and _source_healthy(snapshot, plc, 'output_placement')
              and (expected_adapter_epoch is None or plc.epoch == expected_adapter_epoch)
              and (expected_adapter_revision is None or plc.revision == expected_adapter_revision))
    wm_ok = (Capability.WINDOW_MANAGEMENT in snapshot.capabilities
             and wm.state is EvidenceState.KNOWN
             and bool(wm.supported_actions)
             and snapshot.component_fresh(wm, current, max_age)
             and _source_healthy(snapshot, wm, 'window_management'))

    if expected_lifetime is not None:
        if not act_ok or act.lifetime is None or not act.lifetime.matches(expected_lifetime):
            return deny(EvidenceState.STALE, 'handle_changed')

    target_ok = True
    if expected_target is not None:
        if not pid_ok:
            state = EvidenceState.STALE if pid_ev.state is EvidenceState.KNOWN and not _evidence_fresh(pid_ev, current, max_age) else EvidenceState.UNKNOWN
            return deny(state, 'process_identity_unavailable')
        if tuple(pid_ev.as_target()) != tuple(expected_target):
            return deny(EvidenceState.CONFLICT, 'target_changed')
        if expected_lifetime is not None and reconciled and snapshot.association_state is not EvidenceState.KNOWN:
            return deny(EvidenceState.UNKNOWN, 'unverified_cross_provider_join')
        target_ok = True

    assoc_ok = (not reconciled) or (snapshot.association_state is EvidenceState.KNOWN)
    requires_assoc_for_native = (
        reconciled and (expected_lifetime is not None or act.lifetime is not None)
    )
    can_native = target_ok and (
        (act_ok and (expected_target is None or assoc_ok))
        or (allow_native_stale_activation and pid_ok
            and (not requires_assoc_for_native or assoc_ok))
    )
    can_input = act_ok and (expected_target is None or (target_ok and assoc_ok))
    can_cold = (act_ok and pid_ok and pid_ev.unique_window is True
                and plc_ok and _placement_matches_target(plc, pid_ev)
                and assoc_ok)
    can_manage = (wm_ok and (expected_lifetime is None
                             or (wm.lifetime is not None and wm.lifetime.matches(expected_lifetime))))

    allowed = can_native or can_input or can_cold or can_manage
    if not allowed:
        return deny(EvidenceState.UNKNOWN, act.reason or snapshot.reason or 'inactive')
    return DispatchPermission(
        allowed=True,
        state=EvidenceState.KNOWN,
        reason='',
        epoch=snapshot.epoch,
        revision=snapshot.revision,
        timestamp=current,
        can_activate_native=can_native,
        can_send_input=can_input,
        can_discover_cold=can_cold,
        can_manage_window=can_manage,
    )


@dataclass(frozen=True)
class ReconciledProviderView:
    """Unified immutable view preserving every provider's independent state.

    Never joins wlr-foreign-toplevel, ext-foreign-toplevel-list, ext-workspace,
    or compositor adapters on app_id, title, order, numeric ID, or geometry.
    """
    evidence: EvidenceSnapshot
    toplevel_list: ToplevelListSnapshot | None
    workspace_topology: WorkspaceTopologySnapshot | None
    association_state: EvidenceState
    association_method: str
    timestamp: float
    capabilities: frozenset
    source_health: tuple = ()
    toplevel_associations: tuple = ()
    verified_binding: IdentityBinding | None = None


def reconcile_all(wlr_snapshot=None, *, toplevel_list=None, workspace_topology=None,
                  adapter_snapshot=None, binding=None, toplevel_associations=(),
                  verified_binding=None, now=None,
                  max_age=DEFAULT_SNAPSHOT_MAX_AGE_SEC):
    """Combine independent protocol and adapter snapshots without heuristic joins."""
    current = time.monotonic() if now is None else float(now)
    evidence = reconcile_evidence(
        wlr_snapshot, adapter_snapshot, binding=binding, now=current, max_age=max_age,
    )
    caps = set(evidence.capabilities)
    health_entries = list(evidence.source_health)

    if toplevel_list is not None:
        health_entries.append(
            (toplevel_list.provider.name, toplevel_list.epoch, toplevel_list.health))
        if toplevel_list.is_fresh(current, max_age):
            caps.update((
                Capability.WINDOW_ENUMERATION,
                Capability.TOPLEVEL_LIST,
                Capability.CONNECTION_HEALTH,
            ))

    if workspace_topology is not None:
        health_entries.append(
            (workspace_topology.provider.name, workspace_topology.epoch, workspace_topology.health))
        if workspace_topology.is_fresh(current, max_age):
            caps.update((
                Capability.WORKSPACE_TOPOLOGY,
                Capability.WORKSPACE_EVENTS,
                Capability.CONNECTION_HEALTH,
            ))

    snap_ts = _oldest_timestamp(
        evidence.timestamp,
        toplevel_list.timestamp if (toplevel_list and toplevel_list.is_fresh(current, max_age)) else 0.0,
        workspace_topology.timestamp if (workspace_topology and workspace_topology.is_fresh(current, max_age)) else 0.0,
    )
    return ReconciledProviderView(
        evidence=evidence,
        toplevel_list=toplevel_list,
        workspace_topology=workspace_topology,
        association_state=evidence.association_state,
        association_method=evidence.association_method,
        timestamp=snap_ts,
        capabilities=frozenset(caps),
        source_health=tuple(health_entries),
        toplevel_associations=tuple(toplevel_associations),
        verified_binding=verified_binding,
    )


def authorize_operation(operation, snapshot, *, expected_epoch=None,
                        expected_revision=None, expected_lifetime=None,
                        expected_target=None, expected_adapter_epoch=None,
                        expected_adapter_revision=None, now=None,
                        max_age=DEFAULT_SNAPSHOT_MAX_AGE_SEC):
    """Per-operation authorization check built on strict dispatch_permission()."""
    op = OperationKind(operation)
    allow_stale = op in (OperationKind.NATIVE_DBUSMENU, OperationKind.GTK_ACTION)
    perm = dispatch_permission(
        snapshot,
        expected_epoch=expected_epoch,
        expected_revision=expected_revision,
        expected_lifetime=expected_lifetime,
        expected_target=expected_target,
        expected_adapter_epoch=expected_adapter_epoch,
        expected_adapter_revision=expected_adapter_revision,
        allow_native_stale_activation=allow_stale,
        now=now,
        max_age=max_age,
    )
    if not perm.allowed:
        return perm
    if op in (OperationKind.NATIVE_DBUSMENU, OperationKind.GTK_ACTION):
        ok = perm.can_activate_native
        reason = '' if ok else 'native_action_unauthorized'
    elif op in (OperationKind.KEYBOARD_SHORTCUT, OperationKind.ACCESSIBILITY_ACTION):
        ok = perm.can_send_input
        reason = '' if ok else 'input_injection_unauthorized'
    elif op is OperationKind.WINDOW_MANAGEMENT:
        ok = perm.can_manage_window
        reason = '' if ok else 'window_management_unauthorized'
    elif op is OperationKind.COLD_DISCOVERY:
        ok = perm.can_discover_cold
        reason = '' if ok else 'cold_discovery_unauthorized'
    else:
        ok, reason = False, 'unknown_operation'
    if ok:
        return perm
    return DispatchPermission(
        allowed=False, state=EvidenceState.UNKNOWN, reason=reason,
        epoch=perm.epoch, revision=perm.revision, timestamp=perm.timestamp,
    )


# -------------------------------------------- bounded Unix socket IPC layer


def _decode_json(raw):
    try:
        return json.loads(raw)
    except (ValueError, UnicodeDecodeError):
        raise Refused('ipc_unavailable')


def unix_request_line(path, payload, *, deadline=None, limit=MAX_IPC_BYTES,
                      require_newline=True):
    """Send one JSON-line request over a Unix socket with bounded time and size."""
    dl = current_deadline() if deadline is None else deadline
    raw_req = (json.dumps(payload) + '\n').encode('utf-8')
    reply = bytearray()
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as client:
        client.settimeout(remaining_timeout(dl, 'unix-line'))
        client.connect(path)
        client.settimeout(remaining_timeout(dl, 'unix-line'))
        client.sendall(raw_req)
        while b'\n' not in reply:
            require(len(reply) < limit, 'ipc_unavailable')
            client.settimeout(remaining_timeout(dl, 'unix-line'))
            chunk = client.recv(min(65536, limit - len(reply)))
            if not chunk:
                require(not require_newline and reply, 'ipc_unavailable')
                break
            reply.extend(chunk)
    line = bytes(reply).split(b'\n', 1)[0]
    require(bool(line), 'ipc_unavailable')
    return _decode_json(line)


def unix_request_i3(path, msg_type, *, deadline=None, limit=MAX_IPC_BYTES):
    """Sway/i3 binary framed IPC request with strict header and size checks."""
    dl = current_deadline() if deadline is None else deadline
    header = b'i3-ipc' + struct.pack('<II', 0, int(msg_type))
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as client:
        client.settimeout(remaining_timeout(dl, 'sway'))
        client.connect(path)
        client.settimeout(remaining_timeout(dl, 'sway'))
        client.sendall(header)
        resp_hdr = bytearray()
        while len(resp_hdr) < 14:
            client.settimeout(remaining_timeout(dl, 'sway'))
            chunk = client.recv(14 - len(resp_hdr))
            require(chunk, 'ipc_unavailable')
            resp_hdr.extend(chunk)
        require(bytes(resp_hdr).startswith(b'i3-ipc'), 'ipc_unavailable')
        length, _resp_type = struct.unpack_from('<II', resp_hdr, 6)
        require(length <= limit, 'ipc_unavailable')
        body = bytearray()
        while len(body) < length:
            client.settimeout(remaining_timeout(dl, 'sway'))
            chunk = client.recv(min(65536, length - len(body)))
            require(chunk, 'ipc_unavailable')
            body.extend(chunk)
    return _decode_json(bytes(body))


def unix_request_eof(path, payload, *, deadline=None, limit=MAX_IPC_BYTES):
    """Send a UTF-8 command and read a bounded JSON response until EOF."""
    dl = current_deadline() if deadline is None else deadline
    buf = bytearray()
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as client:
        client.settimeout(remaining_timeout(dl, 'hyprland'))
        client.connect(path)
        client.settimeout(remaining_timeout(dl, 'hyprland'))
        client.sendall(payload.encode('utf-8'))
        while True:
            require(len(buf) < limit, 'ipc_unavailable')
            client.settimeout(remaining_timeout(dl, 'hyprland'))
            chunk = client.recv(min(65536, limit - len(buf)))
            if not chunk:
                break
            buf.extend(chunk)
    require(bool(buf), 'ipc_unavailable')
    return _decode_json(bytes(buf))


def parse_niri_toplevel_identifier(identifier):
    """Parse Niri's ext-foreign-toplevel-list-v1 identifier into exact IPC window ID.

    Live-verified on Niri 26.04: Niri emits the canonical unsigned decimal
    representation of niri_ipc::Window.id (e.g. "2" -> 2). Reject whitespace,
    signs, hex prefixes, leading zeros, and non-numeric strings.
    """
    if not isinstance(identifier, str) or not identifier:
        return None
    if not identifier.isascii() or not identifier.isdigit():
        return None
    if len(identifier) > 1 and identifier[0] == '0':
        return None
    value = int(identifier)
    if value < 0 or value > 0xffffffffffffffff or str(value) != identifier:
        return None
    return value


def niri_toplevel_associations(toplevel_list_snapshot, niri_windows, *,
                               adapter_epoch, start_times=None, now=None,
                               max_age=DEFAULT_SNAPSHOT_MAX_AGE_SEC):
    """Build exact ext-foreign-toplevel <-> Niri IPC Window associations.

    Requires a fresh, initially complete ToplevelListSnapshot and unique
    identifiers/IDs on both sides. Never infers association from titles,
    app IDs, geometry, or enumeration order; refuses contradictory app_ids.
    Returns a tuple of ToplevelWindowAssociation (and/or IdentityBinding dict
    when start_times maps pid -> /proc/<pid>/stat start_time).
    """
    if (toplevel_list_snapshot is None
            or not getattr(toplevel_list_snapshot, 'initial_complete', False)
            or not toplevel_list_snapshot.is_fresh(now=now, max_age=max_age)
            or type(adapter_epoch) is not int or adapter_epoch <= 0
            or not isinstance(niri_windows, list)):
        return ()

    # Index live ext-foreign-toplevel entries by parsed decimal ID; reject duplicates.
    entries_by_id = {}
    ambiguous_ids = set()
    for entry in toplevel_list_snapshot.toplevels:
        win_id = parse_niri_toplevel_identifier(entry.identifier)
        if win_id is None:
            continue
        if win_id in entries_by_id:
            ambiguous_ids.add(win_id)
        else:
            entries_by_id[win_id] = entry

    # Index Niri IPC windows by exact integer id; reject duplicates or booleans.
    windows_by_id = {}
    for row in niri_windows:
        if not isinstance(row, dict):
            continue
        wid = row.get('id')
        if type(wid) is not int or wid < 0:
            continue
        if wid in windows_by_id:
            ambiguous_ids.add(wid)
        else:
            windows_by_id[wid] = row

    ts = float(toplevel_list_snapshot.timestamp)
    associations = []
    for win_id in sorted(entries_by_id):
        if win_id in ambiguous_ids or win_id not in windows_by_id:
            continue
        entry = entries_by_id[win_id]
        row = windows_by_id[win_id]
        ipc_app = row.get('app_id') if isinstance(row.get('app_id'), str) else None
        if entry.app_id and ipc_app and entry.app_id != ipc_app:
            # Defense in depth: never join contradictory app_ids.
            continue
        pid = row.get('pid') if type(row.get('pid')) is int and row.get('pid') > 0 else None
        ws_id = row.get('workspace_id') if type(row.get('workspace_id')) is int else None
        associations.append(ToplevelWindowAssociation(
            protocol_lifetime=entry.lifetime,
            identifier=entry.identifier,
            adapter_provider='niri',
            adapter_epoch=adapter_epoch,
            adapter_window_id=win_id,
            method='ext_foreign_toplevel_identifier',
            pid=pid,
            workspace_id=ws_id,
            app_id=entry.app_id or ipc_app,
            timestamp=min(ts, entry.timestamp) if entry.timestamp > 0 and ts > 0 else (entry.timestamp or ts),
        ))
    return tuple(associations)


def parse_niri_reply(value, request, *, strict=True):
    """Validate a Niri IPC JSON envelope and return the requested Ok payload."""
    require(isinstance(value, dict) and 'Err' not in value, 'ipc_unavailable')
    ok = value.get('Ok')
    if strict:
        require(isinstance(ok, dict) and request in ok, 'ipc_unavailable')
        return ok[request]
    require('Ok' in value, 'ipc_unavailable')
    if isinstance(ok, dict) and request in ok:
        return ok[request]
    return ok


def niri_ipc_request(path, request, *, deadline=None, worker_process=None,
                     strict=True, limit=MAX_IPC_BYTES):
    dl = current_deadline(ipc_timeout(worker_process)) if deadline is None else deadline
    value = unix_request_line(path, request, deadline=dl, limit=limit,
                              require_newline=True)
    return parse_niri_reply(value, request, strict=strict)


def sway_ipc_request(path, msg_type, *, deadline=None, limit=MAX_IPC_BYTES):
    dl = current_deadline(IPC_TIMEOUT_SEC) if deadline is None else deadline
    return unix_request_i3(path, msg_type, deadline=dl, limit=limit)


def hyprland_ipc_request(path, request, *, deadline=None, limit=MAX_IPC_BYTES):
    dl = current_deadline(IPC_TIMEOUT_SEC) if deadline is None else deadline
    return unix_request_eof(path, request, deadline=dl, limit=limit)


def hyprland_address(row):
    try:
        address = row.get('address', '') if isinstance(row, dict) else ''
        return int(address, 16) if isinstance(address, str) and address.startswith('0x') else None
    except ValueError:
        return None


def hyprland_window_associations(mapping_snapshot, clients, *, adapter_epoch,
                                 now=None, max_age=DEFAULT_SNAPSHOT_MAX_AGE_SEC):
    """Join HyprlandMappingSnapshot records to Hyprland IPC j/clients by exact 64-bit address.

    Never infers identity from class, title, workspace, geometry, or list order.
    Rejects duplicate addresses and unmapped/zero addresses.
    """
    if (mapping_snapshot is None
            or not getattr(mapping_snapshot, 'connected', False)
            or getattr(mapping_snapshot, 'state', None) is not EvidenceState.KNOWN
            or type(adapter_epoch) is not int or adapter_epoch <= 0
            or not isinstance(clients, list)):
        return ()
    current = time.monotonic() if now is None else float(now)
    by_addr = {}
    ambiguous = set()
    for row in clients:
        addr = hyprland_address(row)
        if addr is None or addr <= 0:
            continue
        if addr in by_addr:
            ambiguous.add(addr)
        else:
            by_addr[addr] = row
    results = []
    for rec in mapping_snapshot.mappings:
        if rec.address <= 0 or rec.address in ambiguous or rec.address not in by_addr:
            continue
        if hasattr(mapping_snapshot, 'is_fresh'):
            if not mapping_snapshot.is_fresh(rec, now=current, max_age=max_age):
                continue
        elif rec.timestamp <= 0 or (current - rec.timestamp) < -0.001 or (current - rec.timestamp) > max_age:
            continue
        row = by_addr[rec.address]
        pid = row.get('pid') if type(row.get('pid')) is int and row.get('pid') > 0 else None
        ws = row.get('workspace')
        ws_id = ws.get('id') if isinstance(ws, dict) and type(ws.get('id')) is int else None
        app_id = row.get('class') if isinstance(row.get('class'), str) else None
        results.append(ToplevelWindowAssociation(
            protocol_lifetime=rec.protocol_lifetime,
            identifier=rec.address_hex,
            adapter_provider='hyprland',
            adapter_epoch=adapter_epoch,
            adapter_window_id=rec.address,
            method='hyprland_toplevel_mapping_v1',
            pid=pid,
            workspace_id=ws_id,
            app_id=app_id,
            timestamp=rec.timestamp,
        ))
    return tuple(results)


def sway_toplevel_associations(toplevel_list_snapshot, tree, *,
                               adapter_epoch, now=None,
                               max_age=DEFAULT_SNAPSHOT_MAX_AGE_SEC):
    """Build exact ext-foreign-toplevel <-> Sway GET_TREE associations.

    Per swaywm/sway (sway/ipc-json.c, sway-ipc.7.scd), window nodes expose
    "foreign_toplevel_identifier" matching ext-foreign-toplevel-list-v1.
    Never infers identity from title/name, app_id, geometry, or tree order.
    Sway provides no wlr <-> ext handle mapping protocol.
    """
    if (toplevel_list_snapshot is None
            or not getattr(toplevel_list_snapshot, 'initial_complete', False)
            or not toplevel_list_snapshot.is_fresh(now=now, max_age=max_age)
            or type(adapter_epoch) is not int or adapter_epoch <= 0
            or not isinstance(tree, dict)):
        return ()

    entries_by_ident = {}
    ambiguous = set()
    for entry in toplevel_list_snapshot.toplevels:
        ident = entry.identifier
        if not isinstance(ident, str) or not ident:
            continue
        if ident in entries_by_ident:
            ambiguous.add(ident)
        else:
            entries_by_ident[ident] = entry

    nodes_by_ident = {}
    try:
        for node in sway_nodes(tree):
            if node.get('type') not in ('con', 'floating_con'):
                continue
            ident = node.get('foreign_toplevel_identifier')
            if not isinstance(ident, str) or not ident:
                continue
            if ident in nodes_by_ident:
                ambiguous.add(ident)
            else:
                nodes_by_ident[ident] = node
    except Refused:
        return ()

    ts = float(toplevel_list_snapshot.timestamp)
    results = []
    for ident in sorted(entries_by_ident):
        if ident in ambiguous or ident not in nodes_by_ident:
            continue
        entry = entries_by_ident[ident]
        node = nodes_by_ident[ident]
        con_id = node.get('id')
        if type(con_id) is not int or con_id <= 0:
            continue
        ipc_app = node.get('app_id') if isinstance(node.get('app_id'), str) else None
        if entry.app_id and ipc_app and entry.app_id != ipc_app:
            continue
        pid = node.get('pid') if type(node.get('pid')) is int and node.get('pid') > 0 else None
        results.append(ToplevelWindowAssociation(
            protocol_lifetime=entry.lifetime,
            identifier=ident,
            adapter_provider='sway',
            adapter_epoch=adapter_epoch,
            adapter_window_id=con_id,
            method='ext_foreign_toplevel_identifier',
            pid=pid,
            workspace_id=None,
            app_id=entry.app_id or ipc_app,
            timestamp=min(ts, entry.timestamp) if entry.timestamp > 0 and ts > 0 else (entry.timestamp or ts),
        ))
    return tuple(results)


def sway_nodes(tree):
    require(isinstance(tree, dict), 'ipc_unavailable')
    stack = [tree]
    seen = 0
    while stack:
        row = stack.pop()
        require(isinstance(row, dict), 'ipc_unavailable')
        seen += 1
        require(seen <= 10000, 'ipc_unavailable')
        yield row
        for field_name in ('nodes', 'floating_nodes'):
            children = row.get(field_name, [])
            require(isinstance(children, list), 'ipc_unavailable')
            stack.extend(children)


def _node_children(node):
    nodes = node.get('nodes')
    floating = node.get('floating_nodes')
    out = []
    if isinstance(nodes, list):
        out.extend(nodes)
    if isinstance(floating, list):
        out.extend(floating)
    return out


# ----------------------------------------- occupancy pure evaluator helpers


def _target_result(empty, all_windows, visible_windows, target, identity):
    """Return occupancy and uniquely matched target membership, if requested.

    Titles and app IDs are only usable together and must match exactly across
    both protocol views. Ambiguous/missing identity is never authorization.
    """
    if target is None or empty is None:
        return empty
    if not all(isinstance(value, str) and value for value in target):
        return empty, False
    matches = [row for row in all_windows if identity(row) == target]
    return empty, len(matches) == 1 and any(row is matches[0] for row in visible_windows)


def umbriel_desktop(windows, workspaces, target=None):
    if (not isinstance(windows, list) or not isinstance(workspaces, list) or
            not all(isinstance(row, dict) for row in windows + workspaces)):
        return None
    focused_rows = [w for w in workspaces if w.get('focused') is True]
    focused = focused_rows[0] if len(focused_rows) == 1 else None
    if focused is None:
        return None
    visible = [win for win in windows
               if not win.get('minimized') and not win.get('scratchpad')
               and (win.get('workspace') == focused.get('id') or (
                   win.get('pinned') and win.get('output') == focused.get('output')))]
    return _target_result(not visible, windows, visible, target,
                          lambda row: (row.get('app_id'), row.get('title')))


def niri_desktop(windows, workspaces, target=None):
    if (not isinstance(windows, list) or not isinstance(workspaces, list) or
            not all(isinstance(row, dict) for row in windows + workspaces)):
        return None
    focused_rows = [w for w in workspaces if w.get('is_focused') is True]
    focused = focused_rows[0] if len(focused_rows) == 1 else None
    if focused is None:
        return None
    ws_id = focused.get('id')
    visible = [win for win in windows if win.get('workspace_id') == ws_id]
    return _target_result(not visible, windows, visible, target,
                          lambda row: (row.get('app_id'), row.get('title')))


def sway_desktop(tree, target=None):
    if not isinstance(tree, dict):
        return None
    focused_ws = []

    def _node_has_focus(node):
        if not isinstance(node, dict):
            return False
        if node.get('focused') is True:
            return True
        return any(_node_has_focus(c) for c in _node_children(node))

    def walk(node):
        if not isinstance(node, dict):
            return
        if node.get('type') == 'workspace':
            if node.get('focused') is True or any(_node_has_focus(c) for c in _node_children(node)):
                focused_ws.append(node)
            return
        for child in _node_children(node):
            walk(child)

    walk(tree)
    if len(focused_ws) != 1:
        return None
    empty = not _node_children(focused_ws[0])
    if target is None:
        return empty

    def leaves(node):
        if not isinstance(node, dict):
            return []
        children = _node_children(node)
        if children:
            return [leaf for child in children for leaf in leaves(child)]
        return [node] if node.get('type') in ('con', 'floating_con') else []

    return _target_result(empty, leaves(tree), leaves(focused_ws[0]), target,
                          lambda row: (row.get('app_id'), row.get('name')))


def hyprland_desktop(active_ws, clients, target=None):
    if not isinstance(active_ws, dict) or not isinstance(active_ws.get('id'), int):
        return None
    if not isinstance(clients, list) or not all(isinstance(c, dict) for c in clients):
        return None
    ws_id = active_ws['id']
    monitor_id = active_ws.get('monitorID')
    visible = []
    for client in clients:
        if client.get('mapped', True) is False or client.get('hidden', False) is True:
            continue
        if client.get('pinned') is True and monitor_id is not None and client.get('monitor') == monitor_id:
            visible.append(client)
            continue
        ws = client.get('workspace')
        if isinstance(ws, dict) and ws.get('id') == ws_id:
            visible.append(client)
    return _target_result(not visible, clients, visible, target,
                          lambda row: (row.get('class'), row.get('title')))


# ------------------------------------ unified adapter registry & selection


@dataclass(frozen=True)
class AdapterSpec:
    name: str
    env_var: str | None
    capabilities: frozenset
    desktop_name: str | None = None
    cli_binary: str | None = None


ADAPTER_SPECS = {
    'niri': AdapterSpec(
        name='niri',
        env_var='NIRI_SOCKET',
        capabilities=frozenset({
            Capability.WINDOW_ENUMERATION,
            Capability.ACTIVE_WINDOW,
            Capability.PROCESS_IDENTITY,
            Capability.WORKSPACE_OCCUPANCY,
            Capability.OUTPUT_PLACEMENT,
            Capability.WORKSPACE_EVENTS,
            Capability.CONNECTION_HEALTH,
        }),
    ),
    'hyprland': AdapterSpec(
        name='hyprland',
        env_var='HYPRLAND_INSTANCE_SIGNATURE',
        capabilities=frozenset({
            Capability.WINDOW_ENUMERATION,
            Capability.ACTIVE_WINDOW,
            Capability.PROCESS_IDENTITY,
            Capability.WORKSPACE_OCCUPANCY,
            Capability.CONNECTION_HEALTH,
        }),
    ),
    'sway': AdapterSpec(
        name='sway',
        env_var='SWAYSOCK',
        capabilities=frozenset({
            Capability.WINDOW_ENUMERATION,
            Capability.ACTIVE_WINDOW,
            Capability.PROCESS_IDENTITY,
            Capability.WORKSPACE_OCCUPANCY,
            Capability.CONNECTION_HEALTH,
        }),
    ),
    'umbriel': AdapterSpec(
        name='umbriel',
        env_var=None,
        desktop_name='umbriel',
        cli_binary='umbriel',
        capabilities=frozenset({
            Capability.WORKSPACE_OCCUPANCY,
            Capability.WINDOW_MANAGEMENT,
        }),
    ),
}

FOCUS_ADAPTER_ENV = {
    name: spec.env_var
    for name, spec in ADAPTER_SPECS.items()
    if Capability.PROCESS_IDENTITY in spec.capabilities and spec.env_var
}


def hyprland_socket_path(sig=None, env=None, exists=os.path.exists):
    environ = os.environ if env is None else env
    instance = environ.get('HYPRLAND_INSTANCE_SIGNATURE') if sig is None else sig
    if not instance:
        return None
    runtime = environ.get('XDG_RUNTIME_DIR')
    candidates = []
    if runtime:
        candidates.append(os.path.join(runtime, 'hypr', instance, '.socket.sock'))
    candidates.append(os.path.join('/tmp', 'hypr', instance, '.socket.sock'))
    return next((p for p in candidates if exists(p)), None)


def is_umbriel(env=None, which=None):
    environ = os.environ if env is None else env
    finder = shutil.which if which is None else which
    desktops = environ.get('XDG_CURRENT_DESKTOP', '').lower().split(':')
    return 'umbriel' in desktops and finder('umbriel') is not None


def _adapter_present(spec, environ, exists, require_exists, which):
    if spec.name == 'umbriel':
        return is_umbriel(env=environ, which=which)
    raw = environ.get(spec.env_var) if spec.env_var else None
    if not raw:
        return False
    if not require_exists:
        return True
    if spec.name == 'hyprland':
        return hyprland_socket_path(raw, env=environ, exists=exists) is not None
    return bool(exists(raw))


def select_adapter(capability=None, *, env=None, exists=os.path.exists,
                   require_exists=False, strict=False, which=None,
                   require_present_on_override=None):
    """Select the single unambiguous optional adapter for the requested capability.

    When strict=True (used by process-identity/focus proof), ambiguous live
    providers or an invalid explicit override raise Refused('ipc_unavailable').
    When strict=False (used by supplementary occupancy queries), they return
    None so callers degrade cleanly to universal protocol evidence.
    """
    environ = os.environ if env is None else env
    candidates = [
        spec for spec in ADAPTER_SPECS.values()
        if capability is None or capability in spec.capabilities
    ]
    by_name = {spec.name: spec for spec in candidates}
    must_exist_override = strict if require_present_on_override is None else bool(require_present_on_override)

    requested = environ.get(PROVIDER_OVERRIDE_ENV)
    if requested:
        spec = by_name.get(requested)
        if spec is None:
            if strict:
                raise Refused('ipc_unavailable')
            return None
        if must_exist_override and not _adapter_present(spec, environ, exists, require_exists, which):
            if strict:
                raise Refused('ipc_unavailable')
            return None
        return spec.name

    active = [
        spec.name for spec in candidates
        if _adapter_present(spec, environ, exists, require_exists, which)
    ]
    if len(active) > 1:
        if strict:
            raise Refused('ipc_unavailable')
        return None
    if not active and strict and require_exists:
        configured = [
            spec.name for spec in candidates
            if _adapter_present(spec, environ, exists, False, which)
        ]
        if configured:
            raise Refused('ipc_unavailable')
    return active[0] if active else None


# ----------------------------------------- capability-based adapter classes


class CompositorAdapter:
    """Common interface for optional compositor-specific evidence adapters.

    Subclasses advertise only verified capabilities and return explicit
    unknown/unsupported states for anything they cannot prove.
    """
    spec = AdapterSpec('none', None, frozenset())

    def __init__(self, env=None, exists=os.path.exists):
        self._env = env
        self._exists = exists

    @property
    def name(self):
        return self.spec.name

    @property
    def provider_id(self):
        return ProviderId(self.spec.name, 'compositor-adapter', 1)

    def capabilities(self):
        return self.spec.capabilities

    def supports(self, capability):
        return capability in self.spec.capabilities

    def _environ(self):
        return os.environ if self._env is None else self._env

    def query_occupancy(self, target=None, deadline=None):
        return None

    def query_placement(self, target, deadline=None):
        return None, ''


class NiriAdapter(CompositorAdapter):
    spec = ADAPTER_SPECS['niri']

    def query_occupancy(self, target=None, deadline=None):
        path = self._environ().get('NIRI_SOCKET')
        if not path:
            return None
        dl = time.monotonic() + IPC_TIMEOUT_SEC if deadline is None else deadline
        try:
            windows = niri_ipc_request(path, 'Windows', deadline=dl, strict=False)
            workspaces = niri_ipc_request(path, 'Workspaces', deadline=dl, strict=False)
            return niri_desktop(windows, workspaces, target=target)
        except (Refused, OSError, ValueError, TypeError):
            return None

    def query_placement(self, target, deadline=None):
        if not target:
            return None, ''
        path = self._environ().get('NIRI_SOCKET')
        if not path:
            return None, ''
        try:
            dl = current_deadline() if deadline is None else deadline
            wins = niri_ipc_request(path, 'Windows', deadline=dl, strict=True)
            if not isinstance(wins, list):
                return None, ''
            win = next((w for w in wins if isinstance(w, dict) and w.get('id') == target[0]), None)
            if not win or win.get('is_focused') is not True or (
                    win.get('app_id'), win.get('pid')) != tuple(target[1:3]):
                return None, ''
            ws_id = win.get('workspace_id')
            output = ''
            if type(ws_id) is int:
                workspaces = niri_ipc_request(path, 'Workspaces', deadline=dl, strict=True)
                if isinstance(workspaces, list):
                    ws = next((w for w in workspaces if isinstance(w, dict) and w.get('id') == ws_id), None)
                    if ws and ws.get('is_focused') is True and isinstance(ws.get('output'), str):
                        output = ws['output']
            return (ws_id if type(ws_id) is int else None), output
        except (Refused, OSError, ValueError, TypeError):
            return None, ''

    def query_toplevel_associations(self, toplevel_list_snapshot, *, adapter_epoch=1,
                                    deadline=None, now=None,
                                    max_age=DEFAULT_SNAPSHOT_MAX_AGE_SEC):
        path = self._environ().get('NIRI_SOCKET')
        if not path:
            return ()
        dl = current_deadline() if deadline is None else deadline
        try:
            wins = niri_ipc_request(path, 'Windows', deadline=dl, strict=True)
        except (Refused, OSError, ValueError, TypeError):
            return ()
        return niri_toplevel_associations(
            toplevel_list_snapshot, wins, adapter_epoch=adapter_epoch,
            now=now, max_age=max_age,
        )


class SwayAdapter(CompositorAdapter):
    spec = ADAPTER_SPECS['sway']

    def query_occupancy(self, target=None, deadline=None):
        path = self._environ().get('SWAYSOCK')
        if not path:
            return None
        dl = time.monotonic() + IPC_TIMEOUT_SEC if deadline is None else deadline
        try:
            return sway_desktop(sway_ipc_request(path, 4, deadline=dl), target=target)
        except (Refused, OSError, ValueError, TypeError, struct.error):
            return None

    def query_toplevel_associations(self, toplevel_list_snapshot, *, adapter_epoch=1,
                                    deadline=None, now=None,
                                    max_age=DEFAULT_SNAPSHOT_MAX_AGE_SEC):
        path = self._environ().get('SWAYSOCK')
        if not path:
            return ()
        dl = current_deadline() if deadline is None else deadline
        try:
            tree = sway_ipc_request(path, 4, deadline=dl)
        except (Refused, OSError, ValueError, TypeError, struct.error):
            return ()
        return sway_toplevel_associations(
            toplevel_list_snapshot, tree, adapter_epoch=adapter_epoch,
            now=now, max_age=max_age,
        )


class HyprlandAdapter(CompositorAdapter):
    spec = ADAPTER_SPECS['hyprland']

    def query_occupancy(self, target=None, deadline=None):
        environ = self._environ()
        path = hyprland_socket_path(env=environ, exists=self._exists)
        if not path:
            return None
        dl = time.monotonic() + IPC_TIMEOUT_SEC if deadline is None else deadline
        try:
            active_ws = hyprland_ipc_request(path, 'j/activeworkspace', deadline=dl)
            clients = hyprland_ipc_request(path, 'j/clients', deadline=dl)
            return hyprland_desktop(active_ws, clients, target=target)
        except (Refused, OSError, ValueError, TypeError):
            return None


def bounded_output(argv, timeout, limit=MAX_IPC_BYTES):
    """Bound CLI fallback output while reading, with one absolute deadline."""
    deadline = time.monotonic() + timeout
    with subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                          stderr=subprocess.DEVNULL) as child:
        data = bytearray()
        try:
            while True:
                remaining = remaining_timeout(deadline)
                if not select.select([child.stdout], [], [], remaining)[0]:
                    raise subprocess.TimeoutExpired(argv, timeout)
                chunk = os.read(child.stdout.fileno(), min(65536, limit + 1 - len(data)))
                if not chunk:
                    if child.wait(timeout=remaining_timeout(deadline)):
                        raise subprocess.CalledProcessError(child.returncode, argv)
                    return bytes(data)
                data.extend(chunk)
                require(len(data) <= limit, 'ipc_unavailable')
        finally:
            if child.poll() is None:
                child.kill()


class UmbrielAdapter(CompositorAdapter):
    spec = ADAPTER_SPECS['umbriel']

    def query_occupancy(self, target=None, deadline=None):
        dl = time.monotonic() + IPC_TIMEOUT_SEC if deadline is None else deadline
        try:
            found = []
            for what in ('windows', 'workspaces'):
                out = bounded_output(['umbriel', what, '--json'],
                                     remaining_timeout(dl, 'umbriel'))
                data = json.loads(out)
                found.append(data.get('data', data) if isinstance(data, dict) else data)
            return umbriel_desktop(*found, target=target)
        except (Refused, OSError, subprocess.SubprocessError, ValueError, AttributeError):
            return None


ADAPTER_CLASSES = {
    'niri': NiriAdapter,
    'sway': SwayAdapter,
    'hyprland': HyprlandAdapter,
    'umbriel': UmbrielAdapter,
}


def get_adapter(name, env=None, exists=os.path.exists):
    cls = ADAPTER_CLASSES.get(name)
    if cls is None:
        return None
    return cls(env=env, exists=exists)


def query_workspace_desktop(provider, target=None):
    """Query occupancy and optionally target membership via an optional adapter."""
    adapter = get_adapter(provider)
    if adapter is None or not adapter.supports(Capability.WORKSPACE_OCCUPANCY):
        return None
    return adapter.query_occupancy(target=target)
