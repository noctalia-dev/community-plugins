# Phone Connect verification

## Automated checks

Run from the repository root:

```sh
python3 -m unittest discover -s phone-connect/tests -p 'test_*.py'
lua phone-connect/tests/messaging.lua phone-connect
lua phone-connect/tests/connection.lua phone-connect
lua phone-connect/tests/panel.lua phone-connect
lua phone-connect/tests/regressions.lua phone-connect service
lua phone-connect/tests/regressions.lua phone-connect panel
noctalia plugins lint phone-connect
git diff --check
```

For the shared manifest validator, follow the
[repository validation instructions](../README.md#manifest-validation).

The suites use synthetic data and mocked process/D-Bus interfaces. They never
send SMS messages, dismiss notifications, or change phone settings.

| Suite | Coverage |
|-------|----------|
| `test_bridge.py` | Current and legacy typed message tuples, Unicode, attachments, pagination, thread replies, expired notification signals/snapshots, offline actions and sanitized GLib errors. |
| `test_bridge.py` contacts | Folded vCards, quoted-printable soft lines, base64 names, legacy charsets, multiple numbers and device-scoped caches. Embedded photos cover raster validation, size limits, remote URI rejection, private runtime files, replacement/removal and fallback. |
| `test_bridge.py` transport | Large Unicode watch events reconstruct from bounded stream frames. Large one-shot request replies remain a single JSON object. |
| `messaging.lua` | Duplicate/out-of-order messages, loaded-message search, failed-send draft retention, duplicate sends, device changes, reconnection, subscription ordering and late notification snapshots. A 700-message signal burst publishes once per tick; pending sends publish immediately; incomplete frames are discarded. |
| `connection.lua` | Responsive idle phones, two missed replies, automatic discovery, global coalescing, retry backoff, expired callbacks, unsupported checks, opt-out, unpaired devices and missing helpers. Recovery never submits a message. |
| `panel.lua` | Default-page options and fallback, collapsed/expanded contacts, number selection, inline device address, compact navigation and bounded history rendering. Large fixtures cover 1,000 contacts and 2,000 conversations, full-cache search, watched snapshot reuse and frame-coalesced updates. |
| `regressions.lua` | Device controls, media interactions, persistence, panel behavior, bar colors and reconnect status. |

Dependency coverage forces the `gi` import to fail and checks the JSON package
guidance. Lua tests cover missing Python, a failed dependency probe, prompt
command failure with draft retention, successful recovery, the notice on all
three enhanced tabs, and Device actions while the helper is unavailable.

All 26 Python tests, the Lua suites and the shared community validator pass.
Plugin lint reports no errors and one existing unused-setting
warning for `migrated_notice`.

Stalled-send regressions cover backend acceptance without phone confirmation,
sent/failed/outbox records, wrong threads/recipients, cached records, late phone
records, events arriving before method completion, edited drafts, disconnects,
missing subprocess callbacks and ignoring expired callbacks. Watcher tests cover
a silent helper, daemon discovery retries, recovery after verified heartbeats,
and a missing startup callback. Device tests check that explicit Refresh
reconnects before reading caches, that late discovery results are ignored, and
that discovery failures remove stale reachable flags. Tests exercise the fresh
phone read and subsequent desktop replay, new recipients, two submissions in
one thread, a late snapshot, and duplicate suppression. Panel checks cover
the submitted bubble, typing the next message, restoring without sending,
and a long error above a full-height input. These checks use synthetic data.

## Completed native checks

Noctalia 5.7.0 on a headless Sway display with synthetic data, 1366×768 at
1.5× scale, showed wrapping errors above a five-line draft and the submitted
and missing-update states in all three placements. The compact view also
kept **Restore draft** and the composer inside the panel.
In a separate run, the native service and panel used a simulated bridge.
Two successive submissions appeared as local copies, then each matching
sent record replaced one copy. A subsequent incoming message had its own
status. The simulated bridge received exactly two send commands.

Environment: Noctalia 5.4.0, KDE Connect 26.08.2, Hyprland and 1.333 display scale.

- All four tabs, the compact composer, wide/compact layouts and all three panel
  placements were inspected with synthetic preview data. The screenshots in
  `screenshots/` contain only sample content.
- A synthetic stress fixture with 302 contacts, 102 conversations and 102 loaded
  messages allowed repeated tab switching without callback timeouts.
- The live contact cache supplied 265 contacts with phone numbers and 32 embedded
  photos. Twenty quoted-printable names decoded without raw hex sequences in
  displayed names. Tab switching produced no image-load errors or timeouts.
- With 700 cached conversations and 13 active notifications, all three
  placements passed wide/compact checks: nine open/close cycles, 90 search
  changes and 36 tab changes, with no new callback timeouts. Conversation search
  and rendering used retained watch snapshots and bounded display pages.
- Removing only the local override symlink restored community version 0.2.1.
  Restoring the symlink loaded local 0.3.0. The settings file remained unchanged,
  and exactly one bridge watcher ran after restoration.
- Small-display checks used a separate Hyprland 0.56.2 compositor with a
  1366×768 headless output at 1.25× and 1.5×, a 38-logical-pixel bar, and Noctalia
  5.4.0. All three placements rendered all tabs and wide/compact Messages with
  synthetic data. The host clamped the 800×640 request to the smaller display;
  the composer, Send and Device action labels remained visible. These are
  native rendering checks, not physical-display or manual keyboard tests.
- Starting the isolated shell with `python3 -S` reproduced a missing PyGObject
  import without uninstalling packages. The panel displayed the dependency
  notice and package names, with an Open Device controls action.
- A live media-status probe received a response from the currently paired phone.
  This verifies the silent check without sending SMS or changing playback.
  Automatic recovery through a real network outage remains to be verified;
  disconnects, missing replies and retry scheduling are covered by synthetic tests.

## Live verification checklist

Contacts, conversation summaries and active notifications load from KDE Connect.
These display checks do not verify SMS delivery or notification actions. The
following checks remain unverified on the phone:

- [ ] Receive an SMS and verify that its conversation and preview update.
- [ ] Send an SMS to a designated test recipient and confirm it on the phone.
- [ ] Open a real conversation, load beyond the first 50 messages, and verify
  ordering, page boundaries and duplicates against the phone.
- [ ] Reply to an app notification that supplies a reply action; verify the reply.
- [ ] Dismiss a mirrored notification and confirm its removal on the phone.
- [ ] Disconnect/reconnect the phone with populated caches and verify recovery.
- [ ] Restart the KDE Connect daemon and verify that subscriptions recover.
- [ ] Observe incoming and missed-call events while the plugin is running.
- [ ] Check keyboard focus, scrolling and multiline composing in every placement
  at increased display and font scaling.

## Layout and preview checks

Open a panel and load the bundled synthetic fixture:

```sh
noctalia msg panel-open icefish/phone-connect:details
noctalia msg plugin icefish/phone-connect:details all preview "$(cat phone-connect/tests/preview.json)"
noctalia msg plugin icefish/phone-connect:details all view '{"tab":"notifications","compact":false}'
```

Repeat with `details_floating` and `details_widget`. The `view` event accepts
`tab` (`messages`, `notifications`, `contacts`, `device`), `compact` and `search`.
Preview blocks phone commands, uses separate view preferences, and ends when
the panel closes.

Check long names, multiple phone numbers, Unicode and multiline content, empty
lists and large lists. Navigation and the composer should stay visible while
lists scroll; action labels should stay readable. Switch layouts, tabs and
devices, then close/reopen the panel to verify selection and draft retention.
Use preview fixtures for screenshots to avoid including personal content.

See [DEVELOPMENT.md](DEVELOPMENT.md) for formatter checks and the implementation
invariants behind these tests.
