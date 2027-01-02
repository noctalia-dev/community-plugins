"""Pure, read-only HUD index. No D-Bus calls or UI-thread tree walking."""
from bisect import insort
from dataclasses import dataclass
from types import MappingProxyType
from unicodedata import normalize

SEP = ' › '
LIMIT = 80
POWER = frozenset(('Session  »  Suspend', 'Session  »  Restart', 'Session  »  Shut Down'))


@dataclass(frozen=True)
class Node:
    label: str
    key: str
    accel: str
    checked: bool
    deferred: bool
    children: tuple


def freeze(tree, source):
    nodes = []
    for node in tree:
        if (not isinstance(node, dict) or node.get('separator') is True or
                (node.get('enabled') is False and node.get('deferred') is not True)):
            continue
        if source == 'fallback' and node.get('key') in POWER:
            continue
        children = node.get('children')
        # Do not turn a submenu containing only disabled items into an action.
        if isinstance(children, list) and children:
            children = freeze(children, source)
            if not children:
                continue
        else:
            children = ()
        label = str(node.get('label') or '').strip()
        if not label and not children:
            continue
        nodes.append(Node(label, str(node.get('key') or node.get('label') or ''),
                          str(node.get('accelLabel') or ''),
                          node.get('toggleState') is True and bool(node.get('toggleType')),
                          node.get('deferred') is True, children))
    return tuple(nodes)


def search_text(text):
    # Canonically equivalent Unicode and runs of whitespace should match.
    return ' '.join(normalize('NFC', text.casefold()).split())


_MODIFIERS = {
    'ctrl': 'ctrl', 'control': 'ctrl', 'primary': 'ctrl', 'alt': 'alt', 'shift': 'shift',
    'super': 'super', 'meta': 'meta', 'hyper': 'hyper',
}

# Keys that toolkits name differently (keysym aliases, abbreviations, the
# PgUp/PgDn display forms). Only the final key of a chord is folded; every
# other word keeps its literal text.
_KEY_ALIASES = {
    'pgup': 'pgup', 'pageup': 'pgup', 'page_up': 'pgup', 'prior': 'pgup',
    'pgdn': 'pgdn', 'pgdown': 'pgdn', 'pagedown': 'pgdn', 'page_down': 'pgdn', 'next': 'pgdn',
    'esc': 'escape', 'escape': 'escape',
    'enter': 'enter', 'return': 'enter', 'kp_enter': 'enter',
    'del': 'delete', 'delete': 'delete',
    'ins': 'insert', 'insert': 'insert',
    'bksp': 'backspace', 'backspace': 'backspace',
}


def shortcut(text):
    """Canonicalize explicit chords, preserving the literal plus key."""
    if '+' not in text:
        return ''
    rest = ''.join(search_text(text).split())
    mods = set()
    while '+' in rest:
        prefix, key = rest.split('+', 1)
        mod = _MODIFIERS.get(prefix)
        if mod is None:
            break
        if mod in mods:
            return ''
        mods.add(mod)
        rest = key
    if not mods or not rest or ('+' in rest and rest != '+') or rest in _MODIFIERS:
        return ''
    return '+'.join(sorted(mods) + [_KEY_ALIASES.get(rest, rest)])


def build_index(nodes):
    """Index each leaf once, with contiguous ranges for submenu searches."""
    items, spans = [], {}

    def visit(branch, path, path_text):
        start = len(items)
        for node in branch:
            label = search_text(node.label)
            if node.children:
                child_path = path + ((node.label,) if node.label else ())
                child_text = ' '.join(part for part in (path_text, label) if part)
                visit(node.children, child_path, child_text)
            elif node.label:
                candidates = tuple(''.join(c if c.isalnum() else ' ' for c in label).split())
                items.append((node, path, label, label + ' ' + path_text + ' ',
                              shortcut(node.accel), candidates, ''.join(candidates),
                              ''.join(word[0] for word in candidates)))
        spans[id(branch)] = (start, len(items))

    visit(nodes, (), '')
    return tuple(items), MappingProxyType(spans)


def fuzzy_word(word, candidates, compact, initials):
    # Return a higher score for exact initials than a gapped abbreviation.
    if not 2 <= len(word) <= 64:
        return 0
    if word == initials:
        return 2
    if len(word) < 3:
        return 0
    for candidate in candidates + (compact,):
        if not candidate or candidate[0] != word[0]:
            continue
        pos = 0
        for char in word[1:]:
            pos = candidate.find(char, pos + 1, len(word) + 3)
            if pos < 0:
                break
        else:
            return 1
    return 0


