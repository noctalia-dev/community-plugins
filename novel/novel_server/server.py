#!/usr/bin/env python3
# Adapted from dhrruvsharma/shell:
#   https://github.com/dhrruvsharma/shell/blob/main/quickshell/scripts/novel_server/server.py
# Copyright (C) 2026 dhrruvsharma
#
# Modified by deadduck-09 in 2026 for the Noctalia Novel Reader: removed the
# favorites/downloads storage layer, added the idle-exit timer and image
# downscaling, and changed data paths to the plugin directory.
#
# This file is distributed under the GNU General Public License, version 3
# or (at your option) any later version. See the LICENSE file.
"""
Novel backend server for the Noctalia Novel plugin.
Serves clean JSON on http://127.0.0.1:5151

Auth model:
  The server generates a random token on startup and writes it to
  NOVEL_TOKEN_FILE (mode 0600). The panel reads that file and sends
  "Authorization: Bearer <token>" on every data-bearing request.
  /health is the only unauthenticated endpoint and it never returns the token.

Endpoints:
  GET  /search?q=<query>&genre=<genre>&status=<All|Ongoing|Completed>&page=<n>
  GET  /info?id=<novel-id>
  GET  /chapter?id=<chapter-id>
  GET  /hot
  GET  /latest?page=<n>
  GET  /image?url=<encoded-url>&w=<px>
  GET  /health                       (unauthenticated, no secrets)

Provider switching:
  GET  /provider/list         → [{name, label}, ...]
  GET  /provider/active       → {name, label}
  POST /provider/switch       body: {provider: "freewebnovel"}

All novel/chapter IDs crossing the HTTP boundary are PREFIXED:
  "freewebnovel:novel/some-slug"
  "freewebnovel:novel/some-slug/chapter-5"
The providers package handles stripping/adding prefixes transparently.
"""

import json
import os
import secrets
import threading
import time
from http.server import BaseHTTPRequestHandler, HTTPServer
from socketserver import ThreadingMixIn
from urllib.parse import urlparse, parse_qs, quote

import providers

PORT = 5151
TOKEN = ""  # proves the caller is the panel; NEVER returned in any response


def load_token() -> str:
    path = os.environ.get("NOVEL_TOKEN_FILE")
    if not path:
        return ""
    try:
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, "w") as f:
            f.write(secrets.token_hex(32))
    except FileExistsError:
        pass
    with open(path) as f:
        return f.read().strip()

# The plugin starts us on demand; quit once nobody has used the panel for a
# while so the panel costs no RAM in the background.
_last_request = time.monotonic()
IDLE_SECONDS = int(os.environ.get("NOVEL_IDLE_SECONDS", "900"))


# ── Image byte cache ───────────────────────────────────────────────────────

_img_cache:     dict         = {}
_img_cache_lock              = threading.Lock()
_img_cache_max               = 24          # covers only; keep memory tiny
_img_sem                     = threading.Semaphore(8)


def _img_get(key):
    with _img_cache_lock:
        return _img_cache.get(key)


def _img_put(key, body, ctype):
    with _img_cache_lock:
        if len(_img_cache) >= _img_cache_max:
            _img_cache.pop(next(iter(_img_cache)))
        _img_cache[key] = (body, ctype)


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


def proxy_url(img_url: str) -> str:
    return f"http://127.0.0.1:{PORT}/image?url={quote(img_url, safe='')}"


# ── Provider-aware ID helpers ──────────────────────────────────────────────

def _get_info(prefixed_id: str) -> dict:
    """Fetch novel info using whichever provider owns this prefixed ID."""
    pname, raw_id = providers.strip_prefix(prefixed_id)
    p             = providers.provider_for(prefixed_id)
    data          = p.info(raw_id)
    # Re-prefix every chapter id before returning to client
    data["id"]       = providers.prefix_id(data["id"], pname)
    data["chapters"] = [
        {**c, "id": providers.prefix_id(c["id"], pname)}
        for c in data["chapters"]
    ]
    return data


def _get_chapter(prefixed_id: str) -> dict:
    pname, raw_id = providers.strip_prefix(prefixed_id)
    p             = providers.provider_for(prefixed_id)
    data          = p.chapter(raw_id)
    # Re-prefix prev/next so the client can pass them straight back
    data["id"]     = providers.prefix_id(data["id"], pname)
    data["prevId"] = providers.prefix_id(data["prevId"], pname) if data.get("prevId") else ""
    data["nextId"] = providers.prefix_id(data["nextId"], pname) if data.get("nextId") else ""
    return data


def _prefix_results(results: list, pname: str) -> list:
    """Add provider prefix to every id in a list of novel cards."""
    return [{**r, "id": providers.prefix_id(r["id"], pname)} for r in results]


# ── HTTP Server ────────────────────────────────────────────────────────────

class ThreadingHTTPServer(ThreadingMixIn, HTTPServer):
    daemon_threads      = True
    allow_reuse_address = True


