#!/usr/bin/env python3
# Adapted from dhrruvsharma/shell:
#   https://github.com/dhrruvsharma/shell/blob/main/quickshell/scripts/manga_server.py
# Copyright (C) 2026 dhrruvsharma
#
# Modified by deadduck-09 in 2026 for the Noctalia Manga Reader: removed the
# QuickShell-era favorites, downloads and on-disk storage code, changed data
# paths to the plugin directory, and added plugin-specific endpoints.
#
# This file is distributed under the GNU General Public License, version 3
# or (at your option) any later version. See the LICENSE file.
"""
Manga backend server for the Noctalia Manga plugin.
Scrapes WeebCentral and serves clean JSON on http://127.0.0.1:5150

Endpoints:
  GET /search?q=<query>&type=<Manga|Manhwa|Manhua>&offset=<n>
  GET /info?id=<series_id>        (id = "SERIESID/Slug-Name")
  GET /pages?chapterId=<id>
  GET /image?url=<encoded_url>    (image proxy for WeebCentral and its CDNs only)
  GET /hot
  GET /latest?page=<n>
  GET /health
"""

import os
import re
import json
import time
import threading
from http.server import BaseHTTPRequestHandler, HTTPServer
from socketserver import ThreadingMixIn
from urllib.parse import urlparse, parse_qs, quote
from concurrent.futures import ThreadPoolExecutor

# ── Use curl_cffi for browser-grade TLS fingerprinting (bypasses Cloudflare)
# Provided by the python-curl_cffi package on Arch Linux.
try:
    from curl_cffi.requests import Session as CffiSession
    _USE_CFFI = True
    print("[manga-server] Using curl_cffi (Firefox impersonation)")
except ImportError:
    import requests as _requests_mod
    _USE_CFFI = False
    print("[manga-server] curl_cffi not found, falling back to requests (may timeout on Cloudflare)")

PORT        = 5150
BASE        = "https://weebcentral.com"
COVER_SMALL = "https://temp.compsci88.com/cover/small"
COVER_BASE  = "https://temp.compsci88.com/cover/fallback"
PAGE_LIMIT  = 32
# WeebCentral links are root-relative now ("/series/…"); older markup was absolute
HREF        = r'href="(?:https://weebcentral\.com)?'

# The image proxy only fetches from these domains and their subdomains.
# Chapter pages are served from rotating mirrors. Keep README.md in sync.
IMAGE_DOMAINS = (
    "weebcentral.com",
    "compsci88.com",
    "planeptune.us",
    "lastation.us",
    "lowee.us",
    "leanbox.us",
)
IMAGE_TYPES = {"image/jpeg", "image/png", "image/webp", "image/gif", "image/avif"}

HEADERS = {
    "User-Agent":                "Mozilla/5.0 (X11; Linux x86_64; rv:128.0) Gecko/20100101 Firefox/128.0",
    "Accept":                    "text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8",
    "Accept-Language":           "en-US,en;q=0.5",
    "Accept-Encoding":           "gzip, deflate, br",
    "Connection":                "keep-alive",
    "Upgrade-Insecure-Requests": "1",
    "Sec-Fetch-Dest":            "document",
    "Sec-Fetch-Mode":            "navigate",
    "Sec-Fetch-Site":            "none",
    "Sec-Fetch-User":            "?1",
    "DNT":                       "1",
}
SEARCH_HEADERS = {
    **HEADERS,
    "HX-Request":        "true",
    "HX-Target":         "search-results",
    "Sec-Fetch-Dest":    "empty",
    "Sec-Fetch-Mode":    "cors",
    "Sec-Fetch-Site":    "same-origin",
    "X-Requested-With":  "XMLHttpRequest",
}

# One session per thread: the server and _info() fetch concurrently, and a
# shared curl handle intermittently fails the TLS handshake.
_tls = threading.local()


def _session():
    sess = getattr(_tls, "session", None)
    if sess is None:
        if _USE_CFFI:
            sess = CffiSession(impersonate="firefox")
        else:
            sess = _requests_mod.Session()
            sess.headers.update(HEADERS)
        _tls.session = sess
    return sess


