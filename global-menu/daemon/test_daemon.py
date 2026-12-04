#!/usr/bin/env python3
"""Offline test of the daemon: chunked emission, tree serialization,
loopback HTTP authentication, and login1 session actions."""

import io
import json
import sys
import threading
import types

sys.path.insert(0, '.')

# stub dbus/gi so the daemon module imports without a session bus
dbus_stub = types.ModuleType('dbus')
dbus_stub.exceptions = types.SimpleNamespace(DBusException=Exception)
dbus_service = types.ModuleType('dbus.service')
dbus_service.Object = object
dbus_service.BusName = lambda *a, **kw: None
dbus_service.method = lambda *a, **kw: (lambda fn: fn)
dbus_service.signal = lambda *a, **kw: (lambda fn: fn)
sys.modules['dbus.service'] = dbus_service
dbus_stub.service = dbus_service
dbus_stub.SessionBus = lambda: None
dbus_stub.Array = None
dbus_stub.Dictionary = None
dbus_stub.Struct = None
dbus_stub.UInt32 = None
dbus_stub.String = None
dbus_stub.ObjectPath = None
dbus_stub.Interface = None
sys.modules['dbus'] = dbus_stub
glib_mainloop = types.ModuleType('dbus.mainloop.glib')
glib_mainloop.DBusGMainLoop = lambda **kw: None
sys.modules['dbus.mainloop'] = types.ModuleType('dbus.mainloop')
sys.modules['dbus.mainloop.glib'] = glib_mainloop
gi = types.ModuleType('gi')
repository = types.ModuleType('gi.repository')


class _GLib(object):
    @staticmethod
    def idle_add(fn, *a, **kw):
        return 0

    @staticmethod
    def timeout_add(*a, **kw):
        return 0

    @staticmethod
    def io_add_watch(*a, **kw):
        return 0

    @staticmethod
    def source_remove(*a):
        pass

    MainLoop = lambda self=None: types.SimpleNamespace(run=lambda: None,
                                                       quit=lambda: None)


class _DesktopAppInfo(object):
    @staticmethod
    def new(name):
        return None


repository.GLib = _GLib
repository.Gio = types.SimpleNamespace(DesktopAppInfo=_DesktopAppInfo)
repository.GioUnix = types.SimpleNamespace(DesktopAppInfo=_DesktopAppInfo)
gi.repository = repository
sys.modules['gi'] = gi
sys.modules['gi.repository'] = repository

import importlib.util
spec = importlib.util.spec_from_file_location('gmd', 'globalmenu_daemon.py')
gmd = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gmd)

# --- chunked emission ------------------------------------------------------
captured = io.StringIO()
real_stdout = sys.stdout
sys.stdout = captured
out = gmd.StdoutBridge()
big = [{'label': 'Item %d' % i, 'key': 'k%d' % i,
        'children': [{'label': 'x' * 200}]} for i in range(400)]
out.emit_menu('org.test.App', 'App', 'dbusmenu', big)
out.emit_menu('small.app', 'Small', 'fallback', [{'label': 'Session'}])
sys.stdout = real_stdout

lines = [line for line in captured.getvalue().splitlines() if line]
parsed = [json.loads(line) for line in lines]
first = parsed[0]
assert first['chunks'] > 1, 'expected chunking'
body = ''.join(p['body'] for p in parsed[:first['chunks']])
tree = json.loads(body)
assert len(tree) == len(big), 'tree must reassemble'
assert parsed[first['chunks']]['tree'], 'small menu must be unchunked'
print('chunking OK: %d parts, reassembled %d items, small unchunked'
      % (first['chunks'], len(tree)))

# --- node dict conversion ---------------------------------------------------
from treelib import Tree
from menu_item import DbusAppMenuItem

t = Tree()
root_item = DbusAppMenuItem([0, {}, []], [])
t.create_node('', 'rootnode', data=root_item)
file_item = DbusAppMenuItem([1, {'label': 'File'}, []], [])
t.create_node('File', 1, 'rootnode', data=file_item)
open_item = DbusAppMenuItem([2, {'label': 'Open', 'enabled': 1,
                                 'shortcut': [['ctrl'], 'o']}, []], ['File'])
