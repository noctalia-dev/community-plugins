#!/usr/bin/env python3
"""Discord Rich Presence bridge for World Radio.

Started by the plugin's sync service only when "Discord Rich Presence" is
enabled in the plugin settings. It needs nothing but the Python standard
library: it talks to the Discord client over its local IPC socket and shows
the station (and current song, when the stream announces one) as a
"Listening to ..." activity, similar to Spotify.

The service keeps <data dir>/discord-rpc.json fresh while the option is on.
When that file says enabled=false, or stops being refreshed (Noctalia quit,
plugin disabled), the presence is cleared and this process exits.

Usage: discord_rpc.py <plugin data dir>
"""

import json
import os
import re
import socket
import struct
import subprocess
import sys
import time
import urllib.parse
import urllib.request
import uuid

POLL_SECONDS = 2.0
STALE_SECONDS = 20.0
RECONNECT_SECONDS = 15.0
MPRIS_PREFIX = "org.mpris.MediaPlayer2.mpv.World_Radio"
UUID_RE = re.compile(r"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")

OP_HANDSHAKE = 0
OP_FRAME = 1
OP_CLOSE = 2


def read_text(path):
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as f:
            return f.read()
    except OSError:
        return None


def read_json(path):
    raw = read_text(path)
    if raw is None:
        return None
    try:
        return json.loads(raw)
    except ValueError:
        return None


def clip(value, limit=128):
    value = " ".join(str(value or "").split())
    if len(value) > limit:
        value = value[: limit - 1] + "…"
    # Discord rejects details/state shorter than two characters.
    if 0 < len(value) < 2:
        value = value + " "
    return value


def flag_emoji(code):
    code = str(code or "").upper()
    if len(code) != 2 or not code.isalpha():
        return ""
    return "".join(chr(0x1F1E6 + ord(c) - ord("A")) for c in code)


def socket_candidates():
    bases = []
    for var in ("XDG_RUNTIME_DIR", "TMPDIR", "TMP", "TEMP"):
        val = os.environ.get(var)
        if val:
            bases.append(val)
    bases.append("/run/user/%d" % os.getuid())
    bases.append("/tmp")
    subdirs = ["", "app/com.discordapp.Discord", "app/dev.vencord.Vesktop", "snap.discord", ".flatpak/dev.vencord.Vesktop/xdg-run"]
    seen = set()
    for base in bases:
        for sub in subdirs:
            for i in range(10):
                path = os.path.join(base, sub, "discord-ipc-%d" % i)
                if path not in seen:
                    seen.add(path)
                    yield path


class DiscordIpc:
    def __init__(self):
        self.sock = None
        self.client_id = None

    def connected(self):
        return self.sock is not None

    def close(self):
        if self.sock is not None:
            try:
                self._send(OP_CLOSE, {})
            except OSError:
                pass
            try:
                self.sock.close()
            except OSError:
                pass
        self.sock = None

    def _send(self, op, payload):
        data = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.sock.sendall(struct.pack("<II", op, len(data)) + data)

    def _recv_exact(self, n):
        buf = b""
        while len(buf) < n:
            chunk = self.sock.recv(n - len(buf))
            if not chunk:
                raise OSError("discord closed the connection")
            buf += chunk
        return buf

    def _recv(self):
        op, length = struct.unpack("<II", self._recv_exact(8))
        payload = json.loads(self._recv_exact(length).decode("utf-8", "replace") or "{}")
        if op == OP_CLOSE:
            raise OSError("discord closed: %s" % payload.get("message", ""))
        return payload

    def connect(self, client_id):
        self.close()
        for path in socket_candidates():
            if not os.path.exists(path):
                continue
            s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            s.settimeout(5)
            try:
                s.connect(path)
                self.sock = s
                self._send(OP_HANDSHAKE, {"v": 1, "client_id": str(client_id)})
                ready = self._recv()
                if ready.get("evt") == "READY":
                    self.client_id = client_id
                    return True
                log("handshake refused on %s: %s" % (path, ready))
            except (OSError, ValueError) as err:
                log("connect %s failed: %s" % (path, err))
            try:
                s.close()
            except OSError:
                pass
            self.sock = None
        return False

    def set_activity(self, activity):
        self._send(OP_FRAME, {
            "cmd": "SET_ACTIVITY",
            "args": {"pid": os.getpid(), "activity": activity},
            "nonce": str(uuid.uuid4()),
        })
        reply = self._recv()
        if reply.get("evt") == "ERROR":
            log("SET_ACTIVITY error: %s" % reply.get("data"))
            return False
        return True


