# Zypper Updater — Noctalia plugin

Bar widget, pop-up panel and background service that track and apply system updates on
**openSUSE Tumbleweed / Leap**, plus Flatpak applications.

## Plugin

| Field | Value |
| --- | --- |
| ID | `hjtan9809/zypper-updater` |
| Version | 1.2.0 (`plugin_api = 43`) |
| Entries | Bar widget `widget`, panel `panel`, headless service `service` (no launcher entry) |


## Requirements

- openSUSE Tumbleweed or Leap with `zypper` (always present)
- `PackageKit` — **optional**. It is only the last-resort metadata refresh route; see
  *How repository metadata is refreshed* below. Without it the plugin still works, as long
  as the helper or `sudo -n` is available.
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
| Everything selected | `zypper --non-interactive dup --auto-agree-with-licenses` |
| Some packages skipped | `zypper --non-interactive update --auto-agree-with-licenses -- <selected...>` |
| Flatpak, system installation | `sudo flatpak update -y <refs...>` (helper when installed) |
| Flatpak, per-user installation | `flatpak update -y --user <refs...>`, never elevated |

Package names always come after `--`: shell quoting keeps an argument in one piece, it does
not stop zypper from reading a name that begins with `-` as an option.

`--allow-vendor-change` is appended to both zypper forms when *Allow Vendor Change* is on.

`dup` is the supported way to update Tumbleweed. Skipping individual packages is expressed
as an explicit `update` of the rest, because zypper has no `--exclude` option for `dup`
(and package locks are persistent system state, which a toggle in a panel should not
silently create). Prefer "Update All" on Tumbleweed.

With **Run Updates in Terminal** enabled (the default) the command runs in your terminal
emulator via `sudo`; otherwise it runs in the background through `pkexec` and the helper.

Flatpak has two installations and they need opposite treatment. A *system* installation
(`/var/lib/flatpak`) can only be deployed by root: as a normal user flatpak asks polkit for
`org.freedesktop.Flatpak.update` and a plain session usually answers `Flatpak system
operation Deploy not allowed for user`. A *per-user* installation
(`~/.local/share/flatpak`) must **not** be elevated - `sudo flatpak update` would look at
root's own installation, which normally does not exist, so a user app listed in the panel
could never update through it.

The check therefore lists both installations (`flatpak remote-ls --updates` once with
`--system`, once with `--user`) and remembers the installation on every row. Updates are
split the same way: system rows go through the helper (or `sudo` in terminal mode), user
rows run as you with `--user`. The two commands are chained with `;`, as are the zypper and
Flatpak steps, so one failing does not cancel the other.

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
| `Include Vendor-Change Candidates` | `bool` | `false` | Also list packages that are only updatable by switching repository (`list-updates --all`). |
| `Refresh Repo Metadata Before Checking` | `bool` | `true` | Refresh the root-owned metadata cache before a check (helper first, PackageKit as fallback). |
| `Refresh Metadata On Update` | `bool` | `false` | Run 'zypper refresh' before updating, forcing repository metadata to be re-downloaded. |
| `Allow Vendor Change` | `bool` | `false` | Pass --allow-vendor-change so packages may switch repository (needed for Packman, NVIDIA and other third-party repos on Tumbleweed). |


## Behaviour notes

- **Checks run unprivileged, but the cache is kept fresh.** `zypper list-updates` itself is
  called with `--no-refresh`, so it only reads `/var/cache/zypp` - a root-owned cache. That
  is why a check used to lag behind reality until you happened to run `sudo zypper dup`.
  With *Refresh Repo Metadata Before Checking* on (the default) the plugin refreshes that
  cache when it is older than an hour, and always on a manual check (panel button, widget,
  `noctalia msg ... check`).
- **How repository metadata is refreshed.** In order: `pkexec
  /usr/local/bin/zypper-updater-helper refresh`, then `sudo -n` with the same helper, then
  `pkcon refresh force`. The first two are `zypper refresh`, which only downloads each
  repo's `repomd.xml` and compares checksums, so an unchanged repo costs a few KB. PackageKit
  is the password-free route on machines without the helper, but it ignores checksums and
  re-downloads everything, which is minutes instead of seconds on a full repo set - it is the
  fallback, not the default. With PackageKit absent the plugin still checks; when no route
  succeeds it lists whatever `zypper list-updates --no-refresh` can read from the cache and
  marks the result `metadata_stale` rather than pretending it is current.