t.create_node('Open', 2, 1, data=open_item)
sep_item = DbusAppMenuItem([3, {'type': 'separator'}, []], ['File'])
sep_item.separator = True
t.create_node('', 3, 1, data=sep_item)
quit_item = DbusAppMenuItem([4, {'label': 'Quit'}, []], ['File'])
t.create_node('Quit', 4, 1, data=quit_item)

payload = gmd.GlobalMenuDaemon.tree_payload(types.SimpleNamespace(tree=t))
assert payload[0]['label'] == 'File', payload
assert payload[0]['key'] == 'File'
kids = payload[0]['children']
assert kids[0]['label'] == 'Open' and kids[0]['accel'], kids
assert {'separator': True} in kids
assert kids[-1]['label'] == 'Quit'
assert kids[-1]['key'].startswith('File'), kids[-1]
print('tree payload OK:', json.dumps(payload)[:120], '...')

# mnemonic markers are stripped from labels; keys stay raw for activation
t = Tree()
t.create_node('', 'rootnode', data=DbusAppMenuItem([0, {}, []], []))
edit_item = DbusAppMenuItem([1, {'label': '_Edit'}, []], [])
t.create_node('_Edit', 1, 'rootnode', data=edit_item)
amp_item = DbusAppMenuItem([2, {'label': 'Save & Close',
                                'shortcut': [['Control', 'Shift', 's']]}, []],
                           ['_Edit'])
t.create_node('Save & Close', 2, 1, data=amp_item)
under_item = DbusAppMenuItem([3, {'label': 'snake__case'}, []], ['_Edit'])
t.create_node('snake__case', 3, 1, data=under_item)
payload = gmd.GlobalMenuDaemon.tree_payload(types.SimpleNamespace(tree=t))
assert payload[0]['label'] == 'Edit', payload
assert payload[0]['key'] == '_Edit', 'activation key must stay raw'
kids = payload[0]['children']
assert kids[0]['label'] == 'Save & Close', 'a literal & must survive'
assert kids[1]['label'] == 'snake_case', kids[1]
gmd._add_accel_labels(payload)
assert kids[0]['accelLabel'] == 'Control+Shift+s', kids[0]
assert 'accelLabel' not in kids[1]
assert gmd.accel_label('<Primary>Page_Up') == 'Primary+Page Up'
print('label cleanup + accelLabel OK')

# --- wayland self-pipe drain must never block ------------------------------
from waybridge import WaylandBridge, Toplevel

bridge = WaylandBridge()
bridge._enqueue('update', None)
done = threading.Event()


def _drain():
    bridge.drain()
    done.set()


threading.Thread(target=_drain, daemon=True).start()
assert done.wait(1.0), 'WaylandBridge.drain() blocked on the self-pipe'
assert bridge._queue == [], 'drain must consume queued events'

# losing activation must not clear focus: the plugin popup steals it
win = Toplevel(7)
bridge.focused_wid = 7
win.activated = False
bridge._maybe_focus(win)
assert bridge.focused_wid == 7, 'deactivation must keep the last focused app'
print('non-blocking wayland drain + focus persistence OK')

# --- desktop flag: no activated toplevel (empty workspace) -------------------
bridge.toplevels = {7: win}
sent = []
probe = object.__new__(gmd.GlobalMenuDaemon)
probe.wayland = bridge
probe.out = types.SimpleNamespace(line=sent.append)
probe._last_window_state = None
probe._last_desktop = None
probe._umbriel_desktop = None
bridge.umbriel = False   # the protocol path, whatever this session runs
probe._emit_window_state()
assert sent[-1]['desktop'] is True, sent
win.activated = True
probe._emit_window_state()
assert sent[-1]['desktop'] is False, sent
probe._emit_window_state()
assert len(sent) == 2, 'unchanged state must not be re-sent'
print('desktop flag OK')