def log(msg):
    sys.stderr.write("world-radio discord: %s\n" % msg)
    sys.stderr.flush()


def player_alive(data_dir):
    raw = read_text(os.path.join(data_dir, "player.pid"))
    if not raw or not raw.strip().isdigit():
        return None
    comm = read_text("/proc/%s/comm" % raw.strip())
    if comm is None:
        return None
    comm = comm.strip()
    return comm if comm in ("mpv", "ffplay") else None


def mpris_paused():
    """True when mpv reports Paused through MPRIS; False when unknown."""
    try:
        names = subprocess.run(
            ["gdbus", "call", "--session", "--dest", "org.freedesktop.DBus",
             "--object-path", "/org/freedesktop/DBus", "--method", "org.freedesktop.DBus.ListNames"],
            capture_output=True, text=True, timeout=3,
        ).stdout
        bus = next((n for n in re.findall(r"'([^']+)'", names) if n.startswith(MPRIS_PREFIX)), None)
        if bus is None:
            return False
        status = subprocess.run(
            ["gdbus", "call", "--session", "--dest", bus, "--object-path", "/org/mpris/MediaPlayer2",
             "--method", "org.freedesktop.DBus.Properties.Get",
             "org.mpris.MediaPlayer2.Player", "PlaybackStatus"],
            capture_output=True, text=True, timeout=3,
        ).stdout
        return "Paused" in status or "Stopped" in status
    except (OSError, subprocess.SubprocessError):
        return False


FAVICON_SERVICE = "https://www.google.com/s2/favicons?sz=256&domain="
_favicon_cache = {}


def domain_favicon(stream_url):
    """Favicon of the stream's site (stream.ehr.lt -> ehr.lt), if one exists."""
    host = urllib.parse.urlsplit(str(stream_url or "")).hostname or ""
    if not host or host.replace(".", "").isdigit():
        return None
    if host in _favicon_cache:
        return _favicon_cache[host]
    labels = host.split(".")
    candidates = [".".join(labels[i:]) for i in range(len(labels) - 1)]
    found = None
    for domain in reversed(candidates):  # registrable domain first
        url = FAVICON_SERVICE + domain
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "world-radio-discord"})
            with urllib.request.urlopen(req, timeout=4) as resp:
                if resp.status == 200:
                    found = url
                    break
        except (OSError, ValueError):
            # 404 means the service only has its generic globe for it.
            continue
    _favicon_cache[host] = found
    return found


# ---------------------------------------------------------------------------
# Album cover lookup for the current song (iTunes Search, then Deezer).
# ---------------------------------------------------------------------------

_cover_cache = {}
COVER_CACHE_MAX = 200


def http_json(url):
    req = urllib.request.Request(url, headers={"User-Agent": "world-radio-discord"})
    with urllib.request.urlopen(req, timeout=5) as resp:
        return json.loads(resp.read().decode("utf-8", "replace"))


def norm(text):
    text = str(text or "").lower()
    text = re.sub(r"\(.*?\)|\[.*?\]", " ", text)
    text = re.sub(r"\b(feat|ft|featuring)\b.*", " ", text)
    return " ".join(re.findall(r"\w+", text))


