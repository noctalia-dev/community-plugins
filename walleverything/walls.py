#!/usr/bin/env python3
"""Helper for the WallEverything Noctalia plugin. Standard library only (+ ffmpeg/ffprobe).

Every command prints exactly one JSON object on stdout: {"ok": true, ...} or {"ok": false, "error": "..."}.

  list     --source S [--page N] [--query Q] [--category C] [--min-res WxH] [--orient landscape|portrait] [--sort K] [--kind image|video]
  fetch    --item JSON --progress FILE         download a remote item into the library (detached by the panel)
  frames   --item JSON --out DIR               cut a video preview into JPEG frames for the panel
  preview  --item JSON                         URL (or path) of a video preview clip, for mpv
  random   --source library|favorites|images|videos   pick one local file (wallpaper rotation)
  categories --source S                         category list of a source
  we-props --path <item>/project.json           editable properties of a Wallpaper Engine scene/web wallpaper
  vinfo    --path VIDEO                         codec/size/fps of a video, its kept original, ffmpeg encoders
  optimize --path VIDEO --width W --height H [--fps N] [--crf Q] [--codec h264|hevc] [--encoder auto|gpu|cpu]
           [--keep-res] [--force] [--progress FILE]   re-encode for the screen, original kept in .originals/
  restore  --path VIDEO                         put the original of an optimized video back

Sources: library, favorites, moewalls, motionbgs, wallhaven, wallpaperengine, gh:<owner>/<repo>
Common options: --image-dir --video-dir --cache-dir --data-dir [--wallhaven-key-file F] [--quality 4k|hd]

Wallpaper Engine items: kind "video" (path = the video file, played by mpvpaper) or "live" (scene/web,
path = <item dir>/project.json, played by linux-wallpaperengine); still = an image for Noctalia's colors.

Unified item: {id, source, kind, title, category, res "WxH" or "4K", w, h, size, mtime,
               thumb (URL or local path), url (download/page URL), path (local file, if any), fav, downloaded}
"""

import argparse
import concurrent.futures
import hashlib
import html
import json
import os
import random
import re
import shutil
import signal
import struct
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request

UA = "Mozilla/5.0 (X11; Linux x86_64; rv:140.0) Gecko/20100101 Firefox/140.0"
TIMEOUT = 20
PAGE_SIZE = 24
IMAGE_EXT = (".jpg", ".jpeg", ".png", ".webp", ".bmp", ".gif")
VIDEO_EXT = (".mp4", ".webm", ".mkv", ".mov")
LFS_POINTER = b"version https://git-lfs.github.com/spec/"
PROBE_BUDGET = 8      # seconds of image-size probing per helper run (see gh_probe_dims)
PROBE_CHUNK = 128
PROBE_THREADS = 32
PROBE_TIMEOUT = 6
THUMB_WIDTH = 400
THUMB_MAX_AGE = 30 * 86400        # thumbnails not shown for 30 days are deleted
THUMB_MAX_BYTES = 200 * 1024 ** 2  # and the oldest go when the folder is bigger than this
WSRV = "https://wsrv.nl/?url={url}&w=" + str(THUMB_WIDTH) + "&h=" + str(THUMB_WIDTH) + "&fit=inside&output=jpg&q=80"

ARGS = None  # parsed command line, set in main()


# =============================================================================== utils

class Fail(Exception):
    pass


def out(obj):
    sys.stdout.write(json.dumps(obj, ensure_ascii=False))
    sys.stdout.write("\n")


def fetch_text(url, referer=None, headers=None):
    req = urllib.request.Request(url, headers={"User-Agent": UA, **(headers or {})})
    if referer:
        req.add_header("Referer", referer)
    with urllib.request.urlopen(req, timeout=TIMEOUT) as resp:
        return resp.read().decode("utf-8", "replace")


def fetch_json(url, headers=None):
    return json.loads(fetch_text(url, headers=headers))


def fetch_range(url, n, timeout=TIMEOUT):
    req = urllib.request.Request(url, headers={"User-Agent": UA, "Range": f"bytes=0-{n - 1}"})
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return resp.read(n)


def read_json(path, default):
    try:
        with open(path) as f:
            return json.load(f)
    except (OSError, ValueError):
        return default


def write_json(path, obj):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    # Unique temp name: the panel runs several helpers at once (list + categories) that may
    # write the same cache file; a shared ".tmp" made the slower one fail on os.replace.
    tmp = f"{path}.{os.getpid()}.{threading.get_ident()}.tmp"
    try:
        with open(tmp, "w") as f:
            json.dump(obj, f, ensure_ascii=False)
        os.replace(tmp, path)
    finally:
        if os.path.exists(tmp):
            os.remove(tmp)


def h(s):
    return hashlib.sha1(s.encode()).hexdigest()[:16]


def xdg_dir(name, fallback):
    home = os.path.expanduser("~")
    cfg = os.path.join(os.environ.get("XDG_CONFIG_HOME") or os.path.join(home, ".config"), "user-dirs.dirs")
    try:
        with open(cfg) as f:
            m = re.search(rf'^XDG_{name}_DIR="([^"]+)"', f.read(), re.M)
        if m:
            return m.group(1).replace("$HOME", home)
    except OSError:
        pass
    return os.path.join(home, fallback)


def image_dir():
    return os.path.expanduser(ARGS.image_dir) if ARGS.image_dir else xdg_dir("PICTURES", "Pictures")


def video_dir():
    return os.path.expanduser(ARGS.video_dir) if ARGS.video_dir else xdg_dir("VIDEOS", "Videos")


def kind_of(path):
    p = path.lower()
    if p.endswith(VIDEO_EXT):
        return "video"
    if p.endswith(IMAGE_EXT):
        return "image"
    return None


def parse_res(res):
    m = re.match(r"^(\d+)\s*[x×]\s*(\d+)$", res or "")
    return (int(m.group(1)), int(m.group(2))) if m else (0, 0)


def image_dims(data):
    """Width/height from the first bytes of a PNG, JPEG, WebP or GIF file, or None."""
    if data[:8] == b"\x89PNG\r\n\x1a\n" and len(data) >= 24:
        return struct.unpack(">II", data[16:24])
    if data[:6] in (b"GIF87a", b"GIF89a") and len(data) >= 10:
        return struct.unpack("<HH", data[6:10])
    if data[:4] == b"RIFF" and data[8:12] == b"WEBP" and len(data) >= 30:
        chunk = data[12:16]
        if chunk == b"VP8 ":
            w, hh = struct.unpack("<HH", data[26:30])
            return w & 0x3FFF, hh & 0x3FFF
        if chunk == b"VP8L":
            b = data[21:25]
            return 1 + (((b[1] & 0x3F) << 8) | b[0]), 1 + (((b[3] & 0xF) << 10) | (b[2] << 2) | ((b[1] & 0xC0) >> 6))
        if chunk == b"VP8X":
            return 1 + int.from_bytes(data[24:27], "little"), 1 + int.from_bytes(data[27:30], "little")
    if data[:2] == b"\xff\xd8":
        i = 2
        while i + 9 < len(data):
            if data[i] != 0xFF:
                i += 1
                continue
            m = data[i + 1]
            if m in (0xC0, 0xC1, 0xC2, 0xC3, 0xC5, 0xC6, 0xC7, 0xC9, 0xCA, 0xCB, 0xCD, 0xCE, 0xCF):
                hh, w = struct.unpack(">HH", data[i + 5:i + 9])
                return w, hh
            if m in (0xD8, 0x01, 0xFF) or 0xD0 <= m <= 0xD7:
                i += 2 if m != 0xFF else 1
                continue
            i += 2 + struct.unpack(">H", data[i + 2:i + 4])[0]
    return None


def video_dims(path_or_url):
    try:
        r = subprocess.run(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries",
                            "stream=width,height", "-of", "csv=p=0:s=x", path_or_url],
                           capture_output=True, text=True, timeout=20)
        w, hh = r.stdout.strip().split("x")[:2]
        return int(w), int(hh)
    except Exception:
        return None