# Umbriel: desktop = no un-minimized window on the focused workspace, so a
# shell panel taking the keyboard (window deactivated) is not a desktop
from waybridge import umbriel_desktop
ws = [{'id': 'eDP-1:1', 'output': 'eDP-1', 'focused': True},
      {'id': 'eDP-1:2', 'output': 'eDP-1', 'focused': False}]
foot = {'workspace': 'eDP-1:1', 'output': 'eDP-1', 'minimized': False}
elsewhere = {'workspace': 'eDP-1:2', 'output': 'eDP-1', 'minimized': False}
assert umbriel_desktop([foot, elsewhere], ws) is False
assert umbriel_desktop([elsewhere], ws) is True, 'empty focused workspace'
assert umbriel_desktop([dict(foot, minimized=True), elsewhere], ws) is True, \
    'all minimized counts as empty'
assert umbriel_desktop([dict(foot, workspace='', scratchpad='term')], ws) is True
assert umbriel_desktop([{'workspace': '', 'output': 'eDP-1', 'pinned': True}], ws) is False
assert umbriel_desktop([foot], []) is None, 'no focused workspace: no answer'
# the daemon prefers Umbriel's answer over "nothing activated"
probe._last_desktop = None
probe._umbriel_desktop = False
bridge.umbriel = True
win.activated = False
probe._emit_window_state()
assert sent[-1]['desktop'] is False, 'panel focus is not a desktop on Umbriel'
bridge.umbriel = False
print('umbriel desktop OK')

# --- Umbriel: maximize/fullscreen go through its IPC, the rest stay wire ---
ipc, wire = [], []
bridge.umbriel = True
bridge._umbriel_msg = ipc.append
bridge._send = lambda wid, opcode, payload=b'': wire.append(opcode)
bridge.focused_wid = 7
win.maximized, win.fullscreen = True, True
assert bridge.window_action('restore') is True
assert ipc == ['window-toggle-maximize', 'window-toggle-fullscreen'], ipc
win.maximized, win.fullscreen = False, False
ipc.clear()
assert bridge.window_action('restore') is False and ipc == [], ipc
assert bridge.window_action('fullscreen') is True
assert ipc == ['window-toggle-fullscreen'] and wire == [], (ipc, wire)
bridge.window_action('minimize')
assert wire == [2], 'minimize must stay on foreign-toplevel'
print('umbriel geometry routing OK')

# Bring All to Front: un-minimize every minimized window, no focus needed
sent_ids = []
bridge._send = lambda wid, opcode, payload=b'': sent_ids.append((wid, opcode))
bridge.focused_wid = None
a_win, b_win, c_win = Toplevel(11), Toplevel(12), Toplevel(13)
a_win.minimized, b_win.minimized, c_win.minimized = True, False, True
bridge.toplevels = {11: a_win, 12: b_win, 13: c_win}
from waybridge import REQ_UNSET_MINIMIZED
assert bridge.window_action('unminimize_all') is True
assert sorted(sent_ids) == [(11, REQ_UNSET_MINIMIZED), (13, REQ_UNSET_MINIMIZED)], sent_ids
sent_ids.clear()
a_win.minimized = c_win.minimized = False
assert bridge.window_action('unminimize_all') is False and sent_ids == []
print('bring all to front OK')

# --- registrar ownership must fall back to adopting an existing owner ------
import resolver

class FakeSession(object):
    def add_signal_receiver(self, *args, **kwargs):
        pass

    def get_object(self, *args, **kwargs):
        return types.SimpleNamespace(GetMenus=lambda timeout=2: {})


class NameTaken(Exception):
    pass


def _busy(*args, **kwargs):
    raise NameTaken('name already owned')


original = resolver.dbus.service.BusName
resolver.dbus.service.BusName = _busy
try:
    registrar = resolver.Registrar(FakeSession())
finally:
    resolver.dbus.service.BusName = original
assert registrar.owned is False and registrar.external is True, \
    'must adopt an external registrar instead of aborting setup'