def _get(url, headers, timeout, **kwargs):
    """GET with one retry on connection-level errors (TLS resets, timeouts)."""
    try:
        return _session().get(url, headers=headers, timeout=timeout, **kwargs)
    except Exception as e:
        if getattr(e, "response", None) is not None:
            raise
        _tls.session = None
        return _session().get(url, headers=headers, timeout=timeout, **kwargs)


# ── TTL Cache ──────────────────────────────────────────────────────────────

_cache      = {}
_cache_lock = threading.Lock()

TTL_HOT    = 300
TTL_LATEST = 120
TTL_SEARCH = 600
TTL_INFO   = 1800
TTL_PAGES  = 3600


def _cached(key, ttl, fn):
    with _cache_lock:
        entry = _cache.get(key)
    if entry:
        val, expires = entry
        if time.monotonic() < expires:
            return val
    val = fn()
    with _cache_lock:
        _cache[key] = (val, time.monotonic() + ttl)
    return val


# ── Helpers ────────────────────────────────────────────────────────────────

class BlockedURL(Exception):
    pass


def _check_image_url(url):
    u = urlparse(url)
    host = u.netloc.lower()
    # The character check also rejects ports, user@host and backslash tricks
    allowed = (
        u.scheme == "https"
        and re.fullmatch(r"[a-z0-9.-]+", host) is not None
        and any(host == d or host.endswith("." + d) for d in IMAGE_DOMAINS)
    )
    if not allowed:
        print(f"[manga-server] blocked image URL, host: {host!r}")
        raise BlockedURL("URL not allowed")


def fetch(url, extra_headers=None, timeout=30):
    headers = {**HEADERS, **(extra_headers or {})}
    r = _get(url, headers, timeout)
    r.raise_for_status()
    return r.text


def _raw_get(url, timeout=30):
    """Return raw bytes + content-type for image proxy."""
    _check_image_url(url)
    r = _get(url, HEADERS, timeout, allow_redirects=False)
    if r.status_code != 200:  # redirects are refused, not followed
        raise BlockedURL(f"upstream returned {r.status_code}")
    ctype = r.headers.get("Content-Type", "").split(";")[0].strip().lower()
    if ctype not in IMAGE_TYPES:
        raise BlockedURL("upstream is not an image")
    return r.content, ctype


def series_id(full_id):
    return full_id.split("/")[0]


def clean_text(html):
    return re.sub(r"<[^>]+>", "", html).strip()


def proxy_url(img_url):
    return f"http://127.0.0.1:{PORT}/image?url={quote(img_url, safe='')}"


def cover_url(sid):
    return proxy_url(f"{COVER_SMALL}/{sid}.webp")


# ── Search ─────────────────────────────────────────────────────────────────

def search(query, mtype=None, offset=0, sort="Latest Updates"):
    key = f"search:{query}:{mtype}:{offset}:{sort}"
    return _cached(key, TTL_SEARCH, lambda: _search(query, mtype, offset, sort))


def _search(query, mtype, offset, sort):
    params = (
        f"text={quote(query)}"
        f"&limit={PAGE_LIMIT}"
        f"&offset={offset}"
        f"&official=Any&anime_only=any&display_mode=Minimal+Display"
        f"&sort={quote(sort)}"
    )
    if mtype:
        params += f"&included_type={quote(mtype)}"

    html     = fetch(f"{BASE}/search/data?{params}", extra_headers=SEARCH_HEADERS)
    articles = re.findall(r"<article[^>]*>(.*?)</article>", html, re.S)

    results = []
    for a in articles:
        href  = re.search(HREF + r'/series/([^"]+)"', a)
        title = re.search(r"<h2[^>]*>([^<]+)</h2>", a)
        if not (href and title):
            continue
        sid  = href.group(1)
        bid  = series_id(sid)
        divs = re.findall(r"<div>([^<]+)</div>", a)
        tags = re.findall(r"<span>([^<,]+),?</span>", a)
        results.append({
            "id":     sid,
            "title":  clean_text(title.group(1)),
            "image":  cover_url(bid),
            "status": divs[2].strip() if len(divs) >= 3 else "",
            "year":   divs[1].strip() if len(divs) >= 2 else "",
            "type":   divs[0].strip() if len(divs) >= 1 else "",
            "tags":   [t.strip() for t in tags if t.strip()],
        })

    return {
        "results":    results,
        "hasMore":    len(results) >= PAGE_LIMIT,
        "nextOffset": offset + len(results),
    }


