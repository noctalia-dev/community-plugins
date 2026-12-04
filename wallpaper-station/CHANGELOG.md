# Changelog

## 0.26.2

- The cache is in the plugin's own data folder (`cache/` in `~/.local/state/noctalia/plugins/data/ashmitw/wallpaper-station`); the Cache folder setting is gone. The old cache folder is no longer used and can be deleted.
- Saving into your folders (Keep, Download, Auto-save, Save all cached, crops, converted GIFs) never replaces a file there, also one that appears while saving: the file is copied to a hidden staging file and published under the first free name (`-2`, `-3`, ...). Only the crop's Replace replaces a file.
- The converter writes into the plugin's cache until the GIF is done; nothing half-written is in the output folder.
- Cropping needs a save folder; crops are no longer saved next to the original picture.
- A GIF's copy sized for the monitor is drawn only after the GIF itself, so it can no longer be painted over by the full-size GIF arriving late.
- Fixes: "apply failed" (and the picture not recorded) when a GIF's copy, a fullscreen window closing or an awww restart redrew it while it was still loading; files set aside by Clear were never deleted, because the sweep at start gave up while the cache was being listed; "Crop saved" showed the intended name, not the real one; Keep took a folder named like the picture as the saved picture; a cache or thumbnail path saved by an older version is no longer reused; the crop helper could delete a file at its socket path; the plugin did not start without a data folder from Noctalia; a conversion still running could be removed by the cache limit.

## 0.26.1

- The Wallhaven API key is added, changed or removed in Noctalia's settings; the panel's Manage key button opens them.
- Cropping a picture again for the same monitor size asks first: Replace the existing file, Save as new copy, or go Back. A crop is never lost or written over another file.
- Only files inside the plugin's own cache subfolders are ever deleted, also when the cache folder is a shared one. Working files (scan and colour lists) moved to a `work` subfolder.
- Wallhaven images are downloaded without following redirects, so they only come from Wallhaven's image servers.

## 0.26.0

- Settings in the panel: a Settings chip opens every setting in tabs (General, Rotation, Library, Sources, Display, Converter, Advanced) with a search across all of them. Changes are staged, marked, counted in a bar, and saved together; the panel opens again on the same tab after Noctalia closes it. Leaving with unsaved changes asks first. The API key is never shown.
- Noctalia's settings page lists the most important settings first, keeps rare ones under "show advanced", and shows dependent ones only when they matter.
- The Rotation screen has the rotation switch, the interval and the scope. Turning rotation on also turns off Noctalia's own rotation, says so, and offers Undo.
- Choosing what rotates is explained on the Rotation screen: what sources, Picks and weights are, with tooltips. New Picks only preset. "Add to rotation" is now "Add to Picks".
- Select several wallpapers (circle on a card, `s`, Shift with the arrow keys, `a`) and favorite, add to Picks, hide, save or move them to the Trash together. Move to Trash is also in a single wallpaper's actions.
- First start: one notification with an Open button, and a welcome card that walks through the folder, what rotates, the rotation switch and how to open the panel next time.
- Settings controls fit the value: Browse categories are chips, Color source monitor is a list of your monitors, file formats are small chips, and 0 or -1 values say what they mean (auto, as shell, off, at start only).
- A failed Move to Trash says why; saving several Wallhaven wallpapers notifies once with the total.
- Rotation: a missing source folder says "Folder not found", the footer says "Nothing to pick" when every source is off, `next` no longer picks the picture already on screen, and a `next` waiting on a picture that never arrives ends with "Nothing to change to".
- A search with no matches names the text and offers Clear search. The gallery has a Settings button.
- Number settings at their lowest or highest value keep − and + visible but dimmed, and say "Already at the lowest value" (or highest) on hover and on click. Animation speed shows its unit, "×".
- The converter's Close and Convert sit on its title row, so finished jobs can no longer push them out of view.
- `gio` is listed as a dependency (it is used for Move to Trash).
- Missing-tool hints give the install command for your distro (Fedora or Arch), and none where it isn't known.
- The welcome card's Copy button says "Copied".
- The Wallhaven filter row fits with both "× Color" and "× Similar" set.
- Return in the Rotation screen's Add folder field adds the folder.
- The converter lists running jobs and the newest finished ones (two rows), says how many earlier GIFs are in the output folder, and says "File not found" for a missing video.
- Fixes: Wallhaven tags and uploader never showed in the preview; Change next to "Theme colors come from" did not scroll to that setting; Status said "unknown" instead of idle for awww at start; reading a short clip kept its length for the next, longer one; `open-source` on a deleted file opened the file manager instead of saying it is gone; a Wallhaven picture showed its cache name in Up next when the cache folder was changed; `unhide all` with nothing hidden said "0 hidden wallpapers are back"; the store catalog entry still said 0.25.0; the crop dialog stayed blank with a long cache folder path; `open grid <tab>` was ignored after the core restarted; "Cache cleared" mentioned a restart when nothing was set aside.

