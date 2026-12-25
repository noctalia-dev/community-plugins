# NixOS Updates

Shows what an update would bring, like `apt list --upgradable` on Debian:
the flake inputs that have new commits, the package versions of your NixOS
configuration that change with them (`brave 1.97.59 → 1.98.60`), and pending
Flatpak updates. The bar widget shows the count in a highlight color, the panel
the details.

Checking does not touch your configuration: `flake.lock` stays as it is, nothing
is built or installed. Updating is up to you, through the command you set for
the panel's **Update** button.

## Plugin

| Field | Value |
| --- | --- |
| ID | `dmopp/nixos-updates` |
| Entries | Bar widget: `updates`; panels: `panel` (compact), `details` (full list); service: `service` |

## Requirements

- `nix` with flakes (the plugin passes `--extra-experimental-features` for
  `nix-command` and `flakes` itself) and support for `nix flake update --output-lock-file` and
  `nix eval --reference-lock-file`. Tested with Nix 2.34.
- `sh`, `timeout`, `cat`, `cmp`, `cp`, `cut`, `grep`, `head`, `id`, `mv`,
  `readlink`, `rm`, `sed`, `stat`, `tail`, `tr` (a shell, coreutils, diffutils,
  grep, sed).
- Optional: `flatpak` for the Flatpak list; without it that section is left out.
- Optional: `tack` for configurations that pin inputs with tack (see
  [tack pins](#tack-pins)). Tested with tack 2.0.0.
- `systemd-run` for the update process scope (part of any systemd-based Linux installation).
- `systemctl`, `journalctl` and `nix-collect-garbage` for the **Clean up** button (systemd and Nix).
- `df` for the free space of the Nix store (coreutils), only where Noctalia's
  system monitor is not running; otherwise the plugin reads it from there.
- `du` and `nice` (coreutils) for the size of the whole store, unless
  `store_size` is off. Optional: `ionice` (util-linux) to run it at idle I/O
  priority; without it `du` runs with `nice` only.
- Optional: `xdg-open` to open changelogs and commit comparisons from the panels.

## Usage

1. Enable the plugin and add the bar widget `dmopp/nixos-updates:updates`.
2. Open the settings (Settings → Plugins → gear). **Flake directory** defaults
   to `/etc/nixos`; **NixOS configuration** defaults to the hostname.
3. Set **Update command** to whatever you use to update, for example
   `nix flake update --flake /etc/nixos && sudo nixos-rebuild switch --flake /etc/nixos && flatpak update -y`.
   It runs in a terminal from the panel's **Update** button.

The first check runs about a minute after the plugin starts when the last one
is older than the check interval; the result of the last check is kept across
restarts. After a failed check (no network yet, for instance) the plugin tries
again after 15 minutes, after each further failure in a row twice as long, up to
the check interval, and keeps showing the last known lists. A change of `flake.lock` or of a Flatpak installation (after you
updated) triggers a new check within about two minutes. A change of the
configuration alone does not; it shows with the next check or **Check now**. A
change of a setting the check depends on triggers one within a minute.

Left-click the widget for the panel:

- **Package changes**: every entry of `environment.systemPackages`, the kernel
  and the packages of Home Manager users (see below) whose version changes,
  appears or disappears. Packages are told apart by name, so a renamed one shows
  up as removed plus new.
- **Flatpak updates**: system and user installation, installed and new
  version (runtimes without a version show "new build").
- **Flake inputs with new commits**: old and new revision, source and commit
  dates.
- **Check now**, **Clean up** (see [Cleaning up](#cleaning-up)) and **Update**.

Above the lists, when they apply:

- **Restart needed**: the running kernel, initrd or kernel modules are not the
  ones of the current system, so the last update takes full effect only after a
  restart. Read from `/run/booted-system` and `/run/current-system` whenever
  `/run` changed (checked once a minute, so within a minute of a switch); the widget shows a restart glyph in the highlight color when nothing
  else is pending.
- **Download estimate**, on request only: **Estimate download size** asks
  `nix build --dry-run` what the updated system needs that is not in the Nix
  store yet: store paths to download with download and unpacked size, and
  derivations to build. While it runs, the button is disabled and shows the
  seconds and a progress bar against the duration of the last estimate (Nix
  reports no progress of its own). The result stays until a check finds a
  different updated lock, or the flake has that lock. It counts every store path,
  libraries and packages rebuilt with an unchanged version included, so it is
  much higher than the list, which shows versions like `apt list --upgradable`.
  The unpacked size is used on top of the current system until old generations
  are cleaned up.

Below the lists a block with Nix facts: the current generation of the system
and of Home Manager (where it has a profile) and how many older ones there are,
how much space the whole store takes, the closure size of the running system
(everything it needs in the store) and the free space of the file system
holding `/nix/store`. The store size needs `du` over every store path, see the
setting `store_size`.

Home Manager: as a NixOS module, the `home.packages` of all its users are part
of the package list without any setting. A standalone configuration in the same
flake (`homeConfigurations.<name>`) is compared too when you set
`home_configuration`.

Packages and Flatpaks come first, the inputs after.
The compact panel has one section open at a time, by default the first with
updates; a click on a section header opens it. The open section lists at most
seven packages, or five Flatpak or input rows, fewer while errors are shown, so
the facts and buttons below stay visible. Where it cuts the list, one
button says how many updates are hidden and opens the details window
("9 more · show all 17 updates", the same count as above). When everything
fits, the same button sits under the list ("Show all 8 updates in the
details") as long as an update is pending. The maximize button in the header
opens it as well: one table with name, installed and new
version and where to read the changes, plus a search field and a filter by
kind.

Changes column (a click on the row opens it; in the compact panel too):

- Packages: the package's `meta.changelog` from nixpkgs, often for exactly
  the new version; else the GitHub releases page when the homepage is a
  GitHub repository; else "No changelog".
- Flatpaks from Flathub: the app page, which lists the release notes.
  Runtimes have none.
- Inputs on GitHub, GitLab or Codeberg: the comparison of both revisions; else
  "No comparison available".

Plugins get no activation token, so whether the browser window comes to the
front is up to the compositor; it may open on another workspace.

```sh
noctalia msg panel-toggle dmopp/nixos-updates:panel
noctalia msg panel-toggle dmopp/nixos-updates:details
```

The count is the number of listed rows: package changes, Flatpak updates and
inputs with new commits. An input counts on its own because a package built
from it can get new commits without a new version number, so it would not show
up as a package change. A nixpkgs bump therefore counts as one more on top of
the packages it changes. While updates are pending, glyph and count take the
highlight color. The widget draws no surface of its own, so it keeps the
capsule style set for the bar. With **Fill the capsule with updates**, the
capsule itself takes the color instead, where Noctalia lets plugins set the
capsule fill (`barWidget.setCapsuleFill`) and the widget has a capsule of its
own; elsewhere glyph and count are colored. An error turns them to the error color and
crosses out the glyph (`package-off`; with a custom glyph, `alert-triangle`),
as both colors can be alike in a wallpaper theme. The reason shows up in the tooltip and the panel.

## tack pins

A configuration can pin its inputs with [tack](https://github.com/manic-systems/tack)
instead of, or next to, `flake.lock`. When `<flake_dir>/.tack/pins.lock.json`
exists, the plugin checks those pins too, with nothing to set:

- `tack update` runs on a copy of `.tack` in the plugin data directory
  (`TACK_DIR` points it there, its undo history goes there too), so your pins,
  lock and tack history stay as they are. Frozen pins stay frozen, as with
  `tack update`.
- Changed pins appear among the inputs, marked `tack` before their source.
  `ignored_inputs` applies to pin names as well.
- For the package comparison the updated pins are evaluated from a copy of the
  flake source as Nix sees it (`nix flake prefetch`; with a Git repository only
  tracked files), with the new `pins.lock.json`. Pins are no flake inputs, so
  `--reference-lock-file` cannot swap them.
- A flake whose inputs are all tack pins needs no `flake.lock`.
- `tack` has to be installed (`programs.tack.enable = true;`). Without it the
  panel says so and checks only the flake inputs.

`tack look` shows the same drift, but as text and without a lock to evaluate,
so the plugin cannot tell from it which package versions change.

Set **Update command** to include `tack update`, for example
`tack update && sudo nixos-rebuild switch --flake /etc/nixos`. tack looks for
its pins from the working directory upwards, and the terminal would start in
your home directory, so with tack pins the **Update** button runs the command
in `<flake_dir>`. If `.tack` belongs to root, use `sudo tack update` (sudo keeps
the directory).

## Settings

Plugin settings:

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `flake_dir` | `folder` | `/etc/nixos` | Directory with `flake.nix` and `flake.lock`, as an absolute path without `?` or `#`. Not written to. A symlink (`/etc/nixos` pointing at the repository elsewhere, say) is resolved first. Empty: only Flatpaks. |
| `nixos_configuration` | `string` | `""` | Attribute under `nixosConfigurations` to evaluate. Empty: the hostname. |
| `check_packages` | `bool` | `true` | Evaluate the configuration with the current and the updated lock and compare package versions; needed for the download estimate. |
| `flake_as_path` | `bool` | `false` | Advanced. Evaluate `path:<flake_dir>` instead of the Git repository, like `nixos-rebuild --flake path:…`. Only for a configuration that imports files Git does not track (a `hardware-configuration.nix` in `.gitignore`, for instance) and is built that way anyway: Nix then copies every file of the directory, untracked ones included, to the world-readable Nix store. |
| `home_configuration` | `string` | `""` | Advanced. Name under `homeConfigurations` of a standalone Home Manager configuration in the same flake, compared too. Not needed for Home Manager as a NixOS module. |
| `check_flatpak` | `bool` | `true` | List pending Flatpak updates of the system and user installations. |
| `check_interval_hours` | `int` | `6` | Hours between two checks (1-168). After a failed check sooner: 15 minutes, doubled with each further failure in a row. |
| `update_command` | `string` | `""` | Shell command for the **Update** button, run in a terminal when you press it, never on its own. With [tack pins](#tack-pins) it runs in `flake_dir`. Empty: the button opens the settings instead. |
| `cleanup_button` | `bool` | `true` | Show the **Clean up** button, see [Cleaning up](#cleaning-up). |
| `store_size` | `bool` | `true` | Show how much space the whole Nix store takes. `du` reads every store path for it, from a few seconds to minutes on a large store, at low priority (`nice`, `ionice`); it runs again only after the store changed, at most once a day, and right after the **Clean up** button's script finished. The last result is kept across restarts. Off: `du` never runs. |
| `terminal` | `string` | `""` | Terminal command the **Update** and **Clean up** buttons start their command with, e.g. `kitty --class nixos-updates -e`. Include the option your terminal needs to run a command. Give it its own window class or app id, then match that in a compositor window rule to float it without affecting other terminals. Empty: Noctalia's default terminal. |
| `github_token_file` | `file` | `""` | Optional. Path to a file with a GitHub token, see [GitHub rate limit](#github-rate-limit). The token itself never goes into the settings. |
| `notify` | `bool` | `true` | Notify when a check finds updates that were not pending before. |
| `ignored_inputs` | `string_list` | `[]` | Advanced. Input names left out of the input list. Packages they change are still listed. |

Widget settings:

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `glyph` | `glyph` | `package` | Glyph of the widget |
| `show_count` | `bool` | `true` | Show the number of updates |
| `show_zero` | `bool` | `false` | Show `0` when up to date |
| `hide_when_up_to_date` | `bool` | `false` | Hide the widget while nothing is pending and there is no error |
| `highlight_color` | `color` | `tertiary` | Color of glyph and count while updates are pending (errors: `error`) |
| `fill_capsule` | `bool` | `false` | Fill the widget's capsule with that color instead; needs a Noctalia version with `barWidget.setCapsuleFill`, otherwise glyph and count are colored |

## GitHub rate limit

`nix flake update` asks GitHub's API for the latest revision of each `github:`
input. Without a token GitHub allows 60 requests per hour per IP address, shared
by everything in your network. One check costs about one request per direct
input, so the default interval is far from the limit; it can be reached with
many checks in a row or other Nix use on the same address.

Nix does not fail then: it warns and reuses what it knew. The plugin treats this
as a failed check, shows the reason, keeps the last known lists and tries again
after 15 minutes, then at growing intervals. It does not claim "up to date" after a failed check. Note that a
plain `nix flake update` or your update command is affected the same way while
the limit is reached: it can finish without updating anything.

A token raises the limit to 5000 requests per hour. It is optional, and you do
not need one if you never see the error.

### Creating a token

Give it no access beyond what is public anyway, so that it is worth little if it
ever leaks:

1. Open [github.com/settings/personal-access-tokens/new](https://github.com/settings/personal-access-tokens/new)
   (a **fine-grained** token).
2. **Token name:** for example `noctalia-nixos-updates`. **Expiration:** keep it
   short, for example 90 days. The plugin tells you when GitHub rejects it.
3. **Resource owner:** your account. **Repository access:** **Public
   repositories**. Do not select private repositories: this plugin does not need
   them, and if your flake has private inputs, a separate token for those belongs
   in your own Nix setup.
4. **Permissions:** add none. Read access to public repositories is always
   included.
5. **Generate token** and copy it. GitHub shows it only once.

Store it with these commands. `read -rs` keeps it out of your shell history and
off the screen; paste it and press Enter:

```sh
install -d -m 700 ~/.config/noctalia-nixos-updates
(umask 077; IFS= read -rs token && printf '%s\n' "$token" > ~/.config/noctalia-nixos-updates/github-token)
```

Then set **GitHub token file** to `~/.config/noctalia-nixos-updates/github-token`.

Check that it works; this should print a limit of 5000. The token reaches `curl`
through stdin and stays off the command line:

```sh
printf 'header = "Authorization: Bearer %s"\n' "$(cat ~/.config/noctalia-nixos-updates/github-token)" | curl -s -K - https://api.github.com/rate_limit | grep -m1 '"limit"'
```

To remove it, delete the token on GitHub (same settings page), delete the file
and clear the setting.

Do not put the token into your NixOS configuration, `nix.settings` or anywhere
inside the flake: those end up in the Nix store, which every user can read.

### How the plugin handles the token

- Only the path is in the settings; the token stays out of `settings.toml` and
  anything exported from it.
- The file is refused, with a message and without being used, unless it is your
  own, has mode `600` or `400`, lies outside `flake_dir`, and its first line
  consists only of letters, digits and `_`. So it cannot add other Nix settings.
- It reaches only `nix flake update`, through that process's environment
  (`NIX_CONFIG`, `extra-access-tokens`), which other users cannot read, and never
  a command line. The evaluation of not yet accepted code (see Notes) runs
  without it.
- Nix sends it only to `github.com` and its API. It is not written to the plugin's
  files, not logged, and not sent anywhere by the plugin itself.

## Cleaning up

The **Clean up** button (setting `cleanup_button`, on by default) runs the
plugin's `scripts/cleanup.sh` in a terminal, only when you press it. It removes
only what nothing needs any more and follows your system's own cleanup rules
where there are some:

- **Nix store:** if NixOS cleans up on its own (`nix.gc.automatic`), the button
  starts that very service, `nix-gc.service`, so the rules from your
  configuration apply, such as `nix.gc.options = "--delete-older-than 14d"`.
  That removes old generations, and with them boot entries you could roll back
  to, exactly as the automatic run does. Without the service it runs only
  `nix-collect-garbage`, which deletes unused store paths but no generations.
- **Store optimisation:** `nix-optimise.service`, if `nix.optimise.automatic`
  created it.
- **Flatpak:** `flatpak uninstall --unused --noninteractive`, runtimes and
  extensions no installed app uses.

Starting the system services asks for your password through polkit, in the
terminal or your polkit agent. The terminal stays open with a summary until you
press Enter.

**Which generations it deletes is never the plugin's decision.** It does not
run `nix-collect-garbage -d` or `--delete-older-than` with an age of its own:
`-d` would delete every old generation at once, including the ones you keep to
roll back to after a bad update. With `nix.gc.automatic` your own
`nix.gc.options` decide, so pressing the button deletes what the next automatic
run would delete anyway, just earlier. Without it no generation is deleted at
all. To have old generations removed, configure that in NixOS, for example:

```nix
nix.gc = {
  automatic = true;
  dates = "weekly";
  options = "--delete-older-than 14d";
};
```

## IPC

```sh
noctalia msg plugin dmopp/nixos-updates:service all check    # check now
noctalia msg plugin dmopp/nixos-updates:service all update   # run the update command in a terminal
noctalia msg plugin dmopp/nixos-updates:service all estimate # estimate the download size
noctalia msg plugin dmopp/nixos-updates:service all cleanup  # run the cleanup in a terminal
```

## Notes

- **How the check works** (`scripts/check.sh`, started with `runStream` as it
  can take longer than the 60 s limit of `runAsync`):
  1. `nix flake update --flake <flake_dir> --output-lock-file <data>/new.lock`
     resolves every input to its latest revision and writes the result to the
     plugin data directory, not to `flake.lock`. With tack pins also
     `TACK_DIR=<data>/tack/.tack tack update` on a copy of `.tack`, which gives
     `<data>/pins-new.lock.json` (see [tack pins](#tack-pins)).
  2. `nix eval --json --no-write-lock-file --reference-lock-file <lock> '<flake_dir>#nixosConfigurations."<name>".config' --apply …`
     reads name, version, `meta.changelog` and `meta.homepage` of every
     `environment.systemPackages` entry and of `boot.kernelPackages.kernel`, once
     with `flake.lock` and once with `new.lock`, both with the configuration as
     it is at that moment, so that an edit of the configuration does not look
     like an update. When both locks are equal nothing is evaluated: there is
     nothing to update, and a configuration that no longer evaluates shows with
     the next update.
     The NixOS module of Home Manager adds `home.packages` of its users; with
     `home_configuration` the same runs for
     `homeConfigurations."<name>".config.home.packages`. With changed tack
     pins the second evaluation runs on `path:<data>/tree`, a copy of the flake
     source from `nix flake prefetch --json <flake_dir>` with the new
     `pins.lock.json`; the copy is removed after the check.
  3. Only on **Estimate download size** (`scripts/estimate.sh`):
     `nix build --dry-run --no-link … '<flake_dir>#nixosConfigurations."<name>".config.system.build.toplevel'`
     with the `new.lock` of the last check. Nothing is built; Nix asks the
     binary caches which store paths they have. 10 minute limit.
  4. `flatpak list` (with origin, for the Flathub link) and
     `flatpak remote-ls --system|--user --updates`.

  The script runs at low priority (`nice`). Every `nix` and `flatpak` call runs
  under `timeout` (10 minutes for the flake update, 10 per evaluation, 3 per
  Flatpak call) without stdin, so a stalled call cannot keep the script alive;
  the service gives a run up only after 90 minutes and ignores anything a given-up run still prints.
- **Security - unaccepted code is evaluated:** step 2 evaluates the Nix code of
  input revisions you have not accepted yet, automatically and in the
  background. Nix evaluation is pure here (no `--impure`), and the plugin
  overrides your `nix.conf` for these calls: `accept-flake-config = false`,
  `allow-unsafe-native-code-during-evaluation = false`, `max-jobs = 0` and no
  `builders`, so nothing is built. A build the evaluation asks for (import from
  derivation) can only come from a binary cache; otherwise the evaluation fails
  and the panel lists only the inputs. If you do not want this, turn off
  `check_packages`: then only the lock file is compared.
- **Security - links** (changelogs, releases, Flathub, commit comparisons) come
  from `flake.lock` and package metadata. Only plain `http://` / `https://` URLs
  are shown and opened, with a host that cannot be disguised and without
  whitespace or shell metacharacters; anything else (`file://`, paths, values
  starting with `-`) gets no link. Credentials and query strings of an input
  URL are not shown.
- **Network:** `nix` fetches the inputs' latest revisions (and, on the first
  evaluation of a new revision, its source) like `nix flake update` does, using
  your flake registry and binary caches; the download estimate, when you ask for it, queries the binary caches
  about the missing store paths (one small request each); `flatpak remote-ls`
  fetches the remotes' metadata. The plugin itself makes no HTTP requests. Automatic checks pause
  while `shell.offline_mode` is on; **Check now** and the IPC command still run.
- **CPU:** an evaluation of the NixOS configuration takes a few seconds to a
  minute, depending on the configuration. Without a newer lock nothing is
  evaluated.
- **tack:** `tack update` fetches the pins' latest revisions the way it does
  when you run it, with the GitHub token (if set) as `GITHUB_TOKEN` in its
  environment only. It runs with your `nix.conf`; the overrides above apply to
  the plugin's own `nix` calls.
- **Files read:** `<flake_dir>` through `nix`, directly `flake.lock` and
  `.tack/pins.lock.json` (copied with the rest of `.tack`), the
  optional token file, and
  `/var/lib/flatpak/.changed` and `~/.local/share/flatpak/.changed` (modification
  time only).
- **Files written:** by the plugin only in its data directory
  (`noctalia.pluginDataDir()`, owner only): `new.lock`, `packages-old.json`,
  `packages-new.json`, `home-old.json`, `home-new.json`, `dry-run.txt`, `estimate.lock`, `flatpak-installed.tsv`, `flatpak-updates.tsv`, `stderr`
  during a run, `store.json` with the last store size, `cleanup.done` for a moment
  after a cleanup, and `result.json` with the last result and the settings it was
  made with (of the token only the path). With tack pins also
  `pins-new.lock.json`, and during a run `tack/` (the copy of `.tack` and
  tack's history for it) and `tree/` (the copy of the flake source). `nix` also does what
  every flake command does: it copies `<flake_dir>` to the world-readable Nix
  store (for a Git repository only tracked files, otherwise the whole directory),
  stores fetched input sources there until the next garbage collection, and uses
  `~/.cache/nix`.
- **Processes:** `sh scripts/check.sh` (with the `nix`, `tack` and `flatpak`
  calls above), `sh scripts/estimate.sh` on **Estimate download size**, `xdg-open <url>` on a click on a row with a changes link, and the
  configured update command on **Update** and `sh scripts/cleanup.sh` on
  **Clean up**, each in a terminal (with `terminal` set,
  `systemd-run --user --scope --collect --quiet <terminal> sh -lc '<command>'`).
  The cleanup script runs `systemctl start nix-gc.service` /
  `nix-optimise.service` or `nix-collect-garbage`, `journalctl` (to show what was
  freed) and `flatpak uninstall --unused`. Once a minute, without a process, the
  free space of `/nix/store` is read from Noctalia's system monitor (`df` only
  where that does not run), and `/nix/var/nix/profiles` is
  listed to count system generations, the same for Home Manager in
  `~/.local/state/nix/profiles` or `/nix/var/nix/profiles/per-user/<user>`.
  Only after a change: `readlink -f` on the kernel, initrd and kernel-modules
  links of `/run/booted-system` and `/run/current-system` (when `/run` changed),
  `readlink` on the system and Home Manager profile
  (current generation, when its directory changed) and
  `nix path-info --closure-size /run/current-system` (when `/run` changed). Unless
  `store_size` is off: `nice -n 19 ionice -c 3 du -s -B1 /nix/store`, see the setting.
- Only packages listed in `environment.systemPackages`, the kernel and Home
  Manager's `home.packages` are compared, not their dependencies or services;
  the download estimate covers those. A package built from an input can get new commits without a new
  version number; then only the input is listed.
