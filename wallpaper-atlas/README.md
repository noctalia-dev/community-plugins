# Wallpaper Atlas

Browse local wallpaper folders and Bing's recent images in a native thumbnail
grid. Download once, apply explicitly, and optionally let Bing update your
wallpaper once a day. English is the default UI and documentation language.

## Plugin

| Field | Value |
| --- | --- |
| ID | `muei/wallpaper-atlas` |
| Version | `0.5.1` |
| Entries | Bar widget: `widget`; panel: `browser`; browser service: `service`; daily service: `daily` |
| Plugin API | `43` |
| License | MIT |

![Wallpaper Atlas browser](screenshots/browser.webp)

## Requirements

- Noctalia with released plugin API **43** or later (tested on Noctalia 5.8.0).
- `xdg-open` on `PATH` for source links.
- GNU Coreutils `realpath` on `PATH`, supporting `-e`, `-m`, and `-z`, for
  canonical-path checks. It is invoked with an argument array, never through a shell.
- A writable wallpaper directory. Image decoding depends on Noctalia's host support.
- Internet access to `www.bing.com` for Bing metadata and images. No account or API key.

## Usage

Enable **Wallpaper Atlas** in Noctalia's plugin store after it is accepted into
the community catalog. Add `muei/wallpaper-atlas:widget` to your bar: click its
photo icon to open the browser. Alternatively:

```sh
noctalia msg panel-toggle muei/wallpaper-atlas:browser
```

1. Choose **Local** or **Bing**. The choice changes the current view, not your
   default source setting.
2. Use **Filter images…** to filter titles, names and captions locally. Filter
   text is not sent to Bing. **Refresh** reloads the current directory or catalog.
3. Click a thumbnail to select it; click a folder to enter it. The up-arrow
   returns to its parent, stopping at the configured save-directory root.
4. **Download** saves a Bing original without changing the wallpaper. **Apply**
   uses the existing file, or downloads it first. Stable source/image IDs prevent
   repeated downloads; UHD falls back to 1080p when unavailable.
5. **Delete…** requires confirmation and **permanently deletes** the saved file.
   **It cannot be undone and does not use the trash.** Current wallpapers,
   directories, symlinks and paths outside the save-directory tree are protected.
   Local images do not need plugin-generated filenames. The list refreshes after deletion.
6. The gear opens Noctalia's native plugin settings. No separate settings app is used.

Local folders and regular JPG/JPEG, PNG, WebP, GIF, BMP, AVIF and TIFF files are
shown with folders first. Empty files and symlinks are skipped. Local does not
show a Download button. Current-wallpaper deletion is disabled with an explanation.

**Daily Bing wallpaper is enabled by default.** Its independent service may
apply an image immediately when first enabled, then checks every 10 minutes.
It applies at most once per local calendar day and persists a marker across
restarts. Disable it if you want manual-only wallpaper changes. It always uses
Bing, even while browsing Local, and never changes the browser's selection.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `source` | select | `bing` | Default browser source: `bing` or `local`. |
| `market` | string | `en-US` | Bing market, e.g. `en-US` or `zh-CN`; Bing may return a regional fallback. |
| `save_directory` | string | empty | Follow `noctalia.wallpaperDirectory()`, or specify an absolute / `~/` directory. |
| `daily_enabled` | bool | `true` | Automatically apply Bing's daily image; independent of browser view. |

The resolved directory appears in the browser. If no valid directory is available,
downloading reports an error instead of silently choosing another location.
For a custom directory to appear in Noctalia's built-in Wallpaper picker, add it
to Noctalia's wallpaper configuration separately. Panel placement and position
are provided by Noctalia; the plugin defaults to floating to avoid inheriting a
highly transparent bar's attached styling.

## IPC

The browser service accepts `refresh`, `source`, `select`, `up`, `next`,
`previous`, `download`, `apply`, and `inspect`. Services use target `all`:

```sh
noctalia msg plugin muei/wallpaper-atlas:service all source local
noctalia msg plugin muei/wallpaper-atlas:service all source bing
noctalia msg plugin muei/wallpaper-atlas:service all refresh
noctalia msg plugin muei/wallpaper-atlas:service all next
noctalia msg settings-open-plugin muei/wallpaper-atlas
```

`select` takes an ID from the current catalog, `up` navigates Local only, and
`download` / `apply` operate on the selected image. Permanent deletion is intended
for the panel's confirmation flow; `delete` requires a matching JSON `{id,path}`
payload and repeats the path/current-wallpaper checks. The `daily` service runs
on its own timer and has no custom IPC events.

## Notes

- **Network:** Bing metadata uses HTTPS `HPImageArchive.aspx` with `idx=0&n=8`.
  Image URLs are restricted to Bing image paths. TLS verification remains enabled.
  Source-link clicks call `xdg-open` with an HTTPS Bing URL. Bing's catalog is finite,
  not an infinite random feed; refresh may return the same images.
- **Filesystem:** Local directory enumeration uses `listDir()` / `fileInfo()`.
  Browsing never automatically applies a selected image. Previews and the durable
  `daily.json` marker live in Noctalia's private `pluginDataDir`; originals go into
  the save directory. `.part` files are renamed before applying. Current local
  images are read for thumbnails. Only confirmed image deletion uses `removeFile()`.
- **Processes:** `realpath` checks canonical paths in batches of at most 64 entries.
  Panel actions use the `noctalia` IPC executable supplied by the host. No shell,
  Python, Node, separate UI runtime or downloaded executable code is used at runtime.
- **Automation:** failed daily requests preserve the current wallpaper and retry
  no more often than every 30 minutes. An unchanged Bing ID is not reapplied.
  Avoid another automatic wallpaper plugin or built-in rotation running concurrently.
- Cache pruning and persistent offline catalogs are not implemented. Existing
  v0.1 originals in the private cache are left untouched, not silently migrated.
- Plugins are trusted user code, not a sandbox. The path checks limit normal
  operations but do not provide OS-level protection against hostile concurrent
  filesystem changes.
- Images and screenshot previews remain subject to their owners' copyrights and
  Bing's source terms. No original wallpaper files are bundled with this plugin.

## Development

For a single-plugin checkout, link it into Noctalia's local plugin directory
as `wallpaper-atlas` (the ID suffix), then reload and enable. Inspect any existing
link before replacing it:

```sh
git clone https://github.com/muei/noctalia-wallpaper-atlas.git
mkdir -p ~/.local/share/noctalia/plugins
ln -s "$PWD/noctalia-wallpaper-atlas" ~/.local/share/noctalia/plugins/wallpaper-atlas
noctalia msg config-reload
noctalia msg plugins enable muei/wallpaper-atlas
```

From the plugin directory:

```sh
noctalia plugins lint .
lua tests/run.lua
lua tests/daily.lua
```

Runtime scripts use a Lua-compatible subset of Luau. Offline tests run with
Lua 5.5 and mocked APIs; they never change real wallpapers, delete user images,
or call the network. They cover native browsing, filtering, folder navigation,
deduplication, download fallback, deletion/alias/permission checks, daily markers,
disabled-in-flight requests, and retries. Live testing on Noctalia 5.8.0 has
verified the grid, folder browsing, Bing previews, daily application and deletion
using a disposable test image.

Community translations are maintained through [Noctalia Translate](https://i18n.noctalia.dev).
