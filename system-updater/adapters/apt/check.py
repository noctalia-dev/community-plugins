#!/usr/bin/env python3
"""Check for pending APT updates using a rootless user cache."""

import json
import os
import re
import subprocess
import sys

INST_RE = re.compile(r"^Inst\s+(\S+)\s+\[([^\]]+)\]\s+\(([^\s\)]+)")
REPO_WARNING_MARKERS = (
    "W: Failed to fetch",
    "NO_PUBKEY",
    "EXPKEYSIG",
    "is not signed",
    "does not have a Release file",
    "Skipping acquire",
    "Some index files failed to download",
)
LOW_PRIORITY_SUFFIXES = ("-locales", "-data", "-common", "-doc", "-dev")
REBOOT_REQUIRED_PATHS = ("/var/run/reboot-required", "/run/reboot-required")


def _make_icon_lookup():
    try:
        import gi

        gi.require_version("Gtk", "3.0")
        from gi.repository import Gtk

        theme = Gtk.IconTheme.get_default()
        if theme is None:
            return lambda _name: None

        def lookup(name, size=48):
            info = theme.lookup_icon(name, size, Gtk.IconLookupFlags.USE_BUILTIN)
            if info:
                return info.get_filename()
            parts = name.split("-")
            for cut in (1, 2):
                if len(parts) > cut:
                    info = theme.lookup_icon(
                        "-".join(parts[:-cut]), size, Gtk.IconLookupFlags.USE_BUILTIN
                    )
                    if info:
                        return info.get_filename()
            return None

        return lookup
    except Exception:
        return lambda _name: None


def _prepare_cache_opts():
    xdg_cache = os.environ.get("XDG_CACHE_HOME") or os.path.join(
        os.path.expanduser("~"), ".cache"
    )
    cache_dir = os.path.join(xdg_cache, "noctalia", "system-updater-apt")
    lists_dir = os.path.join(cache_dir, "lists")
    archives_dir = os.path.join(cache_dir, "archives")

    os.makedirs(os.path.join(lists_dir, "partial"), exist_ok=True)
    os.makedirs(os.path.join(archives_dir, "partial"), exist_ok=True)

    return [
        "-o", "Debug::NoLocking=true",
        "-o", f"Dir::State::lists={lists_dir}",
        "-o", f"Dir::Cache::pkgcache={os.path.join(cache_dir, 'pkgcache.bin')}",
        "-o", f"Dir::Cache::srcpkgcache={os.path.join(cache_dir, 'srcpkgcache.bin')}",
        "-o", "Acquire::http::Timeout=15",
        "-o", "Acquire::https::Timeout=15",
        "-o", "Acquire::Retries=1",
    ]


def _classify_apt_lines(output):
    error_lines = []
    err_fetch_lines = []
    warning_lines = []
    for raw_line in output.splitlines():
        line = raw_line.strip()
        if not line:
            continue
        if line.startswith("E:"):
            error_lines.append(line)
        elif line.startswith("Err:"):
            err_fetch_lines.append(line)
        elif any(marker in line for marker in REPO_WARNING_MARKERS):
            warning_lines.append(line)
    return error_lines, err_fetch_lines, warning_lines


def _format_ordered_errors(error_lines, err_fetch_lines, warning_lines, fallback=""):
    ordered = error_lines + err_fetch_lines + warning_lines
    if ordered:
        return "\n".join(ordered)
    return fallback.strip()


def refresh_indices(apt_opts, env):
    proc = subprocess.run(
        ["apt-get", *apt_opts, "update"],
        capture_output=True,
        text=True,
        env=env,
    )
    combined = "\n".join(part for part in (proc.stdout, proc.stderr) if part)
    error_lines, err_fetch_lines, warning_lines = _classify_apt_lines(combined)

    if proc.returncode != 0:
        msg = _format_ordered_errors(error_lines, err_fetch_lines, warning_lines, combined)
        if msg:
            print(msg, file=sys.stderr)
        sys.exit(1)

    if warning_lines:
        return f"Repository warning: {warning_lines[0]}"
    return ""


def get_upgradable_packages(apt_opts, env):
    proc = subprocess.run(
        ["apt-get", "-s", *apt_opts, "upgrade", "--with-new-pkgs"],
        capture_output=True,
        text=True,
        env=env,
    )
    combined = "\n".join(part for part in (proc.stdout, proc.stderr) if part)
    if proc.returncode != 0:
        error_lines, err_fetch_lines, warning_lines = _classify_apt_lines(combined)
        msg = _format_ordered_errors(error_lines, err_fetch_lines, warning_lines, combined)
        if msg:
            print(msg, file=sys.stderr)
        sys.exit(1)

    parsed = []
    kept_back = []
    in_kept_back = False
    for raw_line in proc.stdout.splitlines():
        stripped = raw_line.strip()
        if in_kept_back:
            if raw_line.startswith((" ", "\t")) and stripped:
                kept_back.extend(stripped.split())
                continue
            in_kept_back = False
        if stripped.startswith("The following packages have been kept back:"):
            in_kept_back = True
            continue
        match = INST_RE.match(stripped)
        if match:
            parsed.append(match.groups())
    return parsed, len(kept_back)


