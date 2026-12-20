import os
import re
import signal
import time
import json
import hashlib
import subprocess
import threading
import urllib.request
import syncedlyrics
from pathlib import Path

# Config
CACHE_DIR = Path.home() / ".cache" / "noctalia" / "lyrics"
CACHE_DIR.mkdir(parents=True, exist_ok=True)
CURRENT_STATE_FILE = CACHE_DIR / "current.json"

ART_CACHE_DIR = CACHE_DIR / "art"
ART_CACHE_DIR.mkdir(parents=True, exist_ok=True)

# NetEase Cloud Music prepends credit headers (e.g. 作词/作曲/制作人 : ...) at 00:00-00:02.
CREDIT_LINE_RE = re.compile(
    r"^(?:作词|作曲|编曲|制作人|制作|监制|策划|统筹|录音|混音|母带|和声|吉他|贝斯|鼓|键盘|弦乐|文案|出品|发行|OP|SP)\s*[:：]"
)
MAX_HEADER_LINES_CHECKED = 15

class SpotifyLyricsDaemon:
    def __init__(self):
        self.lyrics_cache = {}  # song_key -> list of lines
        self.fetching_keys = set()  # Tracks keys currently fetching in the background
        self.fetch_failures = {}  # song_key -> (count, next_retry_monotonic)
        self.last_written_state = None
        self.art_cache = {}     # art_url -> local file path
        self.art_fetching = set()  # URLs currently being downloaded
        self.lock = threading.Lock()
        self.state_event = threading.Event()
        self.stop_event = threading.Event()
        self.players = {}  # instance -> {player, status, pos_ms, sample_at, title, artist, art_url}
        self._follow_proc = None
        self._last_prune_at = 0.0
        self._last_pos_sync_at = 0.0

    def clean_filename(self, name):
        return "".join(c for c in name if c.isalnum() or c in (" ", "_", "-")).strip()

    def get_parsed_lyrics(self, title, artist):
        song_key = f"{artist} - {title}"
        if song_key in self.lyrics_cache:
            return self.lyrics_cache[song_key]
        
        # Check local disk cache first
        safe_name = self.clean_filename(song_key)
        lrc_file = CACHE_DIR / f"{safe_name}.lrc"
        
        if lrc_file.exists():
            parsed = self.load_lrc_file(lrc_file)
            self.lyrics_cache[song_key] = parsed
            return parsed
        
        # Fetch from syncedlyrics asynchronously with backoff on misses/failures
        if song_key not in self.fetching_keys:
            _, next_retry = self.fetch_failures.get(song_key, (0, 0.0))
            if time.monotonic() >= next_retry:
                self.fetching_keys.add(song_key)
                threading.Thread(
                    target=self._async_fetch_lyrics, 
                    args=(song_key, lrc_file), 
                    daemon=True
                ).start()
        
        return []

    def _async_fetch_lyrics(self, song_key, lrc_file):
        try:
            print(f"[Daemon] Fetching lyrics in background for: {song_key}...")
            # Prefer Lrclib first; NetEase frequently times out depending on region/network.
            lrc_text = syncedlyrics.search(song_key, providers=["Lrclib", "NetEase"])
            if lrc_text:
                with open(lrc_file, "w", encoding="utf-8") as f:
                    f.write(lrc_text)
                
                parsed = self.parse_lrc_text(lrc_text)
                self.lyrics_cache[song_key] = parsed
                self.fetch_failures.pop(song_key, None)
                self.state_event.set()
                print(f"[Daemon] Fetch completed for: {song_key}")
            else:
                count = self.fetch_failures.get(song_key, (0, 0.0))[0] + 1
                delay = min(7200, 600 * (3 ** min(count - 1, 2)))  # 10m -> 30m -> 1h cap (2h max)
                self.fetch_failures[song_key] = (count, time.monotonic() + delay)
                print(f"[Daemon] No lyrics found online for: {song_key} (next retry in {delay // 60}m)")
        except Exception as e:
            count = self.fetch_failures.get(song_key, (0, 0.0))[0] + 1
            delay = min(3600, 300 * (2 ** min(count - 1, 3)))  # 5m -> 10m -> 20m -> 40m -> 1h
            self.fetch_failures[song_key] = (count, time.monotonic() + delay)
            print(f"[Daemon] Error fetching lyrics for {song_key}: {e} (next retry in {delay // 60}m)")
        finally:
            self.fetching_keys.discard(song_key)

    def parse_lrc_text(self, lrc_text):
        parsed = []
        seen_lyric = False
        header_checked = 0
        for line in lrc_text.splitlines():
            # Format: [mm:ss.xx] Text
            if line.startswith("[") and "]" in line:
                parts = line.split("]", 1)
                time_part = parts[0].replace("[", "").strip()
                text = parts[1].strip()
                if not text:
                    continue
                if not seen_lyric and header_checked < MAX_HEADER_LINES_CHECKED:
                    header_checked += 1
                    if CREDIT_LINE_RE.match(text):
                        continue
                seen_lyric = True
                
                try:
                    # mm:ss.xx or mm:ss
                    if "." in time_part:
                        min_sec, hund = time_part.split(".")
                        hund_val = int(hund) * 10 if len(hund) == 2 else int(hund)
                    else:
                        min_sec = time_part
                        hund_val = 0
                    
                    minutes, seconds = min_sec.split(":")
                    time_ms = ((int(minutes) * 60) + int(seconds)) * 1000 + hund_val
                    parsed.append({"time_ms": time_ms, "text": text})
                except Exception:
                    pass
        return parsed

    def load_lrc_file(self, lrc_file):
        try:
            with open(lrc_file, "r", encoding="utf-8") as f:
                return self.parse_lrc_text(f.read())
        except Exception as e:
            print(f"[Daemon] Error reading LRC file: {e}")
        return []

    def get_album_art_path(self, art_url):
        """Download album art from URL or resolve local file path, returning local path."""
        if not art_url or art_url == "":
            return ""
        
        # Check in-memory cache
        if art_url in self.art_cache:
            path = self.art_cache[art_url]
            if os.path.exists(path):
                return path
        
        # Check if local file:// URL
        if art_url.startswith("file://"):
            local_file = urllib.request.url2pathname(art_url[7:])
            if os.path.exists(local_file):
                self.art_cache[art_url] = local_file
                return local_file
        
        # Derive a stable filename from the URL hash
        url_hash = hashlib.md5(art_url.encode()).hexdigest()
        ext = ".jpg"  # Spotify art is always JPEG
        local_path = str(ART_CACHE_DIR / f"{url_hash}{ext}")
        
        # If already downloaded on disk, cache and return
        if os.path.exists(local_path):
            self.art_cache[art_url] = local_path
            return local_path
        
        # Download in background to avoid blocking the main loop
        if art_url not in self.art_fetching:
            self.art_fetching.add(art_url)
            threading.Thread(
                target=self._download_art,
                args=(art_url, local_path),
                daemon=True
            ).start()
        
        return ""  # Not yet available
    
    def _download_art(self, url, local_path):
        try:
            tmp_path = local_path + ".tmp"
            urllib.request.urlretrieve(url, tmp_path)
            os.replace(tmp_path, local_path)
            self.art_cache[url] = local_path
            self.state_event.set()
            print(f"[Daemon] Downloaded album art: {url[:60]}...")
        except Exception as e:
            print(f"[Daemon] Error downloading album art: {e}")
            # Clean up partial download
            try:
                os.remove(local_path + ".tmp")
            except OSError:
                pass
        finally:
            self.art_fetching.discard(url)

    def _parse_pos_ms(self, pos_raw):
        try:
            return int(float(pos_raw) / 1000) if pos_raw else 0
        except (ValueError, TypeError):
            return 0

    def _follow_playerctl(self):
        """Stream MPRIS metadata/status changes from a single persistent playerctl process."""
        cmd = [
            "playerctl", "-a", "-F", "metadata", "--format",
            "{{playerInstance}}\x1f{{status}}\x1f{{position}}\x1f{{title}}\x1f{{artist}}\x1f{{mpris:artUrl}}",
        ]
        while not self.stop_event.is_set():
            proc = None
            try:
                proc = subprocess.Popen(
                    cmd,
                    stdout=subprocess.PIPE,
                    stderr=subprocess.DEVNULL,
                    text=True,
                    bufsize=1,
                )
                self._follow_proc = proc
                assert proc.stdout is not None
                for raw_line in proc.stdout:
                    if self.stop_event.is_set():
                        break
                    line = raw_line.rstrip("\r\n")
                    if not line:
                        continue
                    fields = line.split("\x1f", 5)
                    if len(fields) != 6:
                        continue
                    instance, status, pos_raw, title, artist, art_url = fields
                    if not instance:
                        continue
                    now = time.monotonic()
                    pos_ms = self._parse_pos_ms(pos_raw)
                    with self.lock:
                        self.players[instance] = {
                            "player": instance,
                            "status": status,
                            "pos_ms": pos_ms,
                            "sample_at": now,
                            "title": title,
                            "artist": artist,
                            "art_url": art_url,
                        }
                    self.state_event.set()
            except Exception as e:
                if not self.stop_event.is_set():
                    print(f"[Daemon] playerctl --follow error: {e}")
            finally:
                self._follow_proc = None
                if proc is not None:
                    try:
                        proc.terminate()
                        proc.wait(timeout=1)
                    except Exception:
                        try:
                            proc.kill()
                        except Exception:
                            pass
            if not self.stop_event.is_set():
                time.sleep(2.0)

    def _prune_players(self):
        """Occasionally drop MPRIS players that have exited without emitting Stopped."""
        try:
            active = set(
                subprocess.check_output(["playerctl", "-l"], stderr=subprocess.DEVNULL)
                .decode("utf-8")
                .strip()
                .splitlines()
            )
        except Exception:
            active = set()
        with self.lock:
            stale = [name for name in self.players if name not in active]
            for name in stale:
                del self.players[name]

    def _seed_players(self):
        """Seed initial state for all currently active players on startup."""
        try:
            players = (
                subprocess.check_output(["playerctl", "-l"], stderr=subprocess.DEVNULL)
                .decode("utf-8")
                .strip()
                .splitlines()
            )
        except Exception:
            return
        for name in players:
            try:
                output = (
                    subprocess.check_output(
                        [
                            "playerctl", "-p", name, "metadata", "--format",
                            "{{playerInstance}}\x1f{{status}}\x1f{{position}}\x1f{{title}}\x1f{{artist}}\x1f{{mpris:artUrl}}",
                        ],
                        stderr=subprocess.DEVNULL,
                    )
                    .decode("utf-8")
                    .rstrip("\r\n")
                )
                fields = output.split("\x1f", 5)
                if len(fields) == 6 and fields[0]:
                    instance, status, pos_raw, title, artist, art_url = fields
                    with self.lock:
                        self.players[instance] = {
                            "player": instance,
                            "status": status,
                            "pos_ms": self._parse_pos_ms(pos_raw),
                            "sample_at": time.monotonic(),
                            "title": title,
                            "artist": artist,
                            "art_url": art_url,
                        }
            except Exception:
                continue

    def _sync_position(self, instance):
        """Low-frequency position resync to catch in-track seeks while Playing."""
        try:
            out = (
                subprocess.check_output(["playerctl", "-p", instance, "position"], stderr=subprocess.DEVNULL)
                .decode("utf-8")
                .strip()
            )
            if not out:
                return
            pos_ms = int(float(out) * 1000)
            now = time.monotonic()
            with self.lock:
                entry = self.players.get(instance)
                if entry is not None:
                    entry["pos_ms"] = pos_ms
                    entry["sample_at"] = now
        except Exception:
            self._prune_players()

    def get_player_status(self):
        now = time.monotonic()
        with self.lock:
            if not self.players:
                return None
            # Prioritize Spotify (handling instance names like spotify.instance1 or Flatpak)
            spotify_name = next((p for p in self.players if "spotify" in p.lower()), None)
            chosen = self.players[spotify_name] if spotify_name else next(iter(self.players.values()))
            pos_ms = chosen["pos_ms"]
            if chosen["status"] == "Playing":
                pos_ms += int(max(0.0, now - chosen["sample_at"]) * 1000)
            return {
                "player": chosen["player"],
                "status": chosen["status"],
                "position_ms": pos_ms,
                "title": chosen["title"],
                "artist": chosen["artist"],
                "art_url": chosen["art_url"],
            }

    def _write_state(self, state):
        if state != self.last_written_state:
            tmp_file = CURRENT_STATE_FILE.with_suffix(".tmp")
            with open(tmp_file, "w", encoding="utf-8") as f:
                json.dump(state, f)
            tmp_file.replace(CURRENT_STATE_FILE)
            self.last_written_state = state

    def stop(self, *_args):
        self.stop_event.set()
        self.state_event.set()
        proc = self._follow_proc
        if proc is not None:
            try:
                proc.terminate()
            except Exception:
                pass

    def run(self):
        print("[Daemon] Starting event-driven lyrics cache daemon (playerctl --follow)...")
        signal.signal(signal.SIGTERM, self.stop)
        signal.signal(signal.SIGINT, self.stop)

        self._seed_players()
        self._last_prune_at = time.monotonic()
        watcher = threading.Thread(target=self._follow_playerctl, daemon=True)
        watcher.start()

        while not self.stop_event.is_set():
            self.state_event.clear()
            now = time.monotonic()

            if now - self._last_prune_at >= 10.0:
                self._prune_players()
                self._last_prune_at = now

            player = self.get_player_status()
            if player and player["status"] == "Playing" and now - self._last_pos_sync_at >= 5.0:
                self._sync_position(player["player"])
                self._last_pos_sync_at = now
                player = self.get_player_status()

            if not player or not player["title"]:
                self._write_state({"status": "Stopped"})
                self.state_event.wait(timeout=10.0)
                continue

            title = player["title"]
            artist = player["artist"]
            lyrics_lines = self.get_parsed_lyrics(title, artist)

            # Find active line
            active_idx = -1
            pos_ms = player["position_ms"]
            for i, line in enumerate(lyrics_lines):
                if pos_ms >= line["time_ms"]:
                    active_idx = i
                else:
                    break

            prev_prev = lyrics_lines[active_idx - 2]["text"] if active_idx >= 2 else ""
            prev = lyrics_lines[active_idx - 1]["text"] if active_idx >= 1 else ""
            current = lyrics_lines[active_idx]["text"] if active_idx >= 0 else "..."
            next_line = lyrics_lines[active_idx + 1]["text"] if active_idx >= 0 and active_idx + 1 < len(lyrics_lines) else ""
            next_next = lyrics_lines[active_idx + 2]["text"] if active_idx >= 0 and active_idx + 2 < len(lyrics_lines) else ""

            art_path = self.get_album_art_path(player.get("art_url", ""))

            state = {
                "player": player["player"],
                "status": player["status"],
                "title": title,
                "artist": artist,
                "prev_prev": prev_prev,
                "prev": prev,
                "current": current,
                "next": next_line,
                "next_next": next_next,
                "art_path": art_path,
            }
            self._write_state(state)

            if player["status"] == "Playing":
                next_idx = active_idx + 1
                if next_idx < len(lyrics_lines):
                    until_next = (lyrics_lines[next_idx]["time_ms"] - pos_ms) / 1000.0
                    wait_secs = max(0.1, min(until_next, 5.0))
                else:
                    wait_secs = 5.0
                self.state_event.wait(timeout=wait_secs)
            else:
                self.state_event.wait(timeout=10.0)

if __name__ == "__main__":
    daemon = SpotifyLyricsDaemon()
    daemon.run()