def set_dims(item, wh):
    if wh:
        item["w"], item["h"] = int(wh[0]), int(wh[1])
        item["res"] = f"{item['w']}x{item['h']}"


def safe_name(name):
    name = os.path.basename(name)
    name = re.sub(r"[^\w.\-]+", "-", name).strip("-.")
    return name or "wallpaper"


# =============================================================================== favorites / downloads

def favorites_path():
    return os.path.join(ARGS.data_dir, "favorites.json")


def downloads_path():
    return os.path.join(ARGS.data_dir, "downloads.json")


def load_favorites():
    favs = read_json(favorites_path(), [])
    return favs if isinstance(favs, list) else []


def load_downloads():
    d = read_json(downloads_path(), {})
    return {k: v for k, v in d.items() if isinstance(v, str) and os.path.exists(v)} if isinstance(d, dict) else {}


def decorate(items):
    """Mark favorites and already-downloaded remote items."""
    fav_ids = {f.get("id") for f in load_favorites()}
    downloads = load_downloads()
    for it in items:
        it["fav"] = it["id"] in fav_ids
        if not it.get("path") and it["id"] in downloads:
            it["path"] = downloads[it["id"]]
        it["downloaded"] = bool(it.get("path"))
    return items


# =============================================================================== thumbnails (local files)

def thumbs_dir():
    return os.path.join(ARGS.cache_dir, "thumbs")


def local_thumb(path, kind, mtime):
    """Small JPEG of a local image or of a video frame, cached by path+mtime."""
    dest = os.path.join(thumbs_dir(), f"l-{h(path + str(mtime))}.jpg")
    if os.path.exists(dest):
        return dest
    os.makedirs(thumbs_dir(), exist_ok=True)
    pre = ["-ss", "1"] if kind == "video" else []
    cmd = ["ffmpeg", "-v", "error", "-nostdin", "-y", *pre, "-i", path, "-frames:v", "1",
           "-vf", f"scale='min({THUMB_WIDTH},iw)':-2", "-q:v", "4", dest]
    try:
        subprocess.run(cmd, capture_output=True, timeout=30)
    except Exception:
        return ""
    if not os.path.exists(dest) and kind == "video":  # clips shorter than 1 s
        subprocess.run([c for c in cmd if c not in ("-ss", "1")], capture_output=True, timeout=30)
    return dest if os.path.exists(dest) else ""


def remote_thumb_path(item_id):
    """Path the panel downloads a remote thumbnail to (same rule as cacheName() in panel.luau)."""
    raw = item_id.encode()
    name = re.sub(rb"[^A-Za-z0-9-]", b"_", raw).decode()
    if len(name) > 150:
        name = name[:100] + "_" + str(len(raw)) + name[-40:]
    return os.path.join(thumbs_dir(), f"r-{name}.jpg")


def touch_thumbs(items):
    """Mark the thumbnails of a listed page as used (mtime = now), so pruning keeps them."""
    now = time.time()
    for it in items:
        th = it.get("thumb") or ""
        path = th if th.startswith("/") else remote_thumb_path(it["id"])
        try:
            os.utime(path, (now, now))
        except OSError:
            pass  # not made yet


def prune_thumbs():
    """At most once a day: drop thumbnails unused for THUMB_MAX_AGE, then the oldest above THUMB_MAX_BYTES."""
    stamp = os.path.join(ARGS.cache_dir, ".thumbs-pruned")
    try:
        if time.time() - os.path.getmtime(stamp) < 86400:
            return
    except OSError:
        pass
    os.makedirs(ARGS.cache_dir, exist_ok=True)
    with open(stamp, "w"):
        pass
    files = []
    try:
        with os.scandir(thumbs_dir()) as it:
            for e in it:
                if e.is_file():
                    st = e.stat()
                    files.append((st.st_mtime, st.st_size, e.path))
    except OSError:
        return
    cutoff = time.time() - THUMB_MAX_AGE
    files.sort()  # oldest first
    total = sum(f[1] for f in files)
    for mtime, size, path in files:
        if mtime >= cutoff and total <= THUMB_MAX_BYTES:
            break
        try:
            os.remove(path)
            total -= size
        except OSError:
            pass


def fill_local_thumbs(items):
    todo = [it for it in items if it.get("path") and not it.get("thumb")]
    with concurrent.futures.ThreadPoolExecutor(6) as ex:
        for it, th in zip(todo, ex.map(lambda i: local_thumb(i["path"], i["kind"], i.get("mtime", 0)), todo)):
            it["thumb"] = th


# =============================================================================== library

def scan_dir(root, want_kind):
    """All image or video files under root (recursive), with sizes, dims (cached) and first-level category."""
    if not os.path.isdir(root):
        return []
    index_path = os.path.join(ARGS.cache_dir, "local-index.json")
    index = read_json(index_path, {})
    changed = False
    items = []
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = [d for d in dirnames if not d.startswith(".")]
        for fn in filenames:
            if fn.startswith(".") or fn.endswith(".part"):
                continue
            path = os.path.join(dirpath, fn)
            k = kind_of(fn)
            if k != want_kind:
                continue
            try:
                st = os.stat(path)
            except OSError:
                continue
            rel = os.path.relpath(path, root)
            cat = rel.split(os.sep)[0] if os.sep in rel else ""
            it = {"id": "local:" + path, "source": "library", "kind": k, "title": os.path.splitext(fn)[0],
                  "category": cat, "res": "", "w": 0, "h": 0, "size": st.st_size, "mtime": int(st.st_mtime),
                  "thumb": "", "url": "", "path": path}
            key = f"{path}|{int(st.st_mtime)}|{st.st_size}"
            cached = index.get(key)
            if cached is None:
                if k == "image":
                    try:
                        with open(path, "rb") as f:
                            cached = image_dims(f.read(65536))
                    except OSError:
                        cached = None
                else:
                    cached = video_dims(path)
                index[key] = list(cached) if cached else [0, 0]
                changed = True
            set_dims(it, cached if cached and cached[0] else None)
            items.append(it)
    if changed:
        live = {f"{i['path']}|{i['mtime']}|{i['size']}" for i in items}
        index = {k: v for k, v in index.items() if k in live or not k.startswith(root)}
        write_json(index_path, index)
    return items


def library_items(kind):
    items = []
    if kind in ("", "image"):
        items += scan_dir(image_dir(), "image")
    if kind in ("", "video"):
        items += scan_dir(video_dir(), "video")
    # the same folder may hold both: dedupe by id
    seen, uniq = set(), []
    optimized = load_optimized() if kind in ("", "video") else {}
    for it in items:
        if it["id"] not in seen:
            seen.add(it["id"])
            if it["path"] in optimized:
                it["optimized"] = True
            uniq.append(it)
    return uniq


def library_categories():
    cats = set()
    for root in {image_dir(), video_dir()}:
        if os.path.isdir(root):
            for d in os.listdir(root):
                if not d.startswith(".") and os.path.isdir(os.path.join(root, d)):
                    cats.add(d)
    return sorted(cats, key=str.lower)


# =============================================================================== github collections

def gh_cache_path(repo):
    return os.path.join(ARGS.cache_dir, "github", repo.replace("/", "__") + ".json")


def gh_index(repo):
    """Cached file list of a repo: {files: [{path, size}], dims: {path: [w, h]}, branch}."""
    cache = read_json(gh_cache_path(repo), {})
    if cache.get("files"):
        return cache  # never refreshed by itself: only the panel's "reload repository" button (reset-gh)
    try:
        tree = fetch_json(f"https://api.github.com/repos/{repo}/git/trees/HEAD?recursive=1",
                          headers={"Accept": "application/vnd.github+json"})
    except urllib.error.HTTPError as e:
        if cache.get("files"):
            return cache  # rate-limited or offline: keep the stale list
        if e.code == 403:
            raise Fail("GitHub API rate limit reached (60 requests/hour), try again later")
        if e.code == 404:
            raise Fail(f"repository {repo} not found")
        raise
    files = [{"path": x["path"], "size": x.get("size", 0)} for x in tree.get("tree", [])
             if x.get("type") == "blob" and kind_of(x["path"]) and not x["path"].startswith(".")]
    cache = {"fetched_at": time.time(), "files": files, "dims": cache.get("dims", {}), "lfs": cache.get("lfs", {})}
    write_json(gh_cache_path(repo), cache)
    return cache


