# Anki Reviewer

Review your Anki cards from the Noctalia bar. The current card is always
visible as a constant reminder, and clicking it opens a small panel where
you can reveal the answer and grade the card — without opening Anki's
reviewer.

![Anki Reviewer panel](thumbnail.webp)

## Plugin

| Field | Value |
| --- | --- |
| ID | `soundofthesky/anki-reviewer` |
| Entries | Bar widget: `status`; panel: `review`; service: `queue` |

## Requirements

- [Anki](https://apps.ankiweb.net) desktop, running (minimized is fine).
- [AnkiConnect](https://ankiweb.net/shared/info/2055492159) add-on
  (code `2055492159`: Tools → Add-ons → Get Add-ons, then restart Anki).
  The plugin talks to it over HTTP on `127.0.0.1:8765` by default.

## Usage

Add the **Anki Reviewer** bar widget to your bar. It shows the front of
the next due card, rendered from your front format. Clicking it opens
the review panel; the same panel can be toggled with:

```sh
noctalia msg panel-toggle soundofthesky/anki-reviewer:review
```

In the panel, **Show answer** reveals the back, then
**Wrong / Hard / Good / Easy** grade the card and move to the next.
**Suspend** suspends the card in Anki. **Bury** hides it until tomorrow
(see Notes).

First-time setup: open **Settings → Plugins → Anki Reviewer** and choose
your decks and front/back formats (see Settings).

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `decks` | `string_list` | — | Decks to review, in priority order (subdecks included) |
| `queue_order` | `select` | `deck_priority` | Finish one deck before the next, or mix decks round-robin |
| `include_new` | `bool` | `true` | Also serve new cards, within the daily limit |
| `respect_limits` | `bool` | `true` | Cap reviews/new cards at each deck's remaining daily limit |
| `format` | `string` | `<DeckName>: <Kanji><Expression>` | Front format: template for the card front shown in the bar and panel |
| `answer_format` | `string` | `<DeckName>: <Meaning>` | Back format: template for the card back shown after Show answer |
| `custom_query` | `string` | — | Advanced: raw Anki search query replacing the deck list (limits not applied) |
| `poll_interval` | `int` | `15` | Seconds between queue refreshes |
| `idle_text` | `string` | `No reviews` | Bar text when nothing is due |
| `ankiconnect_url` | `string` | `http://127.0.0.1:8765` | Advanced: AnkiConnect endpoint |
| `ankiconnect_key` | `string` | — | Advanced: AnkiConnect API key, if you set one |

In format templates, `<FieldName>` inserts a note field and
`<DeckName>` the deck name. A field your note type doesn't have renders
as nothing, so `<Kanji><Expression>` shows whichever exists. HTML,
markdown, images, `[sound:...]` tags and furigana readings are stripped
from fields before display.

## Notes

- **Network:** the plugin only talks to AnkiConnect at the configured
  URL, `http://127.0.0.1:8765` by default. No other network access.
- **Files:** burying a card writes `buried.json` in the plugin data
  directory, because AnkiConnect has no bury action. Bury is therefore
  local to this plugin: the card stays due in Anki's own reviewer and
  on other devices until tomorrow. Everything else (grading, suspend)
  goes through Anki's scheduler via AnkiConnect, so intervals, learning
  steps and FSRS behave exactly as in Anki itself.
- **Processes:** none spawned.
- Anki must be running for the plugin to work — AnkiConnect lives inside
  Anki. Autostarting Anki minimized works well. If the bar says
  "Anki offline", Anki isn't running or AnkiConnect isn't installed.
- Daily new/review limits from your deck options are respected, and
  learning cards only appear when their step is actually due.
