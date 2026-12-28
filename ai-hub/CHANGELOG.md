# Changelog

All notable changes to this plugin are recorded here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the version numbers
follow [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.2.6]

### Changed

- Removed the `web_fetch` tool. The host HTTP client resolves hostnames itself
  and exposes neither the resolved address nor redirect targets, so the plugin
  cannot enforce a public-only policy; approving a displayed URL does not reveal
  where the request will connect. `web_search` remains and always talks to the
  fixed DuckDuckGo endpoint.
- Saved API keys are scoped to `provider|endpoint` in per-provider mode on both
  read and write. Changing only the endpoint no longer reuses the previous key
  there; explicit global mode still reuses one key across destinations.

### Fixed

- The panel's message cache uses a stable per-message id instead of the array
  index and byte lengths, so two different messages that occupy the same index
  after the 200-message window trims can no longer share a cache entry.

## [0.2.5]

### Fixed

- The panel stays responsive while a reply streams. The in-flight answer is
  rendered as capped plain text instead of parsing the full markdown and
  building a code-block node for every chunk; the completed message still
  renders the full markdown with copy buttons.
- `trim` short-circuits when the first and last bytes are not whitespace,
  instead of scanning the whole string with a pattern. This removes the
  callback CPU-budget overruns that got the panel auto-disabled during long
  answers.
- Stream updates are published every 250 ms instead of 120 ms, and non-SSE
  recovery bodies are capped, so a large payload cannot overrun one callback.

## [0.2.4]

### Fixed

- The approval prompt shows the full command or URL in a scrollable view; it no
  longer truncates at 600 bytes, so the user cannot approve an operation that
  was never displayed.
- `web_fetch` required approval, refused literal private, loopback, link-local
  and local hostnames, and did not follow redirects. This reduced the unattended
  fetch surface, but it could not verify the resolved address; the tool was
  removed in 0.2.6.
- A key typed in `api_key` is bound to the provider and endpoint it was entered
  for. Switching providers or endpoints no longer forwards the previous bearer
  token to the new host; the panel asks for a key for the new destination.
- Streaming follows the `stream` setting again instead of always starting
  buffered. The buffered retry remains for servers that cannot stream.
- A buffered request that finishes after Stop is ignored, so its reply or tool
  calls can no longer be applied to a newer turn.
- Remaining user-facing Spanish strings moved to `translations/en.json`, and the
  unreadable-state diagnostic is now English.
- Removed the `panel_width` and `panel_height` settings, which had no effect on
  the fixed panel size, and corrected the README's persistence wording.

## [0.2.3]

### Fixed

- Stopping a turn during a tool call now answers every tool call in the
  transcript, so the next request no longer fails with HTTP 400 for an orphaned
  `assistant(tool_calls)` message. Existing transcripts are sanitised before
  being sent.

## [0.2.2]

### Fixed

- `run_command` now requires approval even with `tool_permission = allow`;
  only the web tools are auto-approved. The permission label and README no
  longer present the blocklist as a security boundary.
- Typing a new key in `api_key` always overrides a stored credential, so a
  rotated or mistyped key can be fixed from settings. `key_store_mode` is now
  honoured for stored keys.
- Hardcoded Spanish tool, credential and provider messages moved to the
  translation catalog. Debug logs no longer write request bodies, error bodies,
  transcript contents or command metadata to the shared log.
- README and IPC documentation now match the actual network calls, filesystem
  reads and spawned processes.

## [0.2.1]

### Fixed

- The panel no longer rebuilds the whole transcript on every state update.
  Rendered messages are cached by content, and only the newest messages are
  shown at first, so a long conversation stays under the host's 25 ms callback
  budget. This also stops Noctalia from auto-disabling the plugin after repeated
  timeouts — the reason toolbar buttons such as **Clear** stopped responding.
- Markdown without fenced code takes a fast path instead of scanning every
  line, cutting render cost substantially.

### Added

- A **Show more** button at the top of the transcript reveals 12 older messages
  at a time.

## [0.2.0]

### Added

- **Message bubbles** – sent and received messages render as chat-style bubbles
  with role-based alignment (user right, assistant/error left) and distinct
  background fills.
- **Per-provider API keys** – keys typed manually are automatically saved in
  `state.json` and restored when switching providers. A `key_store_mode` setting
  (`global` or `per_provider`) controls the behaviour.
- **Code-block copy buttons** – each fenced code block in an answer gets its own
  "Copy code block" button, copying only the code without surrounding text.
- **Panel width/height settings** – `panel_width` (300–1200) and `panel_height`
  (400–1200) change the default floating-panel size (requires a panel reload).

### Fixed

- The **send button** now sends the composer text. Button clicks arrive at the
  callback as empty strings rather than `nil`, so the button uses a dedicated
  handler that reads the live draft instead of `onComposerSubmit`.
- The composer re-focuses after sending, so typing can continue without an
  extra click.
- **Long code blocks** now wrap to the panel width instead of overflowing and
  being cut off. Fenced code is rendered as a native monospaced label (language
  and copy button in a header row) so the host can wrap it; user messages and
  streaming replies that contain code get a full-width bubble for the same
  reason.
- The model picker's filter row rendered `ui tree node is not a table` when
  tools were off — wrapped nil‑producing expressions in `nodes(...)`.


## [0.1.0] - First release

### Added

- A `chat` panel with a streaming transcript, a fuzzy-searchable model picker, a
  composer and inline tool-call approvals, plus a `status` bar widget and the
  `brain` service that owns the conversation.
- Provider presets for OmniRoute, CheaperInference, Google Gemini (OpenAI-compatible
  endpoint), OpenRouter, Ollama / LM Studio, OpenCode Zen and any custom
  OpenAI-compatible endpoint.
- Keys read from the settings or from an existing OpenCode `auth.json` entry, and
  an `Authorization` header that is only sent when there is a key at all, so a
  local keyless gateway works out of the box.
- Server-Sent Events streaming, with a buffered retry when a server ignores
  `stream: true`, and a non-streaming mode for servers that cannot stream at all.
- Tools the assistant can call: `run_command`, `web_fetch` and `web_search`.
  `tool_permission` defaults to `off`; `ask` approves each call and `allow` runs
  the calls that pass the blocklist, which is re-checked at execution time.
- Reasoning traces, token usage and stopped or truncated answers are preserved
  and explained instead of being shown as empty messages.
- A `dump` IPC event that writes a JSON bug-report file next to the plugin's
  state, without the API key.