# ── Info + Chapters ─────────────────────────────────────────────────────────

def info(full_id):
    return _cached(f"info:{full_id}", TTL_INFO, lambda: _info(full_id))


def _info(full_id):
    bid = series_id(full_id)

    with ThreadPoolExecutor(max_workers=2) as ex:
        f_detail = ex.submit(fetch, f"{BASE}/series/{full_id}")
        f_chaps  = ex.submit(fetch, f"{BASE}/series/{bid}/full-chapter-list")
        detail_html = f_detail.result()
        ch_html     = f_chaps.result()

    title_m  = re.search(r"<title>([^|<]+)", detail_html)
    type_m   = re.search(r"Type: </strong>.*?<a[^>]+>([^<]+)</a>", detail_html, re.S)
    status_m = re.search(r"Status: </strong>.*?<a[^>]+>([^<]+)</a>", detail_html, re.S)
    og_img   = re.search(r'og:image" content="([^"]+)"', detail_html)

    authors = []
    for block in re.findall(r'(?:Author|Artist)(?:s|\(s\))?: </strong>(.*?)(?:</li>|</ul>)', detail_html, re.S):
        for name in re.findall(r"<a[^>]+>([^<]+)</a>", block):
            n = name.strip()
            if n and n not in authors:
                authors.append(n)

    description = ""
    for p in re.findall(r"<p[^>]*>([\s\S]{80,600}?)</p>", detail_html):
        c = clean_text(p)
        if c and "{" not in c and "function" not in c and "Login" not in c:
            description = c
            break

    anchors = re.findall(
        r'<a\s+' + HREF + r'/chapters/([^"]+)"[^>]*>([\s\S]*?)</a>',
        ch_html, re.S
    )
    chapters = []
    for cid, inner in anchors:
        spans      = re.findall(r"<span[^>]*>([\s\S]*?)</span>", inner)
        text_spans = [clean_text(s) for s in spans if clean_text(s) and "{" not in s and len(clean_text(s)) > 1]
        ch_label   = text_spans[0] if text_spans else ""
        ch_num     = re.sub(r"(?i)(?:chapter|episode)\s*", "", ch_label).strip()
        dt_m       = re.search(r'datetime="([^"]+)"', inner)
        chapters.append({
            "id":        cid,
            "title":     ch_label,
            "chapter":   ch_num,
            "publishAt": dt_m.group(1) if dt_m else "",
        })
    chapters.reverse()

    raw_cover = og_img.group(1) if og_img else f"{COVER_BASE}/{bid}.jpg"
    return {
        "id":          full_id,
        "title":       clean_text(title_m.group(1)).strip() if title_m else "",
        "description": description,
        "type":        type_m.group(1).strip() if type_m else "",
        "status":      status_m.group(1).strip() if status_m else "",
        "image":       proxy_url(raw_cover),
        "authors":     authors,
        "chapters":    chapters,
    }


# ── Latest Updates ─────────────────────────────────────────────────────────

def latest_updates(page=1):
    return _cached(f"latest:{page}", TTL_LATEST, lambda: _latest_updates(page))


