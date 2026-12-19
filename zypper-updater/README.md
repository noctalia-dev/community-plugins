# Zypper Updater — Noctalia plugin

Bar widget, pop-up panel and background service that track and apply system updates on
**openSUSE Tumbleweed / Leap**, plus Flatpak applications.

## Plugin

| Field | Value |
| --- | --- |
| ID | `hjtan9809/zypper-updater` |
| Version | 1.3.2 (`plugin_api = 43`) |
| Entries | Bar widget `widget`, panel `panel`, headless service `service` (no launcher entry) |


## Requirements

- openSUSE Tumbleweed or Leap with `zypper` (always present)
- `PackageKit` (`pkcon`) - needed for metadata refresh. `pkcon refresh` runs through
  `packagekitd`, which is allowed to write zypper's root-owned cache without a password.
  Without it the check still lists from the existing cache and says so.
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
| Flatpak, system installation | `sudo flatpak update -y --system <refs...>` (helper/polkit as fallback) |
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
| `Refresh Repo Metadata Before Checking` | `bool` | `true` | Run `pkcon refresh` (incremental, never `force`) before a check, so the list is not read from a stale root-owned cache. |
| `Allow Vendor Change` | `bool` | `false` | Pass --allow-vendor-change so packages may switch repository (needed for Packman, NVIDIA and other third-party repos on Tumbleweed). |


## Behaviour notes

- **Checks run unprivileged, but the cache is kept fresh.** `zypper list-updates` itself is
  called with `--no-refresh`, so it only reads `/var/cache/zypp` - a root-owned cache. That
  is why a check used to lag behind reality until you happened to run `sudo zypper dup`.
  With *Refresh Repo Metadata Before Checking* on (the default) the plugin refreshes that
  cache when it is older than an hour, and always on a manual check (panel button, widget,
  `noctalia msg ... check`).
- **How repository metadata is refreshed.** There is one route: `pkcon refresh`, never
  `pkcon refresh force`. PackageKit honours its own cache age and downloads each repo's
  `repomd.xml`, comparing checksums, so an unchanged repo set costs a few seconds instead of
  a full re-download. The client gets a generous 30-minute allowance instead of a short
  timeout - killing `pkcon` does not stop the job inside `packagekitd`, it only leaves the
  cache to land with nobody watching - so its exit code is the verdict, and the cache timestamps are only logged, because a refresh of an
  up-to-date repo set writes nothing at all. The success is also remembered
  (`last_refresh_ok`), so a check an hour later reuses it instead of refreshing again just
  because no file was touched. When the refresh fails the plugin lists whatever `zypper
  list-updates --no-refresh` can read from the cache and marks the result `metadata_stale`
  rather than pretending it is current.
- **A refresh waits for the lock it just took.** `packagekitd` can still hold the zypp lock
  for a moment after `pkcon` exits; the list that follows would then fail with *PackageKit is
  blocking zypper*, reporting a failure for a refresh that succeeded. The check waits up to
  20 seconds for the lock to clear, then lists anyway and shows the usual lock hint.
- **A stopped `pkcon` is not a failed refresh.** The host stops waiting for a child process
  at a ceiling of its own - 60 seconds here, however large a timeout is passed - but killing
  `pkcon` does not stop the transaction inside `packagekitd`: it keeps the zypp lock and
  keeps writing the cache. A killed `pkcon` is therefore treated as *still running*: the
  check waits for the lock to clear (up to 7 minutes), then judges the round by the cache
  timestamps and by `pkcon get-time refresh`, and only counts it as failed when neither
  moved. Before this, a kill was reported as a cut-short round, so a refresh that needed
  longer than a minute looked like it took three rounds and three clicks to work.
- **A slow first refresh is given time.** One refresh round has a wall-clock budget instead
  of a short per-command timeout: 20 minutes for the first round of a service session (cold
  cache, every repo from scratch) and 10 minutes afterwards, and that budget also caps
  `pkcon`'s own 30-minute allowance. Never leave the timeout out: with no timeout argument
  the host applies 5 seconds, which ends the refresh four seconds in - the journal then says
  `pkcon timed out` and every round looks cut short.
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
- **The terminal reports its exit code, and the panel shows the result.** Holding the
  window open only made the user dismiss it without telling the plugin anything. Every step
  now appends `"<kind> <exit code>"` to `last-run` in the plugin data directory as it
  finishes; the service reads that file (every 5 s while an update is pending, and on the
  60 s tick), then closes the terminal as usual. A non-zero code puts the step's failure in
  the panel - `zypper update failed (exit 104)` with the code's meaning - and a clean run
  re-checks immediately, refreshing the repositories as well when
  *Refresh Before Check* is on. A terminal that is closed before writing anything falls
  back to the lock-driven re-check after two minutes.
