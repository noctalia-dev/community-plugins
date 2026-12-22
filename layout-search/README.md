# Layout & Translit Search

Cross-layout, transliteration, diacritic-folding, phonetic, custom-alias, and UTF-8 case-insensitive fallback search for desktop applications in the Noctalia launcher. It rescues mistyped queries when your keyboard layout does not match the application name and works around ASCII-only case folding for non-ASCII desktop entries (#5526).

## Plugin

| Field | Value |
| --- | --- |
| ID | `ineron/layout-search` |
| Entries | Launcher provider: `layout-search` (global search enabled, no prefix) |

## Requirements

- `gio` (optional, recommended): used to launch `.desktop` entries directly via `gio launch <path>`. When `gio` is unavailable on `PATH`, the plugin falls back to splitting the `Exec=` command into a direct argv array for `noctalia.runAsync` (no shell is spawned).
- Requires Noctalia plugin API `24` or newer (`require`, `readFileAsync`, and direct argv execution in `runAsync`).

## Usage

Enable the plugin and type directly in the Noctalia global launcher (no prefix required). Results already matched by Noctalia's built-in `AppProvider` are deduplicated automatically, except for explicit custom alias matches.

### Examples

| Query | Matched App | Match Type |
| --- | --- | --- |
| `ашкуащч` | Firefox | Keyboard layout swap (RU ↔ US) |
| `идутвук` | Blender | Keyboard layout swap (RU ↔ US) |
| `блендр` | Blender | Phonetic matching |
| `cjj,otybz` | Messages (Waydroid) | Keyboard layout swap (US ↔ RU) |
| `zoutube` | YouTube (with `de` QWERTZ) | Keyboard layout swap (DE ↔ US) |
| `uber` | Über | Diacritic folding |
| `tg` | Telegram (with alias `tg = "Telegram"`) | Custom alias |

Activating a result launches the selected `.desktop` application (or opens it in the configured terminal when `Terminal=true`).

### Supported Keyboard Layouts

Bidirectional mapping against US QWERTY is built in for:

- `ru` — Russian (JCUKEN)
- `uk` — Ukrainian (JCUKEN)
- `be` — Belarusian (JCUKEN)
- `de` — German (QWERTZ)
- `fr` — French (AZERTY)
- `el` — Greek
- `he` — Hebrew
- `ar` — Arabic
- `dvorak` — Dvorak
- `colemak` — Colemak

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `primary_layout` | `select` | `"auto"` | Primary layout mapped against US QWERTY. `auto` detects it from `LANGUAGE` / `LC_ALL` / `LC_MESSAGES` / `LANG` and falls back to the query's script (Cyrillic, Greek, Hebrew, Arabic) on English locales; `none` disables layout swapping. |
| `enable_translit` | `bool` | `true` | Enable bidirectional Cyrillic (RU/UK/BE) and Greek transliteration. |
| `enable_diacritics` | `bool` | `true` | Fold accented and umlauted characters to plain ASCII equivalents (including `ä/ö/ü` → `ae/oe/ue`). |
| `enable_utf8_case` | `bool` | `true` | Enable UTF-8 case-insensitive fallback for non-ASCII names missed by ASCII-only matching. |
| `aliases` | `string_map` | `{}` | Map short alias keys (matched with UTF-8 lowercase, layout swap, and diacritics) to application names or desktop IDs. |
| `show_match_hint` | `bool` | `true` | Show the transformed query hint (e.g. `⇄ firefox`, `≈ gugl`, `★ tg`) in the result subtitle. |
| `extra_layouts` | `string_list` | `[]` | Additional layout IDs checked alongside the primary layout (advanced). |
| `enable_phonetic` | `bool` | `true` | Match approximate phonetic spellings of name words when query and phonetic key are at least 3 characters long (advanced, shown when `enable_translit` is enabled). |
| `min_query_len` | `int` | `2` | Minimum query length in characters (`1`–`5`) before fallback matching runs (advanced). |
| `max_results` | `int` | `12` | Maximum number of fallback results returned (`3`–`30`, advanced). |
| `track_frecency` | `bool` | `true` | Record local launch counts in `usage.json` to add a small ranking boost up to `+50` (advanced). |

## Notes

- **Privacy & network:** Zero network requests are made.
- **Files written:** Only `index_v2.json` (locale- and mtime-validated desktop entry cache) and `usage.json` (optional launch counts) inside `noctalia.pluginDataDir()`.
- **Spawned processes:** Only user-selected `.desktop` applications on activation via `gio launch`, `noctalia.runAsync`, or `noctalia.runInTerminal`.
- **Matching discipline:** Layout, transliteration, diacritic, and phonetic matching run strictly against `Name`, active localized `Name[*]`, and low-priority `GenericName`. `Keywords=`, `Exec=`, and desktop `id` are used only for deduplicating against Noctalia's built-in `AppProvider`.