print('registrar adoption OK')

# --- identity matching: whole app id first, last segment as fallback -------
assert resolver.Registrar._wanted('org.kde.dolphin') == \
    ({'orgkdedolphin'}, {'dolphin'})
assert resolver.Registrar._wanted('foot') == ({'foot'}, set())
assert resolver.Registrar._wanted('org.example.App') == \
    ({'orgexampleapp'}, set()), 'generic last segments must not match'


def _reg(window_id, sender, identities):
    reg = resolver.Registration(window_id, sender, '/MenuBar/1')
    reg.identities = set(identities)
    return reg


registrar.registrations = {
    1: _reg(1, ':1.1', {'firefox'}),              # last-segment match
    2: _reg(2, ':1.2', {'orgmozillafirefox'}),    # exact match
}
assert registrar.match('org.mozilla.firefox', '', True) == \
    (':1.2', '/MenuBar/1'), 'an exact match must win over the last segment'
registrar.registrations = {1: _reg(1, ':1.1', {'firefox'})}
assert registrar.match('org.mozilla.firefox', '', True) == \
    (':1.1', '/MenuBar/1'), 'the last segment must still match alone'
registrar.registrations = {1: _reg(1, ':1.1', {'app'})}
assert registrar.match('org.example.App', '', True) is None
registrar.registrations = {}
print('identity matching order OK')

# --- unregistered menubars: tiering, positive cache, pruning ---------------
list_calls = []


class ListSession(object):
    def get_object(self, *args, **kwargs):
        return types.SimpleNamespace(
            ListNames=lambda **kw: list_calls.append(1) or
            [':1.7', ':1.8', 'org.example.Name'])


registrar.session = ListSession()
registrar._sender_pid = lambda name: {':1.7': 70, ':1.8': 80}.get(name)
registrar._identity_for_pid = lambda pid: {70: {'hydrogen'},
                                           80: {'orghydrogenmusichydrogen'}}[pid]
registrar._menubar_paths = lambda name: ['/MenuBar/4']
registrar._top_level_count = lambda name, path: {':1.7': 9, ':1.8': 2}[name]
registrar._pid_cache[':1.8'] = 80

hit = registrar.discover_unregistered('org.hydrogenmusic.Hydrogen')
assert hit == (':1.8', '/MenuBar/4'), \
    'an exact identity must win even with fewer menus: %r' % (hit,)
assert registrar.discover_unregistered('org.hydrogenmusic.Hydrogen') == hit
assert len(list_calls) == 1, 'a refocus must reuse the cached hit'
registrar.registrations_died(':1.8')
assert 'org.hydrogenmusic.Hydrogen' not in registrar._discovered
assert ':1.8' not in registrar._pid_cache, 'caches must be pruned'
registrar.discover_unregistered('org.hydrogenmusic.Hydrogen')
assert len(list_calls) == 2, 'a vanished sender must force a new probe'
print('unregistered menubar discovery OK: tiering, cache, pruning')

# --- friendly application names -------------------------------------------
daemon = object.__new__(gmd.GlobalMenuDaemon)
daemon._app_names = {}
daemon._wm_classes = None
assert daemon._display_app_name('org.gnome.Nautilus') == 'Nautilus'
assert daemon._display_app_name('google-chrome') == 'Google Chrome'
assert daemon._display_app_name(None) == ''
print('app display names OK')

# Wine/Xwayland: app id matches no desktop id, but a StartupWMClass does
class _FakeApp(object):
    def get_startup_wm_class(self):
        return 'robloxstudiobeta.exe'

    def get_display_name(self):
        return 'Roblox Studio (Vinegar)'

    def get_name(self):
        return 'Roblox Studio (Vinegar)'