- **A slow first refresh is given time.** One refresh round has a wall-clock budget instead
  of a short per-command timeout: 20 minutes for the first round of a service session (cold
  cache, every repo from scratch) and 10 minutes afterwards. The budget is split across the
  attempts, so one hung mirror cannot starve the fallbacks.
- **A failed or cut-short refresh is retried twice.** If a round fails, or if our own
  timeout kills it halfway, the panel keeps its result and says so, and the timer runs
  another round a minute later - up to three rounds in total. A fresh button press restarts
  that budget, and an hour after a failed series the budget reopens by itself. A refresh
  that only *partially* wrote the cache is used for the list (it is better than nothing) but
  is flagged `metadata_partial` and finished by the queued round.
- **Refreshing never fights a running update.** `/run/zypp.pid` tells us whether zypper
  holds its lock; while it does, the plugin skips the refresh entirely and only lists the
  cache. Before 1.1.0 every such attempt failed with "System management is locked" and was
  recorded as a metadata error that then stuck in the panel.
- **No download-size figures for system packages.** zypper only reports sizes inside a
  privileged dry-run transaction, so package rows show the version transition
  (`132.0-1.1 → 133.0-1.1`) instead. Flatpak sizes are real and still shown.
- **Reboot hint.** Three sources, in this order: `/run/reboot-needed`, `zypper
  needs-rebooting` (exit 102), and the newest `kernel-default`'s `INSTALLTIME` compared
  with the boot time derived from `/proc/uptime`. If the kernel was installed *after* this
  boot, the banner stays until you actually boot into it. Versions are never compared as
  strings (`uname -r` reports `6.18.1-1-default` while rpm reports `6.18.1-1.1`), which is
  what used to make the banner stick around forever.
- **Old → new versions** come straight from `zypper list-updates`, which reports the
  installed version as `edition-old` alongside the candidate `edition` — no extra rpm call.
- **The list is rebuilt after every update.** A terminal update is fire-and-forget — the
  plugin cannot see when `zypper dup` exits — so the moment the command is launched the
  affected section is emptied and the result is re-read on the next timer tick. While
  zypper still holds its lock the check is treated as *still updating* rather than an error,
  and retrying is bounded by wall clock (90 minutes), not by a minute budget a slow dup can
  exhaust. A clean check ends the loop and clears the busy state.
- **Buttons never go dead.** A state stuck on "updating" (terminal already finished, no
  callback ever arrived) used to disable the refresh button, and the panel then looked
  frozen. The refresh button is now always clickable unless a check is literally running,
  the footer says *"The update has been marked as running for a while…"* after 15 minutes,
  and opening the panel in that state asks the service for a check once.
- **Last-updated time** comes from rpm: the newest `%{INSTALLTIME}` across installed
  packages, so a manual `zypper dup` counts too. `/var/log/zypp/history` would be the
  precise record but it is `0640 root:root` on Tumbleweed (it can carry repo URLs with
  credentials), so an unprivileged plugin cannot read it.
- **Vendor-change candidates are opt-in.** `zypper list-updates` hides packages that can only be
  updated by switching them to another repository; the plugin used to always pass `--all`, so
  rebuilds from third-party repos (Packman, NVIDIA, `home:` projects, OBS repos) showed up as
  permanent "updates" that `zypper dup` never applies. The *Include Vendor-Change Candidates*
  setting turns them back on; it is off by default, which matches what the terminal reports.
- **Exit codes are read, not assumed.** `zypper`'s informational results above 100 are
  accepted (100/101 = patches, 102 = reboot suggested, 103 = the package manager was
  replaced and the command has to run again). 104 (a requested package name did not match,
  which aborts a non-interactive run) and 105 (`SIGINT`/`SIGTERM` - the update was
  interrupted) are reported as failures, because they mean the transaction did not finish.
  A failed update also keeps its message on screen: the immediate re-check is skipped on
  failure instead of overwriting the error with a fresh list.