def gh_raw(repo, path):
    return f"https://raw.githubusercontent.com/{repo}/HEAD/" + urllib.parse.quote(path)


def gh_media(repo, path):
    """URL of a file stored in Git LFS: raw.githubusercontent.com only serves its small pointer."""
    return f"https://media.githubusercontent.com/media/{repo}/HEAD/" + urllib.parse.quote(path)


def gh_probe_dims(repo, cache, paths, budget=None):
    """Read the first 4-64 KB of each image to learn its size; results are cached forever.

    Files in Git LFS are detected here too (raw.githubusercontent.com returns a pointer that
    starts with LFS_POINTER): they are recorded in cache["lfs"] with their real size and read
    from media.githubusercontent.com. Videos are only checked for that when the listed size is
    pointer-sized. With a budget (seconds) it stops after the chunk that crosses it and returns
    how many files are still unknown, so a big repo is probed over several short helper runs
    (the shell kills helpers that run too long)."""
    lfs = cache.setdefault("lfs", {})
    sizes = {f["path"]: f.get("size", 0) for f in cache["files"]}
    todo = [p for p in paths if p not in cache["dims"]
            and (kind_of(p) == "image" or (kind_of(p) == "video" and sizes.get(p, 0) < 1024))]
    if not todo:
        return 0

    def probe(p):
        url = gh_raw(repo, p)
        try:
            data = fetch_range(url, 4096, timeout=PROBE_TIMEOUT)
            if data.startswith(LFS_POINTER):
                m = re.search(rb"\nsize (\d+)", data)
                real = int(m.group(1)) if m else 0
                if kind_of(p) != "image":
                    return p, [0, 0], real
                url = gh_media(repo, p)
                data = fetch_range(url, 4096, timeout=PROBE_TIMEOUT)
            else:
                real = None
                if kind_of(p) != "image":
                    return p, [0, 0], None  # a real (tiny) video: nothing more to learn
            d = image_dims(data) or image_dims(fetch_range(url, 65536, timeout=PROBE_TIMEOUT))
        except Exception:
            return p, None, None  # network trouble: try again next time
        return p, list(d) if d else [0, 0], real

    start = time.time()
    left = len(todo)
    with concurrent.futures.ThreadPoolExecutor(PROBE_THREADS) as ex:
        for i in range(0, len(todo), PROBE_CHUNK):
            chunk = todo[i:i + PROBE_CHUNK]
            for p, d, real in ex.map(probe, chunk):
                if d is not None:
                    cache["dims"][p] = d
                if real is not None:
                    lfs[p] = real
            left -= len(chunk)
            write_json(gh_cache_path(repo), cache)  # keep progress even if the next chunk is killed
            if budget is not None and left and time.time() - start > budget:
                break
    return left


def gh_items(repo):
    cache = gh_index(repo)
    lfs = cache.get("lfs", {})
    items = []
    for f in cache["files"]:
        p = f["path"]
        k = kind_of(p)
        name = os.path.splitext(os.path.basename(p))[0]
        cat = p.split("/")[0] if "/" in p else ""
        url = gh_media(repo, p) if p in lfs else gh_raw(repo, p)
        it = {"id": f"gh:{repo}:{p}", "source": "gh:" + repo, "kind": k, "title": name.replace("_", " ").replace("-", " "),
              "category": cat, "res": "", "w": 0, "h": 0, "size": lfs.get(p) or f["size"], "mtime": 0,
              "thumb": WSRV.format(url=urllib.parse.quote(url, safe="")) if k == "image" else "",
              "url": url, "path": "", "ghpath": p}
        set_dims(it, cache["dims"].get(p) if cache["dims"].get(p, [0])[0] else None)
        items.append(it)
    return items, cache


# =============================================================================== moewalls

MOE = "https://moewalls.com"
MOE_CATS = ["abstract", "animal", "anime", "fantasy", "games", "landscape", "lifestyle", "movies",
            "others", "pixel-art", "sci-fi", "vehicle"]
MOE_RES = ["1280x720", "1366x768", "1920x1080", "2560x1080", "2560x1440", "2560x1600", "2560x1700",
           "3440x1440", "3840x2160", "3840x2400", "5120x1440", "5760x1080", "7680x2160"]


def moe_list(page, query, category, min_res):
    params = {}
    base = MOE
    # The site can filter one exact resolution: use it when the minimum is 4K (most files are 3840x2160).
    if min_res == "3840x2160" and not query:
        base = f"{MOE}/resolution/3840x2160"
        if category:
            params["category_name"] = category
    elif category:
        base = f"{MOE}/category/{category}"
    if query:
        params["s"] = query
    url = f"{base}/page/{page}/" if page > 1 else f"{base}/"
    if params:
        url += "?" + urllib.parse.urlencode(params)
    try:
        doc = fetch_text(url)
    except urllib.error.HTTPError as e:
        if e.code == 404:
            return [], False
        raise
    items = []
    for art in re.findall(r"<article\b.*?</article>", doc, re.S):
        m = re.search(r'<a title="([^"]*)" class="g1-frame" href="([^"]+)"', art)
        if not m:
            continue
        title = re.sub(r"\s*Live Wallpaper\s*$", "", html.unescape(m.group(1)), flags=re.I)
        thumb = re.search(r'<img [^>]*src="([^"]+)"', art)
        res = re.search(r'class="entry-resolutions"><a [^>]*>([^<]+)<', art)
        cat = re.search(r'class="entry-category[^"]*">([^<]+)<', art)
        slug = m.group(2).rstrip("/").rsplit("/", 1)[-1]
        it = {"id": "moe-" + slug, "source": "moewalls", "kind": "video", "title": title,
              "category": html.unescape(cat.group(1)) if cat else "", "res": "", "w": 0, "h": 0,
              "size": 0, "mtime": 0, "thumb": thumb.group(1) if thumb else "", "url": m.group(2), "path": ""}
        set_dims(it, parse_res(res.group(1).strip()) if res else None)
        items.append(it)
    last = max([1] + [int(n) for n in re.findall(r"/page/(\d+)/", doc)])
    return items, page < last


def moe_video_url(page_url):
    doc = fetch_text(page_url)
    m = re.search(r'id="moe-download"[^>]*data-url="([^"]+)"', doc)
    if not m:
        raise Fail("download link not found on the page")
    return "https://go.moewalls.com/download.php?video=" + m.group(1), MOE + "/"


def moe_preview(page_url):
    m = re.search(r'src="(/wp-content/uploads/preview/[^"]+\.(?:webm|mp4))"', fetch_text(page_url))
    if not m:
        raise Fail("preview not found")
    return MOE + m.group(1)


# =============================================================================== motionbgs

MBG = "https://motionbgs.com"
MBG_CATS = {"anime": "anime", "games": "games", "nature": "nature", "fantasy": "fantasy", "sci-fi": "sci-fi",
            "space": "space", "pixel": "pixel", "car": "car", "animal": "animal", "abstract": "abstract",
            "cat": "cat", "cyberpunk": "cyberpunk"}