## 0.25.0

- Opening the action menu or a dialog over a scrolled grid keeps the cards and the scroll position.
- A new folder says "Scanning…" until its count is known, without a "0 items" in between.

## 0.24.0

- The last purity or category chip, which can't be turned off, keeps its normal on look.
- Changing a weight under a preset makes the setup Custom instead of switching to another preset, and undoing the change returns to the preset.
- Each finished conversion has its own Show in folder and Apply.

## 0.23.0

- A folder added on the Rotation screen says "Scanning…" and shows its count as soon as the scan ends.
- Controls that can't act right now stay clickable, look dimmed, and say why when clicked (Noctalia shows no tooltip on disabled buttons).
- `apply wallhaven:<id>` with an unknown id says there is no such wallpaper; `save-cached` with nothing to save says so.
- Previous skips pictures you hid.
- Monitors with the same name each show their connector, and a command with a shared name lists the monitors instead of picking one.
- With per-monitor rotation each monitor gets its own change notification, and its Skip changes only that monitor.
- Converting the same video again writes a numbered GIF instead of replacing the first.

## 0.22.0

- Pictures outside the library folders, such as saved crops, show their file size in the preview like every other picture.

## 0.21.0

- Every card on the Status screen lines its values up in one column.
- Up next states and converter job rows line up with the rows around them.
- The "Monitor for colors" setting names its default like the others.

## 0.20.0

- A new search reads "Fetching…" on the Rotation screen until its first results arrive, and saving a search no longer blanks the other sources' counts.
- Pressing c on a GIF says GIFs can't be cropped.

## 0.19.0

- A monitor that is turned on again shows its GIF animating again instead of a frozen frame.
- The first picture on a monitor that was just turned to portrait is portrait.
- An empty Favorites tab says so at once instead of showing Loading first.
- A newly saved search shows "Fetching…" until its first results arrive, and fetches them right away.

## 0.18.0

- A disabled menu entry says why in a few words, for example "Crop to monitor (not for GIFs)".
- Turning off a monitor no longer redraws the other monitors with a fade, and the monitor that was turned off is not tried again.

## 0.17.0

- A picture shown recently is never shown again from the queue.
- A monitor that was turned off is not redrawn, and errors read in plain words ("Left is no longer connected") instead of awww's own text.
- `convert <file>` right after `close` still opens the converter.
- Favorites shows at once, also in a large library.

## 0.16.0

- Next always answers: it shows a picture that is already downloading as soon as it lands, fetches a Wallhaven source with no results right away, shows "Preparing the next wallpaper" once while it waits, and says "Nothing to change to" when nothing can be shown.
- The scroll wheel no longer changes a source's weight on the Rotation screen: weights use − and + buttons, and the page scrolls.
- The converter enables Convert only once the video has been read, says File not found for a missing file, shows finished jobs only for the video in the field, and keeps Show in folder and Apply on the button row so nothing is pushed out of the dialog.
- Command mistakes read as one sentence that names what to type instead, for example: Unknown preset "nope". Use local, wallhaven, mixed or custom.
- The strip shows its whole search hint.

