# Lorem Ipsum

Generate random lorem ipsum from the launcher and copy it to the clipboard.

## Plugin

| Field | Value |
| --- | --- |
| ID | `hylu/lorem` |
| Entries | Launcher provider: `lorem` |
| Launcher Prefix | `/lorem` |

## Usage

Open the launcher, type `/lorem` and press Enter on a result to copy its text.

| Query | Result |
| --- | --- |
| `/lorem` | Common presets |
| `/lorem 4` | A choice of 4 paragraphs, sentences or words |
| `/lorem 20 w` | 20 words (`s` for sentences, `p` for paragraphs) |

Counts are limited to 50 paragraphs, 100 sentences or 1000 words.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `start_with_lorem` | `bool` | `true` | Begin the text with "Lorem ipsum dolor sit amet". |

## Notes

The result icons use a fixed light color, so they are meant for dark themes.