original_gio = gmd.Gio
gmd.Gio = types.SimpleNamespace(AppInfo=types.SimpleNamespace(get_all=lambda: [_FakeApp()]))
try:
    daemon = object.__new__(gmd.GlobalMenuDaemon)
    daemon._app_names = {}
    daemon._wm_classes = None
    assert daemon._display_app_name('robloxstudiobeta.exe') == 'Roblox Studio'
    assert daemon._display_app_name('RobloxStudioBeta.exe') == 'Roblox Studio'
    assert daemon._display_app_name('notepad.exe') == 'Notepad'
finally:
    gmd.Gio = original_gio
print('wm-class app names OK')

# --- hello carries a private token ------------------------------------------
import re

daemon = gmd.GlobalMenuDaemon('/nonexistent/noctalia-test-data',
                              '/nonexistent/noctalia-test-shortcuts')
assert re.fullmatch(r'[0-9a-f]{64}', daemon.token), \
    'the HTTP token must be 64 hex chars from secrets.token_hex(32)'

captured_hello = []
daemon.out = types.SimpleNamespace(
    line=lambda payload: captured_hello.append(payload))
daemon.wayland = None
daemon.keyer = types.SimpleNamespace(available=lambda: False)
daemon.registrar = types.SimpleNamespace(owned=True)
daemon.store = types.SimpleNamespace(mappings={})
daemon._http_port = 0
daemon._emit_hello()
hello = captured_hello[0]
assert hello['type'] == 'hello' and hello['port'] == 0, hello
assert hello['token'] == daemon.token, 'hello must carry the private token'
print('hello token OK (%d hex chars)' % len(daemon.token))

# --- loopback HTTP server must reject unauthenticated callers ----------------
import socket

received = []
daemon.queue_command = lambda request: received.append(request)
daemon._start_http()
port = daemon._http_port


def raw_request(method, path, headers, body=b''):
    request = '%s %s HTTP/1.1\r\n' % (method, path)
    for name, value in headers:
        request += '%s: %s\r\n' % (name, value)
    request += 'Content-Length: %d\r\nConnection: close\r\n\r\n' % len(body)
    with socket.create_connection(('127.0.0.1', port), timeout=5) as client:
        client.sendall(request.encode('utf-8') + body)
        data = b''
        while True:
            part = client.recv(65536)
            if not part:
                break
            data += part
    return data.split(b'\r\n', 1)[0].decode('ascii')


attack_body = b'{"cmd":"window","action":"quit"}'
# the isolated repro: no credentials, foreign Host, text/plain
status = raw_request('POST', '/cmd',
                     [('Host', 'evil.example'),
                      ('Content-Type', 'text/plain')], attack_body)
assert ' 403 ' in status and received == [], status
# wrong token -> 403
status = raw_request('POST', '/cmd',
                     [('Host', '127.0.0.1:%d' % port),
                      ('Content-Type', 'application/json'),
                      ('X-GlobalMenu-Token', 'ab' * 32)], attack_body)
assert ' 403 ' in status and received == [], status
# valid token but foreign Host -> 403
status = raw_request('POST', '/cmd',
                     [('Host', 'evil.example'),
                      ('Content-Type', 'application/json'),
                      ('X-GlobalMenu-Token', daemon.token)], attack_body)
assert ' 403 ' in status and received == [], status
# the exact request shape the plugin sends -> accepted and dispatched
status = raw_request('POST', '/cmd',
                     [('Host', '127.0.0.1:%d' % port),
                      ('Content-Type', 'application/json'),
                      ('X-GlobalMenu-Token', daemon.token)], attack_body)
assert ' 200 ' in status, status
assert received == [{'cmd': 'window', 'action': 'quit'}], received
# /health is token-gated too
status = raw_request('GET', '/health', [('Host', '127.0.0.1:%d' % port)])
assert ' 403 ' in status, status
status = raw_request('GET', '/health',
                     [('Host', '127.0.0.1:%d' % port),
                      ('X-GlobalMenu-Token', daemon.token)])
assert ' 200 ' in status, status
daemon._http.shutdown()
daemon._http.server_close()
print('loopback HTTP auth OK: unauthenticated repro rejected, '
      'tokenized request accepted')

# --- session power actions must use the system-bus login1 API ----------------
import fallback


