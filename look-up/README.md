# Look Up

Select a word in any app, press a shortcut, and a popover shows its dictionary
entry, synonyms and Wikipedia summary, much like Look Up on macOS. You can also
type a word into the popover, the bar button or the launcher.

![The Look Up popover showing the entry for "happy"](screenshots/popover.webp)

## Plugin

| Field | Value |
| --- | --- |
| ID | `voltcrash/look-up` |
| Entries | Service: `service`; panel: `panel`; launcher provider: `define`; bar widget: `button` |
| Launcher Prefix | `/define` |

## Requirements

- `python3` runs the bundled `look_up.py` helper. It uses only the standard library.
- `wl-paste` (from wl-clipboard) reads the selected text.
- `xdg-open` opens Wiktionary and Wikipedia in your browser.
- `noctalia` is used to open the popover from the service and launcher.
- `wn` (from the `wordnet` package) is optional. It provides the offline WordNet
  dictionary and thesaurus. Without it, the popover uses Wiktionary only and says
  WordNet isn't installed.
- `espeak-ng` is optional. The speaker button plays the Wiktionary recording when
  there is one and falls back to `espeak-ng` when there isn't.

Wiktionary and Wikipedia need a network connection. When the connection fails, or
Noctalia's offline mode is on, the popover says so for that source instead of
leaving it blank.

## Usage

### Keyboard shortcut

The main way to use Look Up is a compositor keybind that runs:

```sh
noctalia msg plugin voltcrash/look-up:service all lookup
```

This reads the primary selection (the text you last highlighted) and opens the
popover on it. If nothing is selected, it uses the clipboard unless you turn that
off in the settings. macOS uses Ctrl+Cmd+D, so the examples below use Super+Ctrl+D.

Hyprland (`~/.config/hypr/hyprland.conf`):

```ini
bind = SUPER CTRL, D, exec, noctalia msg plugin voltcrash/look-up:service all lookup
```

niri (`~/.config/niri/config.kdl`, inside `binds { }`):

```kdl
Mod+Ctrl+D hotkey-overlay-title="Look Up" { spawn "noctalia" "msg" "plugin" "voltcrash/look-up:service" "all" "lookup"; }
```

Sway (`~/.config/sway/config`):

```text
bindsym $mod+Ctrl+d exec noctalia msg plugin voltcrash/look-up:service all lookup
```

### Popover

The popover has up to three sections:

- **Dictionary**: headword, pronunciation (IPA with accent labels and syllables),
  parts of speech with numbered senses, sub-senses, examples and the word's
  origin. WordNet entries come first, then Wiktionary. Long entries show four
  senses with a Show all link.
- **Thesaurus**: synonyms grouped by sense, plus opposites. Click a word, or
  focus it with Tab and press Enter, to look it up. Back (or Alt+Left) returns to
  the previous word.
- **Wikipedia**: the article's thumbnail, title, short description and summary.

Type in the search field at the top to look up another word. The footer has
Open in Wiktionary and Open in Wikipedia buttons. The speaker button next to the
headword plays the pronunciation. Press Escape or click outside to close it.

Open or close the popover without reading the selection:

```sh
noctalia msg panel-toggle voltcrash/look-up:panel
```

### Launcher

Type `/define` followed by a word. The results show the first few senses from each
dictionary. Choose any result, including the Open in Look Up row, to open the full
popover on that word.

### Bar widget

Add the `button` widget to a bar from the bar settings. Left-click opens or closes
the popover. Right-click looks up the current selection, like the shortcut.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `dictionaries` | `select` | `both` | `both` shows WordNet (when `wn` is installed) and Wiktionary. `wordnet` shows WordNet only and works fully offline. `wiktionary` shows Wiktionary only. |
| `show_thesaurus` | `bool` | `true` | Show the Thesaurus section. It uses WordNet when `wn` is installed, otherwise Wiktionary. |
| `show_wikipedia` | `bool` | `true` | Show the Wikipedia section. |
| `wikipedia_language` | `string` | `en` | Language code of the Wikipedia to search, such as `de` or `fr`. The dictionary always uses English Wiktionary. |
| `clipboard_fallback` | `bool` | `true` | When nothing is selected, look up the clipboard instead. When this is off, the popover says nothing is selected. |

## IPC

```sh
# Look up the current selection (or the clipboard).
noctalia msg plugin voltcrash/look-up:service all lookup

# Look up a specific word.
noctalia msg plugin voltcrash/look-up:service all lookup serendipity

# Open the popover on a word directly.
noctalia msg panel-open voltcrash/look-up:panel serendipity
```

## Notes

- **Placement.** Noctalia's plugin API doesn't expose the pointer position (on
  Wayland only the compositor knows it), so the popover opens as a floating panel
  centred on the screen rather than next to the word.
- **Network access.** A lookup sends the looked-up text (the selection, clipboard or
  typed word, trimmed to at most 100 characters) and nothing else to these Wikimedia
  endpoints, with a generic User-Agent:
  - `en.wiktionary.org/api/rest_v1/page/definition/<word>` for definitions and
    examples.
  - `en.wiktionary.org/w/api.php?action=parse` for the page's English section,
    which supplies pronunciation, origin and the thesaurus.
  - `<lang>.wikipedia.org/api/rest_v1/page/summary/<word>` and the article
    thumbnail from `upload.wikimedia.org`.
  - `upload.wikimedia.org` again for the Wiktionary pronunciation recording,
    downloaded only when you press the speaker button.

  The plugin downloads only JSON, HTML text, images and audio. It never downloads
  or runs code.

  Turn off `clipboard_fallback` if your clipboard often holds private text. To keep
  every lookup on your computer, turn on Noctalia's offline mode; only WordNet then
  answers.
- **Files.** Thumbnails, recordings and `espeak-ng` output are cached in
  `~/.local/state/noctalia/plugins/data/voltcrash/look-up/cache`. The helper keeps
  at most 60 files and deletes files older than 7 days.
- **Processes.** The plugin runs `wl-paste`, `python3 look_up.py`, `wn`,
  `espeak-ng`, `xdg-open` (with https URLs only) and `noctalia msg panel-open`.
- **Differences from macOS.**
  - The popover is centred on the screen, not anchored to the word, and the word
    isn't highlighted in the source app.
  - There is no Force Touch or three-finger tap trigger. Use a keybind instead.
  - The dictionaries are WordNet and Wiktionary, not the Oxford dictionaries that
    macOS licenses, so wording and sense order differ.
  - Noctalia labels can't render italics, so examples are shown in quotes in a
    muted colour.
  - There are no Siri Knowledge or App Store sections.
