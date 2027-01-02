#!/usr/bin/env python3
"""
shortcuts.py - shortcut menus for applications that export nothing.

Each mapping file describes one application's menu bar. A leaf item
carries a GTK action to activate on the application's action bus
(optionally with an integer target), a validated AccessKit control
selector ('accesskit'), or a plain GTK accelerator string typed into
the focused window on click (see keyer.py; once a GTK action call is
attempted it is never repeated with a keystroke). Items with none of
these are disabled placeholders. The 293
built-in mappings ship bundled in shortcuts/apps.zip; loose *.json
files dropped in shortcuts/apps (or the user directory
~/.config/noctalia/global-menu/shortcuts/apps) override the bundled
entry with the same name outright.
"""

import json
import os
import zipfile


class ShortcutStore(object):

    def __init__(self, builtin_dir, user_dir=None, log=None):
        self.builtin_dir = builtin_dir
        self.user_dir = user_dir
        self._log = log or (lambda msg: None)
        self.mappings = {}           # app -> mapping dict
        self.warnings = []
        self.reload()

    def reload(self):
        self.mappings = {}
        self.warnings = []
        # the bundled archive loads first; a loose file with the same
        # name (shipped apps/ dir or the user directory) replaces it
        if self.builtin_dir:
            bundle = self.builtin_dir.rstrip('/') + '.zip'
            if os.path.isfile(bundle):
                self._load_bundle(bundle)
        files = {}
        if self.builtin_dir and os.path.isdir(self.builtin_dir):
            for name in sorted(os.listdir(self.builtin_dir)):
                if name.endswith('.json'):
                    files[name] = os.path.join(self.builtin_dir, name)
        if self.user_dir and os.path.isdir(self.user_dir):
            for name in sorted(os.listdir(self.user_dir)):
                if name.endswith('.json'):
                    files[name] = os.path.join(self.user_dir, name)
        for name, path in files.items():
            mapping = self._load(name, path)
            if mapping is not None:
                self.mappings[mapping.get('app', name[:-5])] = mapping

    def _load_bundle(self, bundle):
        """Load mapping JSONs straight out of apps.zip - no extraction."""
        try:
            with zipfile.ZipFile(bundle) as archive:
                for info in archive.infolist():
                    name = os.path.basename(info.filename)
                    if info.is_dir() or not name.endswith('.json'):
                        continue
                    try:
                        data = json.loads(
                                archive.read(info).decode('utf-8'))
                    except (ValueError, UnicodeDecodeError) as exc:
                        self.warnings.append('%s: %s' % (name, exc))
                        continue
                    if isinstance(data, dict) and 'menus' in data:
                        self.mappings[data.get('app', name[:-5])] = data
                    else:
                        self.warnings.append(
                                '%s: not a mapping file' % name)
        except (OSError, zipfile.BadZipFile) as exc:
            self.warnings.append('%s: %s' %
                                 (os.path.basename(bundle), exc))

    def _load(self, name, path):
        try:
            with open(path, encoding='utf-8') as handle:
                data = json.load(handle)
        except (OSError, ValueError) as exc:
            self.warnings.append('%s: %s' % (name, exc))
            return None
        if not isinstance(data, dict) or 'menus' not in data:
            self.warnings.append('%s: not a mapping file' % name)
            return None
        return data

    def match(self, identifiers):
        """identifiers: lowercase-able strings describing the focused app."""
        wanted = {str(i).lower() for i in identifiers if i}
        if not wanted:
            return None
        for app, mapping in self.mappings.items():
            ids = {str(i).lower() for i in mapping.get('identifiers', [])}
            if ids & wanted:
                return mapping
        return None

    # --------------------------------------------------------------- tree

    @staticmethod
    def build_tree(mapping):
        """Returns (tree, actions) in the bridge tree format.

        actions maps the full path key to either {'accesskit': selector}
        for validated AccessKit controls or a dict with 'accel' (GTK
        accelerator to type when no action is set), 'action' (GTK action
        name), and 'target' (integer or None). Items with none of these
        are disabled placeholders.
        """
        tree = []
        actions = {}
        used = set()
        for menu in mapping.get('menus', []):
            label = str(menu.get('label', '')).strip()
            if not label:
                continue
            node = {
                'label': label,
                'key': label,
                'enabled': True,
                'toggleType': '',
                'toggleState': False,
            }
            children, menu_actions = _items_to_children(
                    menu.get('items', []), [label], actions, used)
            if children:
                node['children'] = children
                tree.append(node)
            actions.update(menu_actions)
        return tree, actions


