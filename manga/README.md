# Manga Reader

Browse WeebCentral from a Noctalia panel, keep a local library, and read manga or manhwa in a paginated or continuous reader that follows the active Noctalia palette.

## Plugin

| Field | Value |
| --- | --- |
| ID | `deadduck-09/manga` |
| Entries | Panel: `reader` |

## Requirements

- Noctalia with plugin API 43 or newer.
- `python3` to run the backend.
- `python-curl_cffi` for browser-like TLS that WeebCentral expects.
- `python-requests` as a fallback when `python-curl_cffi` is not available.
- `python-pillow` to resize covers and reader pages.
- `xdg-user-dir` to find your Downloads folder. The panel falls back to `~/Downloads` when it is missing.
- Network access to `weebcentral.com` and its image CDN.

On Arch Linux:

```bash
sudo pacman -S --needed python python-curl_cffi python-requests python-pillow xdg-user-dirs
```

## Usage

Open the panel with:

```sh
noctalia msg panel-toggle deadduck-09/manga:reader
```

The panel has three areas:

- **Browse** shows popular and latest series, category tabs for manga, manhwa, and manhua, and search results.
- **Library** keeps the series you saved and remembers the last chapter you opened.
- **Reader** opens a chapter. Manga uses right-to-left pagination, manhwa uses continuous vertical scrolling, and other series use left-to-right pagination.

Use the toolbar buttons or these keys:

| Key | Action |
| --- | --- |
| `b` | Go back, or close the panel from the browse view |
| `l` | Add or remove the current series from the library |
| `s` | Start from the first chapter |
| `c` | Continue from the last-read chapter |
| `j` / `k` | Move through pages or the vertical strip |
| `d` | Save the current page to Downloads |
| `f` | Toggle width fit and page fit |
| `h` | Hide or show the reader toolbar |
| `Ctrl` + `+` / `-` | Zoom in or out |
| `Ctrl` + `0` | Reset zoom |
| `Ctrl` + `Left` / `Right` | Pan horizontally while zoomed in |

For right-to-left manga, `j` advances forward and `k` goes backward. The reader also supports scrolling and clicking a page to advance.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `python` | `string` | `python3` | Python executable used to start the backend. Set an absolute path to use a virtual environment, for example `/home/you/.venvs/manga/bin/python`. Relative paths and `~` are not expanded. |

## Notes

- The panel starts `manga_server.py` with the configured Python the first time it needs data. The backend listens only on `127.0.0.1:5150`, exits after 15 minutes without requests, and also exits when Noctalia goes away. Set `MANGA_IDLE_SECONDS` in the environment that launches Noctalia to change the timeout.
- The plugin reads public WeebCentral pages and cover images. It does not use an account, cookies, or credentials.
- Library and preference files live in the plugin data directory. Cover and page images are cached in its `cache/` subdirectory and pruned automatically.
- Downloaded pages are written to `~/Downloads/Manga/<series>/`, or to the directory reported by `xdg-user-dir DOWNLOAD`.
- `xdg-user-dir` is spawned once when the panel loads. The Python backend is the only other process the plugin starts.
- Scraping depends on WeebCentral's HTML, so site changes can break browsing until the plugin is updated.

## Credits and license

This plugin is a port of the Manga Reader from [dhrruvsharma/shell](https://github.com/dhrruvsharma/shell), copyright (C) 2026 dhrruvsharma, and is distributed under the GNU General Public License, version 3 or later.

- The Luau panel is a port of the upstream Quickshell/QML views.
- `manga_server.py` is adapted from `quickshell/scripts/manga_server.py`. The QML-era favorites, downloads, and on-disk storage code was removed, and data paths now point at the Noctalia plugin directory.

See [LICENSE](LICENSE) for the full license text.
