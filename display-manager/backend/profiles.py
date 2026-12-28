"""Shared per-compositor profiles with locked, atomic, one-name updates."""
import fcntl
import hashlib
import json
import os
from pathlib import Path

from .config_editor import atomic, read


RESERVED = {"internal", "external", "extend"}


def _name(value):
    return (isinstance(value, str) and bool(value.strip())
            and len(value.encode("utf-8")) <= 100 and value not in RESERVED)


def _unique(items):
    result = dict(items)
    if len(result) != len(items):
        raise ValueError("Duplicate keys in saved display profiles")
    return result


def _invalid_number(_):
    raise ValueError("Invalid number in saved display profiles")


def _valid_profile(value):
    # Both the current envelope and the original connector-to-entry map are supported.
    if not isinstance(value, dict):
        return False
    entries = value.get("displays", value)
    if entries == []:
        entries = {}  # Older Luau versions can encode an empty table as an array.
    if not isinstance(entries, dict) or not all(
        isinstance(entry, dict) and isinstance(entry.get("connector"), str)
        and isinstance(entry.get("state"), dict) for entry in entries.values()
    ):
        return False
    mirror = value.get("duplication") if "displays" in value else None
    return mirror is None or mirror is False or (
        isinstance(mirror, dict) and isinstance(mirror.get("source"), str)
        and isinstance(mirror.get("targets"), list) and all(isinstance(name, str) for name in mirror["targets"])
    )


def _load(path):
    if path.is_symlink():
        raise ValueError("The display profile store must not be a symbolic link")
    try:
        data = json.loads(read(path), object_pairs_hook=_unique, parse_constant=_invalid_number)
    except FileNotFoundError:
        return {}
    except (ValueError, UnicodeError) as exc:
        raise ValueError("The display profile store is invalid and has not been changed") from exc
    if data == []:  # An empty catalog serialized by an older plugin.
        return {}
    if not isinstance(data, dict) or not all(_name(name) and _valid_profile(value) for name, value in data.items()):
        raise ValueError("The display profile store is invalid and has not been changed")
    return data


def _revision(profile):
    content = json.dumps(profile, sort_keys=True, separators=(",", ":"), allow_nan=False)
    return hashlib.sha256(content.encode()).hexdigest()


def _result(data, status="ready", detail=""):
    return {"profiles": data, "revisions": {name: _revision(profile) for name, profile in data.items()},
            "status": status, "detail": detail}


def profile_request(backend, request):
    if not backend.can_edit or not backend.profile_file:
        raise ValueError("Display profiles are unavailable on this backend")
    if not isinstance(request, dict):
        raise ValueError("Invalid display profile request")
    if request.get("profileFile") != backend.profile_file:
        raise ValueError("The compositor changed; refresh display profiles before editing")
    root = request.get("dataDir")
    if not isinstance(root, str) or not Path(root).is_absolute():
        raise ValueError("An absolute plugin data directory is required")
    action = request.get("action")
    if action not in ("read", "saveProfile", "renameProfile", "deleteProfile"):
        raise ValueError("Unknown display profile operation")
    directory = Path(root)
    path = directory / backend.profile_file
    if action == "read":
        # Writers use atomic replacement; a concurrent reader sees either complete version.
        return _result(_load(path))

    directory.mkdir(parents=True, exist_ok=True)
    flags = os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW | os.O_CLOEXEC
    fd = os.open(path.with_suffix(".lock"), flags, 0o600)
    with os.fdopen(fd, "a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        data = _load(path)
        old, name = request.get("old"), request.get("name")
        if (old is not None and not _name(old)) or (action != "deleteProfile" and not _name(name)):
            return _result(data, "invalid_profile")
        if old is not None and (old not in data or _revision(data[old]) != request.get("expected")):
            return _result(data, "profile_error", "The profile changed in another session. Review it and try again.")
        if action != "deleteProfile" and name in data and name != old:
            return _result(data, "invalid_profile")
        if action == "saveProfile":
            if old is not None and old != name:
                raise ValueError("Rename the display profile separately before replacing it")
            replacement = request.get("profile")
            if not _valid_profile(replacement):
                raise ValueError("Invalid display profile")
            data[name] = replacement
        elif old is None:
            return _result(data, "invalid_profile")
        elif action == "renameProfile":
            data[name] = data.pop(old)
        else:
            del data[old]
        atomic(path, json.dumps(data, ensure_ascii=False, allow_nan=False) + "\n")
        return _result(data)
