"""Short-lived AT-SPI connections. Only structural routes cross sessions."""
import hashlib
import secrets
import re
import time
from collections import deque

import dbus

from compatibility import require, Refused, matches

ACC = 'org.a11y.atspi.Accessible'
ACTION = 'org.a11y.atspi.Action'
PROPS = 'org.freedesktop.DBus.Properties'
NOTION = 'com.notion.app.desktop.notion'
WORK = 'workbuddyai'
# Only these standard labels may be stored verbatim.
COMMANDS = set(('File|Edit|View|History|Window|Help|About|Tools|Format|Search|'
    'New|Open|Save|Save As|Export|Close|Quit|New Tab|New Window|Reopen Last Closed Tab|'
    'Close Tab|Close Window|Print|Check for Updates|Exit Without Saving Tabs|Exit|'
    'Undo|Redo|Cut|Copy|Copy Link to Current Page|Copy Name of Current Page|Paste|'
    'Select All|Reload|Force Reload|Toggle Developer Tools|Show/Hide Sidebar|Zoom In|'
    'Zoom Out|Actual Size|Reset Zoom|Toggle Full Screen|Documentation|Diagnostics|'
    'Resource Usage|Open Logs Folder|Feedback|Settings|Preferences|Find|Replace|'
    'Zoom|Full Screen|Line Numbers|Minimize|Maximize|Back|Forward|Bring All to Front|'
    'About ExcaliApp|Insert|Options|Go|Bookmarks|Terminal|Run|Selection|Code').split('|'))
ROLES = (8, 33, 35, 45)
CONTROL_ROLES = (7, 11, 37, 43, 44, 62)
ACTION_CONTROL_ROLES = (7, 11, 43, 44, 62)
SURFACE_ROLES = (23, 38, 39, 46, 54, 63, 69, 99)
# Semantic headings are fallback evidence for weakly typed panels, not app IDs
# or per-application command mappings. Real toolbars can expose unknown labels.
COMMAND_GROUPS = {'File', 'Edit', 'View', 'Insert', 'Format', 'Tools', 'Help',
                  'Home', 'Layout', 'Review', 'Design', 'References', 'Clipboard',
                  'Font', 'Paragraph', 'Styles', 'Arrange', 'Draw', 'Data'}
STANDARD_CONTROLS = COMMANDS | {'Bold', 'Italic', 'Underline', 'Strikethrough',
    'Align Left', 'Align Center', 'Align Right', 'Justify', 'Increase Indent',
    'Decrease Indent', 'Bullets', 'Numbering', 'Select', 'Recover', 'Info',
    'New Slide', 'Duplicate', 'Delete', 'Group', 'Ungroup', 'Home'}
TAB_SURFACE_NAME = re.compile(r'^(?:ribbon(?: tabs)?|command tabs|tool tabs|ruban|menüband|cinta de opciones|faixa de opções|リボン|功能区)$', re.I)
# Only application/window chrome containers; never descend through document,
# list, text, form, canvas or web content roles to infer command surfaces.
SURFACE_ANCESTORS = (20, 23, 28, 30, 39, 46, 49, 53, 63, 69, 75, 99)
NAMED_ACTIONS = ('click', 'activate', 'press')
DROPDOWN_ACTIONS = ('expand', 'show menu', 'open menu')


def control_actions(role, actions):
    names = [str(action[0]).lower() for action in actions]
    if role == 11:
        expand = [name for name in names if name in DROPDOWN_ACTIONS]
        if expand:
            return expand
    return [name for name in names if name in NAMED_ACTIONS]

ZOOM_PAIR = {'Zoom In', 'Zoom Out'}
ENABLED, FOCUSED, SELECTED, SHOWING, VISIBLE = 8, 12, 23, 25, 30


MOD = r'(?:Ctrl|Control|Shift|Alt|Primary|Super|Meta)'
KEY = r'(?:F(?:2[0-4]|1[0-9]|[1-9])|Delete|Enter|Return|Tab|Space|Escape|Backspace|Home|End|Left|Right|Up|Down|PageUp|PageDown|[A-Z0-9=+.,/\[\]\\-])'
BINDING = re.compile(rf'(?:(?:{MOD}\+)+{KEY}|F(?:2[0-4]|1[0-9]|[1-9]))', re.I)
DYNAMIC = re.compile(r'recent|document[s]? list|chat|conversation|account|profile|reopen file|previous files|最近|最近使用|récent|zuletzt', re.I)


def binding(raw):
    value = re.sub(rf'<({MOD})>', r'\1+', raw.strip(), flags=re.I)
    if BINDING.fullmatch(value):
        return re.sub(rf'({MOD})\+', r'<\1>', value, flags=re.I)
    return ''


def split_label(raw):
    # egui/AccessKit often appends a list of shortcuts in parentheses.
    # Only remove it if every entry is a recognized binding; preserve
    # literal parenthetical text and unknown platform-specific glyphs.
    match = re.fullmatch(r'(.+?)\s+\(([^()]*)\)', raw.strip())
    if match:
        hints = [binding(part) for part in match[2].split(',')]
        if hints and all(hints):
            return match[1].strip(), hints[0]
    parts = raw.strip().rsplit(None, 1)
    if len(parts) == 2 and binding(parts[1]):
        return parts[0].strip(), binding(parts[1])
    return raw.partition('\t')[0].strip(), ''


def command(label):
    name = re.sub(r'\([A-Za-z]\)$', '', split_label(label)[0]).rstrip('.… ')
    return name if name in COMMANDS else None


def accelerator(label, actions):
    hint = split_label(label)[1]
    if hint:
        return hint
    for action in actions:
        if len(action) > 2:
            hint = binding(str(action[2]).split(';')[-1])
            if hint:
                return hint
    return ''


def safe_label(label):
    return (0 < len(label) <= 80 and label.isprintable()
            and not DYNAMIC.search(label) and not re.search(r'[@\\/:]|\w\.\w|^\d+\s', label))


def fingerprint(label, salt):
    return hashlib.blake2b(label.encode(), salt=bytes.fromhex(salt), digest_size=16).hexdigest()


def _ribbon_tab_key(label):
    if label in COMMAND_GROUPS or label in COMMANDS:
        return label
    return 'tab-' + hashlib.sha256(('tab:' + label).encode()).hexdigest()[:16]


def _is_vanished(exc):
    getter = getattr(exc, 'get_dbus_name', None)
    return callable(getter) and getter() in (
        'org.freedesktop.DBus.Error.UnknownObject',
        'org.freedesktop.DBus.Error.UnknownInterface',
        'org.freedesktop.DBus.Error.UnknownMethod',
        'org.a11y.atspi.Error.ObjectDestroyed',
    )


def _group_suffix(label, name):
    """Separate only the generated duplicate-group suffix, not digits in a name."""
    if label == name:
        return ''
    require(isinstance(label, str) and isinstance(name, str)
            and re.fullmatch(re.escape(name) + r' [0-9]+', label))
    return label[len(name):]


def _group_digest_valid(node):
    return all(isinstance(node.get(key), str) and re.fullmatch('[0-9a-f]{32}', node[key])
               for key in ('salt', 'digest'))


