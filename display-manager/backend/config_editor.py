"""Source-range edits for Niri's top-level KDL include and output nodes."""
from dataclasses import dataclass
from pathlib import Path
import json
import os
import re
import stat
import tempfile

import subprocess

from .identity import identifiable
from .outputs import internal


TOKEN = re.compile(r'//[^\r\n]*|/\*|/-|\\[ \t]*(?://[^\r\n]*)?\r?\n|(?:r?\#+|r)(?=")|"""|"(?:\\[\s\S]|[^"\\])*"|[\r\n;{}()=]|[^\S\r\n]+|[^\s;{}()="\\/]+', re.MULTILINE)


@dataclass
class Node:
    start: int
    end: int
    head: list
    children: list
    close: int | None = None


def tokens(source):
    cursor = 0
    while cursor < len(source):
        match = TOKEN.match(source, cursor)
        if not match:
            raise ValueError(f"Unsupported KDL token at character {cursor}")
        value = match[0]
        end = match.end()
        if value == "/*":
            depth = 1
            for comment in re.finditer(r"/\*|\*/", source[end:]):
                depth += 1 if comment[0] == "/*" else -1
                if depth == 0:
                    end += comment.end()
                    break
            if depth:
                raise ValueError("Unterminated KDL comment")
        elif value == '"""' or (value.startswith(("r", "#")) and source[end:end+1] == '"' and
                                 (value == "r" or "#" in value)):
            marker = '"""' if value == '"""' or source.startswith('"""', end) else '"'
            hashes = "" if value == '"""' else value.removeprefix("r")
            opening = end if value == '"""' else end + len(marker)
            finish = source.find(marker + hashes, opening)
            if finish < 0:
                raise ValueError("Unterminated KDL string")
            end = finish + len(marker + hashes)
            value = source[cursor:end]
        if not (value.startswith(("//", "/*", "\\")) or (value.isspace() and value not in "\r\n")):
            yield value, cursor, end
        cursor = end


def parse(source):
    stream = list(tokens(source))
    index = 0

    def block(nested=False):
        nonlocal index
        nodes = []
        while index < len(stream):
            value, start, end = stream[index]
            if value == "}":
                if not nested:
                    raise ValueError("Unexpected KDL closing brace")
                index += 1
                return nodes, start
            if value in "\r\n;":
                index += 1
                continue
            head = []
            children = []
            close = None
            while index < len(stream):
                value, _, stop = stream[index]
                if value in ("\r", "\n", ";", "}"):
                    break
                head.append(stream[index])
                index += 1
                end = stop
                if value == "{":
                    children, close = block(True)
                    end = close + 1
                    break
            if head and head[0][0] != "/-":
                nodes.append(Node(start, end, head, children, close))
        if nested:
            raise ValueError("Unclosed KDL block")
        return nodes, None

    return block()[0]


def string(token):
    if token.startswith('"') and not token.startswith('"""'):
        return json.loads(token)
    raw = re.fullmatch(r'(?:r)?(#+|)"(.*)"\1', token, re.DOTALL)
    if raw:
        return raw[2]
    if re.fullmatch(r'[^\s"{}=();/\\]+', token):
        return token
    raise ValueError(f"Unsupported KDL identifier: {token}")


def named(node, name):
    value = node.head[0][0]
    return value == name or (value.startswith(('"', "#", 'r"', "r#")) and string(value) == name)


def splice(source, edits):
    for start, end, replacement in sorted(edits, reverse=True):
        source = source[:start] + replacement + source[end:]
    return source


def root_config():
    default = Path(os.environ.get("XDG_CONFIG_HOME", Path.home() / ".config")) / "niri/config.kdl"
    return Path(os.environ.get("NIRI_CONFIG") or default).expanduser().resolve()


def read(path):
    return path.read_bytes().decode("utf-8")


