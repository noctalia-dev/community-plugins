"""One synchronous discovery operation per interpreter. No GLib dispatch."""
import json
import signal
import sys
import time

import dbus

import compatibility
from compatibility import Refused, require
from keyer import Keyer
from native_probe import (
    inspect_owner,
    DBUSMENU,
    discover_exporters,
    validate_exporter,
)
from resolver import Registrar, Registration, GtkProbe


def native(bus, app, pid, tracked, snapshot):
    probe = Registrar(bus)  # inert, never export a service here
    probe.restore_caches(snapshot['caches'])
    probe.registrations = {w: Registration(w, s, p)
                           for w, s, p in snapshot['registrations']}
    if not pid:
        # app ids and titles are labels, not independent ownership evidence.
        # Exporters without a compositor-verified PID require explicit user
        # selection through the manual exporter flow.
        return dict(match=None, gtk=None, caches=probe.caches())
    match = gtk = None
    hits = [r for r in probe.registrations.values()
            if probe._sender_pid(r.sender) == pid]
    hits = probe._distinct(hits)
    if len(hits) == 1:
        match = hits[0].sender, hits[0].menu_path
    if match:
        # dbus-python only accepts well-known names in get_name_owner.
        # Introspect the unique sender directly to prove it is still live.
        owner = match[0] if match[0].startswith(':') else str(bus.get_name_owner(match[0]))
        try:
            paths = inspect_owner(bus, owner, time.monotonic()+2, match[1])
        except (dbus.exceptions.DBusException, Refused, ValueError):
            paths = []
        match = (owner, match[1]) if (match[1], DBUSMENU) in paths else None
    if not match and app:
        match = probe.discover_unregistered(app, pid)
        if not match and len(probe.module) == 1:
            owner, path = probe.module[0]
            gtk = dict(bus_name=owner, app_path='/org/appmenu/gtk',
                       win_path='/org/appmenu/gtk/window',
                       menubar_path=path, appmenu_path=None)
        if not match and not gtk:
            gtk = GtkProbe(bus).discover(app)
            if gtk:
                owner = str(bus.get_name_owner(gtk['bus_name']))
                if pid and probe._sender_pid(owner) != pid:
                    gtk = None
                else:
                    gtk['bus_name'] = owner
    return dict(match=match, gtk=gtk, caches=probe.caches())


def guard():
    # Every input still requires live compositor proof in the parent.
    print('guard', flush=True)
    require(sys.stdin.readline() == 'ok\n', 'Cancelled')


def emit_progress(info):
    print(json.dumps({'progress': info}), flush=True)