## 0.15.0

- Switched off by a config reload (an edited or restored settings file), the plugin stops rotating and stops its awww within seconds, and shows Noctalia's wallpaper again where no other tool draws. After any exit its awww stops once another wallpaper tool runs or Noctalia exits, and a leftover daemon is stopped at start.
- Colors are read for the whole library in the background, so the color ribbon and Color sort work within minutes; a color filter that finds nothing while colors are still being read says how many are known.
- The crop dialog has its own card, so nothing behind it shows through.
- `apply` with a missing file says File not found. Typing mistakes in commands show at normal urgency, with one clear message: "There is no monitor called "nowhere"", "… isn't hidden".
- "Preparing next wallpaper…" ends when a download fails or its queue is rebuilt.
- Picks stay on in every preset: Local uses your local picks, Wallhaven your Wallhaven picks.
- Never show takes the card off the grid at once; in the Hidden tab Show again is the first action.
- A downloaded Wallhaven picture reads "Saved • Show in folder".
- The converter waits for a video before estimating, and a finished GIF has Show in folder and Apply.
- A one-monitor `next` and a monitor that changes shape leave the other monitors' queues alone.
- The widget tooltip names each monitor's picture; the tile shows a preset changed while paused.
- Smaller fixes: the footer no longer moves when a menu or dialog opens, the header stays whole under a dialog, the same details for a picture in every tab, "1 item" and other singulars, "1 warning" with its space and "last run just now", one value column in the Cache card, a labelled scrubber and a plain search hint in the strip, gallery and deck, and a shorter card tooltip.
- With debug logging, the parsed hyprctl monitors and every orientation correction are logged.

## 0.14.0

- Portrait and square monitors get pictures of their shape right away: every picture's size is read from its file header (python3) after each scan, instead of only from thumbnails. While sizes are still being read, a portrait monitor waits instead of taking a landscape picture.
- On Hyprland a rotated monitor keeps its portrait shape after the first wallpaper is drawn, because its size is now checked against hyprctl's transform.
- `never`, `favorite` and `keep` act on the picture on screen: a picture counts as current once it is drawn, and the footer says "Preparing next wallpaper…" until then.
- A cache Clear no longer causes "failed to decode image" warnings: pictures Noctalia has shown stay on disk until it restarts, and Status lists them separately.
- Enter reads the path in the converter and adds the search in Save this search.
- `clear-cache` takes one category, for example `clear-cache thumbs`.
- Status says "1 warning", and the Compositor row lines up with the rows above it.

## 0.13.0

- Convert works reliably: a command from the panel that gets lost on the way to the core is sent again, the core no longer floods the panels with unchanged updates, and every conversion step is logged and announced. `convert <file> start` converts from the command line.
- A cache Clear takes every picture off screen, open or closed, before deleting the files, and thumbnails come back under new names.
- A monitor turned portrait drops the landscape pictures already queued for it; `next <monitor>` changes only that monitor and says when it has to wait for a download.
- The action menu has exactly one highlight, also with the pointer resting on it.
- Wallhaven pictures are named `wallhaven-<id>` everywhere, including saved crops.
- Clear filters empties the search field too.
- Shift+Return and `c` act on the focused monitor; `focused` works as a monitor name in commands.
- Sort by Color no longer gets stuck on Loading; pictures without a colour sort last. A list that fails offers Try again.
- Rescan during a scan says Already scanning.
- A disabled or unplugged monitor leaves the Rotation screen, also when Noctalia sends no output event.
- Save this search, the converter and the crop dialog open over the dimmed screen.

## 0.12.0