def mbg_list(page, query, category, min_res):
    if query:
        if page > 1:
            return [], False
        url = f"{MBG}/search?q=" + urllib.parse.quote_plus(query)
    elif category:
        url = f"{MBG}/tag:{MBG_CATS.get(category, category)}/" + (f"{page}/" if page > 1 else "")
    elif min_res == "3840x2160":
        url = f"{MBG}/4k/" + (f"{page}/" if page > 1 else "")
    else:
        url = f"{MBG}/" + (f"{page}/" if page > 1 else "")
    try:
        doc = fetch_text(url)
    except urllib.error.HTTPError as e:
        if e.code == 404:
            return [], False
        raise
    items = []
    for m in re.finditer(r'<a title="([^"]*)" href=(/[a-z0-9-]+)>(.*?)</a>', doc, re.S):
        body = m.group(3)
        img = re.search(r"<img [^>]*src=(/i/c/[^ >]+)", body)
        if not img:
            continue
        ttl = re.search(r"<span class=ttl>([^<]*)<", body)
        title = html.unescape(ttl.group(1)).strip() if ttl else re.sub(r"\s*live wallpaper\s*$", "", html.unescape(m.group(1)), flags=re.I)
        frm = re.search(r"<span class=frm>([^<]*)<", body)
        mid = re.search(r"/media/(\d+)/", img.group(1))
        dims = re.search(r"\.(\d+)x(\d+)\.jpg", img.group(1))
        it = {"id": "mbg-" + (mid.group(1) if mid else m.group(2).strip("/")), "source": "motionbgs", "kind": "video",
              "title": title, "category": category, "res": frm.group(1).strip() if frm else "", "w": 0, "h": 0,
              "size": 0, "mtime": 0, "thumb": MBG + img.group(1), "url": MBG + m.group(2), "path": ""}
        if dims:
            set_dims(it, (int(dims.group(1)), int(dims.group(2))))
        elif it["res"].upper() == "4K":
            set_dims(it, (3840, 2160))
        items.append(it)
    has_next = False
    if not query:
        has_next = re.search(r"href=(?:https://motionbgs\.com)?/(?:tag:[a-z0-9-]+/|4k/)?" + str(page + 1) + r"/[ >]", doc) is not None
    return items, has_next


def mbg_video_url(page_url, quality):
    links = re.findall(r"href=(/dl/(4k|hd)/(\d+))", fetch_text(page_url))
    if not links:
        raise Fail("download link not found on the page")
    by_q = {q: p for p, q, _ in links}
    return MBG + (by_q.get(quality) or by_q.get("4k") or by_q.get("hd")), MBG + "/"


def mbg_preview(page_url):
    m = re.search(r"src=(/media/\d+/[^ >]+\.mp4)", fetch_text(page_url))
    if not m:
        raise Fail("preview not found")
    return MBG + m.group(1)


# =============================================================================== wallhaven

WH_CATS = {"general": "100", "anime": "010", "people": "001"}
WH_SORTS = {"date": "date_added", "toplist": "toplist", "views": "views", "favorites": "favorites",
            "random": "random", "relevance": "relevance"}


def wh_list(page, query, category, min_res, sort, orient=""):
    params = {"categories": WH_CATS.get(category, "111"), "purity": "100", "page": str(page),
              "sorting": WH_SORTS.get(sort, "date_added"), "order": "desc"}
    if query:
        params["q"] = query
    if orient in ("landscape", "portrait"):
        params["ratios"] = orient
    if min_res:
        mw, mh = parse_res(min_res)
        params["atleast"] = f"{mh}x{mw}" if orient == "portrait" else min_res
    if ARGS.wallhaven_key:
        params["apikey"] = ARGS.wallhaven_key
    d = fetch_json("https://wallhaven.cc/api/v1/search?" + urllib.parse.urlencode(params))
    items = []
    for x in d.get("data", []):
        it = {"id": "wh-" + x["id"], "source": "wallhaven", "kind": "image", "title": f"wallhaven-{x['id']}",
              "category": x.get("category", ""), "res": "", "w": 0, "h": 0, "size": x.get("file_size", 0),
              "mtime": 0, "thumb": x.get("thumbs", {}).get("original") or x.get("thumbs", {}).get("large", ""), "url": x.get("path", ""), "path": "",
              "views": x.get("views", 0), "favorites": x.get("favorites", 0)}
        set_dims(it, parse_res(x.get("resolution", "")))
        items.append(it)
    meta = d.get("meta", {})
    return items, page < int(meta.get("last_page", 1))


# =============================================================================== list

# =============================================================================== Wallpaper Engine

WE_APP = "431960"
WE_TYPES = ("scene", "video", "web")
STEAM_ROOTS = ("~/.local/share/Steam", "~/.steam/steam", "~/.var/app/com.valvesoftware.Steam/.local/share/Steam")


def steam_libraries():
    """Every Steam library folder (the default one plus those in libraryfolders.vdf), deduped."""
    libs = []
    for root in STEAM_ROOTS:
        root = os.path.expanduser(root)
        vdf = os.path.join(root, "steamapps", "libraryfolders.vdf")
        if not os.path.isdir(os.path.join(root, "steamapps")):
            continue
        libs.append(root)
        try:
            with open(vdf, encoding="utf-8", errors="replace") as f:
                libs += re.findall(r'"path"\s+"([^"]+)"', f.read())
        except OSError:
            pass
    seen, out_ = set(), []
    for lib in libs:
        real = os.path.realpath(lib)
        if real not in seen and os.path.isdir(real):
            seen.add(real)
            out_.append(real)
    return out_


def we_assets_dir():
    for lib in steam_libraries():
        d = os.path.join(lib, "steamapps", "common", "wallpaper_engine", "assets")
        if os.path.isdir(d):
            return d
    return ""


def we_items():
    items = []
    for lib in steam_libraries():
        root = os.path.join(lib, "steamapps", "workshop", "content", WE_APP)
        try:
            entries = os.listdir(root)
        except OSError:
            continue
        for wid in entries:
            d = os.path.join(root, wid)
            try:  # Wallpaper Engine writes project.json with a BOM
                with open(os.path.join(d, "project.json"), encoding="utf-8-sig") as f:
                    proj = json.load(f)
            except (OSError, ValueError):
                continue
            if not isinstance(proj, dict):
                continue
            typ = str(proj.get("type", "")).lower()
            if typ not in WE_TYPES:
                continue
            preview = os.path.join(d, str(proj.get("preview") or "preview.jpg"))
            if not os.path.isfile(preview):
                preview = ""
            if typ == "video":
                path = os.path.join(d, str(proj.get("file") or ""))
                if not os.path.isfile(path):
                    continue
                kind = "video"
            else:
                path = os.path.join(d, "project.json")
                kind = "live"
            try:
                mtime = int(os.path.getmtime(d))
            except OSError:
                mtime = 0
            items.append({"id": "we-" + wid, "source": "wallpaperengine", "kind": kind,
                          "title": str(proj.get("title") or wid), "category": typ, "res": "", "w": 0, "h": 0,
                          "size": 0, "mtime": mtime, "thumb": "", "url": f"steam://url/CommunityFilePage/{wid}",
                          "path": path, "preview": preview, "still": preview})
    return items


WE_PROP_TYPES = ("bool", "slider", "combo", "color", "textinput")
WE_LABELS = {"ui_browse_properties_scheme_color": "Scheme color"}


def we_label(key, text):
    """Readable label: HTML stripped; untranslated ui_* keys and empty labels fall back to the key."""
    t = html.unescape(re.sub(r"<[^>]+>", " ", str(text or ""))).replace("\u200e", "")
    t = re.sub(r"\s+", " ", t).strip()
    if t in WE_LABELS:
        return WE_LABELS[t]
    if not t or t.startswith("ui_"):
        t = re.sub(r"^ui_(browse_properties_)?", "", t or key).replace("_", " ")
        t = t[:1].upper() + t[1:]
    return t