- **A missing terminal is reported.** `runInTerminal` says whether a terminal could be
  started. If it could not, the selection and the lists stay as they were and the panel
  shows an error, instead of claiming an update is running.
- **zypper and Flatpak are independent steps.** They are chained with `;`, not `&&`, so a failing
  `zypper dup` no longer silently keeps `flatpak update` from running.

## Troubleshooting

**Buttons seem to do nothing.** The panel states it when the service heartbeat is older than
three minutes. Check the journal first:

```bash
journalctl --user -b --no-pager | grep zypper-updater
```

A working install prints `service starting (v1.2.0, id hjtan9809/zypper-updater)`.
Two copies of the plugin installed side by side is the other classic:
`grep -rn "zypper-updater" ~/.local/state/noctalia/settings.toml`.

**The check sits on "Refreshing repository metadata".** That is the slow path doing real
work; each round is logged with its number and budget:

```bash
journalctl --user -b --no-pager | grep -e "refreshing repository metadata" -e "refresh round" -e "retrying the metadata refresh"
```

Run `./scripts/diagnose.sh` to reproduce the three refresh routes by hand (exit codes,
timings and the cache timestamp are printed).

**Still showing updates after `sudo zypper dup` in the terminal.** Open the panel: if the
footer hint is there, press refresh. The service re-checks by itself every minute while
zypper holds `/run/zypp.pid`, and stops as soon as a check comes back clean.

## Translations

`translations/` uses the language ids Noctalia itself ships, matched **exactly** against the
configured shell language: `en.json`, `zh-Hans.json`. A file named `zh.json` or `zh-CN.json`
is never read (the loader does not resolve locale aliases); a traditional Chinese file has
to be `zh-Hant.json`. Missing keys fall back to `en.json`.

```toml
# ~/.local/state/noctalia/settings.toml
language = "zh-Hans"
```

## Files

```
plugin.toml                         manifest, settings, entries
service.luau                        background checker / updater
panel.luau                          pop-up panel
widget.luau                         bar widget
translations/en.json, zh-Hans.json  strings
scripts/zypper-updater-helper.sh    privileged helper (refresh/dup/update/flatpak)
scripts/install.sh                  installs helper + polkit rule
scripts/diagnose.sh                 reproduces the refresh routes for troubleshooting
polkit/50-zypper-updater.rules      passwordless policy for wheel/sudo
```

## Changes in 1.2.0

- Flatpak is checked and updated per installation: system rows are deployed by root (helper
  or `sudo`), per-user rows with `flatpak update --user` and no elevation. Previously the
  mere presence of `/var/lib/flatpak` sent everything through `sudo`, so a user-installed
  app could be listed but never updated.
- zypper exit 105 (interrupted by `SIGINT`/`SIGTERM`) and 104 (requested package not found)
  are failures now; 105 used to end in an "Update Complete" notification.
- Package names are validated where they are parsed *and* where they are handed to the
  privileged side, and they are separated from options with `--`, in both the direct and the
  helper path.
- A terminal that cannot be started no longer leaves the panel in "updating": the lists and
  the selection are kept and the error is shown.
- A failed update keeps its error message instead of being re-checked away in the same tick.

## Changes in 1.1.0

- First refresh of a session gets a 20-minute budget (10 minutes for later rounds) instead
  of a 2-minute per-command timeout, so a cold cache on a slow mirror can actually finish.
- A failed or timed-out refresh is retried automatically, twice, one round per timer tick.
- Refresh attempts are skipped while zypper holds its lock, and a partially written cache is
  marked `metadata_partial` instead of being trusted blindly.
- A manual check no longer skips the refresh when the previous round failed - that was why a
  second button press kept reporting the same empty list.
- The post-update re-check is bounded by wall clock (90 minutes) and no longer burns its
  budget while the update is still running; a clean check clears the busy state.
- The refresh button stays clickable while an update lingers, and a 15-minute stale
  "updating" state is called out in the footer.
