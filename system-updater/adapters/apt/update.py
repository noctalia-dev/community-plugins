#!/usr/bin/env python3
"""Apply APT upgrades for all packages or a single binary/source package group."""

import argparse
import os
import re
import subprocess
import sys

INST_RE = re.compile(r"^Inst\s+(\S+)\s+\[([^\]]+)\]\s+\(([^\s\)]+)")
TIMEOUT_OPTS = [
    "-o", "Acquire::http::Timeout=15",
    "-o", "Acquire::https::Timeout=15",
    "-o", "Acquire::Retries=1",
]


def _run_update(env):
    proc = subprocess.run(["apt-get", *TIMEOUT_OPTS, "update"], env=env)
    return proc.returncode


def _get_upgradable_ids(env):
    proc = subprocess.run(
        ["apt-get", "-s", "upgrade", "--with-new-pkgs"],
        capture_output=True,
        text=True,
        env=env,
    )
    if proc.returncode != 0:
        if proc.stdout:
            print(proc.stdout, end="")
        if proc.stderr:
            print(proc.stderr, end="", file=sys.stderr)
        sys.exit(proc.returncode)

    ids = []
    for line in proc.stdout.splitlines():
        match = INST_RE.match(line.strip())
        if match:
            ids.append(match.group(1))
    return ids


def _resolve_target_packages(target, upgradable_ids, env):
    if not upgradable_ids:
        return []

    proc = subprocess.run(
        [
            "dpkg-query",
            "-W",
            "-f=${binary:Package}\t${source:Package}\n",
            *upgradable_ids,
        ],
        capture_output=True,
        text=True,
        env=env,
    )

    source_by_exact = {}
    source_by_base = {}
    if proc.returncode == 0 or proc.stdout:
        for line in proc.stdout.splitlines():
            if "\t" not in line:
                continue
            bin_pkg, src_pkg = (part.strip() for part in line.split("\t", 1))
            source_by_exact[bin_pkg] = src_pkg
            base = bin_pkg.split(":", 1)[0]
            source_by_base.setdefault(base, src_pkg)

    matched = []
    for pkg_id in upgradable_ids:
        base_name = pkg_id.split(":", 1)[0]
        source_pkg = source_by_exact.get(pkg_id) or source_by_base.get(base_name) or ""
        if pkg_id == target or base_name == target or source_pkg == target:
            matched.append(pkg_id)
    return matched


def main():
    parser = argparse.ArgumentParser(description="Apply APT package upgrades.")
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--all", action="store_true", help="Upgrade all pending packages.")
    group.add_argument(
        "--package",
        metavar="TARGET",
        help="Upgrade a single binary package or all upgradable packages from a source package.",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Simulate the upgrade without refreshing indices or modifying packages.",
    )
    args = parser.parse_args()

    env = dict(os.environ, LC_ALL="C", DEBIAN_FRONTEND="noninteractive")

    if not args.dry_run:
        rc = _run_update(env)
        if rc != 0:
            sys.exit(rc)

    if args.all:
        cmd = ["apt-get"]
        if args.dry_run:
            cmd.append("-s")
        cmd.extend(["upgrade", "--with-new-pkgs", "-y"])
        sys.exit(subprocess.run(cmd, env=env).returncode)

    upgradable_ids = _get_upgradable_ids(env)
    matched = _resolve_target_packages(args.package, upgradable_ids, env)
    if not matched:
        print(f"No pending upgrades found for '{args.package}'.")
        sys.exit(0)

    cmd = ["apt-get"]
    if args.dry_run:
        cmd.append("-s")
    cmd.extend(["install", "--only-upgrade", "-y", "--", *matched])
    sys.exit(subprocess.run(cmd, env=env).returncode)


if __name__ == "__main__":
    main()
