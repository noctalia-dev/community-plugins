#!/usr/bin/env python3
"""
menureader.py - reads application menus over the session bus.

Two protocols, both part of the classic Linux global menu stack:

* DbusMenuReader   com.canonical.dbusmenu - exported by Qt, Electron,
                   Chromium and Firefox apps. The app registers its menu
                   with com.canonical.AppMenu.Registrar and we read the
                   layout from the registered (sender, object path).
* GtkMenuReader    org.gtk.Menus + org.gtk.Actions - exported by GTK 3/4
                   applications that set a menubar with
                   gtk_application_set_menubar. Without a compositor
                   handing us the window properties we discover the bus
                   name and object paths by probing the focused app id.

Both build the same plain dict tree used by the bridge:
  { label, key, enabled, toggleType, toggleState, accel?, children? }
  children entries may be {"separator": True}
Activation is by the full path key ("File  »  Open  »  Recent").
"""

import functools
import time

import dbus

from gi.repository import GLib

from treelib import Tree

from menu_item import DbusGtkMenuItem, DbusAppMenuItem

CLIENT_TIMEOUT = .5          # seconds; a frozen app must not hold us
ACTION_RETRY_SEC = 2.0      # pause before a failed DescribeAll is retried
LABEL_SEPARATOR = u'\u0020\u0020\u00bb\u0020\u0020'


def format_label(parts):
    return LABEL_SEPARATOR.join(parts)


def claim_key(item, actions):
    key, n = item.text, 2
    while key in actions:
        key = '%s  #%d' % (item.text, n)
        n += 1
    item.text = key
    return key


MAX_NODES = 4096
MAX_TEXT = 1024 * 1024
MAX_DEPTH = 32
MAX_GROUPS = 128


def check(condition):
    if not condition:
        raise ValueError('invalid or oversized native menu')


def bounded_update(fn):
    """Discard a failed update as a unit. Partial trees cannot be activated."""
    @functools.wraps(fn)
    def update(self, *args, **kwargs):
        if self.stopped:
            return False
        try:
            return fn(self, *args, **kwargs)
        except (ValueError, TypeError, IndexError, KeyError, AttributeError,
                OverflowError, RecursionError):
            self.actions.clear()
            self.tree = Tree()
            self.results = {}
            self.top_level_menus = []
            try:
                self._notify()
            finally:
                self.stop()
            return False
    return update


class BaseReader(object):

    def __init__(self, session, on_changed=None):
        self.layout_dirty = False
        self.stopped = False
        self._reset_budget()
        self.session = session
        self.on_changed = on_changed
        self.tree = Tree()
        self.actions = {}
        self.accels = {}
        self.top_level_menus = []
        self.signal_matcher = []
        self._update_timer = 0

    def _reset_budget(self):
        self._remaining = MAX_NODES
        self._text_left = MAX_TEXT

    def _visit(self, props, labels):
        self._remaining -= 1
        check(self._remaining >= 0 and not self.stopped and isinstance(props, dict))
        for field in ('label', 'action', 'accel', 'toggle-type'):
            value = props.get(field, '')
            check(isinstance(value, str) and len(value) <= 1024)
            self._text_left -= len(value.encode())
        self._text_left -= sum(len(part.encode()) + 6 for part in labels)
        check(self._text_left >= 0)
        shortcut = props.get('shortcut', [])
        if isinstance(shortcut, str) and isinstance(self, GtkMenuReader):
            check(len(shortcut) <= 1024)
        elif shortcut:
            check(isinstance(shortcut, (list, tuple)) and len(shortcut) <= 16
                  and isinstance(shortcut[0], (list, tuple)) and len(shortcut[0]) <= 16
                  and all(isinstance(s, str) and len(s) <= 64 for s in shortcut[0]))

    # lifecycle -----------------------------------------------------------

    def start(self):
        raise NotImplementedError

    def stop(self):
        self.stopped = True
        self.on_changed = None
        self.actions.clear()
        for matcher in self.signal_matcher:
            try:
                matcher.remove()
            except Exception:
                pass
        self.signal_matcher = []
        if self._update_timer:
            GLib.source_remove(self._update_timer)
            self._update_timer = 0

    # shared --------------------------------------------------------------

    def _notify(self):
        if self.on_changed is not None:
            self.on_changed()

    def schedule_refresh(self, delay_ms=200):
        if not self.stopped and self._update_timer == 0:
            self._update_timer = GLib.timeout_add(delay_ms, self._refresh_now)

    def _refresh_now(self):
        self._update_timer = 0
        if self.stopped:
            return False
        self.refresh()
        self._notify()
        return False

    def refresh(self):
        raise NotImplementedError

    def empty(self):
        root = self.tree.get_node(self.tree.root) if self.tree.root is not None else None
        return root is None or not self.tree.children(root.identifier)

    def activate(self, selection):
        action = self.actions.get(selection)
        if action is None:
            return False
        return self._activate_action(selection, action)

    def _activate_action(self, selection, action):
        raise NotImplementedError