- Thumbnails can no longer be poisoned for a session: every image path is checked (present and not empty) when the view is built, a thumbnail deleted since it was shown falls back to the placeholder, views are refreshed after a cache Clear, and a closed panel or layer leaves no image paths for Noctalia to load again later.
- Portrait (and square) monitors get pictures of their shape even in a library of thousands with few such pictures and most sizes not measured: rotation keeps shape buckets and prefers sources that have the monitor's shape.
- The action menu has one highlight colour, and a key press is not overridden by a resting pointer.
- With four or more monitors the per-monitor button reads "Apply here".

## 0.11.0

- Thumbnails no longer stay blank. Noctalia remembers a failed image path for the life of the shell, and cached thumbnails reused the same names in every session, so a path once loaded while missing stayed blank on later runs. Cached file names now carry a per-cache token that changes with a new or cleared cache, and an empty file is never shown.
- The action menu's backdrop is dimmed, and the menu has one highlight that follows the mouse.
- A portrait monitor gets portrait pictures: square pictures now rank after real fits on wide and tall screens.
- "Apply to one monitor" stays one row: equal buttons up to three monitors, a monitor dropdown with Apply beyond.
- Monitor make and model are shown without the serial number or a repeated connector.
- Identify and the Monitor names setting say that position names change when a monitor is added; Status has Rename… next to Identify.
- Rotation off is a neutral info row, not a red error.
- Converter sliders fill their column, dropdowns share one width, and rotation source rows reach the card edge.

## 0.10.0

- Wallhaven thumbnails always appear: downloads Noctalia refuses at its 8-request limit are retried, and a card shows its thumbnail as soon as the file exists.
- Monitors have names: Left / Middle / Right (Top / Bottom when stacked, Monitor N otherwise) or your own from the new Monitor names setting, used everywhere instead of connector names; commands accept them too. Make, model and connector are in tooltips and Status.
- Identify monitors (Status, the preview, the `identify` command) shows each monitor its name for two seconds.
- The UI adapts to the number of monitors: one monitor drops the per-monitor buttons, menu entries, headings and scope wording; three or four wrap the "Apply to one monitor" buttons two per row, and fit lines sit below the actions. Up next is grouped by monitor in screen order.
- Dialog and menu cards grow with their text, so buttons no longer hang below the welcome card or Save this search.
- Forms and tables line up: the converter is a two-column form with full-width sliders, Status and preview rows use fixed columns, and rotation weight sliders line up.
- The action menu opens over the dimmed grid; empty tabs drop the preview pane; Rotation and Status scroll without slivers under the header; the gallery grid reaches the preview.
- The crop box always has an outline.
- Status re-measures the cache when it opens; categories say what they hold; Clear is an outlined button.
- Text sizes match Noctalia's caption, body and title.
- Every button has a stable key, so clicks right after the panel opens are not lost.
- The widget tooltip explains clicks in short rows; the paused tile reads "Paused"; the strip's side column fits, with the browse keys in the search placeholder.

## 0.9.0

- The deck, gallery and strip open with an empty search field, so `.` and `,` browse right away, and they no longer overwrite the grid's search text.
- Never show can be undone: hidden wallpapers get a Hidden tab (and a Status link), where `x` or Show again brings them back; there is also an `unhide <path|wallhaven:id|all>` verb, and `never` over IPC offers Show again.
- Folders added in the Rotation screen can be removed there; folders from settings point to settings; removing any source asks first.
- The converter estimates GIF size from a 1 s sample of the clip instead of a fixed range that ran 2 to 8 times too high.
- GIF copies only ever shrink a GIF, and a copy made for a queued GIF that is dropped unseen is deleted.
- Freezing GIFs under a fullscreen window now freezes only that monitor; the others keep animating.
- Up next gives every monitor its next wallpaper first; a nested refill no longer doubles a queue.
- History cards for files outside the library (crops) show their size and a thumbnail.
- Status calls a stopped awww "idle" and only shows the RAM estimate while a GIF is shown.
- Presets can be undone with the Custom chip (or `preset custom`); Previous says when History has nothing earlier; Pause is disabled while rotation is off.
- Feedback everywhere: rejected IPC commands, Download with no save folder or an existing file, Show in folder on a missing file, crop on a GIF, favorite/unhide/restore over IPC, saved searches and collections (with duplicate checks), and different errors are no longer swallowed by a one-per-minute limit.
- Empty states offer Clear filters and Try again; the footer error can be dismissed; disabled controls say why.
- The welcome card blocks keys to the grid behind it; `.` in the preview opens a visible menu; tab clicks close an open dialog.
- The Wallhaven ribbon color shows as selected and a second click clears it; the last purity or category chip stays on and says why.
- The deck preview closes from the keyboard; favorite and pick show their state; the strip shows its tab and a key hint.
- Settings: the unused collection sync folder is gone, prefetch count starts at 1, browse defaults apply when changed, and descriptions match what the settings do.
- The conflict notification and Rotation screen offer "Turn off Noctalia rotation".