class DBusException(Exception):
    pass


class RecObj(object):
    def __init__(self, kind, service, path):
        self.kind, self.service, self.path = kind, service, path

    def get_dbus_method(self, name, iface=None):
        def call(*args, **kwargs):
            calls.append(('call', self.kind, self.service, name,
                          args, sorted(kwargs.items())))
            if self.service != 'org.freedesktop.login1':
                # ScreenSaver services are absent on this fake bus
                raise DBusException('no such service')
        return call


class RecBus(object):
    def __init__(self, kind):
        self.kind = kind

    def get_object(self, service, path):
        calls.append(('bus', self.kind, service, path))
        return RecObj(self.kind, service, path)


class RecInterface(object):
    def __init__(self, obj, iface):
        calls.append(('interface', iface))

    def __getattr__(self, name):
        def call(*args, **kwargs):
            calls.append(('manager', name, args, sorted(kwargs.items())))
        return call


class FakeSession(object):
    def get_object(self, service, path):
        return RecObj('session', service, path)


recording_dbus = types.SimpleNamespace(
    SystemBus=lambda: RecBus('system'),
    Interface=RecInterface,
    exceptions=types.SimpleNamespace(DBusException=DBusException))
original_dbus = fallback.dbus

# the noctalia route: `noctalia msg session <action>`, never run for real
spawned = []
original_which, original_popen = fallback.shutil.which, fallback.subprocess.Popen
fallback.shutil.which = lambda name: '/usr/bin/' + name
fallback.subprocess.Popen = lambda argv, **kw: spawned.append(argv)
try:
    menu = fallback.FallbackMenu(FakeSession(), None)
    for action in ('lock', 'suspend', 'reboot', 'poweroff'):
        assert menu._session_action(action) is True
finally:
    fallback.subprocess.Popen = original_popen
assert [argv[-1] for argv in spawned] == \
    ['lock', 'suspend', 'reboot', 'shutdown'], spawned
assert spawned[0][:3] == ['noctalia', 'msg', 'session'], spawned
print('noctalia session route OK')
# without noctalia on PATH the login1 D-Bus fallback below is exercised
fallback.shutil.which = lambda name: None

# suspend: system bus + the mandatory boolean argument
calls = []
fallback.dbus = recording_dbus
try:
    menu = fallback.FallbackMenu(FakeSession(), None)
    assert menu._session_action('suspend') is True
finally:
    fallback.dbus = original_dbus
assert [c[1] for c in calls if c[0] == 'bus'] == ['system'], calls
assert [c for c in calls if c[0] == 'manager'] == \
    [('manager', 'Suspend', (False,), [('timeout', 10)])], calls

# lock: ScreenSaver misses on the session bus, then LockSessions() (the
# Manager has no Lock member) on the system bus
calls = []
fallback.dbus = recording_dbus
try:
    menu = fallback.FallbackMenu(FakeSession(), None)
    assert menu._session_action('lock') is True
finally:
    fallback.dbus = original_dbus
assert [c for c in calls if c[0] == 'call' and c[3] == 'LockSessions'] == \
    [('call', 'system', 'org.freedesktop.login1', 'LockSessions',
      (), [('timeout', 5)])], calls
assert len([c for c in calls if c[0] == 'call' and c[1] == 'session']) == 2, calls

# reboot / poweroff keep their boolean and go to the system bus too
calls = []
fallback.dbus = recording_dbus
try:
    menu = fallback.FallbackMenu(FakeSession(), None)
    assert menu._session_action('reboot') is True
    assert menu._session_action('poweroff') is True
finally:
    fallback.dbus = original_dbus
assert [c[1] for c in calls if c[0] == 'manager'] == ['Reboot', 'PowerOff'], calls
assert [c[1] for c in calls if c[0] == 'bus'] == ['system', 'system'], calls
print('login1 session actions OK: system bus, correct methods/signatures')
fallback.shutil.which = original_which

print('ALL DAEMON TESTS PASSED')
