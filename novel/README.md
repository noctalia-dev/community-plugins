# Novel Reader

Browse and read novels from FreeWebNovel, Chikari, and NovelArrow in a Noctalia panel, with a local library, saved highlights, and a distraction-free reader that follows the active palette.

## Plugin

| Field | Value |
| --- | --- |
| ID | `deadduck-09/novel` |
| Entries | Panel: `reader` |

## Requirements

- Noctalia with plugin API 43 or newer.
- `python3` to run the backend.
- `python-curl_cffi` for browser-like TLS that the sources expect.
- `python-requests` as a fallback when `python-curl_cffi` is not available.
- `python-pillow` to resize cover images.
- Network access to `freewebnovel.com`, `chikari.moe`, and `novelping.com` (and their subdomains).

On Arch Linux:

```bash
sudo pacman -S --needed python python-curl_cffi python-requests python-pillow
```

## Usage

Open the panel with:

```sh
noctalia msg panel-toggle deadduck-09/novel:reader
```

The panel has three areas:

- **Browse** shows popular and latest novels, search results, and a source selector for FreeWebNovel, Chikari, and NovelArrow.
- **Library** keeps the novels you saved and remembers your last-read chapter.
- **Reader** shows one chapter at a time with adjustable text size, paragraph highlighting, and previous/next chapter navigation.

Use the toolbar buttons or these keys:

| Key | Action |
| --- | --- |
| `b` | Go back, or close the panel from the list view |
| `l` | Add or remove the current novel from the library |
| `s` | Start from chapter 1 |
| `c` | Continue from the last-read chapter |
| `n` / `p` | Next or previous chapter |
| `j` / `k` | Move down or up through paragraphs |
| `m` | Highlight or unhighlight the focused paragraph |
| `+` / `-` | Increase or decrease text size |

Clicking a paragraph also toggles its highlight. Highlights are stored per chapter in the plugin data directory.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `python` | string | `python3` | Python executable used to start the backend. Set an absolute path to use a virtual environment, for example `/home/you/.venvs/novel/bin/python`. Relative paths and `~` are not expanded. |

## Notes

- The panel starts `novel_server/main.py` with the configured Python the first time it needs data. The backend listens only on `127.0.0.1:5151`, exits after 15 minutes without requests, and also exits when Noctalia goes away. Set `NOVEL_IDLE_SECONDS` in the environment that launches Noctalia to change the timeout.
- The image proxy only fetches covers over HTTPS from `freewebnovel.com`, `chikari.moe`, and `novelping.com` (including subdomains). Redirects and non-image responses are rejected.
- The backend stores a random token in the plugin data directory, and the panel checks it before sending requests. If another program holds port 5151, the panel reports the conflict.
- Backend logs show the route and status, without query strings.
- The plugin reads public pages from the selected source. It does not use an account, cookies, or credentials.
- Library, preferences, and highlight files live in the plugin data directory. Cached chapter lists live in its `cache/chapters/` subdirectory and are trimmed to the 20 newest files.
- FreeWebNovel chapter lists are fetched in paced requests and cached on disk, so reopening a very long novel does not refetch every page.
- The Python backend is the only process the plugin starts.
- Scraping depends on each source's HTML, so source changes can break browsing or reading until the plugin is updated.

## Credits and license

This plugin is a port of the Novel Reader from [dhrruvsharma/shell](https://github.com/dhrruvsharma/shell), copyright (C) 2026 dhrruvsharma, and is distributed under the GNU General Public License, version 3 or later.

- The Luau panel is a port of the upstream Quickshell/QML views.
- Everything under `novel_server/` is derived from `quickshell/scripts/novel_server/`. The favorites/downloads storage layer was removed, the chapter cache moved into the plugin cache directory, and idle-exit and image downscaling were added.

See [LICENSE](LICENSE) for the full license text.
