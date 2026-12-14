#!/bin/bash
#
# Zypper Updater - Privileged Update Helper (openSUSE Tumbleweed)
#
# Grants polkit a single, auditable entry point for updating packages:
# a `zypper dup` / `zypper update` of already-known package names only.
# No other action, no arbitrary arguments, no shell interpolation.
#

set -euo pipefail

usage() {
    cat <<'USAGE'
Usage:
  zypper-updater-helper dup [--refresh] [--no-vendor-change]
  zypper-updater-helper update <package>... [--refresh] [--no-vendor-change]
  zypper-updater-helper flatpak [<ref>...]
  zypper-updater-helper refresh

Options:
  --refresh           Run `zypper refresh` before updating.
  --no-vendor-change  Do not pass --allow-vendor-change to zypper.
  -h, --help          Show this help.
USAGE
}

# Standard, predictable environment: pkexec already scrubs most of it, this is
# belt and braces against anything inherited from a sudo -E style invocation.
export PATH="/usr/sbin:/usr/bin:/sbin:/bin"
unset IFS
unset LD_PRELOAD LD_LIBRARY_PATH LD_AUDIT PYTHONPATH PYTHONHOME ZYPP_PLUGIN_PATH ZYPP_CONF

if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
    echo "Error: zypper-updater-helper must be run as root." >&2
    exit 1
fi

if [[ $# -eq 0 ]]; then
    usage >&2
    exit 1
fi

ACTION="$1"
shift

case "$ACTION" in
    -h|--help|help)
        usage
        exit 0
        ;;
    flatpak)
        # Flatpak *system* installations need root to deploy; an ordinary session gets
        # "Flatpak system operation Deploy not allowed for user" from polkit.
        FLATPAK_BIN="/usr/bin/flatpak"
        if [[ ! -x "$FLATPAK_BIN" ]]; then
            echo "Error: $FLATPAK_BIN not found. Is Flatpak installed?" >&2
            exit 1
        fi
        REFS=()
        for arg in "$@"; do
            # refs look like app/org.example.App/x86_64/stable
            if [[ "$arg" =~ ^(app|runtime)/[A-Za-z0-9._-]+/[A-Za-z0-9_-]+/[A-Za-z0-9._-]+$ ]]; then
                REFS+=("$arg")
            else
                echo "Error: invalid Flatpak ref rejected: '$arg'" >&2
                exit 1
            fi
        done
        FP_CMD=("$FLATPAK_BIN" update -y --noninteractive)
        if [[ ${#REFS[@]} -gt 0 ]]; then
            FP_CMD+=("${REFS[@]}")
        fi
        if command -v systemd-inhibit >/dev/null 2>&1 && \
            systemd-inhibit --what=shutdown:sleep:idle --who="zypper-updater" --why="probe" true >/dev/null 2>&1; then
            exec systemd-inhibit --what=shutdown:sleep:idle \
                --who="zypper-updater" --why="Applying Flatpak updates" "${FP_CMD[@]}"
        fi
        exec "${FP_CMD[@]}"
        ;;
    refresh)
        if [[ $# -gt 0 ]]; then
            echo "Error: 'refresh' takes no arguments." >&2
            exit 1
        fi
        # Repo metadata is a root-owned cache; without this the unprivileged
        # `list-updates` keeps reading whatever the last dup left behind.
        ZYPPER_BIN="/usr/bin/zypper"
        if [[ ! -x "$ZYPPER_BIN" ]]; then
            echo "Error: $ZYPPER_BIN not found. Is zypper installed?" >&2
            exit 1
        fi
        exec "$ZYPPER_BIN" --non-interactive --no-color refresh
        ;;
    dup|update)
        ;;
    *)
        echo "Error: unsupported action '$ACTION'. Only 'dup', 'update', 'flatpak' and 'refresh' are allowed." >&2
        usage >&2
        exit 1
        ;;
esac

REFRESH=0
VENDOR_CHANGE=1
PKGS=()

for arg in "$@"; do
    case "$arg" in
        --refresh)
            REFRESH=1
            ;;
        --no-vendor-change)
            VENDOR_CHANGE=0
            ;;
        *)
            # Package names only: no dashes, no paths, no globs, no substitutions.
            if [[ "$arg" =~ ^[A-Za-z0-9][A-Za-z0-9._+-]*$ ]]; then
                PKGS+=("$arg")
            else
                echo "Error: invalid package name rejected: '$arg'" >&2
                exit 1
            fi
            ;;
    esac
