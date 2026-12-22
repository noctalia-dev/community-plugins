# Libre Glucose

Keeps your current FreeStyle Libre glucose level and trend arrow always in view on the
Noctalia bar, read from LibreLinkUp. The widget is colour-coded by range and turns grey
when the data is stale or the connection is lost.

![Libre Glucose in the bar](thumbnail.webp)

## Plugin

| Field | Value |
| --- | --- |
| ID | `frigaut/libre-glucose` |
| Entries | Bar widget: `glucose`; service: `fetcher` |

## Requirements

- `libsecret`: provides `secret-tool`, used to read the LibreLinkUp password from your
  Secret Service keyring (GNOME Keyring, KWallet, KeePassXC…). On Debian/Ubuntu the
  command is in `libsecret-tools`. A running Secret Service provider is required.
- A **LibreLinkUp** (follower) account that follows the sensor wearer, including yourself.
  This is the account of the LibreLinkUp app, not of the LibreLink app the sensor is
  paired with.

## Usage

1. Store your LibreLinkUp password in the keyring. `secret-tool` prompts for it without
   echoing it:

   ```sh
   secret-tool store --label="LibreLinkUp" service librelinkup account you@example.com
   ```

2. Enable the plugin, then open **Settings → Plugins → Libre Glucose** and enter the same
   email in **LibreLinkUp email**.
3. Add the **Libre Glucose** widget (`frigaut/libre-glucose:glucose`) to a bar from
   **Settings → Bar**.

The widget shows the value and the sensor's own trend arrow (↓ ↘ → ↗ ↑), for example `6.4 ↗`.
Default colours (mmol/L):

| Reading | Colour |
| --- | --- |
| below 3.9 | red |
| 3.9 – 9.9 | green |
| 10.0 – 12.9 | yellow |
| 13.0 and above | orange |
| last reading older than 10 min, or 3 failed polls in a row | grey (last value kept) |

The colour follows the value as displayed, so `10.0` is always yellow. Hover for details
(mmol/L and mg/dL, trend, reading time and age, error reason). **Left click** forces a refresh.
**Middle click** opens the widget settings.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `email` | `string` | `""` | LibreLinkUp account email; also the `account` attribute of the keyring entry. |
| `patient_id` | `string` | `""` | Advanced. Which followed person to show; empty uses the first connection. |
| `poll_seconds` | `int` | `60` | Seconds between polls (30–900). |
| `stale_minutes` | `int` | `10` | Grey out when the latest reading is older than this many minutes. |
| `units` | `select` | `mmol` | Display `mmol` (mmol/L, one decimal) or `mgdl` (mg/dL). Thresholds stay in mmol/L. |
| `color_style` | `select` | `text` | `text` colours the value and arrow; `background` fills the widget instead. |
| `low` | `double` | `3.9` | mmol/L; readings below are shown in the low colour. |
| `high` | `double` | `10.0` | mmol/L; readings at or above are shown in the high colour. |
| `very_high` | `double` | `13.0` | mmol/L; readings at or above are shown in the very-high colour. |
| `color_low` | `color` | `#e5484d` | Advanced. Low colour. |
| `color_in_range` | `color` | `#46a758` | Advanced. In-range colour. |
| `color_high` | `color` | `#f5d90a` | Advanced. High colour. |
| `color_very_high` | `color` | `#f76b15` | Advanced. Very-high colour. |
| `color_stale` | `color` | `#8b8d98` | Advanced. Colour when there is no recent data. |

## IPC

```sh
noctalia msg plugin frigaut/libre-glucose:fetcher all refresh   # poll now, and retry a paused login
noctalia msg plugin frigaut/libre-glucose:fetcher all logout    # forget the cached login token
```

## Notes

- **Network:** HTTPS requests to `api.libreview.io`, or the regional `api-<region>.libreview.io`
  host it redirects to. It logs in (`/llu/auth/login`) only when needed and polls
  `/llu/connections` every `poll_seconds`. One background service polls for all bars.
- **Credentials:** the password is never stored in a file or in Noctalia settings. It is read
  with `secret-tool lookup service librelinkup account <email>` only when a login is needed.
  After changing it in the keyring, click the widget to retry.
- **Files written:** `session.json` (mode 0600) in the plugin data directory holds the
  login token, its expiry, the account email, the regional API host and a SHA-256 hash of the account id, so the
  plugin need not log in on every poll or shell restart.
- **Account safety:** a rejected login, or a Terms-of-Use or Privacy-Policy prompt pending in
  the LibreLinkUp app, pauses automatic retries to avoid locking the account. Fix the cause,
  then click the widget. Network and API errors back off exponentially up to 15 minutes, and
  HTTP 429 waits at least 5 minutes.
- **Debugging:** service messages go to the Noctalia log
  (`grep libre-glucose ~/.cache/noctalia/noctalia.log`).

## Disclaimer

This plugin is an independent community project. It is **not affiliated with, endorsed by,
or supported by Abbott** (or Abbott Diabetes Care). FreeStyle Libre, LibreLinkUp and
LibreView are trademarks of Abbott.

The plugin uses LibreView endpoints the way the official mobile apps do. That API is
**not publicly documented**: it can change or break without notice, and Abbott may
restrict, suspend or terminate access for accounts it considers to be used unusually.

The software is provided **as is**, without warranty of any kind (see the MIT licence).
The author accepts **no liability** for failed logins, delayed, missing or incorrect
readings, account restrictions, service outages, or any other consequence of its use.
It is a desktop convenience, **not a medical device, and not meant for medical
decisions**. Always use your sensor, reader or phone app, or other clinician-approved
tools for treatment choices.