def persistent(nodes):
    """Persist only standard names. Unknown commands and groups must be rehydrated."""
    result = []
    for node in nodes:
        if node.get('separator'):
            result.append({'separator': True})
            continue
        saved = {k:node[k] for k in ('role','route','down','popup','hidden','lazy','accel',
                                      'label','salt','digest','bar','surface','control_action',
                                      'control_disabled','surface_name','unnamed_popup') if k in node}
        if saved.get('surface') == 'ribbon_group':
            valid(node)
            name = saved.get('surface_name')
            if 'digest' in saved or name not in COMMAND_GROUPS | COMMANDS:
                # Keep an existing digest, including after live rehydration.
                # Never serialize a recovered private group name.
                suffix = _group_suffix(saved['label'], name if name is not None else 'Group')
                saved.pop('surface_name', None)
                if 'digest' not in saved:
                    saved['salt'] = secrets.token_hex(16)
                    saved['digest'] = fingerprint(name, saved['salt'])
                saved['label'] = 'Group' + suffix
        elif not saved.get('surface') and not command(saved.get('label','')):
            label = saved.pop('label', None)
            if label:
                saved['salt'] = secrets.token_hex(16)
                saved['digest'] = fingerprint(label, saved['salt'])
        saved['children'] = persistent(node['children'])
        result.append(saved)
    return result


def active_ribbon_tab(menus):
    """Return a privacy-safe key for the currently selected ribbon tab."""
    for node in menus or []:
        if node.get('surface') != 'tabs':
            continue
        selected = [c for c in node.get('children', [])
                    if c.get('role') == 37 and SELECTED in c.get('_state', set())]
        if len(selected) == 1:
            label = selected[0].get('label', '')
            if label and safe_label(label):
                return _ribbon_tab_key(label)
    return None


def valid(node):
    if node.get('surface'):
        require(node['surface'] in ('toolbar', 'zoom', 'strip', 'group', 'toolbar_group',
                                    'ribbon_group', 'tabs')
                and node['role'] in SURFACE_ROLES
                and 'control_action' not in node and 'control_disabled' not in node)
        base = node['label'].rsplit(' ', 1)
        base = base[0] if len(base) == 2 and base[1].isdigit() else node['label']
        if node['surface'] == 'group':
            require('digest' not in node and node.get('surface_name') in COMMAND_GROUPS
                    and base == node['surface_name'] and node['role'] in (39,46,99))
        elif node['surface'] == 'ribbon_group':
            require(node['role'] in (39,46,99))
            name = node.get('surface_name')
            if 'digest' in node:
                require(_group_digest_valid(node))
                if name is None:
                    _group_suffix(node['label'], 'Group')
                else:
                    require(isinstance(name, str) and safe_label(name)
                            and fingerprint(name, node['salt']) == node['digest'])
                    _group_suffix(node['label'], name)
            else:
                require(isinstance(name, str) and safe_label(name))
                _group_suffix(node['label'], name)
        else:
            require('digest' not in node)
            require(base == {'toolbar':'Tools', 'toolbar_group':'Tools',
                             'zoom':'View', 'tabs':'Tabs', 'strip':'Tools'}[node['surface']])
            require('surface_name' not in node)
    elif node.get('control_disabled'):
        require(node['role'] in CONTROL_ROLES and 'control_action' not in node
                and not node['children'])
    elif 'control_action' in node:
        require(node['role'] in CONTROL_ROLES and (node['control_action'] in NAMED_ACTIONS or
                    (node['role'] == 11 and node['control_action'] in DROPDOWN_ACTIONS))
                and not node['children'])
    else:
        require(node['role'] in ROLES)
    if 'digest' in node:
        require(re.fullmatch('[0-9a-f]{32}', node['salt']) and
                re.fullmatch('[0-9a-f]{32}', node['digest']))
    else:
        require(safe_label(node['label']) or command(node['label']))
    for route in [node['route']] + [node[k] for k in ('popup','bar') if k in node]:
        require(isinstance(route, list) and 0 < len(route) <= 32
                and all(type(i) is int and 0 <= i < 800 for i in route))
    require(type(node['down']) is int and 0 <= node['down'] <= 800)


def render(nodes, actions, parents=()):
    if not parents:
        tabs = [n for n in nodes if n.get('surface') == 'tabs']
        if tabs:
            page = active_ribbon_tab(nodes) if len(tabs) == 1 else None
            for node in nodes:
                if node.get('surface') and node['surface'] != 'tabs':
                    node['_tabs'] = tabs[0]
                    node['_page'] = page
    tree = []
    for node in nodes:
        if node.get('separator'):
            tree.append({'separator': True})
            continue
        valid(node)
        chain = parents + (node,)
        if node.get('surface'):
            require(not parents and node['children'])
        if node.get('control_disabled') or 'control_action' in node:
            require(len(parents) == 1 and parents[0].get('surface'))
        elif parents and parents[0].get('surface'):
            raise Refused('Refresh required')
        if not parents and node.get('bar'):
            require(node['route'][:len(node['bar'])] == node['bar'] and
                    len(node['route']) - len(node['bar']) in (1, 4))
        if parents:
            parent = parents[-1]
            require(node['route'][:-1] == parent.get('popup', parent['route']))
        key = 'accessible-' + '-'.join('.'.join(map(str, p['route'])) for p in chain)
        children = render(node['children'], actions, chain)
        if not children:
            require(key not in actions)
            if not node.get('lazy') and not node.get('control_disabled'):
                actions[key] = chain
        state = node.get('_state', set())
        # A closed lazy popup has unknown state. Offer a guarded request
        # only for known labels, never for a disabled or unresolved route.
        deferred = bool(not node.get('control_disabled') and '_state' not in node and chain[0].get('bar')
                        and any(p.get('lazy') or p.get('hidden') for p in chain)
                        and all(p.get('label') and ('_state' not in p or
                                {ENABLED, VISIBLE} <= p['_state']) for p in chain)
                        and (children or key in actions))
        tree.append(dict(deferred=deferred, label=node.get('label') or 'Load menu state…', key=key,
                         enabled=bool(not node.get('control_disabled')
                                      and (children or key in actions) and node.get('label')
                                      and ENABLED in state and VISIBLE in state),
                         accel=binding(node.get('accel','')), children=children,
                         toggleType={7:'checkmark',8:'checkmark',37:'radio',44:'radio',45:'radio',62:'checkmark'}.get(node['role'],''),
                         toggleState=(SELECTED if node['role'] == 37 else 4) in state if state else None))
    return tree


def poll(read, timeout=.35):
    until = time.monotonic() + timeout
    while True:
        try:
            value = read()
            if value:
                return value
        except IndexError:
            pass
        if time.monotonic() >= until:
            raise Refused('Refresh required')
        time.sleep(.015)