class Handler(BaseHTTPRequestHandler):
    def log_request(self, code="-", size="-"):
        route = urlparse(getattr(self, "path", "")).path
        print(f"[novel-server] {self.command} {route} {int(code) if code != '-' else code}")

    def log_message(self, fmt, *args):
        pass  # the default messages can include the full request line

    def _json(self, data, status=200):
        body = json.dumps(data).encode()
        self.send_response(status)
        self.send_header("Content-Type",   "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _error(self, msg, status=500):
        self._json({"error": msg}, status)

    def _send_image(self, body, ctype):
        self.send_response(200)
        self.send_header("Content-Type",   ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control",  "public, max-age=86400")
        self.end_headers()
        try:
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def _proxy_image(self, img_url: str, width: int = 0):
        key = f"{img_url}|{width}"
        cached = _img_get(key)
        if cached:
            self._send_image(*cached)
            return
        with _img_sem:
            body, ctype = providers.get().fetch_image(img_url)
        body, ctype = _transcode(body, ctype, width)
        _img_put(key, body, ctype)
        self._send_image(body, ctype)

    # ── Auth ───────────────────────────────────────────────────────────────

    def _authorized(self) -> bool:
        """True when the request carries the shared secret in Authorization."""
        if not TOKEN:
            return False
        hdr = self.headers.get("Authorization", "")
        if not hdr.startswith("Bearer "):
            return False
        return secrets.compare_digest(hdr[len("Bearer "):].strip(), TOKEN)

    def _require_auth(self) -> bool:
        if self._authorized():
            return True
        self._error("unauthorized", 401)
        return False

    # ── GET ────────────────────────────────────────────────────────────────

    def do_HEAD(self):
        global _last_request
        _last_request = time.monotonic()
        parsed = urlparse(self.path)
        if parsed.path == "/image":
            if not self._require_auth():
                return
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

        # blocks DNS rebinding from web pages
        if self.headers.get("Host") != f"127.0.0.1:{PORT}":
            return self._error("bad host", 403)

        try:
            p   = parsed.path
            prv = providers.get()           # active provider
            pn  = prv.name                  # its name, for prefixing

            # ── Health: unauthenticated, reveals nothing secret ──────────
            if p == "/health":
                return self._json({"ok": True, "app": "noctalia-novel", "provider": pn})

            # Every other endpoint requires the shared secret.
            if not self._require_auth():
                return

            # ── Provider management ──────────────────────────────────────
            if p == "/provider/list":
                self._json(providers.list_all())

            elif p == "/provider/active":
                self._json({"name": prv.name, "label": prv.label})

            # ── Novel browsing ───────────────────────────────────────────
            elif p == "/hot":
                data = prv.hot()
                self._json(_prefix_results(data, pn))

            elif p == "/latest":
                data = prv.latest(int(param("page", "1")))
                data["results"] = _prefix_results(data["results"], pn)
                self._json(data)

            elif p == "/search":
                q = param("q")
                if not q:
                    return self._error("missing q", 400)
                data = prv.search(
                    q,
                    param("genre") or None,
                    param("status", "All"),
                    int(param("page", "1")),
                )
                data["results"] = _prefix_results(data["results"], pn)
                self._json(data)

            elif p == "/info":
                nid = param("id")
                if not nid:
                    return self._error("missing id", 400)
                self._json(_get_info(nid))

            elif p == "/chapter":
                cid = param("id")
                if not cid:
                    return self._error("missing id", 400)
                self._json(_get_chapter(cid))

            elif p == "/image":
                img_url = param("url")
                if not img_url:
                    return self._error("missing url", 400)
                self._proxy_image(img_url, int(param("w", "0") or 0))

            else:
                self._error("not found", 404)

        except (BrokenPipeError, ConnectionResetError):
            pass
        except ValueError as e:
            self._error(str(e), 400)
        except Exception as e:
            print(f"[novel-server] {parsed.path} failed: {type(e).__name__}")
            self._error(str(e))

    # ── POST ───────────────────────────────────────────────────────────────

    def do_POST(self):
        global _last_request
        _last_request = time.monotonic()
        parsed = urlparse(self.path)
        try:
            length = int(self.headers.get("Content-Length", 0))
            body   = json.loads(self.rfile.read(length)) if length else {}
        except Exception:
            return self._error("bad request body", 400)

        if self.headers.get("Host") != f"127.0.0.1:{PORT}":
            return self._error("bad host", 403)

        if not self._require_auth():
            return

        try:
            p = parsed.path

            # ── Provider switching ───────────────────────────────────────
            if p == "/provider/switch":
                name = body.get("provider", "")
                if not name:
                    return self._error("missing provider", 400)
                providers.switch(name)
                self._json({"ok": True, "active": name})

            else:
                self._error("not found", 404)

        except (BrokenPipeError, ConnectionResetError):
            pass
        except ValueError as e:
            self._error(str(e), 400)
        except Exception as e:
            print(f"[novel-server] {parsed.path} failed: {type(e).__name__}")
            self._error(str(e))


# ── Entry point ────────────────────────────────────────────────────────────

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
        interval = max(1, min(30, IDLE_SECONDS))
        while True:
            time.sleep(interval)
            if time.monotonic() - _last_request > IDLE_SECONDS:
                print(f"[novel-server] Idle for {IDLE_SECONDS}s, exiting")
                os._exit(0)

    threading.Thread(target=watch, daemon=True).start()


def run():
    exit_with_parent()
    exit_when_idle()
    global TOKEN
    TOKEN = load_token()
    try:
        server = ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
    except OSError as e:
        # Another instance already owns the port (e.g. a reload race): quit
        # quietly so the running server keeps serving.
        print(f"[novel-server] port {PORT} busy ({e}); exiting")
        return
    print(f"[novel-server] Listening on http://127.0.0.1:{PORT}")
    print(f"[novel-server] Active provider: {providers.active_name()}")
    server.serve_forever()


if __name__ == "__main__":
    run()