def split_song(song):
    """'Artist - Title /2025.10/' -> ('Artist', 'Title'); None when not a song."""
    song = re.sub(r"/[^/]*/\s*$", "", str(song or "")).strip()  # station tags like /2025.10/
    for sep in (" - ", " – ", " — "):
        if sep in song:
            artist, title = song.split(sep, 1)
            artist, title = artist.strip(), title.strip()
            if artist and title:
                return artist, title
    return None


def matches(want_artist, want_title, artist, title):
    a, t = norm(want_artist), norm(want_title)
    ga, gt = norm(artist), norm(title)
    if not a or not t or not ga or not gt:
        return False
    artist_ok = a in ga or ga in a or a.split()[0] == ga.split()[0]
    title_ok = t in gt or gt in t
    return artist_ok and title_ok


def itunes_cover(artist, title):
    q = urllib.parse.urlencode({"term": artist + " " + norm(title), "entity": "song", "limit": 10})
    for r in http_json("https://itunes.apple.com/search?" + q).get("results", []):
        art = r.get("artworkUrl100")
        if art and matches(artist, title, r.get("artistName"), r.get("trackName")):
            return art.replace("100x100bb", "600x600bb"), r.get("collectionName") or ""
    return None


def deezer_cover(artist, title):
    q = urllib.parse.urlencode({"q": 'artist:"%s" track:"%s"' % (artist, norm(title)), "limit": 10})
    for r in http_json("https://api.deezer.com/search?" + q).get("data", []):
        album = r.get("album") or {}
        art = album.get("cover_xl") or album.get("cover_big")
        if art and matches(artist, title, (r.get("artist") or {}).get("name"), r.get("title")):
            return art, album.get("title") or ""
    return None


def song_cover(song):
    """(cover url, album name) for 'Artist - Title', or None. Cached per song."""
    parts = split_song(song)
    if parts is None:
        return None
    key = "\0".join(parts).lower()
    if key in _cover_cache:
        return _cover_cache[key]
    found = None
    for lookup in (itunes_cover, deezer_cover):
        try:
            found = lookup(*parts)
        except (OSError, ValueError) as err:
            log("%s failed: %s" % (lookup.__name__, err))
            found = None
        if found:
            break
    if len(_cover_cache) >= COVER_CACHE_MAX:
        _cover_cache.clear()
    _cover_cache[key] = found
    return found


_image_ok_cache = {}


def image_ok(url):
    """True when the URL really serves an image (radio-browser logos are often dead,
    and Discord shows a '?' for images it cannot load)."""
    if url in _image_ok_cache:
        return _image_ok_cache[url]
    ok = False
    try:
        req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0 world-radio-discord"})
        with urllib.request.urlopen(req, timeout=5) as resp:
            ctype = resp.headers.get("Content-Type", "")
            ok = resp.status == 200 and ctype.startswith("image/") and len(resp.read(64)) > 0
    except (OSError, ValueError):
        ok = False
    _image_ok_cache[url] = ok
    return ok


def station_logo(station):
    """The station's own logo, only if it really loads."""
    for key in ("favicon", "cover", "coverAuto"):
        url = str(station.get(key) or "").strip()
        if url.startswith(("https://", "http://")) and len(url) <= 300 and image_ok(url):
            return url
    return None


def image_url(station):
    sites = []
    for key in ("favicon", "cover", "coverAuto"):
        url = str(station.get(key) or "").strip()
        if url.startswith(("https://", "http://")) and len(url) <= 300:
            if image_ok(url):
                return url
            sites.append(url)  # dead logo: its site's favicon is the next best thing
    for url in sites + [station.get("url")]:
        fav = domain_favicon(url)
        if fav:
            return fav
    return None