class Session:
    def __init__(self, target, guard, keyer, cancelled=lambda: False, on_progress=None):
        self.cancelled = cancelled
        self.on_progress = on_progress
        self.app, pid = target[1:3]
        self.work = self.app.lower().replace(' ', '') == WORK
        self.guard, self.keyer = guard, keyer
        self.end = time.monotonic() + (20 if on_progress else 12)
        self.opened = 0
        self._progress('connecting', 'Connecting to accessibility bus')
        session = dbus.SessionBus(private=True)
        session.set_exit_on_disconnect(False)
        try:
            obj = session.get_object('org.a11y.Bus', '/org/a11y/bus', introspect=False)
            require(dbus.Interface(obj, PROPS).Get('org.a11y.Status', 'IsEnabled', timeout=.5),
                    'Accessibility disabled')
            address = dbus.Interface(obj, 'org.a11y.Bus').GetAddress(timeout=.5)
        finally:
            session.close()
        self.bus = dbus.bus.BusConnection(str(address))
        self.bus.set_exit_on_disconnect(False)
        try:
            self._select_root(pid)
        except Exception:
            self.bus.close()
            raise

    def _progress(self, stage, detail, current=None, total=None):
        cb = getattr(self, 'on_progress', None)
        if cb is None:
            return
        payload = {'stage': stage, 'detail': detail}
        if type(current) is int and type(total) is int and total > 0:
            payload['current'] = max(0, min(current, total))
            payload['total'] = total
        try:
            cb(payload)
        except Exception:
            pass

    def _select_root(self, pid):
        registry = ('org.a11y.atspi.Registry', '/org/a11y/atspi/accessible/root')
        roots = []
        for ref in self.kids(registry):
            try:
                owner = self.call(('org.freedesktop.DBus','/org/freedesktop/DBus'),
                                  'GetConnectionUnixProcessID', ref[0], iface='org.freedesktop.DBus')
                if matches(self.app, pid, int(owner)):
                    roots.append(ref)
            except Refused:
                raise
            except dbus.exceptions.DBusException:
                continue
        require(roots, 'No accessible root')
        require(len(roots) == 1, 'Ambiguous window')
        self.root = roots[0]
        require(self.root[0].startswith(':') and self.role(self.root) == 75,
                'Ambiguous window')

    def call(self, ref, method, *args, iface=ACC):
        require(not getattr(self, 'cancelled', lambda: False)(), 'Cancelled')
        require(time.monotonic() < self.end, 'Timeout')
        obj = self.bus.get_object(*ref, introspect=False)
        return getattr(dbus.Interface(obj, iface), method)(*args, timeout=.5)

    def kids(self, ref):
        memo = getattr(self, '_memo', None)
        if memo is not None and ('kids', ref) in memo:
            return memo[('kids', ref)]
        children = self.call(ref, 'GetChildren')
        require(len(children) <= 800, 'Menu too large')
        result = [(str(a or ref[0]), str(b)) for a,b in children]
        if memo is not None:
            memo[('kids', ref)] = result
        return result

    def role(self, ref):
        memo = getattr(self, '_memo', None)
        if memo is not None and ('role', ref) in memo:
            return memo[('role', ref)]
        value = int(self.call(ref, 'GetRole'))
        if memo is not None:
            memo[('role', ref)] = value
        return value

    def name(self, ref):
        return split_label(self.raw_name(ref))[0]

    def raw_name(self, ref):
        memo = getattr(self, '_memo', None)
        if memo is not None and ('name', ref) in memo:
            return memo[('name', ref)]
        value = str(self.call(ref, 'Get', ACC, 'Name', iface=PROPS))
        if memo is not None:
            memo[('name', ref)] = value
        return value

    def state(self, ref):
        memo = getattr(self, '_memo', None)
        if memo is not None and ('state', ref) in memo:
            return memo[('state', ref)]
        words = self.call(ref, 'GetState')
        value = {i for i in range(len(words)*32) if int(words[i//32]) & (1 << (i%32))}
        if memo is not None:
            memo[('state', ref)] = value
        return value

    def _doc_menubar_probe(self, doc_ref, doc_path):
        """Shallow chrome-only probe inside DOCUMENT_WEB for real role=34 menubars.

        Never yields document bodies, buttons, panels, links or surface nodes.
        """
        pending = deque([(doc_ref, doc_path, 0)])
        seen = 0
        while pending:
            ref, path, depth = pending.popleft()
            if depth >= 3 or seen >= 24:
                continue
            try:
                children = self.kids(ref)
            except Refused as exc:
                if str(exc) == 'Menu too large':
                    continue
                raise
            except dbus.exceptions.DBusException as exc:
                if _is_vanished(exc):
                    continue
                raise
            for i, child in enumerate(children[:8]):
                if child[0] != self.root[0]:
                    continue
                seen += 1
                if seen > 24:
                    return
                try:
                    crole = self.role(child)
                except dbus.exceptions.DBusException as exc:
                    if _is_vanished(exc):
                        continue
                    raise
                cpath = path + [i]
                if crole == 34:
                    yield child, cpath, 34
                elif crole in (23, 39, 46, 85, 99):
                    pending.append((child, cpath, depth + 1))

    def walk(self):
        pending = deque([(self.root, [])])
        seen = set()
        while pending:
            ref, path = pending.popleft()
            if ref in seen or ref[0] != self.root[0]:
                continue
            seen.add(ref)
            require(len(seen) <= 800 and len(path) <= 32, 'Menu too large')
            try:
                role = self.role(ref)
            except dbus.exceptions.DBusException as exc:
                if _is_vanished(exc):
                    # AccessKit/Electron can destroy transient nodes mid-switch.
                    continue
                raise
            yield ref, path, role
            # Menu rows are read separately with dynamic-label filtering.
            # Never enumerate document bodies or infer chrome inside them;
            # only peek shallowly into DOCUMENT_WEB for an explicit role=34 menubar.
            if role == 95:
                yield from self._doc_menubar_probe(ref, path)
            elif role not in (8, 34, 35, 45, 50, 60, 82, 92, 93, 94, 96):
                try:
                    children = self.kids(ref)
                except dbus.exceptions.DBusException as exc:
                    if _is_vanished(exc):
                        continue
                    raise
                pending.extend((c, path+[i]) for i,c in enumerate(children))
                require(len(pending) <= 800, 'Menu too large')

    def key(self, value):
        self.guard()
        require(self.keyer.send(value))

    def action(self, ref, heading=False, requested=None, verify=None):
        try:
            actions = self.call(ref, 'GetActions', iface=ACTION)
        except dbus.exceptions.DBusException:
            return False
        indices = [i for i,a in enumerate(actions) if a[0].lower() in ('click','activate','press')]
        if requested:
            indices = [i for i,a in enumerate(actions) if a[0].lower() == requested]
        elif actions and not actions[0][0] and (self.work or (heading and self.app == NOTION)):
            indices = [0]
        if len(indices) != 1:
            return False
        require({ENABLED, SHOWING, VISIBLE} <= self.state(ref))
        self.guard()
        if verify:
            verify()
            # Verification can issue several bus calls. Re-attest the target.
            self.guard()
        if not heading:
            # A timeout can mean a dialog already owns focus. Do not
            # send cleanup input after dispatching a leaf.
            self.opened = 0
        require(self.call(ref, 'DoAction', dbus.Int32(indices[0]), iface=ACTION))
        return True

    def reveal(self):
        self.key('Alt_L')
        self.opened = int(self.opened) + 1

    def cleanup(self):
        try:
            levels = min(max(0, int(self.opened)), 8)
            self.opened = 0
            for _ in range(levels):
                self.key('Escape')
        finally:
            self.bus.close()

    def at(self, route):
        ref = self.root
        for i in route:
            ref = self.kids(ref)[i]
            require(ref[0] == self.root[0])
        return ref

    def resolve(self, node):
        valid(node)
        ref = self.at(node['route'])
        require(self.role(ref) == node['role'])
        if node.get('surface'):
            return self.surface_ref(node)
        label = self.name(ref)
        if 'digest' in node:
            require(safe_label(label) and fingerprint(label, node['salt']) == node['digest'])
            node['label'] = label
        else:
            require(label == node['label'])
        return ref

    def control(self, selector):
        role, name = selector['role'], selector['name']
        action = selector.get('action', 'click')
        require(role in (43,62) and isinstance(name, str) and safe_label(name)
                and action in ('click','press','activate'))
        parent = selector.get('parent')
        hits = []
        for ref, path, kind in self.walk():
            if kind != role or self.raw_name(ref) != name:
                continue
            if parent:
                ancestor = self.at(path[:-1])
                if (self.role(ancestor) != parent['role'] or
                        self.raw_name(ancestor) != parent['name']):
                    continue
            hits.append((ref,path))
        require(len(hits) == 1)
        ref, path = hits[0]
        require(self.at(path) == ref and self.raw_name(ref) == name and self.role(ref) == role)
        require(self.action(ref, requested=action))

    def rows(self, ref, path, depth=0, restricted=False):
        require(depth < 10)
        rows = []
        down = 0
        try:
            children = self.kids(ref)
        except dbus.exceptions.DBusException as exc:
            if _is_vanished(exc):
                return rows
            raise
        for i,child in enumerate(children):
            require(child[0] == self.root[0])
            try:
                role = self.role(child)
                if role == 50:
                    rows.append({'separator':True})
                    continue
                if role not in ROLES:
                    continue
                raw = self.raw_name(child)
                label = split_label(raw)[0]
                state = self.state(child)
            except dbus.exceptions.DBusException as exc:
                if _is_vanished(exc):
                    continue
                raise
            if ENABLED in state and VISIBLE in state:
                down += 1
            if not command(label) and (restricted or not safe_label(label)):
                continue
            row = dict(label=label, role=role, route=path+[i], down=down, _ref=child, _parent=ref,
                       children=[], _state=state)
            try:
                actions = self.call(child, 'GetActions', iface=ACTION)
            except dbus.exceptions.DBusException:
                actions = []
            row['accel'] = accelerator(raw, actions)
            valid(row)
            if role == 33 or 9 in state or 42 in state:
                row['children'] = self.rows(child, path+[i], depth+1,
                    restricted or command(label) in ('History','Window','Bookmarks'))
                row['lazy'] = not row['children']
            rows.append(row)
        return rows

    def open(self, node):
        ref = self.resolve(node)
        state = self.state(ref)
        require(node['role'] == 33 or 9 in state or 42 in state or
                (self.app == NOTION and node['role'] == 35 and node.get('bar')) or
                (self.work and node.get('bar') and command(node['label']) in ('Edit','Help','Window')))
        require(10 not in state, 'Cancelled')
        require(self.action(ref, True))
        self.opened = int(self.opened) + 1

    def associated(self, popup, heading, label, same_branch):
        # ATSPI_RELATION_POPUP_FOR and CONTROLLED_BY override any label.
        try:
            relations = self.call(popup, 'GetRelationSet')
        except dbus.exceptions.DBusException:
            return False
        owners = {(str(s or popup[0]), str(p)) for kind,refs in relations
                  if kind in (4,15) for s,p in refs}
        if owners:
            return owners == {heading}
        # Some bridges publish only CONTROLLER_FOR on the heading.
        # Explicit conflicting relationships defeat label matching.
        try:
            links = self.call(heading, 'GetRelationSet')
        except dbus.exceptions.DBusException:
            return False
        targets = {(str(s or heading[0]), str(p)) for kind,refs in links
                   if kind == 3 for s,p in refs}
        if targets:
            return targets == {popup}
        # In the current window an unrelated menu can have the same name.
        # Without an explicit relation also require an expanded heading.
        if same_branch and 10 not in self.state(heading):
            return False
        return bool(label) and self.name(popup) == label

    def _no_conflicting_relations(self, popup):
        try:
            relations = self.call(popup, 'GetRelationSet')
        except dbus.exceptions.DBusException:
            return False
        return not any(kind in (4, 15) and refs for kind, refs in relations)

    def _wait_popup(self, node, route, before_popups):
        """Revalidate a popup route, enforcing strict uniqueness on unnamed popups."""
        if node.get('unnamed_popup'):
            if before_popups or tuple(route) in before_popups:
                raise Refused('Ambiguous window')
            heading = self.resolve(node)
            if 10 not in self.state(heading):
                return None
            unnamed = [(r, p) for r, p in self.sibling_popups(node['route'])
                       if tuple(p) not in before_popups and self.role(r) == 33
                       and not self.name(r) and self._no_conflicting_relations(r)]
            require(len(unnamed) <= 1, 'Ambiguous window')
            if unnamed and unnamed[0][1] == route:
                return unnamed[0][0]
            return None
        return self.popup(node, route)

    def popup(self, node, route):
        ref = self.at(route)
        if self.role(ref) == 33 and len(route) == 5 and self.role(self.at(route[:2])) == 34:
            outer = self.at(route[:-3])
            heading = self.resolve(node)
            require(route[0] != node['route'][0] and 10 in self.state(heading)
                    and 1 in self.state(self.at(route[:1]))
                    and SHOWING in self.state(outer)
                    and self.associated(outer, heading, node['label'], False)
                    and self.bar_rows(outer, route[:-3], popup=True) == (ref, route))
            return ref
        if self.role(ref) not in (33,41) or SHOWING not in self.state(ref):
            return None
        heading = self.resolve(node)
        if node.get('unnamed_popup') and self.role(ref) == 33 and not self.name(ref):
            require(10 in self.state(heading) and self._no_conflicting_relations(ref))
            return ref
        require(self.associated(ref, heading, node['label'],
                                route[0] == node['route'][0]))
        return ref

    def live_popup(self, node):
        """Detached Electron frames are allocated in opening order."""
        heading = self.resolve(node)
        if 10 not in self.state(heading):
            return None
        matches = [(ref, path) for ref, path in self.sibling_popups(node['route'])
                   if len(path) == 2 and self.role(ref) == 34
                   and 1 in self.state(self.at(path[:1]))
                   and self.associated(ref, heading, node['label'], False)]
        require(len(matches) <= 1, 'Ambiguous window')
        if matches:
            return self.bar_rows(*matches[0], popup=True)

    def sibling_popups(self, route):
        """Inspect sibling containers along the route, including other popup windows.

        The path to the heading is already known. Never walk other headings,
        documents, lists, text controls or the contents of unowned menus.
        """
        queue = deque()
        seen = set()
        ref = self.root
        for depth, index in enumerate(route):
            seen.add(ref)
            children = self.kids(ref)
            if self.role(ref) not in (33, 34, 41):
                for i, child in enumerate(children):
                    if i != index and child[0] == self.root[0]:
                        queue.append((child, route[:depth]+[i]))
            require(len(queue) <= 800, 'Menu too large')
            ref = children[index]
            require(ref[0] == self.root[0])
        while queue:
            item, path = queue.popleft()
            if item in seen or item == ref:
                continue
            seen.add(item)
            require(len(seen) <= 800 and len(path) <= 32, 'Menu too large')
            try:
                role = self.role(item)
                if role == 34 and path[0] != route[0] and self.name(item):
                    if SHOWING in self.state(item):
                        yield item, path
                elif role in (33,41):
                    if SHOWING in self.state(item):
                        yield item, path
                elif role in (20,23,28,30,39,46,49,69,85,99):
                    for i, child in enumerate(self.kids(item)):
                        if child[0] == self.root[0]:
                            queue.append((child, path+[i]))
                    require(len(queue) <= 800, 'Menu too large')
            except dbus.exceptions.DBusException as exc:
                if _is_vanished(exc):
                    continue
                raise

    def close_level(self, node, depth):
        """Release only a menu opened here. Do not advance on uncertain cleanup."""
        self.opened = max(0, int(self.opened) - 1)
        self.key('Escape')

        def closed():
            try:
                if 'popup' in node:
                    ref = self.at(node['popup'])
                    # Chromium retains the submenu tree with SHOWING set.
                    # Require focus back on the collapsed heading.
                    if (len(node['popup']) == 5 and self.role(ref) == 33
                            and self.role(self.at(node['popup'][:2])) == 34):
                        state = self.state(self.resolve(node))
                        return (10 not in state and FOCUSED in state and
                                1 in self.state(self.at(node['route'][:1])))
                    return self.role(ref) not in (33,39,41) or SHOWING not in self.state(ref)
                heading = self.resolve(node)
                return 10 not in self.state(heading) and not any(
                    SHOWING in self.state(child) for child in self.kids(heading)
                    if child[0] == self.root[0] and self.role(child) in ROLES)
            except IndexError:
                return True

        poll(closed, timeout=2.5 if 'popup' in node else .35)
        self.opened = max(0, int(depth))
        if node.get('hidden') and 'popup' in node:
            try:
                bar = self.at(node['bar'])
                if self.role(bar) == 34 and SHOWING in self.state(bar):
                    self.opened = max(self.opened, 1)
                elif depth == 0:
                    self.opened = 0
            except IndexError:
                pass

    def ensure_bar(self, node):
        """Escape may also hide the menubar. Only reveal when absent."""
        require(self.app == NOTION and node.get('bar'))
        def visible():
            ref = self.at(node['bar'])
            return self.role(ref) == 34 and SHOWING in self.state(ref)
        try:
            if visible():
                return
        except IndexError:
            pass
        self.reveal()
        poll(visible, timeout=1.0)

    def expand(self, node, depth=0):
        require(depth < 8, 'Menu too large')
        before_popups = {tuple(path) for _, path in self.sibling_popups(node['route'])}
        self.open(node)

        def locate():
            ref = self.resolve(node)
            if self.kids(ref):
                return ref, node['route'], False
            siblings = list(self.sibling_popups(node['route']))
            candidates = [(r,path) for r,path in siblings
                          if self.associated(r, ref, node['label'],
                                             path[0] == node['route'][0])]
            require(len(candidates) <= 1, 'Ambiguous window')
            if candidates:
                item, path = candidates[0]
                if self.role(item) == 34:
                    require(len(path) == 2)
                    if 10 not in self.state(ref) or 1 not in self.state(self.at(path[:1])):
                        return None
                    found = self.bar_rows(item, path, popup=True)
                    return (found[0], found[1], False) if found else None
                return item, path, False
            # Some web/Electron menubars (e.g. WorkBuddy) spawn a single unnamed
            # role=33 sibling popup without AT-SPI relations. Accept only when
            # the heading is expanded, no popups existed before open, and exactly
            # one unnamed conflict-free popup newly appeared.
            if not before_popups and 10 in self.state(ref):
                unnamed = [(r, path) for r, path in siblings
                           if tuple(path) not in before_popups and self.role(r) == 33
                           and not self.name(r) and self._no_conflicting_relations(r)]
                require(len(unnamed) <= 1, 'Ambiguous window')
                if unnamed:
                    item, path = unnamed[0]
                    return item, path, True
            return None

        # Detached Chromium popups can publish their frame well before
        # their rows. Retry read-only evidence, never the opening action.
        def populated():
            result = locate()
            return result if result and self.kids(result[0]) else None
        parent, route, is_unnamed = poll(populated, timeout=1.25 if self.app == NOTION else .35)
        if route != node['route']:
            node['popup'] = route
            if is_unnamed:
                node['unnamed_popup'] = True
        node['lazy'] = True
        node['children'] = self.rows(parent, route, depth+1,
                                     command(node['label']) in ('History','Window','Bookmarks'))
        # A history/window popup may contain only excluded dynamic rows.
        # Omit it without discarding other validated headings.
        self.expand_nested(node, depth+1)
        self.close_level(node, depth)

    def expand_nested(self, node, depth):
        for child in node['children']:
            if child.get('lazy') and ENABLED in child['_state'] and SHOWING in child['_state']:
                self.expand(child, depth)
            elif child.get('children'):
                self.expand_nested(child, depth+1)

    def _is_ribbon_group_panel(self, panel_ref):
        """True if a panel contains >=2 named child groups holding controls."""
        groups = 0
        for child in self.kids(panel_ref):
            if child[0] != self.root[0] or self.role(child) not in (39, 46, 99):
                continue
            cname = self.name(child)
            if not cname or not safe_label(cname):
                continue
            has_ctrl = any(
                gc[0] == self.root[0] and self.role(gc) in ACTION_CONTROL_ROLES
                for gc in self.kids(child)
            )
            if has_ctrl:
                groups += 1
                if groups >= 2:
                    return True
        return False

    def _ribbon_tabs_explicit(self, tabs_ref, tabs_route):
        """True when a role=38 tab list is structurally a ribbon/command strip."""
        children = self.kids(tabs_ref)
        tabs = [self.name(c) for c in children if c[0] == self.root[0]
                and self.role(c) == 37]
        if len(tabs) < 2 or len(set(tabs)) != len(tabs):
            return False, False
        if TAB_SURFACE_NAME.fullmatch(self.name(tabs_ref)):
            return True, True
        parent = self.at(tabs_route[:-1])
        siblings = [c for c in self.kids(parent) if c[0] == self.root[0] and c != tabs_ref]
        # Generic tab lists plus grouped controls can also be document/browser
        # tabs. Without explicit ribbon semantics, expose only conventional
        # command tabs; do not infer arbitrary private labels from shape alone.
        grouped = any(self.role(c) in (39, 46, 99) and self._is_ribbon_group_panel(c)
                      for c in siblings)
        toolbar = any(self.role(c) == 63 for c in siblings)
        return ((toolbar or grouped) and all(n in COMMAND_GROUPS for n in tabs)), False

    def _in_ribbon_page(self, route):
        """True if route points to a named group inside a verified ribbon's page panel."""
        if len(route) < 3:
            return False
        # At most two additional named command-group wrappers, with the
        # same chrome and owner proof required at every ancestor.
        for depth in range(min(3, len(route) - 2)):
            prefix = route[:len(route) - depth]
            if self._ribbon_parent(prefix):
                return True
            ancestor = self.at(prefix[:-1])
            if self.role(ancestor) not in (39, 46, 99) or not safe_label(self.name(ancestor)):
                break
        return False

    def _ribbon_parent(self, route):
        page = self.at(route[:-1])
        if self.role(page) not in (39, 46, 99):
            return False
        ribbon_parent = self.at(route[:-2])
        for child in self.kids(ribbon_parent):
            if child[0] != self.root[0] or self.role(child) != 38:
                continue
            # Unknown group/control labels require positive ribbon semantics,
            # not just a nearby generic tab list. Conventional group discovery
            # remains available for weakly typed panels.
            if not TAB_SURFACE_NAME.fullmatch(self.name(child)):
                continue
            tabs = [self.name(t) for t in self.kids(child)
                    if t[0] == self.root[0] and self.role(t) == 37]
            if len(tabs) >= 2 and len(set(tabs)) == len(tabs):
                return True
        return False

    def live_ribbon_tab(self, menus):
        """Read the currently selected tab key directly from live AT-SPI state."""
        for node in menus or []:
            if node.get('surface') != 'tabs':
                continue
            ref = self.surface_ref(node)
            selected = []
            for child in self.kids(ref):
                if child[0] != self.root[0] or self.role(child) != 37:
                    continue
                if SELECTED in self.state(child):
                    label = self.name(child)
                    if label and safe_label(label):
                        selected.append(label)
            if len(selected) == 1:
                return _ribbon_tab_key(selected[0])
        return None

    def surface_ref(self, node):
        """Recheck chrome ancestry and structural evidence before every action."""
        ref = self.root
        ancestors = []
        for index in node['route']:
            role = self.role(ref)
            require(role in SURFACE_ANCESTORS)
            # Frames have arbitrary document titles; never use those as
            # semantic group names. Refuse dynamic content containers.
            if role not in (23,69,75):
                require(not DYNAMIC.search(self.name(ref)))
            ancestors.append(role)
            ref = self.kids(ref)[index]
            require(ref[0] == self.root[0])
        require(self.role(ref) == node['role'] and {SHOWING, VISIBLE} <= self.state(ref))
        kind = node['surface']
        require(not DYNAMIC.search(self.name(ref)))
        if kind == 'toolbar':
            require(node['role'] == 63)
        elif kind == 'toolbar_group':
            require(node['role'] in (39,46,99) and 63 in ancestors)
        elif kind == 'ribbon_group':
            name = self.name(ref)
            require(node['role'] in (39,46,99) and safe_label(name)
                    and self._in_ribbon_page(node['route']))
            if 'digest' in node:
                require(_group_digest_valid(node)
                        and fingerprint(name, node['salt']) == node['digest'])
                previous = node.get('surface_name')
                require(previous is None or previous == name)
                suffix = _group_suffix(node['label'], previous if previous is not None else 'Group')
                node['surface_name'] = name
                node['label'] = name + suffix
            else:
                require(name == node['surface_name'])
        elif kind == 'tabs':
            require(node['role'] == 38)
            # A page-tab list alone might be a browser's private open tabs.
            # Require explicit ribbon semantics, a sibling grouped command panel,
            # or standard command headings together with a sibling toolbar.
            ok, _ = self._ribbon_tabs_explicit(ref, node['route'])
            require(ok)
        elif kind == 'group':
            require(node['role'] in (39,46,99)
                    and self.name(ref) == node['surface_name']
                    and node['surface_name'] in COMMAND_GROUPS)
            # Generic panels are weak evidence: require multiple unique
            # standard commands before treating one as a command group.
            names = [self.name(c) for c in self.kids(ref) if c[0] == self.root[0]
                     and self.role(c) in (7,43,44,62)]
            require(len({n for n in names if n in STANDARD_CONTROLS
                         and names.count(n) == 1}) >= 2)
        elif kind == 'strip':
            # Weakly typed application chrome: require a shallow anonymous
            # panel, dense visible controls and distinct familiar commands.
            # Generic content and unknown labels are never exposed here.
            require(node['role'] == 39 and len(node['route']) <= 3 and not self.name(ref))
            children = self.kids(ref)
            require(4 <= len(children) <= 96)
            controls = [c for c in children if c[0] == self.root[0]
                        and self.role(c) in (43, 62)
                        and {SHOWING, VISIBLE} <= self.state(c)]
            require(len(controls) * 4 >= len(children) * 3)
            names = [self.name(c) for c in controls]
            require(len({n for n in names if n in STANDARD_CONTROLS
                         and names.count(n) == 1}) >= 4)
        elif kind == 'zoom':
            names = [self.name(child) for child in self.kids(ref)
                     if child[0] == self.root[0] and self.role(child) in (43,62)]
            require(all(names.count(name) == 1 for name in ZOOM_PAIR))
        else:
            raise Refused('Refresh required')
        return ref

    def allowed_control(self, group, role, label, explicit_ribbon=False):
        if not safe_label(label):
            return False
        kind = group['surface']
        if kind == 'tabs':
            if role != 37:
                return False
            if explicit_ribbon or group.get('_explicit_ribbon'):
                return True
            return label in COMMAND_GROUPS
        if role not in ACTION_CONTROL_ROLES:
            return False
        if kind == 'zoom':
            return label in ZOOM_PAIR
        if kind == 'strip':
            return role in (43, 62) and label in STANDARD_CONTROLS | COMMAND_GROUPS
        if kind == 'group':
            return role in (7, 43, 44, 62) and label in STANDARD_CONTROLS
        if kind == 'ribbon_group':
            return True
        return True

    def learn_surfaces(self, snapshot):
        """Discover verified visible controls; never click through tabs at setup."""
        result = []
        counts = {}
        self._memo = {}
        surface_nodes = [(ref, route, role) for ref, route, role in snapshot
                         if route and role in SURFACE_ROLES]
        total_surfaces = len(surface_nodes)
        try:
            for idx, (ref, route, role) in enumerate(surface_nodes, 1):
                if total_surfaces:
                    self._progress('surfaces', f'Inspecting control group {idx} of {total_surfaces}',
                                   idx - 1, total_surfaces)
                try:
                    name = self.name(ref)
                except dbus.exceptions.DBusException as exc:
                    if _is_vanished(exc):
                        continue
                    raise
                if role == 63:
                    candidates = [('toolbar', 'Tools')]
                elif role == 38:
                    candidates = [('tabs', 'Tabs')]
                else:
                    candidates = []
                    if role in (39,46,99):
                        # A group nested in a toolbar or verified ribbon page has
                        # stronger structural evidence than a generic named panel.
                        candidates.append(('toolbar_group', 'Tools'))
                        if name and safe_label(name):
                            candidates.append(('ribbon_group', name))
                        if name in COMMAND_GROUPS:
                            candidates.append(('group', name))
                    candidates.append(('zoom', 'View'))
                    if role == 39 and len(route) <= 3 and not name:
                        candidates.append(('strip', 'Tools'))
                for kind, base in candidates:
                    group = dict(surface=kind, role=role, route=route, down=0, _ref=ref,
                                 label=base, children=[], _state={ENABLED, SHOWING, VISIBLE})
                    if kind in ('group', 'ribbon_group'):
                        group['surface_name'] = name
                    try:
                        self.surface_ref(group)
                    except (IndexError, Refused) as exc:
                        if isinstance(exc, Refused) and str(exc) != 'Refresh required':
                            raise
                        continue
                    try:
                        if kind == 'tabs':
                            _, explicit = self._ribbon_tabs_explicit(ref, route)
                            group['_explicit_ribbon'] = explicit
                        kids = self.kids(ref)
                    except dbus.exceptions.DBusException as exc:
                        if _is_vanished(exc):
                            continue
                        raise
                    rows = []
                    for i, child in enumerate(kids):
                        if child[0] != self.root[0]:
                            continue
                        try:
                            child_role = self.role(child)
                            if child_role not in CONTROL_ROLES:
                                continue
                            state = self.state(child)
                            if not {SHOWING, VISIBLE} <= state:
                                continue
                            raw = self.raw_name(child)
                        except dbus.exceptions.DBusException as exc:
                            if _is_vanished(exc):
                                continue
                            raise
                        label = split_label(raw)[0]
                        if not self.allowed_control(group, child_role, label):
                            continue
                        if ENABLED not in state:
                            if kind in ('ribbon_group', 'group', 'toolbar', 'toolbar_group'):
                                rows.append(dict(role=child_role, _ref=child, route=route+[i], down=0,
                                                 label=label, control_disabled=True,
                                                 accel=accelerator(raw, []), children=[],
                                                 _state=state))
                            continue
                        try:
                            actions = self.call(child, 'GetActions', iface=ACTION)
                        except dbus.exceptions.DBusException:
                            continue
                        names = control_actions(child_role, actions)
                        if len(names) != 1:
                            # Never invent a click for a control with no advertised action.
                            continue
                        rows.append(dict(role=child_role, _ref=child, route=route+[i], down=0, label=label,
                                         control_action=names[0], accel=accelerator(raw, actions),
                                         children=[], _state=state))
                    group.pop('_explicit_ribbon', None)
                    group['children'] = [row for row in rows
                                         if sum(r['label'] == row['label'] for r in rows) == 1]
                    if kind == 'zoom' and {r['label'] for r in group['children']} != ZOOM_PAIR:
                        continue
                    if not group['children']:
                        continue
                    counts[base] = counts.get(base, 0) + 1
                    group['label'] = base if counts[base] == 1 else f"{base} {counts[base]}"
                    result.append(group)
                    break
        finally:
            self._memo = None
        require(result, 'No menubar')
        return result

    def bar_rows(self, ref, path, popup=False):
        """Electron can wrap its headings in panels and an anonymous menu."""
        require(self.role(ref) == 34)
        label = self.name(ref) if popup else ''
        for role in (39, 39, 33):
            children = self.kids(ref)
            if popup and not children:
                return None
            if not popup and self.role(ref) == 34:
                if len(children) != 1:
                    return ref, path
                require(children[0][0] == self.root[0])
                if self.role(children[0]) != 39:
                    return ref, path
            require(len(children) <= 16 and all(c[0] == self.root[0] for c in children))
            shown = [(i,c) for i,c in enumerate(children) if SHOWING in self.state(c)]
            if popup and not shown:
                return None
            require(len(shown) == 1)
            index, ref = shown[0]
            require(self.role(ref) == role and self.name(ref) == (label if role == 33 else ""))
            path = path + [index]
        return ref, path

    def check_bar(self, node):
        path = node['bar']
        _, parent = self.bar_rows(self.at(path), path)
        require(node['route'][:-1] == parent)

    def learn(self):
        self._progress('scanning', 'Scanning application window')
        snapshot = list(self.walk())
        bars = [(r,p) for r,p,k in snapshot if k == 34]
        require(not any(k in (33,41) and SHOWING in self.state(r)
                        and all(p[:len(path)] != path for _,path in bars)
                        for r,p,k in snapshot), 'Cancelled')
        # Electron can keep an invisible bar in the tree after Escape.
        # Never toggle an ambiguous bar or dispatch Alt to another app.
        hidden = self.app == NOTION and (not bars or
            (len(bars) == 1 and SHOWING not in self.state(bars[0][0])))
        if hidden:
            self._progress('revealing', 'Revealing application menu bar')
            self.reveal()
            def revealed():
                found = [(r,p) for r,p,k in self.walk() if k == 34]
                require(len(found) <= 1, 'No menubar')
                return found if found and SHOWING in self.state(found[0][0]) else None

            bars = poll(revealed, timeout=1.0)
        if not bars:
            return self.learn_surfaces(snapshot)
        require(len(bars) == 1, 'No menubar')
        result = []
        headings = [n for n in self.rows(*self.bar_rows(*bars[0])) if not n.get('separator')]
        total = len(headings)
        for idx, node in enumerate(headings, 1):
            self._progress('inspecting', f'Reading menu {idx} of {total}', idx - 1, total)
            node.update(hidden=hidden, bar=bars[0][1])
            if 10 in node['_state']:
                raise Refused('Cancelled')
            if not node['children']:
                if self.work and command(node['label']) == 'About':
                    continue
                proven = ((self.app == NOTION and command(node['label']) in
                           ('File','Edit','View','History','Window','Help')) or
                          (self.work and command(node['label']) in ('Edit','Window','Help')))
                if not (proven or node.get('lazy')) or ENABLED not in node['_state']:
                    continue
                if hidden:
                    self.ensure_bar(node)
                self.expand(node)
            else:
                self.expand_nested(node, 1)
            if any(not c.get('separator') for c in node['children']):
                result.append(node)
        require(result, 'No menubar')
        self._progress('validating', 'Validating discovered menu')
        return result

    def refresh(self, menus, reveal=False):
        """Read only known routes. Never auto-open menus during focus."""
        def visit(node):
            if node.get('separator'):
                return
            try:
                ref = self.resolve(node)
                node['_ref'] = ref
                node['_state'] = self.state(ref)
                if node.get('lazy'):
                    if not reveal or ENABLED not in node['_state']:
                        return
                    before_popups = ({tuple(p) for _, p in self.sibling_popups(node['route'])}
                                     if node.get('unnamed_popup') else set())
                    self.open(node)
                    if 'popup' in node:
                        poll(lambda: self._wait_popup(node, node['popup'], before_popups))
                    else:
                        poll(lambda: self.kids(ref))
                for child in node['children']:
                    visit(child)
                if node.get('lazy'):
                    self.close_level(node, 0 if node.get('bar') else 1)
            except (IndexError, Refused) as exc:
                if reveal or str(exc) == 'Cancelled':
                    raise
                node['_state'] = set()

        for node in menus:
            if node.get('surface'):
                try:
                    surf_ref = self.surface_ref(node)
                    node['_ref'] = surf_ref
                    explicit = False
                    if node['surface'] == 'tabs':
                        _, explicit = self._ribbon_tabs_explicit(surf_ref, node['route'])
                    node['_state'] = {ENABLED, SHOWING, VISIBLE}
                    for child in node['children']:
                        require(child['route'][:-1] == node['route'] and (
                            'control_action' in child or child.get('control_disabled')))
                        visit(child)
                        if child.get('label') and not self.allowed_control(
                                node, child['role'], child['label'], explicit_ribbon=explicit):
                            child['_state'] = set()
                        elif child.get('control_disabled') and {ENABLED, SHOWING, VISIBLE} <= child.get('_state', set()):
                            # A cached read-only row may now have an action.
                            # Re-resolve the exact child and inspect its live action
                            # metadata; never fabricate an action or use a stale hint.
                            item = self.resolve(child)
                            require(item in self.kids(surf_ref))
                            if {ENABLED, SHOWING, VISIBLE} <= self.state(item):
                                try:
                                    actions = self.call(item, 'GetActions', iface=ACTION)
                                except dbus.exceptions.DBusException as exc:
                                    if not _is_vanished(exc):
                                        raise
                                    child['_state'] = set()
                                    continue
                                names = control_actions(child['role'], actions)
                                if len(names) == 1:
                                    child['control_action'] = names[0]
                                    child['accel'] = accelerator(self.raw_name(item), actions)
                                    child.pop('control_disabled')
                except (IndexError, Refused) as exc:
                    if reveal or (isinstance(exc, Refused) and str(exc) != 'Refresh required'):
                        raise
                    node['_state'] = set()
                    for child in node['children']:
                        child['_state'] = set()
                continue
            if not node.get('bar'):
                # Pre-upgrade records did not bind routes to a menu bar.
                raise Refused('Refresh required')
            if node.get('hidden'):
                if not reveal:
                    continue
                self.ensure_bar(node)
            self.check_bar(node)
            visit(node)
        return menus

    def activate(self, chain):
        # Rebind only this invocation, not the persistent structural cache.
        require(len(chain) >= 2)
        chain = [dict(item) for item in chain]
        head, leaf = chain[0], chain[-1]
        if head.get('surface'):
            valid(head)
            require(len(chain) == 2 and leaf['route'][:-1] == head['route']
                    and 'control_action' in leaf and not leaf.get('control_disabled'))
            parent = self.surface_ref(head)
            if head['surface'] == 'ribbon_group' or '_tabs' in head:
                require(head.get('_page') and head.get('_tabs'))
                require(self.live_ribbon_tab([head['_tabs']]) == head['_page'])
                # A page switch can reuse the exact same group and row paths.
                # Check every recorded sibling, including labels and roles.
                for sibling in head['children']:
                    require(sibling['route'][:-1] == head['route'])
                    self.resolve(sibling)
            explicit = False
            if head['surface'] == 'tabs':
                _, explicit = self._ribbon_tabs_explicit(parent, head['route'])
            ref = self.resolve(leaf)
            require(ref in self.kids(parent) and {ENABLED, SHOWING, VISIBLE} <= self.state(ref))
            require(self.allowed_control(head, leaf['role'], leaf['label'],
                                         explicit_ribbon=explicit))
            if head['surface'] == 'tabs' and SELECTED in self.state(ref):
                # An already-selected tab is not a second command dispatch.
                return
            def verify():
                if leaf['role'] == 11:
                    require(10 not in self.state(ref), 'Cancelled')
                require(self.resolve(leaf) == ref and {ENABLED, SHOWING, VISIBLE} <= self.state(ref))
                if '_tabs' in head:
                    require(self.live_ribbon_tab([head['_tabs']]) == head['_page'])
            require(self.action(ref, requested=leaf['control_action'], verify=verify))
            return
        require('control_action' not in leaf)
        wrapped = bool(head.get('bar') and len(head['route']) == len(head['bar']) + 4)
        if head.get('hidden'):
            self.ensure_bar(head)
        if 'bar' in head:
            self.check_bar(head)
        for level,parent in enumerate(chain[:-1]):
            ref = self.resolve(parent)
            live = self.state(ref)
            require(ENABLED in live and ('bar' not in head or VISIBLE in live))
            lazy = parent.get('lazy') or ('bar' not in head and (self.work or self.app == NOTION))
            if not lazy:
                child = chain[level + 1]
                lazy = SHOWING not in self.state(self.resolve(child))
            if lazy:
                before_popups = ({tuple(p) for _, p in self.sibling_popups(parent['route'])}
                                 if parent.get('unnamed_popup') else set())
                self.open(parent)
                if wrapped and 'popup' in parent and len(parent['popup']) == 5:
                    child = chain[level+1]
                    old = parent['popup']
                    require(child['route'][:-1] == old)
                    _, path = poll(lambda: self.live_popup(parent), timeout=1.25)
                    require(path[1:] == old[1:])
                    parent['popup'] = path
                    # Descendants within this same frame must follow the
                    # validated new prefix. Independent popup routes are
                    # still checked by their own subsequent open.
                    for descendant in chain[level+1:]:
                        for field in ('route', 'popup'):
                            route = descendant.get(field)
                            if route and route[:len(old)] == old:
                                descendant[field] = path + route[len(old):]
                elif 'popup' in parent:
                    poll(lambda: self._wait_popup(parent, parent['popup'], before_popups))
        def ready():
            item = self.resolve(leaf)
            return item if SHOWING in self.state(item) else None

        ref = poll(ready)
        state = self.state(ref)
        require({ENABLED, SHOWING, VISIBLE} <= state)
        # Electron can accept Ctrl-minus without delivering a menu event.
        # Zoom Out uses the same verified selection path as Zoom In.
        accel = '<Ctrl>0' if command(leaf['label']) == 'Actual Size' else None
        if self.app == NOTION and accel and command(head['label']) == 'View' and self.opened:
            if wrapped and 'popup' in head:
                self.close_level(head, 0)
                if self.opened:
                    self.opened = 0
                    self.key('Escape')
            else:
                self.opened = 0
                self.key('Escape')
            self.key(accel)
            return
        if self.app != NOTION and self.action(ref):
            return
        require(self.opened and 0 < leaf['down'] <= 50)
        count = leaf['down']
        if not ({SELECTED, FOCUSED} & state):
            while count:
                batch = min(8, count)
                if batch == 1:
                    self.key('Down')
                else:
                    require(self.keyer.down(batch, self.guard))
                count -= batch

        def selected():
            current = self.resolve(leaf)
            require(current == ref)
            live = self.state(current)
            return {SELECTED, FOCUSED} & live and {ENABLED, SHOWING, VISIBLE} <= live

        poll(selected)
        self.opened = 0
        self.key('Return')