def cmd_we_props():
    """User properties of a scene/web wallpaper (project.json general.properties) that the
    panel can edit and linux-wallpaperengine can override with --set-property."""
    try:
        with open(ARGS.path, encoding="utf-8-sig") as f:
            proj = json.load(f)
    except (OSError, ValueError) as e:
        raise Fail(f"cannot read project.json: {e}")
    props = []
    for key, v in ((proj.get("general") or {}).get("properties") or {}).items():
        if not isinstance(v, dict) or str(v.get("type", "")).lower() not in WE_PROP_TYPES:
            continue
        typ = str(v["type"]).lower()
        p = {"key": key, "type": typ, "label": we_label(key, v.get("text")), "value": v.get("value"),
             "order": v.get("order", v.get("index", 0)), "condition": str(v.get("condition") or "")}
        if typ == "slider":
            p.update(min=v.get("min", 0), max=v.get("max", 100), step=v.get("step") or (1 if not v.get("fraction") else 0.01))
        elif typ == "combo":
            p["options"] = [{"label": we_label(str(o.get("value")), o.get("label")), "value": str(o.get("value"))}
                            for o in v.get("options") or [] if isinstance(o, dict)]
            p["value"] = str(v.get("value"))
        props.append(p)
    props.sort(key=lambda p: (p["order"] if isinstance(p["order"], (int, float)) else 0))
    out({"ok": True, "props": props, "title": proj.get("title", "")})


def we_status():
    return {"steam": bool(steam_libraries()) or shutil.which("steam") is not None,
            "lwpe": shutil.which("linux-wallpaperengine") is not None, "assets": we_assets_dir(),
            "workshop": any(os.path.isdir(os.path.join(l, "steamapps", "workshop", "content", WE_APP))
                            for l in steam_libraries())}


SORT_KEYS = {
    "new": lambda i: -i.get("mtime", 0),
    "name": lambda i: i.get("title", "").lower(),
    "size": lambda i: -i.get("size", 0),
    "res": lambda i: -(i.get("w", 0) * i.get("h", 0)),
}


def res_ok(it, mw, mh):
    """Minimum resolution in either orientation: long side >= mw, short side >= mh."""
    w, h = it.get("w", 0), it.get("h", 0)
    return max(w, h) >= mw and min(w, h) >= mh


def orient_ok(it, orient):
    w, h = it.get("w", 0), it.get("h", 0)
    if orient == "portrait":
        return h > w
    if orient == "landscape":
        return w >= h
    return True


def filter_sort_page(items, page, query, category, min_res, sort, kind):
    q = query.lower()
    mw, mh = parse_res(min_res)
    res = []
    for it in items:
        if kind and it["kind"] != kind:
            continue
        if category and it.get("category") != category:
            continue
        if q and q not in it["title"].lower() and q not in it.get("category", "").lower():
            continue
        if mw and not res_ok(it, mw, mh):
            continue
        if not orient_ok(it, ARGS.orient):
            continue
        res.append(it)
    if sort == "random":
        random.Random(ARGS.seed or 0).shuffle(res)
    elif sort in SORT_KEYS:
        res.sort(key=SORT_KEYS[sort])
    start = (page - 1) * PAGE_SIZE
    return res[start:start + PAGE_SIZE], start + PAGE_SIZE < len(res), len(res)


def cmd_list():
    a = ARGS
    src = a.source
    page = max(1, a.page)
    query = (a.query or "").strip()
    total = None
    if src == "library":
        items, has_next, total = filter_sort_page(library_items(a.kind), page, query, a.category, a.min_res, a.sort or "new", a.kind)
        fill_local_thumbs(items)
    elif src == "favorites":
        favs = load_favorites()
        downloads = load_downloads()
        for f in favs:  # favorites of remote items become local once downloaded
            if not f.get("path") and f.get("id") in downloads:
                f["path"] = downloads[f["id"]]
            if f.get("path") and not os.path.exists(f["path"]):
                f["path"] = ""
        items, has_next, total = filter_sort_page(favs, page, query, a.category, a.min_res, a.sort or "new", a.kind)
        fill_local_thumbs([i for i in items if i.get("source") == "library"])
    elif src.startswith("gh:"):
        repo = src[3:]
        all_items, cache = gh_items(repo)
        if a.min_res or a.orient or a.sort == "res":
            # Needs the size of every image: read their headers once (cached forever), a
            # few seconds per run; the panel repeats the request while "probing" comes back.
            paths = [i["ghpath"] for i in all_items]
            left = gh_probe_dims(repo, cache, paths, budget=PROBE_BUDGET)
            if left:
                images = sum(1 for i in all_items if i["kind"] == "image")
                out({"ok": True, "items": [], "hasNext": False, "total": None,
                     "probing": {"done": max(0, images - left), "total": images}})
                return
            all_items, cache = gh_items(repo)
        items, has_next, total = filter_sort_page(all_items, page, query, a.category, a.min_res, a.sort or "name", a.kind)
        missing = [i["ghpath"] for i in items if not i["w"]]
        if missing:
            gh_probe_dims(repo, cache, missing)
            # Rebuild the page: probing also finds LFS files, which changes their URL and size.
            fresh = {i["id"]: i for i in gh_items(repo)[0]}
            items = [fresh.get(i["id"], i) for i in items]
    elif src == "moewalls":
        items, has_next = moe_list(page, query, a.category, a.min_res)
        if a.min_res:
            mw, mh = parse_res(a.min_res)
            items = [i for i in items if res_ok(i, mw, mh)]
        items = [i for i in items if orient_ok(i, a.orient)]
    elif src == "motionbgs":
        items, has_next = mbg_list(page, query, a.category, a.min_res)
        if a.min_res:
            mw, mh = parse_res(a.min_res)
            items = [i for i in items if res_ok(i, mw, mh)]
        items = [i for i in items if orient_ok(i, a.orient)]
    elif src == "wallhaven":
        items, has_next = wh_list(page, query, a.category, a.min_res, a.sort, a.orient)
    elif src == "wallpaperengine":
        items, has_next, total = filter_sort_page(we_items(), page, query, a.category, "", a.sort or "new", "")
        for it in items:  # the Workshop preview (jpg/png/gif) is the thumbnail
            it["thumb"] = local_thumb(it["preview"], "image", it["mtime"]) if it["preview"] else ""
        touch_thumbs(items)
        prune_thumbs()
        out({"ok": True, "items": decorate(items), "hasNext": has_next, "total": total, "we": we_status()})
        return
    else:
        raise Fail("unknown source " + src)
    seen, uniq = set(), []
    for it in items:
        if it["id"] not in seen:
            seen.add(it["id"])
            uniq.append(it)
    touch_thumbs(uniq)
    prune_thumbs()
    out({"ok": True, "items": decorate(uniq), "hasNext": has_next, "total": total})


def cmd_reset_gh():
    """Forget the cached file list and image sizes of one repo (--source gh:owner/name) or of all."""
    src = ARGS.source
    if src.startswith("gh:"):
        paths = [gh_cache_path(src[3:])]
    else:
        d = os.path.join(ARGS.cache_dir, "github")
        paths = [os.path.join(d, f) for f in os.listdir(d)] if os.path.isdir(d) else []
    for p in paths:
        try:
            os.remove(p)
        except OSError:
            pass
    out({"ok": True})


def cmd_categories():
    src = ARGS.source
    if src == "library":
        cats = library_categories()
    elif src == "favorites":
        cats = sorted({f.get("category", "") for f in load_favorites()} - {""}, key=str.lower)
    elif src.startswith("gh:"):
        items, _ = gh_items(src[3:])
        cats = sorted({i["category"] for i in items} - {""}, key=str.lower)
    elif src == "moewalls":
        cats = MOE_CATS
    elif src == "motionbgs":
        cats = list(MBG_CATS)
    elif src == "wallhaven":
        cats = list(WH_CATS)
    elif src == "wallpaperengine":
        cats = list(WE_TYPES)
    else:
        cats = []
    out({"ok": True, "categories": cats})


# =============================================================================== fetch (download into the library)

def write_progress(**kw):
    if ARGS.progress:
        write_json(ARGS.progress, kw)