def build_activity(data_dir, started):
    playing = read_json(os.path.join(data_dir, "playing.json"))
    if not isinstance(playing, dict) or not isinstance(playing.get("station"), dict):
        return None, None
    player = player_alive(data_dir)
    if player is None:
        return None, None
    if player == "mpv" and mpris_paused():
        return None, None

    station = playing["station"]
    name = clip(station.get("name") or "Radio")
    song = ""
    if player == "mpv":
        song = (read_text(os.path.join(data_dir, "song.txt")) or "").strip()
        song = clip(re.sub(r"\s*/[^/]*/\s*$", "", song))  # station tags like /2025.10/
    flag = flag_emoji(station.get("countrycode"))
    station_line = (flag + " " + name).strip() if flag else name

    key = str(station.get("uuid") or name)
    activity = {
        "type": 2,  # Listening
        "timestamps": {"start": started.get(key) or int(time.time() * 1000)},
    }
    started.clear()
    started[key] = activity["timestamps"]["start"]

    if song:
        activity["details"] = song
        activity["state"] = clip(station_line)
        activity["status_display_type"] = 1  # "Listening to <station>"
    else:
        activity["details"] = name
        activity["state"] = clip(flag + " Live radio" if flag else "Live radio")
        activity["status_display_type"] = 2  # "Listening to <station>"

    # Stations without a logo fall back to an art asset named "radio" uploaded
    # to the Discord application (Rich Presence > Art Assets), if there is one.
    cover = song_cover(song) if song else None
    if cover:
        # Album cover large; the corner icon is used only for a real station
        # logo, a site favicon looks bad at that size.
        url, album = cover
        activity["assets"] = {"large_image": url, "large_text": clip(album or song)}
        logo = station_logo(station)
        if logo:
            activity["assets"]["small_image"] = logo
            activity["assets"]["small_text"] = name
        return key, activity_with_button(activity, station)
    station_img = image_url(station)
    if station_img:
        activity["assets"] = {"large_image": station_img, "large_text": name}

    return key, activity_with_button(activity, station)


def activity_with_button(activity, station):
    uid = str(station.get("uuid") or "")
    if UUID_RE.match(uid):
        activity["buttons"] = [{"label": "Open station", "url": "https://www.radio-browser.info/history/" + uid}]
    return activity


def main():
    if len(sys.argv) < 2:
        log("usage: discord_rpc.py <data dir>")
        return 2
    data_dir = sys.argv[1]
    control_path = os.path.join(data_dir, "discord-rpc.json")
    ipc = DiscordIpc()
    started = {}
    last_sent = None  # JSON of the last activity sent (None = cleared)
    last_attempt = 0.0

    def clear():
        nonlocal last_sent
        if ipc.connected() and last_sent is not None:
            try:
                ipc.set_activity(None)
            except (OSError, ValueError):
                ipc.close()
        last_sent = None

    try:
        while True:
            try:
                age = time.time() - os.stat(control_path).st_mtime
            except OSError:
                age = STALE_SECONDS + 1
            control = read_json(control_path) if age <= STALE_SECONDS else None
            if not isinstance(control, dict) or not control.get("enabled"):
                break
            client_id = str(control.get("client_id") or "").strip()
            if not client_id.isdigit():
                break

            if ipc.connected() and ipc.client_id != client_id:
                clear()
                ipc.close()

            _, activity = build_activity(data_dir, started)
            wanted = json.dumps(activity, sort_keys=True, ensure_ascii=False) if activity else None

            if wanted is None:
                if not ipc.connected():
                    last_sent = None
                elif last_sent is not None:
                    clear()
            elif wanted != last_sent:
                if not ipc.connected() and time.time() - last_attempt >= RECONNECT_SECONDS:
                    last_attempt = time.time()
                    ipc.connect(client_id)
                if ipc.connected():
                    try:
                        ipc.set_activity(activity)
                        last_sent = wanted
                    except (OSError, ValueError) as err:
                        log("lost connection: %s" % err)
                        ipc.close()
                        last_sent = None
            time.sleep(POLL_SECONDS)
    except KeyboardInterrupt:
        pass
    finally:
        clear()
        ipc.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