done

if [[ "$ACTION" == "dup" && ${#PKGS[@]} -gt 0 ]]; then
    echo "Error: 'dup' does not take package names; use 'update' instead." >&2
    exit 1
fi

if [[ "$ACTION" == "update" && ${#PKGS[@]} -eq 0 ]]; then
    echo "Error: 'update' requires at least one package name." >&2
    exit 1
fi

ZYPPER_BIN="/usr/bin/zypper"
if [[ ! -x "$ZYPPER_BIN" ]]; then
    echo "Error: $ZYPPER_BIN not found. Is zypper installed?" >&2
    exit 1
fi

if [[ $REFRESH -eq 1 ]]; then
    # A failed refresh is not fatal: zypper dup will still use the cached metadata.
    "$ZYPPER_BIN" --non-interactive refresh || echo "Warning: repository refresh failed; continuing with cached metadata." >&2
fi

CMD=("$ZYPPER_BIN" --non-interactive)
if [[ "$ACTION" == "dup" ]]; then
    CMD+=(dup)
else
    CMD+=(update)
fi
CMD+=(--auto-agree-with-licenses)

if [[ $VENDOR_CHANGE -eq 1 ]]; then
    CMD+=(--allow-vendor-change)
else
    CMD+=(--no-allow-vendor-change)
fi

# Package names go after `--`: the name regex already rejects anything starting with a
# dash, and this keeps a future pattern change from turning a name into an option.
if [[ "$ACTION" == "update" ]]; then
    CMD+=(--)
    CMD+=("${PKGS[@]}")
fi

# Inhibit sleep/shutdown so a suspend mid-transaction cannot leave the system
# half-updated. Probed first: where logind is unreachable (containers, minimal
# installs) the wrapper fails before the command ever runs, which would silently
# turn every update into a no-op.
INHIBIT=0
if command -v systemd-inhibit >/dev/null 2>&1; then
    if systemd-inhibit --what=shutdown:sleep:idle \
        --who="zypper-updater" --why="probe" true >/dev/null 2>&1; then
        INHIBIT=1
    else
        echo "Warning: systemd-inhibit unavailable; running without an inhibitor lock." >&2
    fi
fi

run_cmd() {
    if [[ $INHIBIT -eq 1 ]]; then
        systemd-inhibit --what=shutdown:sleep:idle \
            --who="zypper-updater" \
            --why="Applying openSUSE Tumbleweed updates" \
            "$@"
    else
        "$@"
    fi
}

RC=0
run_cmd "${CMD[@]}" || RC=$?

# zypper's informational results above 100: 100/101 = patches available, 102 = reboot
# suggested, 103 = the package manager was replaced and the command must run again.
# Those all mean the transaction happened. Everything else is passed through unchanged:
#   104 ZYPPER_EXIT_INF_CAP_NOT_FOUND (a name did not match, abort in non-interactive mode)
#   105 ZYPPER_EXIT_ON_SIGNAL          (SIGINT/SIGTERM: the update was interrupted)
#   106 repositories skipped, 107 a %post script failed
# Folding 105 into 0 made an interrupted dup report "Update complete".
case "$RC" in
    0|100|101|102|103)
        exit 0
        ;;
    *)
        if [[ "$RC" -eq 105 ]]; then
            echo "Error: zypper was interrupted (SIGINT/SIGTERM); the update is incomplete." >&2
        fi
        exit "$RC"
        ;;
esac