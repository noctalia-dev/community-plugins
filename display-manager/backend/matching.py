"""Resolve saved and built-in layouts against one compositor inventory."""

from .capabilities import can_toggle, vrr_mode
from .identity import match_connectors
from .outputs import internal
from .profiles import RESERVED, profile_request
from .state import snapshot


class ProfileIssue(ValueError):
    def __init__(self, status, names=()):
        super().__init__(", ".join(sorted(set(names))))
        self.status = status


def saved_layout(profile, detected, *, vrr_edit):
    entries = profile.get("displays", profile) or {}
    resolved = match_connectors(entries, detected)
    group = profile.get("duplication") if "displays" in profile else None
    if group:
        missing = [name for name in [group["source"], *group["targets"]] if name not in resolved]
        if missing:
            raise ProfileIssue("profile_mirror_missing", missing)
        group = {"source": resolved[group["source"]], "targets": [resolved[n] for n in group["targets"]]}
    if not resolved:
        raise ProfileIssue("profile_no_match", [entry["connector"] for entry in entries.values()])
    edits = {}
    for entry in entries.values():
        name = resolved.get(entry["connector"])
        if name is None:
            continue
        state = entry["state"].copy()
        if not vrr_edit:
            state.pop("vrr", None)
        if "vrrPolicy" not in detected[name]:
            state.pop("vrrPolicy", None)
        edits[name] = state
    missing = sorted(entry["connector"] for entry in entries.values() if entry["connector"] not in resolved)
    unmatched = sorted(detected.keys() - edits.keys())
    coverage = {key: names for key, names in (("missing", missing), ("unmatched", unmatched)) if names}
    return edits, group or None, coverage


def preset(which, detected, panel=None):
    if which != "extend" and panel not in detected:
        panels = [name for name in detected if internal(name)]
        if len(panels) != 1:
            raise ProfileIssue("choose_internal")
        panel = panels[0]
    current = snapshot(detected)
    edits = {}
    x = 0
    for name in sorted(detected):
        on = (which == "extend" or (which == "internal" and name == panel)
              or (which == "external" and name != panel))
        edits[name] = {"enabled": on}
        if on:
            edits[name].update(x=x, y=0)
            if current[name]["enabled"]:
                x += current[name]["width"]
            else:
                modes = detected[name]["modes"]
                if not modes:
                    raise ValueError(f"No available modes: {name}")
                x += next((m for m in modes if m["is_preferred"]), modes[0])["width"]
    return edits, None, {}


def resolve_profile(backend, request, detected):
    name = request["profileName"]
    if not isinstance(name, str) or not name:
        raise ValueError("Invalid display profile name")
    if name in RESERVED:
        if not can_toggle(backend):
            raise ValueError("Output switching is unavailable on this backend")
        return preset(name, detected, request.get("internal"))
    catalog = profile_request(backend, {**request, "action": "read"})
    if name not in catalog["profiles"] or catalog["revisions"][name] != request.get("expected"):
        raise ProfileIssue("profile_stale")
    return saved_layout(catalog["profiles"][name], detected, vrr_edit=vrr_mode(backend) == "toggle")