def remote_source(item):
    """(url, referer) of the full file of a remote item."""
    src = item.get("source", "")
    if src == "moewalls":
        return moe_video_url(item["url"])
    if src == "motionbgs":
        return mbg_video_url(item["url"], ARGS.quality)
    if src.startswith("gh:") and item.get("ghpath"):
        # Favorites saved before the file was known to be in Git LFS still hold the raw URL.
        if item["ghpath"] in read_json(gh_cache_path(src[3:]), {}).get("lfs", {}):
            return gh_media(src[3:], item["ghpath"]), None
    return item["url"], None


def cmd_fetch():
    item = json.loads(ARGS.item)
    try:
        url, referer = remote_source(item)
        hdrs = {"User-Agent": UA}
        if referer:
            hdrs["Referer"] = referer
        resp = urllib.request.urlopen(urllib.request.Request(url, headers=hdrs), timeout=TIMEOUT)
        if resp.headers.get("Content-Type", "").startswith("text/html"):
            raise Fail("the site returned a web page instead of the file")
        cd = resp.headers.get("Content-Disposition", "")
        m = re.search(r"filename\*=UTF-8''([^;]+)", cd) or re.search(r'filename="?([^";]+)"?', cd)
        name = urllib.parse.unquote(m.group(1)) if m else os.path.basename(urllib.parse.urlparse(url).path)
        if item.get("source", "").startswith("gh:"):
            name = item["source"][3:].split("/")[0] + "-" + os.path.basename(item.get("ghpath", name))
        name = safe_name(name)
        kind = item.get("kind") or kind_of(name) or "image"
        if not kind_of(name):
            name += ".mp4" if kind == "video" else ".jpg"
        dest_dir = video_dir() if kind == "video" else image_dir()
        os.makedirs(dest_dir, exist_ok=True)
        dest = os.path.join(dest_dir, name)
        if not (os.path.exists(dest) and os.path.getsize(dest) > 0):
            total = int(resp.headers.get("Content-Length") or 0)
            part, done = dest + ".part", 0
            with open(part, "wb") as f:
                while True:
                    chunk = resp.read(256 * 1024)
                    if not chunk:
                        break
                    f.write(chunk)
                    done += len(chunk)
                    write_progress(state="downloading", done=done, total=total)
            if total and done < total:
                os.remove(part)
                raise Fail("the download was cut short")
            os.replace(part, dest)
        resp.close()
        downloads = read_json(downloads_path(), {})
        downloads[item["id"]] = dest
        write_json(downloads_path(), downloads)
        favs = load_favorites()  # a downloaded favorite now has a local file
        for f in favs:
            if f.get("id") == item["id"]:
                f["path"] = dest
        write_json(favorites_path(), favs)
        write_progress(state="done", path=dest, kind=kind)
        out({"ok": True, "path": dest, "kind": kind})
    except Exception as e:
        msg = str(e) if isinstance(e, Fail) else f"{type(e).__name__}: {e}"
        write_progress(state="error", error=msg)
        out({"ok": False, "error": msg})


# =============================================================================== previews

def preview_source(item):
    if item.get("kind") == "live":
        return item.get("preview", "")  # scene/web: the Workshop preview, often an animated gif
    if item.get("path") and os.path.exists(item["path"]):
        return item["path"]
    src = item.get("source", "")
    if src == "moewalls":
        return moe_preview(item["url"])
    if src == "motionbgs":
        return mbg_preview(item["url"])
    return item.get("url", "")


def cmd_preview():
    out({"ok": True, "url": preview_source(json.loads(ARGS.item))})


def cmd_frames():
    """Cut the first seconds of a video into JPEG frames (f001.jpg…): the panel cannot play
    video, so it flips through these. ffmpeg reads only what it needs over the network."""
    item = json.loads(ARGS.item)
    src = preview_source(item)
    if not src:
        raise Fail("no video to preview")
    shutil.rmtree(ARGS.out, ignore_errors=True)
    os.makedirs(ARGS.out)
    fps = ARGS.fps or 10
    net = ["-user_agent", UA] if re.match(r"^https?://", src) else []
    r = subprocess.run(["ffmpeg", "-v", "error", "-nostdin", *net, "-t", str(ARGS.seconds), "-i", src,
                        "-vf", f"fps={fps},scale={ARGS.width}:-2", "-q:v", "5",
                        os.path.join(ARGS.out, "f%03d.jpg")], capture_output=True, timeout=90)
    count = len([f for f in os.listdir(ARGS.out) if f.endswith(".jpg")])
    if count == 0:
        raise Fail("ffmpeg: " + r.stderr.decode("utf-8", "replace").strip()[-300:])
    out({"ok": True, "dir": ARGS.out, "count": count, "fps": fps})


# =============================================================================== crop

CROP_KEEP = 30  # cropped files kept in <data-dir>/cropped (the newest ones; older are deleted)


def cmd_dims():
    """Pixel size of a local image: header bytes first, ffprobe as the fallback."""
    with open(ARGS.path, "rb") as f:
        wh = image_dims(f.read(512 * 1024))
    wh = wh or video_dims(ARGS.path)
    if not wh:
        raise Fail("cannot read the image size")
    out({"ok": True, "w": int(wh[0]), "h": int(wh[1])})


def cmd_crop():
    """Cut x:y:w:h out of a local image with ffmpeg, scaled down to at most --width pixels wide.
    The result is a new file in <data-dir>/cropped; the original is never touched."""
    m = re.match(r"^(\d+):(\d+):(\d+):(\d+)$", ARGS.rect or "")
    if not m:
        raise Fail("bad crop rectangle")
    x, y, w, hh = (int(v) for v in m.groups())
    if w < 16 or hh < 16:
        raise Fail("crop area too small")
    src = ARGS.path
    stem = os.path.splitext(safe_name(src))[0][:60]
    tag = hashlib.sha1(f"{src}|{ARGS.rect}|{ARGS.width}".encode()).hexdigest()[:10]
    dest_dir = os.path.join(ARGS.data_dir, "cropped")
    os.makedirs(dest_dir, exist_ok=True)
    dest = os.path.join(dest_dir, f"{stem}-{tag}.jpg")
    vf = f"crop={w}:{hh}:{x}:{y}"
    if ARGS.width and w > ARGS.width:
        vf += f",scale={ARGS.width}:-2:flags=lanczos"
    tmp = dest + ".part.jpg"
    r = subprocess.run(["ffmpeg", "-v", "error", "-nostdin", "-y", "-i", src, "-vf", vf, "-frames:v", "1",
                        "-q:v", "2", tmp], capture_output=True, timeout=60)
    if r.returncode != 0 or not os.path.exists(tmp):
        raise Fail("ffmpeg: " + r.stderr.decode("utf-8", "replace").strip()[-300:])
    os.replace(tmp, dest)
    os.utime(dest)
    files = sorted((os.path.join(dest_dir, f) for f in os.listdir(dest_dir)), key=os.path.getmtime, reverse=True)
    for old in files[CROP_KEEP:]:
        try:
            os.remove(old)
        except OSError:
            pass
    out({"ok": True, "path": dest})


# =============================================================================== video optimization

# Re-encodes a video wallpaper to what the monitors can show: scaled down to cover the target size
# (the player fills the screen, like panscan=1.0), optionally at a lower frame rate, 8-bit H.264 or
# HEVC. The result replaces the file in place, so favorites, downloads and the playing state keep
# their path; the original moves to <dir>/.originals/ (hidden folders are not scanned) and can be
# put back with `restore`.

ORIGINALS = ".originals"
OPT_CODECS = {
    # codec: (GPU encoder, CPU encoder, mp4 tag)
    "h264": ("h264_nvenc", "libx264", "avc1"),
    "hevc": ("hevc_nvenc", "libx265", "hvc1"),
}


def optimized_path():
    return os.path.join(ARGS.data_dir, "optimized.json")


def load_optimized():
    """{current path: record}, records whose file is gone are dropped."""
    data = read_json(optimized_path(), {})
    return {p: r for p, r in data.items() if isinstance(r, dict) and os.path.exists(p)}