# ---------------------------------------------------------------------------
# com.canonical.dbusmenu
# ---------------------------------------------------------------------------

class DbusMenuReader(BaseReader):

    def __init__(self, session, sender, menu_path, on_changed=None):
        BaseReader.__init__(self, session, on_changed)
        self.allow_lazy = True
        self.lazy_guard = lambda: True
        self.sender = sender
        self.menu_path = menu_path
        self.interface = None
        self.results = None
        self.layout_dirty = False
        self.ambiguous = set()
        self._seen = {}
        self._id_counts = {}
        self._id_budget = MAX_NODES

    def start(self):
        try:
            obj = self.session.get_object(self.sender, self.menu_path, introspect=False)
            self.interface = dbus.Interface(obj, 'com.canonical.dbusmenu')
            for signal, handler in (
                    ('ItemsPropertiesUpdated', self.on_actions_changed),
                    ('LayoutUpdated', self.layout_updated),
                    ('ItemActivationRequested', self.on_activation_requested)):
                self.signal_matcher.append(
                        self.interface.connect_to_signal(signal, handler))
        except dbus.exceptions.DBusException:
            self.interface = None

    @bounded_update
    def refresh(self):
        if self.interface is None:
            return
        try:
            self.results = self.interface.GetLayout(
                    0, -1, dbus.Array(signature='s'), timeout=CLIENT_TIMEOUT)
            self.clear()
            self._reset_budget()
            self.layout_dirty = False
            self.lazy_until = time.monotonic() + 2.0
            self._count_ids(self.results[1])
            self.collect_entries(self.results[1])
        except dbus.exceptions.DBusException:
            self.clear()
            return
        if self.empty():
            self.clear()

    def clear(self):
        self.actions = {}
        self.accels = {}
        self.tree = Tree()
        self.top_level_menus = []
        self.ambiguous = set()
        self._seen = {}
        self._id_counts = {}
        self._id_budget = MAX_NODES

    def _count_ids(self, item, depth=0):
        # The initial GetLayout and each newly expanded branch are counted
        # exactly once, before dispatching any lazy event for their children.
        self._id_budget -= 1
        check(self._id_budget >= 0 and depth <= MAX_DEPTH and
              isinstance(item, (tuple, list)) and len(item) == 3 and
              isinstance(item[2], (tuple, list)) and len(item[2]) <= MAX_NODES)
        ident = int(item[0])
        check(-2147483648 <= ident <= 2147483647)
        count = self._id_counts.get(ident, 0) + 1
        self._id_counts[ident] = count
        if count > 1:
            self.ambiguous.add(ident)
            for previous in self._seen.get(ident, ()):
                previous.ambiguous = True
                if self.actions.get(previous.text) == ident:
                    del self.actions[previous.text]
        for child in item[2]:
            self._count_ids(child, depth + 1)

    def collect_entries(self, item=None, labels=None, parent=None, depth=0):
        if self.results is None:
            return
        if item is None:
            item = self.results[1]
        if labels is None:
            labels = []
        check(depth <= MAX_DEPTH and len(item) == 3 and len(item[2]) <= MAX_NODES)
        self._visit(item[1], labels)
        menu_item = DbusAppMenuItem(item, labels)
        menu_path = labels

        if 'children-display' in item[1] and not item[2]:
            if parent is None or menu_item.action in self.ambiguous:
                return
            if not self.allow_lazy or not self.lazy_guard() or time.monotonic() >= self.lazy_until:
                return
            try:
                item_id = dbus.Int32(item[0])
            except (TypeError, ValueError, OverflowError):
                raise ValueError('invalid or oversized native menu')
            try:
                self.interface.AboutToShow(item_id, timeout=CLIENT_TIMEOUT)
            except Exception:
                pass
            if self.stopped or not self.lazy_guard():
                return
            interface = self.interface
            closed = False
            try:
                try:
                    interface.Event(item_id, 'opened', dbus.Int32(0, variant_level=1),
                                    dbus.UInt32(int(time.time())), timeout=CLIENT_TIMEOUT)
                except dbus.exceptions.DBusException as exc:
                    # A slow exporter may apply the event without replying in
                    # time. The layout read below decides, within its own
                    # bounded timeout; an exporter that rejected the call is
                    # not retried here.
                    error = getattr(exc, 'get_dbus_name', lambda: None)() or ''
                    if not error.endswith(('NoReply', 'Timeout')):
                        raise
                if self.stopped or not self.lazy_guard():
                    return
                item = interface.GetLayout(item_id, -1, dbus.Array(signature='s'),
                                           timeout=CLIENT_TIMEOUT)[1]
            except dbus.exceptions.DBusException:
                # Never expose an unresolved submenu as a leaf command.
                return
            finally:
                # Open can time out after delivery. Balance every attempted
                # open on the original object, even during reentrant stop or a
                # refused read; an exporter that cannot confirm the close
                # leaves the submenu unresolved, as before.
                try:
                    interface.Event(item_id, 'closed', dbus.Int32(0, variant_level=1),
                                    dbus.UInt32(int(time.time())), timeout=CLIENT_TIMEOUT)
                    closed = True
                except dbus.exceptions.DBusException:
                    pass
            if not closed or self.stopped or not self.lazy_guard():
                return
            if item[0] != item_id or not item[2]:
                return
            check(len(item[2]) <= MAX_NODES)
            self._visit(item[1], labels)
            for child in item[2]:
                self._count_ids(child, depth + 1)

        if bool(menu_item.label) and menu_item.label not in ('Root', 'DBusMenuRoot'):
            menu_path = labels + [menu_item.label]

        # An exporter that reuses an id cannot tell its items apart either
        # (ids derived from action hashes collide across e.g. recent-project
        # entries). Keep every such item visible but disabled; none of them
        # may reach the activatable set, so a click can never resolve to a
        # different command than the row the user chose.
        tag = menu_item.action
        seen = self._seen.setdefault(tag, [])
        seen.append(menu_item)
        if tag in self.ambiguous:
            menu_item.ambiguous = True
        if len(seen) > 1:
            tag = 'ambiguous-%d-%d' % (tag, len(seen))
        try:
            self.tree.create_node(menu_item.label, tag, parent, data=menu_item)
        except Exception:
            return
        children = item[2] if len(item) > 2 else []
        check(isinstance(children, (tuple, list)))
        if children:
            if not self.top_level_menus:
                self.top_level_menus = [c[1].get('label', '') for c in children]
            for child in children:
                self.collect_entries(child, menu_path, tag, depth + 1)
        elif ((bool(menu_item.label) or menu_item.separator)
              and menu_item.action not in self.ambiguous):
            self.actions[claim_key(menu_item, self.actions)] = menu_item.action

    # dbusmenu signals -----------------------------------------------------

    @bounded_update
    def on_actions_changed(self, updated, removed):
        check(len(updated) + len(removed) <= MAX_NODES)
        # Labels and accelerators are part of action keys; property removal
        # restores defaults, not necessarily the old value. Rebuild on these
        # or structural changes, and prevent dispatch until the refresh.
        state_only = {'enabled', 'visible', 'toggle-state', 'toggle-type'}
        if removed or any(set(props) - state_only or self.tree.get_node(int(item)) is None
                          for item, props in updated):
            self.layout_dirty = True
            self.schedule_refresh(0)
            return
        if self.layout_dirty:
            return
        for item, props in updated:
            self.tree.get_node(int(item)).data.update_props(props)
        if updated:
            self._notify()

    def layout_updated(self, revision, parent):
        self.layout_dirty = True
        self.schedule_refresh()

    def on_activation_requested(self, item_id, event_id):
        pass

    def _activate_action(self, selection, action):
        if action == 0 or action in self.ambiguous:
            return False
        try:
            self.interface.Event(dbus.Int32(action), 'clicked',
                                 dbus.Int32(0, variant_level=1), dbus.UInt32(0),
                                 timeout=CLIENT_TIMEOUT)
            return True
        except dbus.exceptions.DBusException as exc:
            code = exc.get_dbus_name().rsplit('.', 1)[-1]
            self.dispatch_error = code if code in (
                'UnknownObject', 'UnknownMethod', 'InvalidArgs', 'AccessDenied',
                'NoReply', 'Timeout', 'ServiceUnknown', 'NameHasNoOwner') else 'dbus_error'
            return False


