# Zypper Updater — Noctalia plugin

Bar widget, pop-up panel and background service that track and apply system updates on
**openSUSE Tumbleweed / Leap**, plus Flatpak applications.
![screenshot](./assets/screenshot.png)
## Plugin

| Field           | Value                         |
| --------------- | ----------------------------- |
| ID              | `hjtan9809/zypper-updater` |
|  Entries | Bar widget: `widget`; panel: `panel`; service: `service` |
| Launcher Prefix | `/zypper-updater`             |

## Requirements

- openSUSE Tumbleweed or Leap with `zypper` (always present)
- `polkit` / `pkexec` (present in a default desktop install)
- `flatpak` — optional; Flatpak checks are skipped when it is not installed
- A user in the `wheel` group (openSUSE's administrative group) for passwordless updates

## Install

1. Copy this directory into one of the plugin source directories configured in
   Noctalia (Plugins → Sources; a `kind = "path"` source pointing at a local folder works).
2. Install the privileged helper and the polkit rule **once**:

   ```bash
   cd zypper-updater
   sudo ./scripts/install.sh
   ```

   This writes `/usr/local/bin/zypper-updater-helper` and
   `/etc/polkit-1/rules.d/50-zypper-updater.rules`. Remove both with
   `sudo ./scripts/install.sh --uninstall`.
3. Enable the widget in Noctalia and pick the icon you want.

## Usage

```sh
noctalia msg panel-toggle hjtan9809/zypper-updater:panel
```

| Selection | Command |
| --- | --- |
| Everything selected | `zypper --non-interactive dup --auto-agree-with-licenses --allow-vendor-change` |
| Some packages skipped | `zypper --non-interactive update <selected...> --auto-agree-with-licenses --allow-vendor-change` |
| Flatpak | `flatpak update -y` |

`dup` is the supported way to update Tumbleweed. Skipping individual packages is expressed
as an explicit `update` of the rest, because zypper has no `--exclude` option for `dup`
(and package locks are persistent system state, which a toggle in a panel should not
silently create). Prefer "Update All" on Tumbleweed.

With **Run Updates in Terminal** enabled (the default) the command runs in your terminal
emulator via `sudo`; otherwise it runs in the background through `pkexec` and the helper.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `Check Interval (Minutes)` | `int` | `30` | How often to automatically check for updates in minutes (0 to disable). |
| `Enable Zypper` | `bool` | `true` | Check for and manage openSUSE system package updates with zypper. |
| `Enable Flatpak` | `bool` | `true` | Check for and manage Flatpak application updates. |
| `Include Flatpak Runtimes` | `bool` | `false` | Include Flatpak runtime and extension updates alongside applications. |
| `Show Widget When Clean` | `bool` | `true` | Show the bar widget even when there are no pending updates. |
| `Notify On New Updates` | `bool` | `true` | Send a desktop notification when new pending updates are found. |
| `Run Updates In Terminal` | `bool` | `true` | Launch update commands inside a terminal emulator instead of running in background with polkit. |
| `Refresh Metadata On Update` | `bool` | `false` | Run 'zypper refresh' before updating, forcing repository metadata to be re-downloaded. |
| `Allow Vendor Change` | `bool` | `true` | Pass --allow-vendor-change so packages may switch repository (needed for Packman, NVIDIA and other third-party repos on Tumbleweed). |

## Behaviour notes

- **Checks run unprivileged.** `zypper list-updates` is called with `--no-refresh` so it
  reads the on-disk metadata cache instead of trying to write under `/var/cache/zypp`.
  That cache is refreshed by `zypper dup` / `zypper refresh` (or by enabling
  *Refresh Metadata on Upgrade*).
- **No download-size figures for system packages.** zypper only reports sizes inside a
  privileged dry-run transaction, so package rows show the version transition
  (`132.0-1.1 → 133.0-1.1`) instead. Flatpak sizes are real and still shown.
- **Reboot hint.** Taken from `zypper needs-rebooting` (exit 102), `/run/reboot-needed`,
  and a comparison of the running kernel with the newest installed `kernel-default`.
  Tumbleweed ships no patches, so zypper's own reboot flag rarely fires — the kernel
  comparison is what usually triggers the banner after a kernel update.
- **Old → new versions** come straight from `zypper list-updates`, which reports the
  installed version as `edition-old` alongside the candidate `edition` — no extra rpm call.
- **The list is rebuilt after every update.** A terminal update is fire-and-forget — the
  plugin cannot see when `zypper dup` exits — so the moment the command is launched the
  affected section is emptied and the result is re-read on the next timer tick. While
  zypper still holds its lock the check reports "locked", which is treated as *still
  updating* rather than an error, and the check is retried every minute for up to 40
  minutes. This is what keeps a finished update from leaving ghost rows behind.
- **Last-updated time** comes from rpm: the newest `%{INSTALLTIME}` across installed
  packages, so a manual `zypper dup` counts too. `/var/log/zypp/history` would be the
  precise record but it is `0640 root:root` on Tumbleweed (it can carry repo URLs with
  credentials), so an unprivileged plugin cannot read it.

- **Vendor-change candidates are opt-in.** `zypper list-updates` hides packages that can only be
  updated by switching them to another repository; the plugin used to always pass `--all`, so
  rebuilds from third-party repos (Packman, NVIDIA, `home:` projects, OBS repos) showed up as
  permanent "updates" that `zypper dup` never applies. The *Include Vendor-Change Candidates*
  setting turns them back on; it is off by default, which matches what the terminal reports.
- **zypper and Flatpak are independent steps.** They are chained with `;`, not `&&`, so a failing
  `zypper dup` no longer silently keeps `flatpak update` from running.

## Troubleshooting

**Stuck on "Checking for updates…"** — a check cycle spans several subprocesses. It is
bounded to 120 s and then reports `Checking for updates timed out`, but you can check by
hand with the exact commands the service runs:

```bash
zypper --non-interactive --xmlout --no-color --no-refresh list-updates --all; echo "exit=$?"
zypper --non-interactive --xmlout --no-color --no-refresh list-updates --all | grep -m2 'edition-old'
zypper --quiet needs-rebooting; echo "exit=$?"
uname -m; uname -r
sudo tail -n 600 /var/log/zypp/history | tail -3   # root-only file; the plugin does not read it
```

- `exit=0` and either `<update …/>` entries or an empty `<list-updates/>` → output shape is fine.
- Hangs on "Loading repository data…" → metadata cache problem; run `sudo zypper refresh`.
- `System management is locked` / `exit=7` → another zypper or YaST transaction is running.
- Nothing printed at all → command not found in the plugin's PATH; check `command -v zypper`.

**`exceeded its CPU budget`** — Noctalia aborts a plugin callback that spends too long.
zypper's XML for a big update run can pass a megabyte, so the response is parsed in
140 KB slices, each continued from a fresh callback; a normal-sized run still parses in
one pass. If you see this message again, note that the package count reported there is
what got through before the abort.

**The Flatpak section reports 0 while `flatpak update` wants hundreds of megabytes** —
runtime updates (`org.gnome.Platform`, …) are hidden unless "Include Flatpak runtimes" is
on, and the section header then shows how many are hidden. Enable that setting to list and
update them. The plugin asks for everything once (`--updates --all`, debug extensions
dropped) and filters locally, so the numbers line up with what `flatpak update` reports.

**Flatpak rows show an app id instead of a name** — `flatpak remote-ls --updates` only
reports a display name when appstream data is present; otherwise the `name` column is empty
and the app id is used as the title (the subtitle then shows branch and origin instead of
repeating the id). Output is read as tab-separated `--columns` fields, not JSON: the JSON
key names are not a documented interface and vary between flatpak builds.

Progress and timings are written with `print`, so start Noctalia from a terminal
(`journalctl --user -b | grep zypper-updater` usually has it too) and watch
`[zypper-updater] check started` / `check watchdog fired`.

After replacing `service.luau`, disable and re-enable the plugin (or restart the shell) so
the new service is loaded.

## Files

```
plugin.toml                         manifest, settings, entries
service.luau                        background checker / updater
panel.luau                          pop-up panel
widget.luau                         bar widget
translations/en.json, zh.json       strings
scripts/zypper-updater-helper.sh    privileged helper (dup/update only)
scripts/install.sh                  installs helper + polkit rule
polkit/50-zypper-updater.rules      passwordless policy for wheel/sudo
```

## License

MIT.