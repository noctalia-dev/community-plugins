#!/usr/bin/env python3
"""Profile picture picker and square/circle avatar processor for Status Window.

Picker order (standard desktop file choosers only, no custom UI windows):
  1. xdg-desktop-portal FileChooser.OpenFile via GLib/Gio D-Bus
  2. zenity --file-selection
  3. kdialog --getopenfilename

Image processing (Pillow):
  - EXIF auto-transpose
  - Center-crop and Lanczos resize to 192x192
  - Caches unmasked square copy as avatar_raw.png for instant Square <-> Circle re-baking
  - Applies 3x supersampled anti-aliased alpha mask -> atomic avatar_<ms>.png
"""

import argparse
import glob
import json
import os
import shutil
import subprocess
import sys
import time
import urllib.parse

AVATAR_SIZE = 192
MAX_ORIG_DIM = 1600
ALIGN_Y = {"top": 0.0, "center": 0.5, "bottom": 1.0}


def emit(payload: dict, exit_code: int = 0):
    sys.stdout.write(json.dumps(payload) + "\n")
    sys.stdout.flush()
    sys.exit(exit_code)


def default_pictures_dir() -> str:
    pics = os.path.expanduser("~/Pictures")
    if os.path.isdir(pics):
        return pics
    return os.path.expanduser("~")


def pick_via_portal() -> tuple[bool, str | None, bool]:
    """Returns (supported, selected_path, cancelled)."""
    try:
        from gi.repository import Gio, GLib
    except Exception:
        return (False, None, False)

    try:
        bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
    except Exception:
        return (False, None, False)

    unique_name = bus.get_unique_name()
    if not unique_name:
        return (False, None, False)

    sender = unique_name.lstrip(":").replace(".", "_")
    token = f"sw_avatar_{os.getpid()}_{int(time.time() * 1000)}"
    req_path = f"/org/freedesktop/portal/desktop/request/{sender}/{token}"

    result = {"done": False, "path": None, "cancelled": False}
    loop = GLib.MainLoop()

    def on_response(_conn, _sender, _obj_path, _iface, _signal, params):
        try:
            response_code, results = params.unpack()
            if response_code == 0:
                uris = results.get("uris") or []
                if uris:
                    parsed = urllib.parse.urlparse(uris[0])
                    if parsed.scheme == "file":
                        result["path"] = urllib.parse.unquote(parsed.path)
            else:
                result["cancelled"] = True
        except Exception:
            result["cancelled"] = True
        result["done"] = True
        loop.quit()

    sub_id = bus.signal_subscribe(
        "org.freedesktop.portal.Desktop",
        "org.freedesktop.portal.Request",
        "Response",
        req_path,
        None,
        Gio.DBusSignalFlags.NONE,
        on_response,
    )

    try:
        image_filter = (
            "Images",
            [
                (0, "*.png"), (0, "*.PNG"),
                (0, "*.jpg"), (0, "*.JPG"),
                (0, "*.jpeg"), (0, "*.JPEG"),
                (0, "*.webp"), (0, "*.WEBP"),
                (0, "*.bmp"), (0, "*.BMP"),
                (0, "*.gif"), (0, "*.GIF"),
            ],
        )
        all_filter = ("All Files", [(0, "*")])

        options = {
            "handle_token": GLib.Variant("s", token),
            "accept_label": GLib.Variant("s", "Select"),
            "multiple": GLib.Variant("b", False),
            "filters": GLib.Variant("a(sa(us))", [image_filter, all_filter]),
            "current_folder": GLib.Variant.new_bytestring(
                os.fsencode(default_pictures_dir())
            ),
        }

        bus.call_sync(
            "org.freedesktop.portal.Desktop",
            "/org/freedesktop/portal/desktop",
            "org.freedesktop.portal.FileChooser",
            "OpenFile",
            GLib.Variant("(ssa{sv})", ("", "Choose Profile Picture", options)),
            GLib.VariantType("(o)"),
            Gio.DBusCallFlags.NONE,
            15000,
            None,
        )

        GLib.timeout_add_seconds(270, lambda: (loop.quit(), False)[1])
        loop.run()
    except Exception:
        bus.signal_unsubscribe(sub_id)
        return (False, None, False)

    bus.signal_unsubscribe(sub_id)
    if not result["done"]:
        return (True, None, True)
    return (True, result["path"], result["cancelled"])


def pick_via_zenity() -> tuple[bool, str | None, bool]:
    exe = shutil.which("zenity")
    if not exe:
        return (False, None, False)
    try:
        proc = subprocess.run(
            [
                exe,
                "--file-selection",
                "--title=Choose Profile Picture",
                f"--filename={default_pictures_dir()}/",
                "--file-filter=Images | *.png *.PNG *.jpg *.JPG *.jpeg *.JPEG *.webp *.WEBP *.bmp *.gif",
                "--file-filter=All Files | *",
            ],
            capture_output=True,
            text=True,
            timeout=270,
        )
        if proc.returncode == 0 and proc.stdout.strip():
            return (True, proc.stdout.strip(), False)
        return (True, None, True)
    except Exception:
        return (False, None, False)