def _latest_updates(page):
    html     = fetch(f"{BASE}/latest-updates/{page}")
    articles = re.findall(r"<article([^>]*)>([\s\S]*?)</article>", html, re.S)
    results  = []

    for attrs, body in articles:
        title_m = re.search(r'data-tip="([^"]+)"', attrs)
        series  = re.search(HREF + r'/series/([A-Z0-9]+)/([^"]+)"', body)
        cover   = re.search(r'<img src="(https://temp\.compsci88\.com/[^"]+)"', body)
        ch_num  = re.search(r"(?:Chapter|Episode) ([0-9][^<]*)<", body)
        dt      = re.search(r'datetime="([^"]+)"', body)

        if not (series and title_m):
            continue

        sid = series.group(1)
        results.append({
            "id":        f"{sid}/{series.group(2)}",
            "title":     title_m.group(1),
            "image":     proxy_url(cover.group(1)) if cover else cover_url(sid),
            "status":    "",
            "type":      "",
            "chapter":   ch_num.group(1).strip() if ch_num else "",
            "updatedAt": dt.group(1) if dt else "",
        })

    has_more = bool(re.search(
        rf'hx-get="(?:https://weebcentral\.com)?/latest-updates/{page + 1}"', html
    ))

    return {
        "results":  results,
        "hasMore":  has_more,
        "nextPage": page + 1,
    }


# ── Hot Updates ────────────────────────────────────────────────────────────

def hot_updates():
    return _cached("hot", TTL_HOT, _hot_updates)


def _hot_updates():
    html     = fetch(f"{BASE}/hot-updates")
    articles = re.findall(r"<article[^>]*>([\s\S]*?)</article>", html, re.S)
    results  = []
    seen     = set()

    for a in articles:
        series  = re.search(HREF + r'/series/([A-Z0-9]+)/([^"]+)"', a)
        chapter = re.search(HREF + r'/chapters/([A-Z0-9]+)"', a)
        cover   = re.search(r'<img src="(https://temp\.compsci88\.com/[^"]+)"', a)
        title   = re.search(r'alt="([^"]+) cover"', a)
        ch_num  = re.search(r"(?:Chapter|Episode) ([0-9][^<]*)</", a)
        dt      = re.search(r'datetime="([^"]+)"', a)

        if not (series and chapter and title):
            continue
        sid = series.group(1)
        if sid in seen:
            continue
        seen.add(sid)

        results.append({
            "id":        f"{sid}/{series.group(2)}",
            "title":     title.group(1),
            "image":     proxy_url(cover.group(1)) if cover else cover_url(sid),
            "status":    "",
            "type":      "",
            "chapter":   ch_num.group(1) if ch_num else "",
            "updatedAt": dt.group(1) if dt else "",
        })

    return results


# ── Pages ──────────────────────────────────────────────────────────────────

def pages(chapter_id):
    return _cached(f"pages:{chapter_id}", TTL_PAGES, lambda: _pages(chapter_id))


def _pages(chapter_id):
    url  = f"{BASE}/chapters/{chapter_id}/images?is_prev=False&current_page=1&reading_style=long_strip"
    html = fetch(url)

    imgs = re.findall(r'<img[^>]+class="[^"]*maw-w-full[^"]*"[^>]+src="([^"]+)"', html)
    if not imgs:
        imgs = re.findall(r'<img[^>]+src="(https://[^"]+\.(?:jpg|jpeg|png|webp)[^"]*?)"', html, re.I)
        imgs = [i for i in imgs if "weebcentral.com" not in i and "logo" not in i.lower()]

    return [{"page": i + 1, "img": proxy_url(img)} for i, img in enumerate(imgs)]


# ── Image byte cache ───────────────────────────────────────────────────────

_img_cache      = {}
_img_cache_lock = threading.Lock()
_img_cache_max  = 24
_img_sem        = threading.Semaphore(10)


def _img_get(url):
    with _img_cache_lock:
        return _img_cache.get(url)


def _img_put(url, body, ctype):
    with _img_cache_lock:
        if len(_img_cache) >= _img_cache_max:
            _img_cache.pop(next(iter(_img_cache)))
        _img_cache[url] = (body, ctype)


def _send_image(handler, body, ctype):
    handler.send_response(200)
    handler.send_header("Content-Type", ctype)
    handler.send_header("Content-Length", str(len(body)))
    handler.send_header("Cache-Control", "public, max-age=86400")
    handler.send_header("X-Content-Type-Options", "nosniff")
    handler.end_headers()
    try:
        handler.wfile.write(body)
    except (BrokenPipeError, ConnectionResetError):
        pass


# ── Image proxy ─────────────────────────────────────────────────────────────