class Config:
    def __init__(self, root):
        self.root = root
        self.sources = {}
        self.includes = {}
        self.outputs = []
        self.visit(root, ())

    def visit(self, path, ancestors):
        if path in ancestors:
            raise ValueError(f"Cyclic include: {path}")
        source = read(path)
        self.sources[path] = source
        self.includes[path] = []
        for node in parse(source):
            if named(node, "include"):
                if len(node.head) != 2:
                    raise ValueError(f"Unsupported include in {path}")
                arg, start, end = node.head[1]
                target = (path.parent / Path(string(arg)).expanduser()).resolve()
                self.includes[path].append((start, end, target))
                self.visit(target, (*ancestors, path))
            if named(node, "output"):
                if len(node.head) != 3 or node.close is None:
                    raise ValueError(f"Unsupported output block in {path}")
                self.outputs.append((string(node.head[1][0]), path, node))

    @staticmethod
    def selector(output):
        # Niri renders missing IPC fields as "Unknown" in the native selector.
        return " ".join(output.get(key) or "Unknown" for key in ("make", "model", "serial"))

    def binding(self, name, detected):
        output = detected[name]
        selector = self.selector(output)
        matches = [entry for entry in self.outputs
                   if entry[0].casefold() in (name.casefold(), selector.casefold())]
        unique = sum(self.selector(other).casefold() == selector.casefold()
                     for other in detected.values()) == 1
        by_device = any(key.casefold() != name.casefold() for key, _, _ in matches)
        if len(matches) > 1 or (by_device and not unique):
            paths = ", ".join(str(item[1]) for item in matches)
            raise ValueError(f"Ambiguous output block for {name}: {paths}")
        # An existing hardware rule is already scoped. Never widen it to a port.
        bind = unique and not internal(name) and identifiable(output) and selector.isprintable()
        return matches, selector if bind else name

    def plan(self, states, detected):
        edits = {}
        approvals = set()
        output_files = {path for _, path, _ in self.outputs if path != self.root}
        target = next(iter(output_files)) if len(output_files) == 1 else self.root
        appended = {}
        for name, state in states.items():
            properties = settings(state)
            matches, selector = self.binding(name, detected)
            quoted = json.dumps(selector, ensure_ascii=False)
            if selector != name and (not matches or matches[0][0].casefold() == name.casefold()):
                destination = matches[0][1] if matches else target
                approvals.add(f"{destination} · {name} → {quoted}")
            if not matches:
                if selector == name:
                    approvals.add(str(target))
                lines = "\n".join("    " + value for value in properties.values() if value)
                appended.setdefault(target, []).append(f'output {quoted} {{\n{lines}\n}}\n')
                continue
            key, path, node = matches[0]
            changes = edits.setdefault(path, [])
            if selector != name and key.casefold() == name.casefold():
                _, start, end = node.head[1]
                changes.append((start, end, quoted))
            for child in node.children:
                keys = [key for key in properties if named(child, key)]
                if keys:
                    key = keys[0]
                    replacement = properties.pop(key) or ""
                    end = child.end + (not replacement and self.sources[path][child.end:child.end+1] == ";")
                    changes.append((child.start, end, replacement))
            pending = [value for value in properties.values() if value]
            if pending:
                changes.append((node.close, node.close, "\n" + "".join(f"    {line}\n" for line in pending)))
        result = {path: splice(self.sources[path], changes) for path, changes in edits.items()}
        for path, chunks in appended.items():
            result[path] = result.get(path, self.sources[path]) + "\n" + "\n".join(chunks)
        return result, sorted(approvals)

    def validate(self, updates):
        with tempfile.TemporaryDirectory(prefix="display-manager-validate-") as folder:
            paths = {path: Path(folder) / f"{i}.kdl" for i, path in enumerate(self.sources)}
            for path, staged in paths.items():
                # Rewrite from freshly parsed ranges because output edits can shift includes.
                source = updates.get(path, self.sources[path])
                args = [node.head[1] for node in parse(source) if named(node, "include")]
                staged.write_text(splice(source, [(start, end, json.dumps(str(paths[target])))
                                    for (_, start, end), (_, _, target) in zip(args, self.includes[path], strict=True)]))
            result = subprocess.run(["niri", "validate", "-c", str(paths[self.root])],
                                    capture_output=True, text=True, timeout=8)
            if result.returncode:
                raise ValueError(result.stderr.strip() or "Niri rejected the candidate configuration")

    def commit(self, updates, transaction, record):
        self.validate(updates)
        for path, source in self.sources.items():
            if read(path) != source:
                raise ValueError(f"Configuration changed during preview: {path}")
        backups = {}
        for path, new in updates.items():
            if new != self.sources[path]:
                permissions = stat.S_IMODE(path.stat().st_mode)
                backup = path.with_name(f"{path.name}.display-manager-{transaction}.bak")
                atomic(backup, self.sources[path], permissions)
                backups[str(path)] = {"backup": str(backup), "new": new, "permissions": permissions}
        record(backups)
        for filename, change in backups.items():
            path = Path(filename)
            if read(path) != self.sources[path]:
                raise ValueError(f"Configuration changed before replacement: {path}")
            atomic(path, change["new"], change["permissions"])


def settings(state):
    if state.get("enabled") is False:
        return {"off": "off"}
    props = {"off": None} if state.get("enabled") is True else {}
    if "mode" in state:
        props["mode"] = f'mode "{state["mode"]}"'
    if "scale" in state:
        props["scale"] = f'scale {state["scale"]}'
    if "x" in state:
        props["position"] = f'position x={state["x"]} y={state["y"]}'
    if "transform" in state:
        props["transform"] = f'transform "{state["transform"]}"'
    if "vrr" in state:
        props["variable-refresh-rate"] = ("variable-refresh-rate on-demand=true" if state["vrr"] == "on-demand"
                                         else "variable-refresh-rate" if state["vrr"] else None)
    return props


def atomic(path, source, permissions=0o600):
    fd, temp = tempfile.mkstemp(prefix=f".{path.name}.", dir=path.parent)
    try:
        with os.fdopen(fd, "wb") as file:
            os.fchmod(file.fileno(), permissions)
            file.write(source.encode("utf-8"))
            file.flush()
            os.fsync(file.fileno())
        os.replace(temp, path)
        directory = os.open(path.parent, os.O_DIRECTORY)
        try:
            os.fsync(directory)
        finally:
            os.close(directory)
    finally:
        Path(temp).unlink(missing_ok=True)