def pick_via_kdialog() -> tuple[bool, str | None, bool]:
    exe = shutil.which("kdialog")
    if not exe:
        return (False, None, False)
    try:
        proc = subprocess.run(
            [
                exe,
                "--title", "Choose Profile Picture",
                "--getopenfilename",
                default_pictures_dir(),
                "Images (*.png *.jpg *.jpeg *.webp *.bmp *.gif);;All Files (*)",
            ],
            capture_output=True,
            text=True,
            timeout=270,
        )
        if proc.returncode == 0 and proc.stdout.strip():
            return (True, proc.stdout.strip(), False)
        return (True, None, True)
    except Exception:
        return (False, None, False)


def pick_file() -> tuple[str | None, bool, str | None]:
    for picker in (pick_via_portal, pick_via_zenity, pick_via_kdialog):
        supported, path, cancelled = picker()
        if supported:
            return (path, cancelled, None)
    return (None, False, "Install zenity, kdialog, or python3-gobject for file picking.")


def process_avatar(source_path: str, data_dir: str, shape: str, align: str = "center") -> dict:
    try:
        from PIL import Image, ImageDraw, ImageOps
    except Exception:
        return {"ok": False, "error": "Install Python Pillow (python3-pillow) for custom avatars."}

    src = os.path.abspath(os.path.expanduser(source_path))
    if not os.path.isfile(src):
        return {"ok": False, "error": "Image file not found."}

    os.makedirs(data_dir, exist_ok=True)
    raw_path = os.path.join(data_dir, "avatar_raw.png")
    orig_path = os.path.join(data_dir, "avatar_orig.png")
    final_align = align if align in ALIGN_Y else "center"

    try:
        with Image.open(src) as opened:
            img = ImageOps.exif_transpose(opened).convert("RGBA")
    except Exception as e:
        return {"ok": False, "error": f"Unsupported image: {e}"}

    # Cache capped uncropped original so Top / Center / Bottom re-crops cleanly anytime
    if os.path.abspath(src) not in (os.path.abspath(raw_path), os.path.abspath(orig_path)):
        orig_copy = img.copy()
        if max(orig_copy.width, orig_copy.height) > MAX_ORIG_DIM:
            orig_copy.thumbnail((MAX_ORIG_DIM, MAX_ORIG_DIM), Image.Resampling.LANCZOS)
        tmp_orig = orig_path + ".tmp.png"
        orig_copy.save(tmp_orig, "PNG")
        os.replace(tmp_orig, orig_path)

    square = ImageOps.fit(
        img,
        (AVATAR_SIZE, AVATAR_SIZE),
        method=Image.Resampling.LANCZOS,
        centering=(0.5, ALIGN_Y[final_align]),
    )

    if os.path.abspath(src) != os.path.abspath(raw_path):
        tmp_raw = raw_path + ".tmp.png"
        square.save(tmp_raw, "PNG")
        os.replace(tmp_raw, raw_path)

    final_shape = "circle" if shape == "circle" else "square"
    ss = 3
    big = AVATAR_SIZE * ss
    mask = Image.new("L", (big, big), 0)
    draw = ImageDraw.Draw(mask)
    if final_shape == "circle":
        draw.ellipse([0, 0, big - 1, big - 1], fill=255)
    else:
        rad = int(round(AVATAR_SIZE * 0.145 * ss))
        draw.rounded_rectangle([0, 0, big - 1, big - 1], radius=rad, fill=255)
    mask = mask.resize((AVATAR_SIZE, AVATAR_SIZE), Image.Resampling.LANCZOS)

    r, g, b, a = square.split()
    combined_alpha = Image.composite(a, Image.new("L", (AVATAR_SIZE, AVATAR_SIZE), 0), mask)
    out_img = Image.merge("RGBA", (r, g, b, combined_alpha))

    out_path = os.path.join(data_dir, f"avatar_{int(time.time() * 1000)}.png")
    tmp_out = out_path + ".tmp.png"
    out_img.save(tmp_out, "PNG")
    os.replace(tmp_out, out_path)

    keep = {os.path.abspath(out_path), os.path.abspath(raw_path), os.path.abspath(orig_path)}
    for old in glob.glob(os.path.join(data_dir, "avatar_*.png")):
        if os.path.abspath(old) not in keep:
            try:
                os.remove(old)
            except OSError:
                pass

    return {
        "ok": True,
        "path": out_path,
        "rawPath": raw_path,
        "origPath": orig_path if os.path.isfile(orig_path) else raw_path,
        "shape": final_shape,
        "align": final_align,
    }


def clear_avatars(data_dir: str) -> dict:
    for path in glob.glob(os.path.join(data_dir, "avatar_*.png")):
        try:
            os.remove(path)
        except OSError:
            pass
    return {"ok": True}


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--data-dir", required=True, help="Plugin data directory")
    p.add_argument("--shape", default="square", choices=["square", "circle"])
    p.add_argument("--align", default="center", choices=["top", "center", "bottom"])
    group = p.add_mutually_exclusive_group(required=True)
    group.add_argument("--pick", action="store_true", help="Open desktop file chooser")
    group.add_argument("--source", help="Process an existing image path directly")
    group.add_argument("--clear", action="store_true", help="Delete cached avatar PNGs")
    args = p.parse_args()

    if args.clear:
        emit(clear_avatars(args.data_dir))

    if args.pick:
        chosen, cancelled, err = pick_file()
        if err:
            emit({"ok": False, "error": err})
        if cancelled or not chosen:
            emit({"ok": False, "cancelled": True})
        emit(process_avatar(chosen, args.data_dir, args.shape, args.align))

    emit(process_avatar(args.source, args.data_dir, args.shape, args.align))


if __name__ == "__main__":
    main()