def access(target, learn, entry):
    import accessible
    on_progress = emit_progress if learn else None
    session = accessible.Session(target, guard, Keyer(), on_progress=on_progress)
    try:
        if learn:
            return session.learn()
        if isinstance(entry, dict) and 'refresh' in entry:
            cached_pages = entry.get('pages') or {}
            if (entry['reveal'] or entry.get('structural')) and any(n.get('surface') for n in entry['refresh']):
                # Explicit live-state load discovers the current ribbon page.
                guard()
                return session.learn_surfaces(list(session.walk()))
            if entry.get('structural') and entry['refresh']:
                head = entry['refresh'][0]
                if head.get('bar') and not head.get('hidden') and not any(
                        n.get('lazy') for n in entry['refresh']):
                    session.check_bar(head)
                    path = head['bar']
                    rows = session.rows(*session.bar_rows(session.at(path), path))
                    menus = [dict(n, bar=path, hidden=False) for n in rows
                             if n.get('children') and not n.get('lazy')]
                    require(menus)
                    return menus
            # On passive warm load with multi-page cache, pick the page matching
            # the live selected ribbon tab if available and valid.
            if not entry['reveal'] and entry['refresh'] and all(
                    n.get('surface') for n in entry['refresh']):
                try:
                    live_tab = session.live_ribbon_tab(entry['refresh'])
                except (Refused, IndexError, dbus.exceptions.DBusException):
                    live_tab = None
                has_tabs = any(n['surface'] == 'tabs' for n in entry['refresh'])
                page = cached_pages.get(live_tab) if has_tabs else entry['refresh']
                if page:
                    candidate = session.refresh(page, False)
                    if has_tabs:
                        require(accessible.active_ribbon_tab(candidate) == live_tab)
                    # refresh() deliberately tolerates vanished objects. A
                    # selected tab alone does not prove its groups survived.
                    if all(node.get('_ref') and all(child.get('_ref') for child in node['children'])
                           for node in candidate):
                        return candidate
                # A tab can report SELECTED before its controls are replaced.
                # Rebuild visible chrome once. Never click or cycle a page.
                guard()
                result = session.learn_surfaces(list(session.walk()))
                if live_tab:
                    require(accessible.active_ribbon_tab(result) == live_tab)
                result[0]['_rebuilt'] = True
                return result
            return session.refresh(entry['refresh'], entry['reveal'])
        if isinstance(entry, dict):
            session.control(entry['accesskit'])
        else:
            session.activate(entry)
            if entry and entry[0].get('surface') in ('tabs', 'strip'):
                # Only a user-selected command can cause this lazy read. No
                # automatic tab cycling, and never repeat a dispatched click.
                unverified = False
                try:
                    if entry[0].get('surface') == 'tabs':
                        # Wait briefly for the newly clicked tab to report SELECTED.
                        def tab_selected():
                            try:
                                ref = session.resolve(entry[-1])
                                return accessible.SELECTED in session.state(ref)
                            except (Refused, IndexError, dbus.exceptions.DBusException):
                                return False
                        for _ in range(8):
                            guard()
                            if tab_selected():
                                break
                            time.sleep(.08)
                        else:
                            # The click was dispatched and the bounded wait
                            # passed without the tab reporting SELECTED: the
                            # application gave no observable confirmation, so
                            # the command must not be reported as a success.
                            unverified = True
                        # Selection and layout are separate events. Let the
                        # daemon's normal post-action passive read verify the
                        # selected page in a fresh session with the page cache.
                        # Never overwrite a good page with a transient tab strip.
                        result = None
                    else:
                        guard()
                        time.sleep(.12)
                        guard()
                        result = session.learn_surfaces(list(session.walk()))
                except (Refused, dbus.exceptions.DBusException, IndexError):
                    result = None
                if unverified:
                    raise Refused('Activation unverified')
                return result
    finally:
        session.cleanup()


def main():
    compatibility.set_worker_process(True)
    request = json.loads(sys.stdin.readline())
    if 'exporters' in request or 'validateExporter' in request:
        bus = dbus.SessionBus(private=True)
        bus.set_exit_on_disconnect(False)
        try:
            if 'exporters' in request:
                return dict(candidates=discover_exporters(bus))
            candidate = validate_exporter(bus, request['validateExporter'])
            return dict(candidate=candidate)
        finally:
            bus.close()
    if 'native' in request:
        bus = dbus.SessionBus(private=True)
        bus.set_exit_on_disconnect(False)
        try:
            return native(bus, **request['native'])
        finally:
            bus.close()
    return dict(menus=access(**request['access']))


_terminated = False


def _on_sigterm(_signum, _frame):
    global _terminated
    if not _terminated:
        _terminated = True
        raise Refused('Cancelled')


if __name__ == '__main__':
    # The supervisor is the only reader. Exit quietly if it dies during
    # progress, a guard handshake or the final reply.
    signal.signal(signal.SIGPIPE, signal.SIG_DFL)
    signal.signal(signal.SIGTERM, _on_sigterm)
    try:
        result = main()
    except Refused as exc:
        result = dict(refused=str(exc))
    except Exception as exc:
        import traceback
        where = traceback.extract_tb(exc.__traceback__)[-1]
        result = dict(error=type(exc).__name__, line=where.lineno, method=where.name)
    print(json.dumps(result, default=list), flush=True)