def _valid_accesskit_selector(selector):
    """Return True iff selector matches accessible.Session.control() requirements."""
    if not isinstance(selector, dict):
        return False
    role = selector.get('role')
    name = selector.get('name')
    action = selector.get('action', 'click')
    if (type(role) is not int or role not in (43, 62)
            or not isinstance(name, str) or not name.strip()
            or len(name) > 120 or any(ord(c) < 32 or ord(c) == 127 for c in name)
            or not isinstance(action, str)
            or action not in ('click', 'press', 'activate')):
        return False
    if 'parent' in selector and selector['parent'] is not None:
        parent = selector['parent']
        if (not isinstance(parent, dict)
                or type(parent.get('role')) is not int
                or not isinstance(parent.get('name'), str)
                or not parent['name'].strip()):
            return False
    return True


def _claim_key(key, used, actions):
    """Two sibling rows may share a label; each must keep its own command.

    A duplicated key would let the later item's accelerator or action
    overwrite the earlier one in `actions`, so clicking the first row would
    run the second row's command. Disambiguate with a numbered suffix.
    """
    base, n = key, 2
    while key in used or key in actions:
        key = '%s  #%d' % (base, n)
        n += 1
    used.add(key)
    return key


def _items_to_children(items, path, actions=None, used=None):
    children = []
    actions = {} if actions is None else actions
    used = set() if used is None else used
    for item in items or []:
        if not isinstance(item, dict):
            continue
        if item.get('separator'):
            if children and not children[-1].get('separator'):
                children.append({'separator': True})
            continue
        label = str(item.get('label', '')).strip()
        if not label:
            continue
        submenu = item.get('items')
        if isinstance(submenu, list) and submenu:
            node = {
                'label': label,
                'key': _claim_key(LABEL_KEY_SEP.join(path + [label]), used, actions),
                'enabled': True,
                'toggleType': '',
                'toggleState': False,
            }
            sub_children, sub_actions = _items_to_children(
                    submenu, path + [label], actions, used)
            node['children'] = sub_children
            node['enabled'] = any(
                    c.get('enabled') for c in sub_children
                    if not c.get('separator')) or True
            children.append(node)
            actions.update(sub_actions)
            continue
        accel = str(item.get('shortcut', '') or '').strip()
        action = str(item.get('action', '') or '').strip()
        raw_selector = item.get('accesskit')
        selector = raw_selector if _valid_accesskit_selector(raw_selector) else None
        target = item.get('target')
        if 'target' in item and (isinstance(target, bool)
                                 or not isinstance(target, int)):
            # upstream requires an integer target; a bad one invalidates
            # the item entirely
            continue
        key = _claim_key(LABEL_KEY_SEP.join(path + [label]), used, actions)
        node = {
            'label': label,
            'key': key,
            'enabled': bool(accel or action or selector),
            'toggleType': '',
            'toggleState': False,
        }
        if accel:
            node['accel'] = accel
        if selector is not None:
            actions[key] = {'accesskit': selector}
        elif action or accel:
            actions[key] = {'accel': accel,
                            'action': action,
                            'target': target}
        children.append(node)
    # trim trailing separator
    while children and children[-1].get('separator'):
        children.pop()
    return children, actions


LABEL_KEY_SEP = u'\u0020\u0020\u00bb\u0020\u0020'