# ---------------------------------------------------------------------------
# GTK org.gtk.Menus / org.gtk.Actions
# ---------------------------------------------------------------------------

class GtkMenuReader(BaseReader):

    def __init__(self, session, bus_name, app_path, win_path,
                 menubar_path, appmenu_path, on_changed=None):
        BaseReader.__init__(self, session, on_changed)
        self.bus_name = bus_name
        self.app_path = app_path
        self.win_path = win_path
        self.menubar_path = menubar_path
        self.appmenu_path = appmenu_path
        self.results = {}
        self.groups = {}
        self.menu_interfaces = {}
        self.targets = {}
        self.nodes_by_action = {}
        self.action_groups = {}
        self._action_retry = {}
        self._node_seq = 0
        self._rebuild_id = 0

    @bounded_update
    def start(self):
        for path in filter(None, (self.menubar_path, self.appmenu_path)):
            try:
                obj = self.session.get_object(self.bus_name, path, introspect=False)
                interface = dbus.Interface(obj, dbus_interface='org.gtk.Menus')
            except dbus.exceptions.DBusException:
                continue
            # listen before start so no change is missed
            self.signal_matcher.append(interface.connect_to_signal(
                    'Changed', functools.partial(self.on_menus_changed, path)))
            self.menu_interfaces[path] = interface
            self.results[path] = {}
            self.groups[path] = set()
            try:
                self._sync_groups(path)
            except dbus.exceptions.DBusException:
                del self.results[path]
                self.groups.pop(path, None)
        if self.results:
            self.watch_actions()
        self.refresh()

    @bounded_update
    def refresh(self):
        for path in list(self.results):
            try:
                self._sync_groups(path)
            except dbus.exceptions.DBusException:
                pass
        self.build_tree()

    def activate(self, selection):
        action = self.actions.get(selection)
        if action is None:
            return False
        prefix, _dot, _name = action.partition('.')
        path = {'app': self.app_path, 'win': self.win_path,
                'unity': self.menubar_path}.get(prefix)
        if not path:
            return False
        target = self.targets.get(selection)
        try:
            obj = self.session.get_object(self.bus_name, path, introspect=False)
            interface = dbus.Interface(obj, dbus_interface='org.gtk.Actions')
            # target keeps its dbus type so it must match the action parameter
            parameter = dbus.Array([] if target is None else [target], signature='v')
            interface.Activate(action.replace(prefix + '.', '', 1), parameter,
                               dbus.Dictionary({}, signature='sv'),
                               timeout=CLIENT_TIMEOUT)
            return True
        except dbus.exceptions.DBusException as exc:
            code = exc.get_dbus_name().rsplit('.', 1)[-1]
            self.dispatch_error = code if code in (
                'UnknownObject', 'UnknownMethod', 'InvalidArgs', 'AccessDenied',
                'NoReply', 'Timeout', 'ServiceUnknown', 'NameHasNoOwner') else 'dbus_error'
            return False

    # org.gtk.Menus --------------------------------------------------------

    def _linked_groups(self, menus):
        groups = set()
        seen = set()
        todo = [(0, 0)]
        budget = MAX_NODES
        while todo:
            key = todo.pop()
            if key in seen:
                continue
            seen.add(key)
            groups.add(key[0])
            for item in menus.get(key, []):
                budget -= 1
                check(budget >= 0)
                for link in (':section', ':submenu'):
                    if link in item:
                        todo.append((int(item[link][0]), int(item[link][1])))
        return groups

    def _sync_groups(self, path):
        menus = self.results[path]
        groups = self.groups[path]
        interface = self.menu_interfaces[path]
        deadline = time.monotonic() + 1
        while True:
            linked = self._linked_groups(menus)
            new = sorted(linked - groups)
            if not new:
                break
            check(not self.stopped and len(groups) + len(new) <= MAX_GROUPS
                  and time.monotonic() < deadline)
            groups.update(new)
            rows = interface.Start(dbus.Array(new, signature='u'), timeout=CLIENT_TIMEOUT)
            check(len(rows) <= MAX_NODES)
            for group, menu, items in rows:
                check(len(items) <= MAX_NODES and len(menus) < MAX_NODES)
                menus[(int(group), int(menu))] = list(items)
                check(sum(map(len, menus.values())) <= MAX_NODES)

        dead = sorted(groups - linked)
        if dead:
            groups.difference_update(dead)
            for key in [k for k in menus if k[0] in dead]:
                del menus[key]
            try:
                interface.End(dbus.Array(dead, signature='u'), ignore_reply=True)
            except dbus.exceptions.DBusException:
                pass

    @bounded_update
    def on_menus_changed(self, path, changes):
        menus = self.results.get(path)
        if menus is None:
            return
        changed = False
        check(len(changes) <= MAX_NODES)
        for group, menu, position, removed, added in changes:
            if group not in self.groups.get(path, ()):
                continue
            items = menus.setdefault((int(group), int(menu)), [])
            check(len(menus) <= MAX_NODES and len(added) <= MAX_NODES
                  and 0 <= position <= position + removed <= len(items))
            items[position:position + removed] = list(added)
            check(sum(map(len, menus.values())) <= MAX_NODES)
            changed = True
        # gtk sends one signal per changed menu so rebuild once per burst
        if changed and not self._rebuild_id:
            self.layout_dirty = True
            self._rebuild_id = GLib.idle_add(self._rebuild)

    @bounded_update
    def _rebuild(self):
        self._rebuild_id = 0
        try:
            for path in self.results:
                self._sync_groups(path)
        except dbus.exceptions.DBusException:
            pass
        self.build_tree()
        self.layout_dirty = False
        self._notify()
        return False

    # org.gtk.Actions ------------------------------------------------------

    def _actions_path(self, prefix):
        return {'app': self.app_path, 'win': self.win_path,
                'unity': self.menubar_path}.get(prefix)

    def _action_group(self, prefix):
        if prefix in self.action_groups:
            if (self.action_groups[prefix] is not None or
                    time.monotonic() < self._action_retry.get(prefix, 0.0)):
                return self.action_groups[prefix]
            # A remembered transport failure is retried after a pause.
            del self.action_groups[prefix]
        path = self._actions_path(prefix)
        if not path:
            self.action_groups[prefix] = None
            return None
        try:
            obj = self.session.get_object(self.bus_name, path, introspect=False)
            described = dbus.Interface(obj, dbus_interface='org.gtk.Actions')
            raw = described.DescribeAll(timeout=CLIENT_TIMEOUT)
            check(len(raw) <= MAX_NODES and all(len(name) <= 1024 and len(desc[2]) <= 16
                                                for name, desc in raw.items()))
            group = {str(name): (desc[0], list(desc[2]))
                     for name, desc in raw.items()}
        except dbus.exceptions.DBusException:
            # A busy application can miss the bounded reply. Remember the
            # failure briefly (so rebuilds do not spin on a stalled app) but
            # never turn one missed reply into a permanent state in which
            # every action of that group stays disabled until the next focus
            # change.
            self.action_groups[prefix] = None
            self._action_retry[prefix] = time.monotonic() + ACTION_RETRY_SEC
            return None
        self._action_retry.pop(prefix, None)
        self.action_groups[prefix] = group
        return group

    def _apply_action(self, item):
        prefix, dot, name = item.action.partition('.')
        group = self._action_group(prefix) if dot else None
        if group is None:
            if item.action:
                item.enabled = False
            return
        enabled, state = group.get(name, (False, []))
        item.enabled = bool(enabled)
        item.toggle_type = ''
        item.toggle_state = False
        item.set_toggle(state)

    def watch_actions(self):
        for prefix in ('app', 'win', 'unity'):
            path = self._actions_path(prefix)
            if not path:
                continue
            try:
                obj = self.session.get_object(self.bus_name, path, introspect=False)
                iface = dbus.Interface(obj, dbus_interface='org.gtk.Actions')
                self.signal_matcher.append(iface.connect_to_signal(
                        'Changed', functools.partial(
                            self.on_gtk_actions_changed, prefix)))
            except dbus.exceptions.DBusException:
                continue

    @bounded_update
    def on_gtk_actions_changed(self, prefix, removed, enabled_changed,
                               state_changed, added):
        check(sum(map(len, (removed, enabled_changed, state_changed, added))) <= MAX_NODES)
        group = self.action_groups.get(prefix)
        if group is not None:
            for name in removed:
                group.pop(name, None)
            for name, (enabled, _parameter_type, state) in added.items():
                check(len(state) <= 16)
                group[name] = (enabled, list(state))
            for name, enabled in enabled_changed.items():
                group[name] = (enabled, group.get(name, (True, []))[1])
            for name, state in state_changed.items():
                group[name] = (group.get(name, (True, []))[0], [state])

        check(group is None or len(group) <= MAX_NODES)
        touched = False
        for name in {*removed, *enabled_changed, *state_changed, *added}:
            for node_id in self.nodes_by_action.get(prefix + '.' + name, []):
                node = self.tree.get_node(node_id)
                if node is not None:
                    self._apply_action(node.data)
                    touched = True
        if group is None:
            # Nothing is cached for this group (an earlier DescribeAll failed);
            # rebuild so the live action state is fetched again.
            self.schedule_refresh(0)
        elif touched:
            self.schedule_refresh(0)

    # tree -----------------------------------------------------------------

    @bounded_update
    def build_tree(self):
        self._reset_budget()
        self.tree = Tree()
        self.tree.create_node('Root', 'Root')
        self.actions = {}
        self.targets = {}
        self.nodes_by_action = {}
        self.top_level_menus = []
        self._node_seq = 0

        menubar = self.results.get(self.menubar_path)
        if menubar:
            self.collect_entries(menubar, [], 'Root')

        app_menu = self.results.get(self.appmenu_path)
        if app_menu:
            menu_item = DbusGtkMenuItem({'label': ''})
            menu_item.app_menu = True
            node_id = self._new_node_id()
            self.tree.create_node('', node_id, 'Root', data=menu_item)
            self.collect_entries(app_menu, [''], node_id)
            if not self.tree.children(node_id):
                self.tree.remove_node(node_id)

        if not self.tree.children('Root'):
            self.tree = Tree()

    def collect_entries(self, menus, labels, parent, link=(0, 0), ancestors=()):
        section = (link[0], link[1])
        check(section not in ancestors and len(ancestors) < MAX_DEPTH)
        ancestors = ancestors + (section,)
        for menu in menus.get(section, []):
            self._visit(menu, labels)
            if ':section' in menu:
                self.collect_entries(menus, labels, parent, menu[':section'], ancestors)
            elif 'label' in menu:
                if len(labels) == 0:
                    self.top_level_menus.append(menu.get('label', None))

                menu_item = DbusGtkMenuItem(menu, labels)
                menu_item.section = section
                self._apply_action(menu_item)

                menu_path = labels + [menu_item.label]
                node_id = self._new_node_id()
                try:
                    self.tree.create_node(menu_item.label, node_id, parent,
                                          data=menu_item)
                except Exception:
                    continue
                if menu_item.action:
                    self.nodes_by_action.setdefault(
                            menu_item.action, []).append(node_id)

                if ':submenu' in menu:
                    self.collect_entries(menus, menu_path, node_id,
                                         menu[':submenu'], ancestors)
                elif 'action' in menu:
                    key = claim_key(menu_item, self.actions)
                    self.actions[key] = menu_item.action
                    if menu_item.target is not None:
                        self.targets[key] = menu_item.target

    def _new_node_id(self):
        self._node_seq += 1
        return 'n%d' % self._node_seq

    def stop(self):
        BaseReader.stop(self)
        if self._rebuild_id:
            GLib.source_remove(self._rebuild_id)
            self._rebuild_id = 0
        for path, groups in self.groups.items():
            if not groups:
                continue
            try:
                self.menu_interfaces[path].End(
                        dbus.Array(sorted(groups), signature='u'),
                        ignore_reply=True)
            except dbus.exceptions.DBusException:
                pass
        self.groups = {}