## 0.8.0

- Searching a large library is quick: the sorted list is built once and each keystroke only filters it, Backspace and clearing come back at once, and the old results stay on screen until the new ones are ready. Background work runs at Noctalia's fastest tick while it lasts.
- `open grid wallhaven` gives the Wallhaven tab its own search text instead of the Local one, and each tab's text is kept across panel opens.
- A fresh install opens on the Local tab; an old open request no longer picks the tab.
- `open <layout> <tab>` closes the layout when that tab is already showing, so one key opens and closes it.
- GIF copies are no longer made at the size the GIF already has, and rotation prepares a copy only for the next GIF per monitor, only at that monitor's size.
- Rotation measures a newly added image before showing it, so a portrait image from a folder that was just added stays off landscape monitors.
- The strip frames the selected card, keeps it centred and fills its width with cards.
- The crop dialog fits the panel, and the crop box starts on the whole image and can be zoomed with the wheel or a slider.
- The converter's length and estimates stop at the end of the clip.
- `restore` copies a wallpaper that is still in the plugin's cache to the save folder before handing back.
- The action menu shows the keyboard selection; the Rotation screen shows its status line once.

## 0.7.0

- Large libraries work: scanning, the index, searches and rotation picks run in short background slices, so no single callback outgrows Noctalia's 25 ms CPU budget and the plugin no longer stalls at "Scanning library…". A failed scan can no longer leave it stuck.
- The grid uses the panel's full width again, and the preview card keeps its width.
- Return in the Wallhaven search runs the search (it used to apply the selected wallpaper); there is also a Search button.
- Each tab keeps its own search text; Save this search saves what was typed.
- Per-monitor rotation keeps portrait images off landscape monitors, also when their size becomes known only after the thumbnail is made.
- The `convert <file>` command fills in the path again.
- The action menu and the large preview say how to close them (Escape always closes the panel).
- Up next no longer shows items from sources that are not in use.
- On start, every monitor shows Noctalia's wallpaper until something is applied.
- The strip keeps the selected card in view.
- The grid opens attached to the bar by default, at 1000x680, with tabs and search in one header row. The README lists the Hyprland keybinds.

## 0.6.0

- The grid no longer spreads its header down the panel or shows empty bands: every node now sets its flex growth, lists up to 240 items build every row, and the scroll position only ever comes from scrolling.
- The gallery grid uses the full width beside the preview; the preview image fits inside its card.
- The converter dialog no longer reopens on every panel open.
- The search field is focused only after `/`, so the letter shortcuts work when the grid opens.
- Deck, gallery and strip: type `.` or `>` (next) and `,` or `<` (previous) into the empty search field to browse.
- Per-monitor rotation keeps portrait images off landscape monitors (and the reverse) while other images exist.
- Favorites update right away when changed over IPC; an empty Favorites tab explains how to add one.
- A blocked Find similar search explains itself and offers to open it on wallhaven.cc; no more raw error keys.
- `open <layout> <tab>` switches tabs on an open grid instead of closing it.
- The control center tile stays usable with rotation off.
- The first pick turns the Picks source on; saved searches are labelled by their query and filters; the add folder field clears after adding.
- The converter size warning defaults to 250 MB.

