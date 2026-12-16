#!/usr/bin/env python3
"""Luciole custom action: send selected items (or the current folder) with LocalSend."""
import json
import os
import subprocess
import sys
from pathlib import Path
from urllib.error import HTTPError
from urllib.request import Request, urlopen

CONTROL_PORT = 53318  # shortcut: uses the plugin's default port; update if customized
TOKEN = Path(os.environ.get("XDG_STATE_HOME", Path.home() / ".local/state")) / \
    "noctalia/plugins/data/mera/localsend/control.token"


def error(message):
    subprocess.run(["zenity", "--error", "--title=LocalSend", f"--text={message}"])


def main():
    paths = [os.path.abspath(p) for p in (sys.argv[1:] or [os.getcwd()])]
    try:
        token = TOKEN.read_text().strip()
        req = Request(f"http://127.0.0.1:{CONTROL_PORT}/state",
                      headers={"X-LocalSend-Token": token})
        with urlopen(req, timeout=3) as response:
            peers = json.load(response).get("peers", [])
    except (OSError, ValueError) as exc:
        error(f"LocalSend is unavailable: {exc}")
        return 1

    peers = [p for p in peers if isinstance(p.get("fingerprint"), str)]
    if not peers:
        error("No nearby LocalSend devices found. Open the LocalSend panel and rescan.")
        return 1

    picker = ["zenity", "--list", "--title=Send with LocalSend",
              "--text=Choose a nearby device", "--column=Device", "--column=Fingerprint",
              "--hide-column=2", "--print-column=2"]
    for peer in peers:
        alias = str(peer.get("alias") or "Unknown").replace("\t", " ").replace("\n", " ")
        picker.extend((alias, peer["fingerprint"]))
    choice = subprocess.run(picker, capture_output=True, text=True)
    if choice.returncode != 0:
        return 0

    fingerprint = choice.stdout.strip()
    if fingerprint not in {p["fingerprint"] for p in peers}:
        error("No valid device was selected.")
        return 1
    payload = json.dumps({"fingerprint": fingerprint, "paths": paths}).encode()
    req = Request(f"http://127.0.0.1:{CONTROL_PORT}/send", data=payload,
                  headers={"X-LocalSend-Token": token, "Content-Type": "application/json"},
                  method="POST")
    try:
        with urlopen(req, timeout=5) as response:
            result = json.load(response)
            if not isinstance(result, dict) or not isinstance(result.get("session"), str):
                error("LocalSend did not accept the transfer.")
                return 1
    except HTTPError as exc:
        try:
            detail = json.load(exc).get("error")
        except (AttributeError, ValueError):
            detail = None
        reason = detail or f"HTTP {exc.code}"
        error(f"LocalSend rejected the send request: {reason}")
        return 1
    except (OSError, ValueError) as exc:
        error(f"Could not start the transfer: {exc}")
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
