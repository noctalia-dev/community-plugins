"""Start the native KDE display module without imposing a timeout on its window."""

import subprocess


def launch() -> int:
    try:
        child = subprocess.Popen(
            ["kcmshell6", "kcm_kscreen"],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
    except OSError:
        return 1

    try:
        return 0 if child.wait(timeout=2) == 0 else 1
    except subprocess.TimeoutExpired:
        # The module may keep a foreground process for the window's lifetime.
        # Leave it running, with no inherited capture pipes to hold open.
        return 0


if __name__ == "__main__":
    raise SystemExit(launch())
