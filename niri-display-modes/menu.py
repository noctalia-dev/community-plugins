#!/usr/bin/env python3
"""Keyboard-friendly display mode chooser using Noctalia's launcher."""
import subprocess
import sys

from controller import LABELS, notify, request


def choose(prompt, options):
    try:
        result = subprocess.run(["noctalia", "dmenu", "--prompt", prompt],
                                input="\n".join(options) + "\n", text=True, capture_output=True, check=False)
    except OSError as exc:
        notify(f"Could not open menu: {exc}", True)
        return None
    answer = result.stdout.strip()
    return answer if result.returncode == 0 and answer in options else None


def main():
    state = request({"action": "status"})
    if not state.get("ok"):
        notify(state.get("error", "Display controller unavailable"), True)
        return 1
    outputs = state.get("outputs", [])
    if not outputs:
        notify("Connect an external display to choose a mode")
        return 0
    if len(outputs) == 1:
        target = outputs[0]["name"]
    else:
        names = [output["name"] for output in outputs]
        target = choose("External display", names)
        if target is None:
            return 0
    selected_mode = state.get("mode") if target == state.get("selected") else None
    choices = {f"{'✓ ' if mode == selected_mode else ''}{label}": mode for mode, label in LABELS.items()}
    answer = choose("Display mode", list(choices))
    if answer is None:
        return 0
    result = request({"action": "select", "mode": choices[answer], "target": target})
    if not result.get("ok"):
        notify(result.get("error", "Could not change display mode"), True)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