def _transcode(body, ctype, width):
    """Downscale to `width` px and re-encode as JPEG (needs Pillow; else passthrough)."""
    if not width:
        return body, ctype
    try:
        import io
        from PIL import Image
        im = Image.open(io.BytesIO(body))
        if im.width > width:
            im = im.resize((width, max(1, int(im.height * width / im.width))), Image.LANCZOS)
        if im.mode not in ("RGB", "L"):
            im = im.convert("RGB")
        out = io.BytesIO()
        im.save(out, "JPEG", quality=85)
        return out.getvalue(), "image/jpeg"
    except Exception:
        return body, ctype


def proxy_image(handler, img_url, width=0):
    key = f"{img_url}|{width}"
    cached = _img_get(key)
    if cached:
        _send_image(handler, *cached)
        return

    with _img_sem:
        body, ctype = _raw_get(img_url)
        body, ctype = _transcode(body, ctype, width)

    _img_put(key, body, ctype)
    _send_image(handler, body, ctype)


# ── HTTP Server ────────────────────────────────────────────────────────────

class ThreadingHTTPServer(ThreadingMixIn, HTTPServer):
    daemon_threads      = True
    allow_reuse_address = True


_last_request = time.monotonic()
IDLE_SECONDS = int(os.environ.get("MANGA_IDLE_SECONDS", "900"))


class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        print(f"[manga-server] {fmt % args}")

    def _json(self, data, status=200):
        body = json.dumps(data).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _error(self, msg, status=500):
        self._json({"error": msg}, status)

    def do_HEAD(self):
        parsed = urlparse(self.path)
        if parsed.path == "/image":
            self.send_response(200)
            self.send_header("Content-Type", "image/jpeg")
            self.end_headers()
        else:
            self.send_response(404)
            self.end_headers()

    def do_GET(self):
        global _last_request
        _last_request = time.monotonic()
        parsed = urlparse(self.path)
        qs     = parse_qs(parsed.query)

        def param(key, default=""):
            return (qs.get(key) or [default])[0]

        try:
            p = parsed.path

            if p == "/hot":
                self._json(hot_updates())
            elif p == "/latest":
                self._json(latest_updates(int(param("page", "1"))))
            elif p == "/search":
                q = param("q")
                if not q:
                    return self._error("missing q", 400)
                self._json(search(q, param("type") or None,
                                  int(param("offset", "0")),
                                  param("sort", "Latest Updates")))
            elif p == "/info":
                mid = param("id")
                if not mid:
                    return self._error("missing id", 400)
                self._json(info(mid))
            elif p == "/pages":
                cid = param("chapterId")
                if not cid:
                    return self._error("missing chapterId", 400)
                self._json(pages(cid))
            elif p == "/image":
                img_url = param("url")  # parse_qs has already decoded it
                if not img_url:
                    return self._error("missing url", 400)
                proxy_image(self, img_url, int(param("w", "0") or 0))
            elif p == "/health":
                self._json({"ok": True})
            else:
                self._error("not found", 404)

        except (BrokenPipeError, ConnectionResetError):
            pass
        except BlockedURL as e:
            self._error(str(e), 403)
        except Exception as e:
            import traceback; traceback.print_exc()
            self._error(str(e))


def exit_with_parent():
    """Quit once the shell that started us is gone: a killed Noctalia
    leaves its children running, and a stale server would hold the port."""
    parent = os.getppid()

    def watch():
        while os.getppid() == parent:
            time.sleep(2)
        os._exit(0)

    threading.Thread(target=watch, daemon=True).start()


def exit_when_idle():
    """Free the RAM when nobody has used the panel for a while; the plugin
    starts the server again on the next request."""
    def watch():
        while True:
            time.sleep(30)
            if time.monotonic() - _last_request > IDLE_SECONDS:
                os._exit(0)

    threading.Thread(target=watch, daemon=True).start()


def run():
    exit_with_parent()
    exit_when_idle()
    server = ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
    print(f"[manga-server] Listening on http://127.0.0.1:{PORT} (threaded)")
    server.serve_forever()


if __name__ == "__main__":
    run()