def search_rank(query, words, chord, path_word, command, label, hay, accel,
                candidates, compact, initials):
    if chord and chord == accel:
        return 9
    if label == query:
        return 8
    if label.startswith(query):
        return 7
    # A complete path word followed by a command prefix beats accidental
    # label substrings (e.g. "file save" matching "Save Profile").
    if path_word and label.startswith(command) and hay.find(path_word, len(label)) >= 0:
        return 6
    # Prefer exact command initials to arbitrary internal substrings, but
    # retain priority for literal labels and label prefixes.
    if 2 <= len(query) <= 64 and query == initials:
        return 5
    if query in label:
        return 4
    if len(words) > 1 and all(word in label for word in words):
        return 3
    if (words[0] in hay if len(words) == 1 else all(word in hay for word in words)):
        return 2
    # Explicit chords must not become unrelated approximate word matches.
    if chord or len(words) > 12:
        return None
    quality = 2
    for word in words:
        if word in hay:
            continue
        match = fuzzy_word(word, candidates, compact, initials)
        if not match:
            return None
        quality = min(quality, match)
    return quality - 1


class HudIndex:
    def __init__(self, app, source, window_id, revision, tree):
        self.app, self.source, self.window_id, self.revision = app, source, window_id, revision
        self.nodes = freeze(tree, source)
        self.items, self.spans = build_index(self.nodes)

    def response(self, request):
        query, epoch, mode = request.get('query'), request.get('epoch'), request.get('mode')
        if (not isinstance(query, str) or len(query) > 2048 or type(epoch) is not int
                or mode not in ('search', 'browse')
                or type(self.window_id) is not int or self.source == 'none'
                or type(request.get('windowId')) is not int or type(request.get('menuId')) is not int
                or request['windowId'] != self.window_id or request['menuId'] != self.revision):
            return {'ok': False}
        nodes, path, text = self.nodes, (), query.strip()
        browse = mode == 'browse'
        if browse and '›' in text:
            parts = [part.strip() for part in text.split('›')]
            for segment in parts[:-1]:
                name = search_text(segment)
                matches = [n for n in nodes if n.children and search_text(n.label) == name]
                # An unknown or ambiguous breadcrumb must not search another menu.
                if len(matches) != 1:
                    return {'ok': True, 'rows': [], 'menuId': self.revision,
                            'windowId': self.window_id}
                node = matches[0]
                nodes, path = node.children, path + (node.label,)
            text = parts[-1]

        def action(node, parent, show_path):
            title = SEP.join(parent + (node.label,)) if show_path else node.label
            if node.checked:
                title = '✓ ' + title
            if node.deferred:
                title += '   (Verify on use)'
            elif node.accel:
                title += '   (' + node.accel + ')'
            return {'id': '\x01action:%d:%d:%d:%s' % (epoch, self.window_id, self.revision, node.key),
                    'title': title, 'icon': self.app, 'glyph': 'menu-2'}

        if browse and not text:
            rows = []
            if path:
                rows.append({'id': '\x01open:' + SEP.join(path[:-1]), 'title': '‹ Back', 'glyph': 'chevron-left'})
            for node in nodes:
                if node.children:
                    rows.append({'id': '\x01open:' + SEP.join(path + (node.label,)),
                                 'title': node.label + ' ›', 'icon': self.app, 'glyph': 'chevron-right'})
                elif node.label:
                    rows.append(action(node, path, False))
                if len(rows) >= LIMIT:
                    break
        else:
            start, end = self.spans[id(nodes)]
            q = search_text(text.replace('›', ' '))
            if not q:
                rows = [action(item[0], item[1], True)
                        for item in self.items[start:min(start + LIMIT, end)]]
            else:
                words = tuple(dict.fromkeys(q.split()))
                chord = shortcut(q)
                first, _, command = q.partition(' ')
                path_word = ' ' + first + ' ' if command and not chord else ''
                # Literal matches retain menu order. Initials and fuzzy ties
                # favor shorter labels, with stable ordering at equal length.
                groups = [[] for _ in range(10)]
                best = 9 if chord else 8
                for order in range(start, end):
                    node, parent, label, hay, accel, candidates, compact, initials = self.items[order]
                    rank = search_rank(q, words, chord, path_word, command, label,
                                       hay, accel, candidates, compact, initials)
                    if rank is None:
                        continue
                    group = groups[rank]
                    if rank <= 1 or rank == 5:
                        score = (len(label), order)
                        if len(group) < LIMIT or score < group[-1][:2]:
                            insort(group, (*score, node, parent))
                            if len(group) > LIMIT:
                                group.pop()
                    elif len(group) < LIMIT:
                        group.append((0, order, node, parent))
                    if rank == best and len(group) == LIMIT:
                        break
                rows = []
                for group in reversed(groups):
                    for _, _, node, parent in group[:LIMIT - len(rows)]:
                        rows.append(action(node, parent, True))
                    if len(rows) == LIMIT:
                        break
        return {'ok': True, 'rows': rows, 'menuId': self.revision, 'windowId': self.window_id}
