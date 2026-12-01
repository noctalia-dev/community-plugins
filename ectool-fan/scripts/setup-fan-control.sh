#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# Fan-control setup for the samxu29/ectool-fan Noctalia plugin.
#
# Fan control on a Framework Laptop (or another ChromeOS-EC machine) goes
# through the embedded controller with `ectool`, which needs root (/dev/cros_ec is root-only). Rather than opening
# /dev/cros_ec to a group -- that would allow every EC command, including
# flashing -- this script:
#   1. installs ectool-fan-ctl, a root-owned helper that only accepts
#      `auto` and `duty <0-100>`, to /usr/local/bin,
#   2. adds a sudoers rule letting you run that one helper without a password.
#
# Usage:      sudo ./setup-fan-control.sh
# Uninstall:  sudo ./setup-fan-control.sh --uninstall
# Idempotent -- safe to re-run.
# ---------------------------------------------------------------------------
set -euo pipefail

if [ "${EUID}" -ne 0 ]; then
  echo "Error: run as root, e.g. sudo $0" >&2
  exit 1
fi

HELPER=/usr/local/bin/ectool-fan-ctl
SUDOERS_FILE=/etc/sudoers.d/90-noctalia-ectool-fan

if [ "${1:-}" = "--uninstall" ]; then
  rm -f "${SUDOERS_FILE}" "${HELPER}"
  echo "Removed ${SUDOERS_FILE} and ${HELPER}."
  exit 0
fi

TARGET_USER="${SUDO_USER:-${1:-}}"
if [ -z "${TARGET_USER}" ] || [ "${TARGET_USER}" = "root" ]; then
  echo "Error: could not determine the target user (run via sudo, not as raw root)." >&2
  exit 1
fi

ECTOOL_BIN="$(command -v ectool || true)"
if [ -z "${ECTOOL_BIN}" ]; then
  echo "Error: ectool not found on PATH. Install it first (on Arch: fw-ectool-git from the AUR)." >&2
  exit 1
fi

if [ ! -w /etc/sudoers.d ]; then
  echo "Cannot write to /etc/sudoers.d -- this looks like an immutable /etc (e.g. NixOS)." >&2
  echo "See this plugin's README.md for the declarative setup instead." >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# 1. The helper, with ectool's absolute path baked in so sudo's PATH never matters.
echo "Installing ${HELPER} (ectool: ${ECTOOL_BIN})..."
tmp_helper="$(mktemp)"
sed "s|@ECTOOL@|${ECTOOL_BIN}|" "${SCRIPT_DIR}/ectool-fan-ctl" >"${tmp_helper}"
install -o root -g root -m 0755 "${tmp_helper}" "${HELPER}"
rm -f "${tmp_helper}"

# 2. The sudoers rule, checked with visudo before it is put in place, since a
#    broken file under /etc/sudoers.d can lock sudo out entirely.
echo "Writing ${SUDOERS_FILE} for user ${TARGET_USER}..."
tmp_rule="$(mktemp)"
printf '%s ALL=(root) NOPASSWD: %s\n' "${TARGET_USER}" "${HELPER}" >"${tmp_rule}"
if ! visudo -cqf "${tmp_rule}"; then
  rm -f "${tmp_rule}"
  echo "Error: generated sudoers rule failed visudo validation; nothing installed." >&2
  exit 1
fi
install -o root -g root -m 0440 "${tmp_rule}" "${SUDOERS_FILE}"
rm -f "${tmp_rule}"

echo
echo "Done. The plugin can now change the fan without a password; no re-login needed."