def get_package_metadata(pkg_names, env):
    if not pkg_names:
        return {}, {}

    proc = subprocess.run(
        [
            "dpkg-query",
            "-W",
            "-f=${binary:Package}\t${source:Package}\t${source:Version}\t${binary:Summary}\n",
            *pkg_names,
        ],
        capture_output=True,
        text=True,
        env=env,
    )

    by_exact = {}
    by_base = {}
    if proc.returncode == 0 or proc.stdout:
        for line in proc.stdout.splitlines():
            parts = line.split("\t", 3)
            if len(parts) < 4:
                continue
            bin_pkg, src_pkg, src_ver, summary = (part.strip() for part in parts)
            entry = {
                "source_pkg": src_pkg,
                "source_ver": src_ver,
                "summary": summary,
            }
            by_exact[bin_pkg] = entry
            base = bin_pkg.split(":", 1)[0]
            by_base.setdefault(base, entry)
    return by_exact, by_base


def _pick_group_summary(source_pkg, members):
    for member in members:
        if member["base_name"] == source_pkg and member["summary"]:
            return member["summary"]
    for member in members:
        if not member["base_name"].endswith(LOW_PRIORITY_SUFFIXES) and member["summary"]:
            return member["summary"]
    for member in members:
        if member["summary"]:
            return member["summary"]
    return ""


def _pick_group_icon(source_pkg, members, lookup_icon):
    icon = lookup_icon(source_pkg)
    if icon:
        return icon
    seen = set()
    for member in members:
        base = member["base_name"]
        if base in seen:
            continue
        seen.add(base)
        icon = lookup_icon(base)
        if icon:
            return icon
    return None


def _build_updates_list(parsed, by_exact, by_base, lookup_icon):
    groups = {}
    for pkg_id, from_ver, to_ver in parsed:
        base_name = pkg_id.split(":", 1)[0]
        meta = by_exact.get(pkg_id) or by_base.get(base_name) or {}
        source_pkg = meta.get("source_pkg") or base_name
        groups.setdefault(source_pkg, []).append(
            {
                "id": pkg_id,
                "base_name": base_name,
                "from_version": from_ver,
                "to_version": to_ver,
                "source_ver": meta.get("source_ver") or "",
                "summary": meta.get("summary") or "",
            }
        )

    updates = []
    for source_pkg, members in groups.items():
        if len(members) == 1:
            member = members[0]
            updates.append(
                {
                    "id": member["id"],
                    "name": member["id"],
                    "icon": lookup_icon(member["base_name"]),
                    "description": member["summary"],
                    "from_version": member["from_version"],
                    "to_version": member["to_version"],
                }
            )
            continue

        summary = _pick_group_summary(source_pkg, members)
        preview_names = sorted({member["base_name"] for member in members})
        preview = ", ".join(preview_names[:4])
        if len(preview_names) > 4:
            preview += ", …"
        pkg_list_text = f"{len(members)} packages: {preview}"
        description = f"{summary} ({pkg_list_text})" if summary else pkg_list_text

        from_versions = {member["from_version"] for member in members if member["from_version"]}
        to_versions = {member["to_version"] for member in members if member["to_version"]}

        if len(from_versions) == 1:
            from_version = next(iter(from_versions))
        else:
            from_version = next(
                (member["source_ver"] for member in members if member["source_ver"]),
                members[0]["from_version"],
            )

        to_version = (
            next(iter(to_versions)) if len(to_versions) == 1 else members[0]["to_version"]
        )

        updates.append(
            {
                "id": source_pkg,
                "name": source_pkg,
                "icon": _pick_group_icon(source_pkg, members, lookup_icon),
                "description": description,
                "from_version": from_version,
                "to_version": to_version,
                "search_terms": " ".join(
                    sorted(
                        {member["id"] for member in members}
                        | {member["base_name"] for member in members}
                    )
                ),
            }
        )

    updates.sort(key=lambda item: item["name"].lower())
    return updates


def apt_updates():
    env = dict(os.environ, LC_ALL="C")
    apt_opts = _prepare_cache_opts()

    repo_warning = refresh_indices(apt_opts, env)
    parsed, kept_back_count = get_upgradable_packages(apt_opts, env)
    by_exact, by_base = get_package_metadata([item[0] for item in parsed], env)
    lookup_icon = _make_icon_lookup()
    updates = _build_updates_list(parsed, by_exact, by_base, lookup_icon)

    notes = []
    if repo_warning:
        notes.append(repo_warning)
    if kept_back_count > 0:
        noun = "package" if kept_back_count == 1 else "packages"
        notes.append(f"{kept_back_count} {noun} kept back (may require manual review).")

    reboot_required = any(os.path.exists(path) for path in REBOOT_REQUIRED_PATHS)
    result = {"info": "", "updates": updates}

    if reboot_required:
        result["actions"] = [
            {
                "name": "Reboot",
                "tip": "Reboot the system to complete updates",
                "command": "reboot",
            }
        ]
        if notes:
            result["info"] = " ".join(["System restart required to complete updates.", *notes])
        else:
            result["info"] = "System restart required to complete updates."
            result["info_key"] = "info_reboot_required"
    elif notes:
        result["info"] = " ".join(notes)

    return result


if __name__ == "__main__":
    print(json.dumps(apt_updates(), indent=2, ensure_ascii=False))