- **A Flatpak row updates in the installation it came from.** Rows are keyed
  `system:<ref>` / `user:<ref>`; a system row is deployed by root with `--system`, a user row
  by your own account with `--user`. An installation that lists nothing is not touched.
- **Flatpak and zypper ask for root the same way.** In a terminal both system commands run
  through `sudo`, so the password is typed once, in the window that shows the update, instead
  of a polkit dialog appearing over a terminal that is also running `sudo zypper dup`. The
  helper is the fallback when there is no `sudo`; a user installation needs neither.
- **A packagekitd lock is reported, never fought.** Reading `/var/cache/zypp` works while the
  lock is held, so "everything is up to date" and `sudo zypper dup` refusing to start can be
  true at the same time; the footer names the holder and says the list will follow. It does
  not offer to stop `packagekitd`: PackageKit is the plugin's own refresh route, and killing
  it would interrupt the very refresh being waited for. The lock is D-Bus owned and clears on
  its own - the panel keeps polling, so the line disappears by itself.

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
scripts/diagnose.sh                 reproduces the refresh route for troubleshooting
polkit/50-zypper-updater.rules      passwordless policy for wheel/sudo
```

## Changes in 1.3.2

- **The terminal's result is reported by the panel, not by a window waiting for Enter.**
  Each update step appends its exit code to `last-run` in the plugin data directory; the
  service polls it (5 s while an update is pending) and the walk-away step is gone.
  - A non-zero exit shows up as an error card: the failing step, its code, and what that
    code means (104 = not all packages found, 105 = interrupted, 107 = repositories
    skipped). Previously a failed `zypper dup` was indistinguishable from "an update that
    had nothing to do": the lock disappeared and the list came back clean.
  - A clean run re-checks at once, and with *Refresh Before Check* on it also refreshes
    the repositories - forced past the 15-second click gap, which exists for repeated
    clicks and not for "an update has just changed the system".
  - If the terminal is closed before writing anything, and no zypper transaction is
    running two minutes later, the old lock-driven re-check takes over.
- **The *Keep Terminal Open* setting is gone** from the manifest, both locales and the
  terminal command itself.

## Changes in 1.3.1

- **A `pkcon` the host stopped is treated as still running.** The host kills a child process
  at a 60-second ceiling whatever timeout is passed, but `packagekitd` keeps its transaction
  alive and keeps writing the cache. The check now waits for the lock to clear (up to seven
  minutes), then judges by the cache timestamps and `pkcon get-time refresh`, so a refresh
  that needed more than a minute no longer looks like it took three rounds to work. The
  journal prints how long the client was allowed and how long it actually lived.
- **No more *Stop PackageKit* button.** The lock hint stays - it explains why
  `sudo zypper dup` refuses to start while the list looks current - but the button and the
  `stop_packagekit` command are gone. With `pkcon` as the only refresh route, stopping
  `packagekitd` would interrupt the refresh the plugin just asked for.
- **Flatpak system updates use `sudo`, like zypper.** One password prompt, in the terminal
  that shows the update; the helper (polkit) is only the fallback when `sudo` is missing.
- **Shorter plugin description**, with the API level no longer repeated in it.

## Changes in 1.3.0

- **The refresh is judged by zypper's exit code.** The cache-timestamp second-guess is gone:
  an incremental refresh of an unchanged repo set writes nothing by design, and the old check
  turned exactly that case into "reported success but wrote nothing".
- **A successful refresh is remembered.** `state.zypper.last_refresh_ok` feeds the metadata
  age, so the panel no longer claims the metadata is old seconds after refreshing it, and
  the interval check does not refresh again within the freshness window. A manual click
  still asks the repositories every time.
- **Refresh goes through `pkcon refresh`, without `force`.** PackageKit's daemon writes
  zypper's root-owned cache without a password prompt and honours its own cache age, so a
  check on an unchanged repo set costs seconds. `force` is never passed. There is no
  *Use PackageKit as a Fallback* switch any more: it is the route.
- **Refresh-on-update removed.** *Refresh Metadata On Update* and the helper's `--refresh`
  flag are gone: `zypper dup`/`zypper update` refresh what they need by themselves, and a
  forced refresh before every update only added minutes.

## Changes in 1.2.9

- **Root-refresh leftovers removed.** The *Refresh as root* button, its `refresh_root`
  command, the terminal `sudo zypper refresh` flow and the `sudo -n` routes are gone.
- README no longer has a troubleshooting section; the behaviour notes carry what is needed
  to understand the plugin.

## Changes in 1.2.8

- **The panel now says who holds the zypper lock.** A check can read the cache perfectly
  while `sudo zypper dup` is refused with *PackageKit is blocking zypper*; that state is now
  reported next to the list, with a button that runs `sudo systemctl stop packagekit` in a
  terminal and re-checks by itself afterwards.

## Changes in 1.2.7

- **PackageKit is no longer called.** `pkcon refresh force` leaves `packagekitd` running with
  the zypp lock, after which every zypper call fails with *PackageKit is blocking zypper*.
  The refresh goes through the helper only.
- **A packagekitd lock is reported, not hidden.** The lock holder is read from
  `/proc/<pid>/comm`; when it is PackageKit the panel and the journal say
  `sudo systemctl stop packagekit` instead of treating it as "another update is running" and
  listing a stale cache. A `list-updates` that fails with the same message gets the same
  advice.

- **Flatpak: every installation is addressed explicitly.** A check that lists nothing in an
  installation no longer marks it as pending, a selection covering every visible row is
  passed on as refs instead of turning into "update everything", and every system path
  passes `--system` (the helper included) so an elevated run cannot land in root's own
  user installation.
- **Refresh exit codes are judged separately.** `zypper refresh` returning 105 (interrupted),
  106 (repositories skipped), 104 or 107 no longer counts as a finished refresh: the partial
  flag stays set and another round is scheduled, so an incomplete cache is not presented as
  current.
- **The panel closes only after the launch is confirmed.** A refused terminal launch leaves
  the panel open with the reason, and an error card now sits above the pending list instead
  of replacing it.
- **The heartbeat is published during checks**, so a slow refresh no longer trips the
  "background service is not running" hint.
- Settings text (both locales) and `diagnose.sh` were corrected; the diagnostic no longer
  prints the session bus address and asks you to redact the output before sharing it.

## Changes in 1.2.5

- **The terminal no longer closes on failure.** Update commands (and the root refresh) end
  with `; rc=$?; printf ...; read -r _`, so the window shows `[zypper-updater] exit code N`
  and waits for Enter. A terminal that closed right after the password prompt is what this
  fixes: the command had already failed and took its output with it.
- **A refresh round can no longer steal the lock from a terminal update.** While a terminal
  update is pending (30 minutes, or while `/run/zypp.pid` is held) checks only re-read the
  cache instead of refreshing - which is what produced `System management is locked` right
  after authentication.
- New setting *Keep Terminal Open* (default on) to restore the old behaviour; removed
  again in 1.3.2, which reads the exit code from a file instead.

## Changes in 1.2.4

- **Another zypper-updater copy is called out.** State carries the id of the plugin that
  wrote it; when it is not `hjtan9809/zypper-updater` the panel says which one it is. This is
  what a leftover `strob3/zypper-updater` (the Fedora original) or a second install looks
  like, and it makes "Check" appear to do nothing.
- `scripts/diagnose.sh` lists every installed copy and every `[plugin_settings."*zypper-updater*"]`
  block, and warns when there is more than one.

## Changes in 1.2.3

- **The panel reports the metadata state itself**: the footer shows how old the repository
  metadata is (and offers *Refresh as root*) once it is more than 15 minutes old, so "no
  updates" can be told apart from "old data" without reading the journal.
- **Service and plugin version are compared**: the panel warns when the running service is a
  different version than the installed manifest, which is what two side-by-side copies look
  like.
- The service publishes its version and the current metadata age in the shared state.

## Changes in 1.2.2

- **A click always asks the repos.** The 120 s / 900 s debounce on manual checks is gone
  (only presses within 15 seconds of a *successful* refresh are collapsed). Previously a
  press shortly after an earlier round did nothing at all - no refresh, no error, the same
  stale list, which is indistinguishable from "no updates".
- **Every decision is logged**: interval skips, click collapses, the package count zypper
  returned, and each refresh route's outcome. Silence in the journal is no longer a
  possible answer.
- Exhausted refresh rounds no longer swallow a manual click; it starts a new budget.

## Changes in 1.2.1

- **Refresh results are verified, not taken on trust.** Cache freshness now looks at the
  newest file under `/var/cache/zypp` instead of the `raw` directory's own mtime, which a
  refresh inside `raw/<alias>/` never updates. An attempt that reports success without
  moving that timestamp (another cache directory, for instance) is logged and the next route
  is tried.
- **`sudo -n zypper refresh` is a route of its own** when the helper is not installed, so a
  machine with passwordless sudo is no longer dependent on PackageKit alone.
- **Refresh as root**, a button in the stale-metadata hint: runs `sudo zypper refresh` in a
  terminal and re-reads the cache until it shows up, without running the routes that already
  failed.
- The failure text in the footer now says what to do instead of only what went wrong.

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