## 0.5.0

- No more black flash when a monitor switches between a still and a GIF: awww draws the same still underneath while Noctalia fades in or out.
- GIFs animate again after a fullscreen pause. awww 0.12.1 cannot resume, so the plugin restarts awww and redraws them; pausing GIFs while fullscreen is now off by default.
- The grid fills the whole panel, starts at the top on open and on tab changes, and no longer shows blank areas on the Wallhaven tab.
- Applying a still always shows Noctalia's wallpaper, including on a monitor another tool left hidden.
- GIFs that already match a monitor are used as they are instead of being copied; copies replace the original without a second transition, and the cache is pruned after each copy.
- Converter estimates: GIF size is shown as a range calibrated on real footage, and awww memory is estimated per monitor at the monitor's size.
- The `convert` verb opens the converter dialog even when the grid was closed; `apply` and `convert` accept unquoted paths with spaces.
- The self-test warns about other wallpaper tools (another awww namespace, swww, hyprpaper, swaybg, mpvpaper); the Status screen refreshes the awww check and shows when the self-test last ran.
- Gallery columns no longer run under the preview; deck and gallery backdrops are opaque; the preview image no longer turns black after scrolling.
- `next` with empty rotation queues applies a Wallhaven pick as soon as it downloads.
- Debug logging records each apply, handover step, pause change and rotation decision.

## 0.4.1

- Disabling the plugin no longer leaves monitors without a wallpaper; awww keeps drawing and the new `restore` verb hands back explicitly.
- Outputs awww stops showing (daemon crash, monitor replug) return to Noctalia automatically.
- Refused background commands no longer leave scans, rotation or downloads stuck; a failed request no longer stops Wallhaven rotation.
- Switching the renderer to Noctalia hands awww outputs back.
- Faster rotation picks on large libraries; thumbnails no longer invalidate every query.
- Rotation weight slider saves its value; Keep moves to Ctrl+K and Shift+Tab works in the grid.
- The filmstrip no longer takes all keyboard input; monitor ratios snap to Wallhaven's standard ones.
- Cache cleanup only ever touches the plugin's own cache folders.

## 0.4.0

- Self-test from the Status screen or the `selftest` verb: dependencies, cache, state, outputs, compositor events, Noctalia rotation conflict, awww and Wallhaven.
- Faster color and random sorting on large libraries; library index saves are batched.
- Store page README.

## 0.3.0

- Video to GIF converter with start, length, fps, size, crop position, dithering and loop smoothing, live estimates, progress and cancel.
- Watched folder offers new videos for conversion.
- GIFs are prepared per monitor at the exact pixel size before awww plays them, with an awww memory estimate and warning.
- Crop to monitor: drag a monitor-shaped box over the image, save the crop and apply it.

## 0.2.0

- Coverflow deck layer with eased sliding, dimmed backdrop of the selected wallpaper and full screen peek.
- Filmstrip layer docked to the bottom or top edge.
- Fullscreen gallery layer with a virtualized grid, full details preview and color ribbon.
- Layers browse with the focused search field, Tab focus and an arrow-key scrubber; `open` toggles them.

## 0.1.0

- Grid panel with Local, Wallhaven, Favorites, Picks and History tabs, a virtualized grid, preview pane and keyboard map.
- Rotation and Status screens, first-run card, color ribbon, disabled-with-reason hints.
- Bar widget (click opens, right click next, scroll next/prev) and control center tile (pause, cycle presets).
- Weighted rotation over folders, saved Wallhaven searches, collections and picks, with presets, per-monitor scope, queue, history and no-repeat memory.
- Hybrid renderer: Noctalia draws stills, awww draws GIFs in its own namespace; fullscreen pause on Hyprland.
- Wallhaven client with header-only auth, client-side purity and ratio checks, seeds, rate limiting and backoff.
- Cache with LRU pruning, Keep/Download, auto-save and startup cleanup.
- Dry run mode for safe first tests.
