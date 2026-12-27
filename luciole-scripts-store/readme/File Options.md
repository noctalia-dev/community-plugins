# File Options

A multi-tool for files and folders selected in Luciole. It inspects the
selection, offers only the actions that fit, and writes results beside their
source. **Rotate images** is the one in-place action: it replaces each selected
image only after a successful rotation. Otherwise nothing you already have is
overwritten: most results get a numbered suffix when the name is taken, and
conversions skip a file whose target name already exists.

## How it works

- Run it from Luciole's custom-script menu. With no selection it exits silently.
- Actions are picked from a `noctalia dmenu` list. Choices you use most often
  move to the top; the counts are stored under the state folder.
- Mixed selections are handled by kind: images first, then video and audio,
  then PDFs. If every selected item is a real folder (symlinks don't count), the
  folder actions are shown instead.
- Merge actions appear only when at least two matching files are selected.
- Pressing Escape in an action menu cancels only that file type's menu; later
  file-type menus still appear for a mixed selection.
- Tools that can take a while report overall progress in a notification with a
  **Cancel** button. Cancel and the Trash actions described below need
  `dbus-monitor` to receive clicks; without it the notifications still appear.
## Images

- **Merge images into PDF** combines two or more images into `merged.pdf` beside
  the first page, adding a numbered suffix if that name is taken. It asks for
  **File list order** (the order Luciole passes, normally the visible file
  order), **Reverse**, **Choose in a grid**, or **Choose one by one**. In the
  grid, click the thumbnails in the order they should appear; each click adds
  the next number in the top-left corner, clicking a numbered image removes it
  and renumbers the rest, and **Merge** is enabled once at least two images are
  selected. Only the selected images are merged, in that order. The grid is
  resizable: widening shows more thumbnails per row, and narrowing wraps them
  onto more rows. **Cancel** or Escape aborts. While the grid's thumbnails are
  being prepared, a **Preparing thumbnails…** notification appears and up to
  four thumbnails are generated in parallel; cancelling the notification stops
  preparation without merging. Luciole does not preserve click order, so use
  one of the choose options for an arbitrary order.
- **Convert images to individual PDFs** writes `<name>.pdf` for each image.
- **Compress images** re-encodes each image at quality 85 with ImageMagick's
  `convert`. A result that is not smaller is deleted and counted as skipped.
- **Rotate images** asks for `90 clockwise`, `90 anticlockwise`, or a custom
  whole-number angle from -360 to 360 (positive is clockwise, negative is
  anticlockwise), then replaces each selected image in place. The original is
  kept if rotation fails, the file mode is preserved, and symlinks are skipped.
- **Crop images** opens a small GTK window with the selected image. Drag the
  area to keep and press **Crop** (or Enter); Escape cancels. Arrow keys nudge
  the selection by one original pixel, Shift+arrows resize it, and after the
  first drag its corner and edge handles can be dragged. Aspect-ratio presets
  are **Free**, **1:1**, **4:3**, **3:2**, and **16:9**. The pointer changes
  from a crosshair to move or resize arrows over the selection and its handles.
  EXIF orientation is applied first, so the preview and result appear upright.
  The result is written as `<name>-cropped.<ext>` and the original is untouched.
  For a batch, check **Apply this crop to all same-size images** to reuse the
  crop for later images with identical oriented dimensions; different sizes
  still get their own dialog. Cancelling or pressing Escape stops the remaining
  batch.
- **Resize images** opens a GTK dialog with percentage presets (**75%**,
  **50%**, **25%**), maximum long-edge presets (**1920**, **1280**, **800**
  px), or exact width and height with **Lock aspect ratio**. **Do not upscale**
  is on by default. Press **Resize** (or Enter) to apply; **Cancel** or Escape
  aborts. The result is written as `<name>-resized.<ext>`, skipping images whose
  dimensions would be unchanged; originals are untouched.
- **Convert image format** asks for a format ImageMagick can write, then writes
  `<name>.<format>`.

## Video and audio

- **Video Tools** first asks what to do:
  - **Compress** re-encodes to H.264/AAC MP4 as `<name>-compressed.mp4` (CRF 28,
    128 kbit/s audio, `faststart`). A result that is not smaller is skipped.
  - **Convert file format** asks for an `ffmpeg` muxer that writes a single
    file and writes `<name>.<extension>`. Multi-file and streaming muxers are not
    offered, so the collision check guards every file FFmpeg can write.
  - **Convert video codec** asks for the target codec and lists only encoders
    the installed FFmpeg provides. **H.264** writes `<name>-h264.mp4` and
    **H.265 / HEVC** writes `<name>-h265.mp4`, both with AAC audio. **VP9** and
    **AV1** write `<name>-vp9.webm` and `<name>-av1.webm` with Opus audio
    (falling back to Vorbis when needed). A numbered suffix is added if the
    result name is taken.
  - **Convert audio codec** transcodes the video's audio track while copying
    the video stream unchanged. It offers **AAC**, **Opus**, **MP3**, **FLAC**,
    and **Vorbis** encoders available in the installed FFmpeg, and writes
    `<name>-<codec>.mkv` (`-aac`, `-opus`, `-mp3`, `-flac`, or `-vorbis`).
    Existing result names get a numbered suffix.
- **Audio** asks for an `ffmpeg` format that writes a single file and writes
  `<name>.<extension>`.
- A conversion is skipped when its target file already exists; nothing is
  replaced.
- After a batch, the notification offers **Move originals to Trash** for the
  files that were converted.

## PDF

- **Merge** joins two or more PDFs into `merged.pdf` beside the first one in the
  chosen order, adding a numbered suffix if that name is taken. It asks for
  **File list order**, **Reverse**, **Choose in a grid**, or **Choose one by
  one**. The grid shows each PDF's first page; clicking thumbnails picks the
  order, a second click removes and renumbers, and **Merge** is enabled once at
  least two PDFs are selected. Only the selected PDFs are merged, in that
  order. Thumbnail preparation shows the same progress notification, runs up to
  four jobs in parallel, and can be cancelled. **Cancel** or Escape aborts.
- **Compress** runs Ghostscript at the level you pick:
  - `screen` (smallest), `ebook` (balanced), `printer` (high quality), or
    `prepress` (highest quality).
  - Writes `<name>-compressed.pdf` and deletes the result when it would not be
    smaller than the original.
- **OCR** runs `ocrmypdf --skip-text -l eng` into `<name>-ocr.pdf`; pages that
  already contain text are left alone. The language is fixed to English at the
  top of the script (`OCR_LANG`).
- **Split into images** renders pages into a new `<name>-pages` folder; pick
  `png`, `jpeg`, or `tiff` and 150, 72, or 300 DPI.
- **Split into pages** writes one PDF per page into `<name>-pages` with `qpdf`.
- **Extract pages** asks for a `qpdf` page range such as `1-3,7` and writes
  `<name>-extract.pdf`.
- **Rotate** turns every page 90° clockwise, 180°, or 90° counter-clockwise into
  `<name>-rotated.pdf`.
- **Extract text** writes a layout-preserving `<name>.txt`; an empty result is
  removed.
- **Extract embedded images** saves the images already inside the PDF into
  `<name>-images`, and is skipped when the PDF has none.

## Folders

Selecting only folders opens a smaller menu:

- **Compress contents** walks every selected folder, finds each image, video,
  and PDF, and compresses it beside itself:
  - images at quality 85 (`-compressed.<ext>`),
  - video to H.264/AAC MP4 (`-compressed.mp4`),
  - PDFs with Ghostscript's `ebook` level (`-compressed.pdf`).

  Existing results and files that would not shrink are skipped, and the
  originals are kept. The notification summarises compressed, skipped, and
  failed counts.

- **Merge folders** (two or more folders) copies the other folders into one
  destination:
  - Pick one of the selected folders as the destination, or type a name to
    create a new folder beside them. Prefix the name with `+` to force creating
    it when the text would otherwise match a listed folder.
  - Identical files are skipped, and a different file with the same name gets a
    `-2`, `-3`, … suffix. A folder that already exists at the target is merged
    into instead of replaced.
  - If a selected folder lies inside another selected folder, the merge is
    refused.
  - Cancelling removes a destination folder the script had just created. If you
    merged into an existing folder, partial files may remain, but the originals
    are untouched.
  - When everything succeeded, the notification offers **Delete originals**,
    which moves the source folders to the Trash with `gio`.

## Output names

Results stay next to their source. The common suffixes are `-compressed`,
`-ocr`, `-extract`, `-rotated`, `-cropped`, `-resized`, `-pages`, `-images`,
and `merged`; video/audio codec conversions add the codec name (`-h264`,
`-h265`, `-vp9`, `-av1`, `-aac`, `-opus`, `-mp3`, `-flac`, or `-vorbis`).
Numbered variants such as `merged-2.pdf` are used instead of overwriting. **Rotate images** is the exception: it replaces the original path
and keeps its mode.

## Removing originals

After a successful batch that produced new files, the completion notification
offers **Move originals to Trash** for the source files. This is available for
image merge, conversion, compression, resizing, cropping, and format
conversion, media conversion, PDF merge/compress/OCR/split/rotate, and folder
compression and merging. It is not offered for **Rotate images** because that
action replaces the original in place, nor for PDF extract actions whose output
is only a subset of the source.

The action never runs automatically: originals are only moved when you click it.
It requires `gio` and `dbus-monitor`; without them the summary notification is
shown without the action.

## Requirements

`File Options` needs `sh`, `busctl` for notifications, `noctalia` for its menus,
and the usual core utilities (`find`, `file`, `stat`, `mktemp`, `setsid`). Each
action checks for the tools it needs and reports a missing command instead of
failing silently.

| Task | Commands |
| --- | --- |
| Notifications, Cancel, and Trash actions | `busctl`, `dbus-monitor` |
| Images | `img2pdf`, `convert` (ImageMagick 6), `magick` (ImageMagick 7) |
| Crop or resize images, or choose image merge order in a grid | ImageMagick and `python3` with PyGObject and GTK 3 |
| Choose PDF merge order in a grid | `pdftoppm` and `python3` with PyGObject and GTK 3 |
| Video and audio | `ffmpeg`, `ffprobe` |
| PDF | `qpdf`, `pdfinfo`, `gs`, `ocrmypdf`, `pdftoppm`, `pdftotext`, `pdfimages` |
| Trash | `gio` |

Settings and menu usage counts live under `$XDG_STATE_HOME/luciole` (usually
`~/.local/state/luciole`). `flock` is used when available so concurrent
invocations do not lose counts, but it is optional. Results are written beside
their source, so those folders must be writable.