def original_of(path):
    """The kept original of an optimized file, or None. Only the record counts: a file left in .originals
    without one (its optimized copy was deleted) belongs to no file of that name now."""
    rec = load_optimized().get(path)
    orig = rec.get("original") if rec else None
    return orig if orig and os.path.exists(orig) else None


def free_path(path):
    """path, or path with .1, .2 ... before the extension when that name is taken."""
    stem, ext = os.path.splitext(path)
    n = 0
    while os.path.exists(path):
        n += 1
        path = f"{stem}.{n}{ext}"
    return path


def probe_video(path):
    r = subprocess.run(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries",
                        "stream=codec_name,width,height,avg_frame_rate,r_frame_rate,pix_fmt:format=duration",
                        "-of", "json", path], capture_output=True, text=True, timeout=30)
    data = json.loads(r.stdout or "{}")
    streams = data.get("streams") or []
    if not streams:
        raise Fail("ffprobe: no video stream" + (": " + r.stderr.strip()[-200:] if r.stderr else ""))
    s = streams[0]

    def rate(v):
        m = re.match(r"^(\d+)/(\d+)$", v or "")
        return round(int(m.group(1)) / int(m.group(2)), 3) if m and int(m.group(2)) else 0

    fps = rate(s.get("avg_frame_rate")) or rate(s.get("r_frame_rate"))
    pix = s.get("pix_fmt") or ""
    return {"codec": s.get("codec_name") or "", "w": int(s.get("width") or 0), "h": int(s.get("height") or 0),
            "fps": fps, "pix_fmt": pix, "bit10": bool(re.search(r"1[02]le|p010|p016", pix)),
            "duration": float((data.get("format") or {}).get("duration") or 0), "size": os.path.getsize(path)}


def has_audio(path):
    r = subprocess.run(["ffprobe", "-v", "error", "-select_streams", "a", "-show_entries", "stream=index",
                        "-of", "csv=p=0", path], capture_output=True, text=True, timeout=30)
    return bool(r.stdout.strip())


def encoders():
    try:
        r = subprocess.run(["ffmpeg", "-hide_banner", "-encoders"], capture_output=True, text=True, timeout=20)
        text = r.stdout
    except Exception:
        text = ""
    return [e for c in OPT_CODECS.values() for e in c[:2] if re.search(r"\s" + e + r"\s", text)]


