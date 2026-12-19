"""Exact transaction identity and conservative profile matching across backends."""
from collections import Counter, defaultdict


def identity(output):
    return [output.get(key) for key in ("name", "make", "model", "serial")]


def hardware(output):
    def field(key):
        value = output.get(key)
        if not isinstance(value, str) or value.strip().lower() in ("", "unknown", "n/a"):
            return None
        return value.strip()
    return field("make"), field("model"), field("serial")


def identifiable(output):
    make, model, _ = hardware(output)
    return bool(make and model)


def match_connectors(entries, detected):
    saved = {}
    for entry in entries.values():
        connector = entry["connector"]
        if not connector or connector in saved:
            raise ValueError("Ambiguous connector in display profile")
        saved[connector] = hardware(entry)
    live = {name: hardware(output) for name, output in detected.items()}
    counts = Counter(saved.values())
    by_device = defaultdict(list)
    for name, key in live.items():
        by_device[key].append(name)
    resolved = {}
    for connector, key in saved.items():
        if not all(key[:2]):
            continue
        if live.get(connector) == key:
            resolved[connector] = connector
            continue
        # A repeated or placeholder serial must never move settings between ports.
        serial = key[2]
        if not serial or not serial.lower().removeprefix("0x").strip("0") or counts[key] != 1:
            continue
        candidates = by_device[key]
        if len(candidates) == 1:
            resolved[connector] = candidates[0]
    return resolved