def cover_size(w, h, box_w, box_h):
    """Smallest even size >= (box_w, box_h) on both axes with the aspect of w x h; None if that is not smaller."""
    if box_w <= 0 or box_h <= 0 or w <= 0 or h <= 0:
        return None
    s = max(box_w / w, box_h / h)
    if s >= 1:
        return None
    nw, nh = int(-(-w * s // 2) * 2), int(-(-h * s // 2) * 2)
    return (nw, nh) if nw < w else None


def opt_plan(src):
    """What `optimize` would do with a probed source: {scale: (w, h) | None, fps, codec, reasons}."""
    size = None if ARGS.keep_res else cover_size(src["w"], src["h"], ARGS.width, ARGS.height)
    fps = ARGS.fps if ARGS.fps and src["fps"] and ARGS.fps < src["fps"] - 0.5 else 0
    reasons = []
    if size:
        reasons.append("resolution")
    if fps:
        reasons.append("fps")
    if src["bit10"]:
        reasons.append("10bit")
    if src["codec"] not in ("h264", "hevc"):
        reasons.append("codec")
    return {"scale": size, "fps": fps, "reasons": reasons}


def cmd_vinfo():
    """Facts the optimize view shows: the file, its original (if optimized) and the encoders ffmpeg has."""
    path = ARGS.path
    info = probe_video(path)
    rec = load_optimized().get(path)
    orig = original_of(path)
    res = {"ok": True, "info": info, "encoders": encoders(), "optimized": rec, "has_original": orig is not None}
    if orig:
        res["original"] = probe_video(orig)
    out(res)


class Cancelled(Exception):
    pass


def on_cancel(_sig, _frame):
    raise Cancelled()


def watch_cancel(path):
    """The service cancels a job by creating its --cancel-file. Interrupts our own main thread, at any step."""
    while not os.path.exists(path):
        time.sleep(0.2)
    signal.pthread_kill(threading.main_thread().ident, signal.SIGTERM)


def run_ffmpeg(argv, duration, tmp):
    """Runs ffmpeg with -progress on stdout, writes progress; SIGTERM (Cancelled) stops it and removes tmp."""
    proc = subprocess.Popen(argv, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    err_lines = []
    threading.Thread(target=lambda: err_lines.extend(proc.stderr), daemon=True).start()
    try:
        last = 0
        for line in proc.stdout:
            k, _, v = line.strip().partition("=")
            if k == "out_time_us" and v.isdigit() and time.time() - last > 0.5:
                last = time.time()
                write_progress(state="encoding", done=int(v) / 1e6, total=duration)
        proc.wait()
    except Cancelled:
        proc.terminate()
        try:
            proc.wait(timeout=10)
        except subprocess.TimeoutExpired:
            proc.kill()
        if os.path.exists(tmp):
            os.remove(tmp)
        raise
    if proc.returncode != 0:
        if os.path.exists(tmp):
            os.remove(tmp)
        raise Fail("ffmpeg: " + "".join(err_lines).strip()[-300:])


def encode(src_path, tmp, plan, src, encoder, codec):
    vf = []
    if plan["scale"]:
        vf.append("scale={}:{}:flags=lanczos".format(*plan["scale"]))
    if plan["fps"]:
        vf.append(f"fps={plan['fps']}")
    vf.append("format=yuv420p")  # 8-bit 4:2:0: decodes everywhere, NVDEC included
    q = str(ARGS.crf)
    if encoder.endswith("_nvenc"):
        # NVENC's -cq gives bigger files than x264's -crf of the same number: +3 lands near the same
        # size, with SSIM within 0.1% of x264 (measured on 4K anime clips scaled to 1440p)
        venc = ["-c:v", encoder, "-preset", "p6", "-tune", "hq", "-rc", "vbr", "-cq", str(ARGS.crf + 3), "-b:v", "0"]
    elif encoder == "libx265":
        venc = ["-c:v", encoder, "-preset", "medium", "-crf", q, "-x265-params", "log-level=error"]
    else:
        venc = ["-c:v", encoder, "-preset", "medium", "-crf", q]
    audio = ["-map", "0:a:0", "-c:a", "aac", "-b:a", "192k"] if has_audio(src_path) else []
    argv = ["nice", "-n", "10", "ffmpeg", "-v", "error", "-nostdin", "-y", "-i", src_path, "-map", "0:v:0",
            *audio, "-vf", ",".join(vf), *venc, "-tag:v", OPT_CODECS[codec][2], "-movflags", "+faststart",
            "-progress", "pipe:1", "-nostats", tmp]
    run_ffmpeg(argv, src["duration"], tmp)


def cmd_optimize():
    """Re-encode --path for a --width x --height screen (cover), optionally at --fps, with --codec/--encoder/--crf.
    Without --force a file that needs nothing (no smaller size, no lower fps, already 8-bit H.264/HEVC) is
    left as it is (skipped). The source is the kept original when the file was optimized before."""
    signal.signal(signal.SIGTERM, on_cancel)  # from watch_cancel, or the service's job timeout
    try:
        if ARGS.cancel_file:
            threading.Thread(target=watch_cancel, args=(ARGS.cancel_file,), daemon=True).start()
        optimize()
    except Cancelled:
        write_progress(state="cancelled")
        out({"ok": False, "error": "cancelled"})
    finally:
        if ARGS.cancel_file and os.path.exists(ARGS.cancel_file):
            os.remove(ARGS.cancel_file)


def optimize():
    path = os.path.abspath(ARGS.path)
    if not os.path.isfile(path) or kind_of(path) != "video":
        raise Fail("not a video file")
    orig = original_of(path)
    have_orig = orig is not None
    if not have_orig:  # a unique name: an old file left in .originals is never overwritten
        orig = free_path(os.path.join(os.path.dirname(path), ORIGINALS, os.path.basename(path)))
    src_path = orig if have_orig else path
    src = probe_video(src_path)
    plan = opt_plan(src)
    if not ARGS.force and not plan["reasons"]:
        write_progress(state="done", path=path, skipped=True)
        out({"ok": True, "path": path, "skipped": True})
        return
    codec = ARGS.codec if ARGS.codec in OPT_CODECS else "h264"
    gpu, cpu, _ = OPT_CODECS[codec]
    have = encoders()
    if ARGS.encoder == "gpu":
        chain = [gpu]
    elif ARGS.encoder == "cpu":
        chain = [cpu]
    else:
        chain = [gpu, cpu]  # the GPU encoder is listed even without a usable GPU: fall back on failure
    chain = [e for e in chain if e in have]
    if not chain:
        raise Fail(f"ffmpeg has no {codec} encoder for this choice")
    # mp4 holds H.264/HEVC + AAC; a .webm/.mkv source gets a .mp4 next to it
    dest = os.path.splitext(path)[0] + ".mp4"
    tmp = os.path.join(os.path.dirname(path), "." + os.path.basename(dest) + ".optimizing.mp4")
    write_progress(state="encoding", done=0, total=src["duration"])
    error = None
    for enc in chain:
        try:
            encode(src_path, tmp, plan, src, enc, codec)
            used = enc
            break
        except Fail as e:
            error = e
    else:
        raise error
    if dest != path and os.path.exists(dest):
        dest = free_path(dest)  # .webm -> .mp4 must not replace another file of that name
    if not have_orig:
        os.makedirs(os.path.dirname(orig), exist_ok=True)
        os.replace(path, orig)
    elif os.path.exists(path) and path != dest:
        os.remove(path)
    os.replace(tmp, dest)
    if dest != path:
        replace_path_refs(path, dest)
    result = probe_video(dest)
    records = load_optimized()
    old = records.pop(path, None) or {}
    records[dest] = {"original": orig, "name": old.get("name") or os.path.basename(path), "source": src, "result": result, "encoder": used, "crf": ARGS.crf,
                     "target": [ARGS.width, ARGS.height], "fps": ARGS.fps or 0, "at": int(time.time())}
    write_json(optimized_path(), records)
    write_progress(state="done", path=dest, old_path=path)
    out({"ok": True, "path": dest, "old_path": path, "encoder": used, "before": src["size"], "after": result["size"]})


def cmd_restore():
    """Put the original of an optimized file back in its place."""
    path = os.path.abspath(ARGS.path)
    records = load_optimized()
    orig = original_of(path)
    if orig is None:
        raise Fail("no original kept for this file")
    dest = os.path.join(os.path.dirname(path), records[path].get("name") or os.path.basename(path))
    if dest != path and os.path.exists(dest):
        raise Fail(f"{os.path.basename(dest)} already exists next to it")
    os.replace(orig, dest)
    if dest != path and os.path.exists(path):
        os.remove(path)
        replace_path_refs(path, dest)
    records.pop(path, None)
    write_json(optimized_path(), records)
    try:
        os.rmdir(os.path.dirname(orig))  # only when empty
    except OSError:
        pass
    out({"ok": True, "path": dest, "old_path": path})


def replace_path_refs(old, new):
    """A file changed its name (.webm -> .mp4): point favorites and downloads at the new one."""
    favs = load_favorites()
    for f in favs:
        if f.get("path") == old:
            f["path"] = new
    write_json(favorites_path(), favs)
    downloads = read_json(downloads_path(), {})
    write_json(downloads_path(), {k: (new if v == old else v) for k, v in downloads.items()})


# =============================================================================== random (rotation)

def cmd_random():
    src = ARGS.source
    if src == "favorites":
        pool = [f for f in load_favorites() if f.get("path") and os.path.exists(f["path"])]
    else:
        kind = {"images": "image", "videos": "video"}.get(src, "")
        pool = library_items(kind)
    if shutil.which("linux-wallpaperengine") is None:  # scenes cannot play: rotation skips them
        pool = [i for i in pool if i.get("kind") != "live"]
    exclude = set(ARGS.exclude or [])
    choices = [i for i in pool if i.get("path") not in exclude] or pool
    if not choices:
        raise Fail("nothing to choose from")
    it = random.choice(choices)
    out({"ok": True, "path": it["path"], "kind": it.get("kind") or kind_of(it["path"]), "still": it.get("still", "")})


# =============================================================================== main

def main():
    global ARGS
    p = argparse.ArgumentParser()
    p.add_argument("cmd", choices=["list", "categories", "fetch", "preview", "frames", "random", "reset-gh", "dims", "crop",
                                   "we-props", "vinfo", "optimize", "restore"])
    p.add_argument("--source", default="library")
    p.add_argument("--page", type=int, default=1)
    p.add_argument("--query", default="")
    p.add_argument("--category", default="")
    p.add_argument("--min-res", dest="min_res", default="")
    p.add_argument("--orient", default="", choices=["", "landscape", "portrait"])
    p.add_argument("--sort", default="")
    p.add_argument("--kind", default="", choices=["", "image", "video"])
    p.add_argument("--seed", type=int, default=0)
    p.add_argument("--image-dir", dest="image_dir", default="")
    p.add_argument("--video-dir", dest="video_dir", default="")
    p.add_argument("--cache-dir", dest="cache_dir", default=os.path.expanduser("~/.cache/noctalia/walleverything"))
    p.add_argument("--data-dir", dest="data_dir", default=os.path.expanduser("~/.local/state/noctalia/walleverything"))
    # a file, not the key itself: argv is readable by any local process
    p.add_argument("--wallhaven-key-file", dest="wallhaven_key_file", default="")
    p.add_argument("--quality", default="4k", choices=["4k", "hd"])
    p.add_argument("--item", default="{}")
    p.add_argument("--progress", default="")
    p.add_argument("--cancel-file", dest="cancel_file", default="")  # optimize: stop when it appears
    p.add_argument("--out", default="")
    p.add_argument("--seconds", type=float, default=5)
    p.add_argument("--fps", type=int, default=None)  # frames: 10 when not given; optimize: 0 = keep
    p.add_argument("--width", type=int, default=640)
    p.add_argument("--exclude", action="append")
    p.add_argument("--path", default="")
    p.add_argument("--rect", default="")
    # optimize: target screen (cover), frame rate (0 = keep), quality and codec
    p.add_argument("--height", type=int, default=0)
    p.add_argument("--keep-res", dest="keep_res", action="store_true")
    p.add_argument("--crf", type=int, default=20)
    p.add_argument("--codec", default="h264", choices=["h264", "hevc"])
    p.add_argument("--encoder", default="auto", choices=["auto", "gpu", "cpu"])
    p.add_argument("--force", action="store_true")
    ARGS = p.parse_args()
    ARGS.wallhaven_key = ""
    if ARGS.wallhaven_key_file:
        try:
            with open(ARGS.wallhaven_key_file, encoding="utf-8") as f:
                ARGS.wallhaven_key = f.read().strip()
            os.chmod(ARGS.wallhaven_key_file, 0o600)
        except OSError:
            pass
    try:
        {"list": cmd_list, "categories": cmd_categories, "fetch": cmd_fetch, "preview": cmd_preview,
         "frames": cmd_frames, "random": cmd_random, "reset-gh": cmd_reset_gh,
         "dims": cmd_dims, "crop": cmd_crop, "we-props": cmd_we_props,
         "vinfo": cmd_vinfo, "optimize": cmd_optimize, "restore": cmd_restore}[ARGS.cmd]()
    except Fail as e:
        out({"ok": False, "error": str(e)})
    except Exception as e:  # network errors, site layout changes
        out({"ok": False, "error": f"{type(e).__name__}: {e}"})


if __name__ == "__main__":
    main()
