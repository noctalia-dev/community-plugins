"""Isolated Spotify HTTP and filesystem regression tests; no real credentials or playback."""
import io
import json
import math
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from contextlib import ExitStack, redirect_stdout
from datetime import datetime, timedelta, timezone
from http.client import InvalidURL
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit
from unittest.mock import Mock, patch

# Let unittest discovery run from either the repository root or the plugin directory.
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import spotify_backend as backend


class SpotifyBackendTests(unittest.TestCase):
    def setUp(self):
        self.stack = ExitStack()
        self.addCleanup(self.stack.close)
        self.root = Path(self.stack.enter_context(tempfile.TemporaryDirectory()))
        self.token_path = self.root / "token.json"
        self.write_token(datetime.now(timezone.utc) + timedelta(hours=1))
        self.config_path = self.root / "app.toml"
        self.config_path.write_text('client_id = "fixture-application"\n')
        self.calls = []
        self.responses = []
        self.authorized_client_id = None
        self.maximum_search_limit = None
        owner = self

        class Handler(BaseHTTPRequestHandler):
            def respond(self):
                body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
                owner.calls.append((self.command, self.path, body))
                path = urlsplit(self.path)
                if (
                    self.command == "POST"
                    and path.path == "/token"
                    and owner.authorized_client_id is not None
                    and parse_qs(body.decode()).get("client_id") != [owner.authorized_client_id]
                ):
                    status, payload, headers, delay = 400, {"error": "invalid_client"}, {}, 0
                elif (
                    path.path == "/search"
                    and owner.maximum_search_limit is not None
                    and int(parse_qs(path.query).get("limit", ["0"])[0]) > owner.maximum_search_limit
                ):
                    status, payload, headers, delay = (
                        400, {"error": {"message": "Search limit exceeds development-mode maximum"}}, {}, 0
                    )
                else:
                    status, payload, headers, delay = (
                        owner.responses.pop(0) if owner.responses else (200, {}, {}, 0)
                    )
                time.sleep(delay)
                content = json.dumps(payload).encode()
                try:
                    self.send_response(status)
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Content-Length", str(len(content)))
                    for name, value in headers.items():
                        self.send_header(name, value)
                    self.end_headers()
                    self.wfile.write(content)
                except (BrokenPipeError, ConnectionResetError):
                    pass

            do_GET = respond
            do_POST = respond
            do_PUT = respond

            def log_message(self, *args):
                pass

        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.server.daemon_threads = True
        self.thread = threading.Thread(
            target=self.server.serve_forever, kwargs={"poll_interval": 0.01}, daemon=True
        )
        self.thread.start()
        self.addCleanup(self.stop_server)
        self.url = f"http://127.0.0.1:{self.server.server_port}"
        self.cache = self.root / "noctalia-spotify"
        self.covers = self.cache / "covers"
        self.covers.mkdir(parents=True)
        for name, value in (
            ("SPOTIFY_API", self.url),
            ("SPOTIFY_TOKEN_URL", self.url + "/token"),
            ("TOKEN_PATH", self.token_path),
            ("PLAYER_CONFIG_PATH", self.config_path),
            ("COVER_CACHE", self.covers),
            ("RATE_LIMIT_PATH", self.cache / "rate-limit.json"),
        ):
            self.stack.enter_context(patch.object(backend, name, value, create=True))

    def stop_server(self):
        self.server.shutdown()
        self.server.server_close()
        self.thread.join()

    def write_token(self, expiry):
        self.token_path.write_text(json.dumps({
            "access_token": "fixture-access",
            "refresh_token": "fixture-refresh",
            "expires_at": expiry.isoformat(),
        }))

    def limited_response(self, retry_after="60"):
        headers = {} if retry_after is None else {"Retry-After": retry_after}
        return 429, {"error": {"message": "API rate limit exceeded"}}, headers, 0

    def test_rate_limit_blocks_a_separate_helper_before_authentication(self):
        self.responses.append(self.limited_response("86400"))
        started = time.time()
        with self.assertRaises(backend.SpotifyApiError) as failure:
            backend.api_request("GET", "/search")
        self.assertEqual(failure.exception.status, 429)
        self.assertGreaterEqual(backend.rate_limit_deadline(), started + 86400)
        # An expired token must not cause another request during the cooldown.
        self.write_token(datetime.now(timezone.utc) - timedelta(hours=1))
        code = '''import json, sys
from pathlib import Path
import spotify_backend as backend
backend.SPOTIFY_API = sys.argv[1]
backend.SPOTIFY_TOKEN_URL = sys.argv[1] + '/token'
backend.TOKEN_PATH = Path(sys.argv[2])
try:
    backend.api_request('GET', '/search')
except backend.SpotifyApiError as error:
    print(json.dumps({'status': error.status}))
else:
    print(json.dumps({'status': 200}))
'''
        result = subprocess.run(
            [sys.executable, "-c", code, self.url, str(self.token_path)],
            cwd=Path(backend.__file__).parent,
            env={**os.environ, "XDG_CACHE_HOME": str(self.root)},
            capture_output=True, text=True, check=True, timeout=5,
        )
        self.assertEqual(json.loads(result.stdout)["status"], 429)
        self.assertEqual([path for _, path, _ in self.calls], ["/search"])

    def test_expired_cooldown_allows_a_new_request(self):
        self.responses.extend([self.limited_response(), (200, {"tracks": {"items": []}}, {}, 0)])
        with self.assertRaises(backend.SpotifyApiError):
            backend.api_request("GET", "/search")
        backend.RATE_LIMIT_PATH.write_text(json.dumps({"retry_at": time.time() - 1}))
        self.assertEqual(backend.search("anything"), [])
        self.assertEqual(len(self.calls), 2)

    def test_bad_retry_after_still_blocks_immediate_requests(self):
        for header in (None, "invalid", "-5", "0"):
            with self.subTest(header=header):
                backend.RATE_LIMIT_PATH.unlink(missing_ok=True)
                count = len(self.calls)
                self.responses.append(self.limited_response(header))
                for _ in range(2):
                    with self.assertRaises(backend.SpotifyApiError) as failure:
                        backend.api_request("GET", "/search")
                    self.assertEqual(failure.exception.status, 429)
                retry_at = backend.rate_limit_deadline()
                self.assertTrue(math.isfinite(retry_at))
                self.assertGreater(retry_at, time.time())
                self.assertEqual(len(self.calls), count + 1)

    def test_overlapping_helpers_cannot_shorten_a_cooldown(self):
        deadlines = [time.time() + 3600, time.time() + 5]
        code = "import sys, spotify_backend as b; b.rate_limit_deadline(float(sys.argv[1]))"
        processes = [subprocess.Popen(
            [sys.executable, "-c", code, str(deadline)],
            cwd=Path(backend.__file__).parent,
            env={**os.environ, "XDG_CACHE_HOME": str(self.root)},
        ) for deadline in deadlines]
        for process in processes:
            self.assertEqual(process.wait(timeout=5), 0)
        self.assertEqual(backend.rate_limit_deadline(), max(deadlines))
        with self.assertRaises(backend.SpotifyApiError) as failure:
            backend.api_request("GET", "/search")
        self.assertEqual(failure.exception.status, 429)
        self.assertEqual(self.calls, [])

    def test_token_endpoint_rate_limit_also_blocks_followup_requests(self):
        self.write_token(datetime.now(timezone.utc) - timedelta(hours=1))
        self.responses.append(self.limited_response())
        for _ in range(2):
            with self.assertRaises(backend.SpotifyApiError) as failure:
                backend.api_request("GET", "/search")
            self.assertEqual(failure.exception.status, 429)
        self.assertEqual([(method, path) for method, path, _ in self.calls], [("POST", "/token")])

    def test_search_works_with_development_mode_result_limit(self):
        self.maximum_search_limit = 10
        self.responses.append((200, {"tracks": {"items": [{
            "id": "track1", "name": "One track", "artists": [{"name": "Artist"}],
            "album": {"id": "album1", "name": "Album", "images": []},
        }]}}, {}, 0))
        self.assertEqual(backend.search("one track"), [
            {"id": "track:track1", "title": "One track", "subtitle": "Artist — Album"},
        ])

    def test_default_track_search_preserves_filters_and_deduplicates_by_album(self):
        query = "artist:Beyoncé track:Love's"
        album = {"id": "album1", "name": "First album", "images": [None]}
        self.responses.append((200, {"tracks": {"items": [
            None,
            {"id": "invalid!", "name": "Invalid", "album": album},
            {"id": "track1", "name": "First", "artists": [{"name": "Beyoncé"}], "album": album},
            {"id": "track2", "name": "Duplicate album", "album": album},
            {"id": "track3", "name": "Second", "artists": None, "album": {"id": "album2"}},
        ]}}, {}, 0))
        self.assertEqual(backend.search(query), [
            {"id": "track:track1", "title": "First", "subtitle": "Beyoncé — First album"},
            {"id": "track:track3", "title": "Second", "subtitle": ""},
        ])
        self.assert_search_request(query, "track")

    def assert_search_request(self, query, kind):
        self.assertEqual(len(self.calls), 1)
        method, target, body = self.calls[0]
        url = urlsplit(target)
        self.assertEqual((method, url.path, body), ("GET", "/search", b""))
        self.assertEqual(parse_qs(url.query), {"q": [query], "type": [kind], "limit": ["10"]})

    def test_album_search_uses_artists_and_returned_cover(self):
        cover = "https://images.example.test/album"
        self.responses.append((200, {"albums": {"items": [
            {"id": "album1", "name": "First", "artists": [None, {"name": "Artist"}, {"name": "Guest"}],
             "images": [None, {}, {"url": cover}]},
            {"id": "album2", "name": "Second", "artists": "invalid", "images": None},
            {"id": "album3", "name": None},
        ], "next": self.url + "/search?offset=10"}}, {}, 0))
        with patch.object(backend, "cache_cover", return_value="/cache/album1.webp") as cache:
            self.assertEqual(backend.search("discovery", "album"), [
                {"id": "album:album1", "title": "First", "subtitle": "Artist, Guest", "icon": "/cache/album1.webp"},
                {"id": "album:album2", "title": "Second", "subtitle": ""},
            ])
        cache.assert_called_once_with("album", "album1", cover)
        self.assert_search_request("discovery", "album")

    def test_playlist_search_keeps_entries_without_owner_or_artwork(self):
        cover = "https://images.example.test/playlist"
        self.responses.append((200, {"playlists": {"items": [
            None, "invalid", {"name": "No identifier"}, {"id": "play-list", "name": "Bad identifier"},
            {"id": "playlist1", "name": "First", "owner": {"display_name": "Curator"},
             "images": [{"url": cover}]},
            {"id": "playlist2", "name": "Second", "owner": None, "images": None},
            {"id": "playlist3", "name": "Third", "owner": {"display_name": None}, "images": []},
        ]}}, {}, 0))
        with patch.object(backend, "cache_cover", return_value=None) as cache:
            self.assertEqual(backend.search("synthwave", "playlist"), [
                {"id": "playlist:playlist1", "title": "First", "subtitle": "Curator"},
                {"id": "playlist:playlist2", "title": "Second", "subtitle": ""},
                {"id": "playlist:playlist3", "title": "Third", "subtitle": ""},
            ])
        cache.assert_called_once_with("playlist", "playlist1", cover)
        self.assert_search_request("synthwave", "playlist")

    def test_empty_or_null_result_pages(self):
        for kind, response in (
            ("track", {}),
            ("album", {"albums": {"items": []}}),
            ("playlist", {"playlists": {"items": [None, None]}}),
            ("playlist", {"playlists": {"items": None}}),
            ("playlist", {"playlists": None}),
        ):
            with self.subTest(kind=kind, response=response):
                self.responses.append((200, response, {}, 0))
                self.assertEqual(backend.search("no match", kind), [])

    def test_invalid_search_response_is_not_an_empty_result(self):
        self.responses.append((200, {"playlists": {"items": "invalid"}}, {}, 0))
        with self.assertRaisesRegex(backend.SpotifyApiError, "invalid search response"):
            backend.search("synthwave", "playlist")

    def test_collection_search_honors_rate_limit_across_modes(self):
        self.responses.append(self.limited_response())
        for kind in ("album", "playlist", "track"):
            with self.subTest(kind=kind), self.assertRaises(backend.SpotifyApiError) as failure:
                backend.search("anything", kind)
            self.assertEqual(failure.exception.status, 429)
        self.assert_search_request("anything", "album")

    def test_playlist_access_error_is_not_an_empty_result(self):
        self.responses.append((403, {"error": {"message": "Playlist search is not available for this app"}}, {}, 0))
        with self.assertRaisesRegex(backend.SpotifyApiError, "not available for this app") as failure:
            backend.search("synthwave", "playlist")
        self.assertEqual(failure.exception.status, 403)

    def test_invalid_search_and_playback_arguments_do_not_discover_devices_or_use_network(self):
        with patch.object(backend, "ensure_playback_device") as discover:
            for kind, item_id in (("artist", "id1"), ("track", ""), ("album", "álbum"), ("playlist", "bad:id")):
                with self.subTest(kind=kind, item_id=item_id), self.assertRaises(backend.SpotifyApiError) as failure:
                    backend.play(kind, item_id)
                self.assertEqual(failure.exception.status, 400)
            discover.assert_not_called()
        for query, kind in (("anything", "artist"), ("  ", "album")):
            with self.subTest(query=query, kind=kind), self.assertRaises(backend.SpotifyApiError) as failure:
                backend.search(query, kind)
            self.assertEqual(failure.exception.status, 400)
        self.assertEqual(self.calls, [])

    def test_playback_targets_the_active_device_with_the_correct_payload(self):
        for kind, payload in (
            ("track", {"uris": ["spotify:track:abc123"]}),
            ("album", {"context_uri": "spotify:album:abc123"}),
            ("playlist", {"context_uri": "spotify:playlist:abc123"}),
        ):
            with self.subTest(kind=kind):
                self.calls.clear()
                self.responses.extend([
                    (200, {"devices": [
                        {"id": "computer", "type": "Computer"},
                        {"id": "active-device", "type": "Speaker", "is_active": True},
                    ]}, {}, 0),
                    (204, None, {}, 0),
                ])
                backend.play(kind, "abc123")
                self.assertEqual(len(self.calls), 2)
                self.assertEqual(self.calls[0], ("GET", "/me/player/devices", b""))
                method, target, body = self.calls[1]
                self.assertEqual((method, target), ("PUT", "/me/player/play?device_id=active-device"))
                self.assertEqual(json.loads(body), payload)

    def test_cli_accepts_type_before_the_search_term_or_playback_id(self):
        self.responses.extend([
            (200, {"albums": {"items": [{"id": "album1", "name": "Example"}]}}, {}, 0),
            (200, {"devices": [{"id": "speaker", "is_active": True}]}, {}, 0),
            (204, None, {}, 0),
        ])
        stdout = io.StringIO()
        with redirect_stdout(stdout):
            self.assertEqual(backend.main(["search", "album", "L'été"]), 0)
        self.assertEqual(json.loads(stdout.getvalue()), [
            {"id": "album:album1", "title": "Example", "subtitle": ""},
        ])
        self.assert_search_request("L'été", "album")
        self.assertEqual(backend.main(["play", "album", "album1"]), 0)
        self.assertEqual(json.loads(self.calls[-1][2]), {"context_uri": "spotify:album:album1"})

    def test_cover_cache_separates_types_and_expires_playlist_artwork(self):
        url = "https://images.example.test/shared"
        with patch.object(backend, "urlopen", side_effect=lambda *args, **kwargs: io.BytesIO(b"cover")) as download:
            album_path = Path(backend.cache_cover("album", "abc123", url))
            playlist_path = Path(backend.cache_cover("playlist", "abc123", url))
            self.assertNotEqual(album_path, playlist_path)
            last_download = playlist_path.stat().st_mtime
            self.assertEqual(backend.cache_cover("playlist", "abc123", url), str(playlist_path))
            self.assertEqual(playlist_path.stat().st_mtime, last_download)
            self.assertEqual(download.call_count, 2)
            expired = time.time() - backend.PLAYLIST_COVER_MAX_AGE_SECONDS - 60
            os.utime(album_path, (expired, expired))
            os.utime(playlist_path, (expired, expired))
            self.assertEqual(backend.cache_cover("playlist", "abc123", url), str(playlist_path))
            self.assertEqual(download.call_count, 3)
        os.utime(playlist_path, (expired, expired))
        backend.prune_cover_cache()
        self.assertFalse(playlist_path.exists())
        self.assertTrue(album_path.exists())

    def test_cover_http_failure_does_not_discard_playlist_metadata(self):
        self.responses.append((200, {"playlists": {"items": [
            {"id": "playlist1", "name": "First", "images": [{"url": "https://images.example.test/bad cover"}]},
        ]}}, {}, 0))
        open_url = backend.urlopen

        def urlopen(request, **options):
            if request.full_url.startswith("https://"):
                raise InvalidURL("Invalid cover URL")
            return open_url(request, **options)

        with patch.object(backend, "urlopen", side_effect=urlopen):
            self.assertEqual(backend.search("anything", "playlist"), [
                {"id": "playlist:playlist1", "title": "First", "subtitle": ""},
            ])

    def test_expired_token_uses_the_configured_application(self):
        self.authorized_client_id = "personal-application"
        self.config_path.write_text('client_id = "personal-application"\n')
        self.write_token(datetime.now(timezone.utc) - timedelta(hours=1))
        self.responses.extend([
            (200, {"access_token": "renewed-access", "expires_in": 3600}, {}, 0),
            (200, {"tracks": {"items": [{
                "id": "track1", "name": "One track", "artists": [{"name": "Artist"}],
                "album": {"id": "album1", "name": "Album", "images": []},
            }]}}, {}, 0),
        ])
        self.assertEqual(backend.search("one track"), [
            {"id": "track:track1", "title": "One track", "subtitle": "Artist — Album"},
        ])
        saved_token = json.loads(self.token_path.read_text())
        self.assertEqual(saved_token["access_token"], "renewed-access")
        self.assertEqual(saved_token["refresh_token"], "fixture-refresh")

    def test_missing_application_configuration_does_not_send_refresh_credentials(self):
        self.config_path.unlink()
        self.write_token(datetime.now(timezone.utc) - timedelta(hours=1))
        with self.assertRaises(backend.SpotifyApiError) as failure:
            backend.search("one track")
        self.assertEqual(failure.exception.status, 401)
        self.assertEqual(self.calls, [])

    def test_disappearing_cache_entry_does_not_discard_search_results(self):
        self.responses.append((200, {"tracks": {"items": [{
            "id": "track1", "name": "One track", "artists": [{"name": "Artist"}],
            "album": {"id": "album1", "name": "Album", "images": []},
        }]}}, {}, 0))
        vanished = Mock(spec=Path)
        vanished.is_file.return_value = True
        vanished.stat.side_effect = FileNotFoundError("concurrent cache deletion")
        original_iterdir = Path.iterdir
        covers = self.covers
        def snapshot(path):
            return iter([vanished]) if path == covers else original_iterdir(path)
        with patch.object(Path, "iterdir", snapshot):
            results = backend.search("one track")
        self.assertEqual(results, [{"id": "track:track1", "title": "One track", "subtitle": "Artist — Album"}])

    def test_cache_expiration_and_size_limit_preserve_newest_artwork(self):
        old, older, newest = [self.covers / name for name in ("expired.webp", "older.webp", "newest.webp")]
        for path in (old, older, newest):
            path.write_bytes(b"cover")
        now = time.time()
        os.utime(old, (now - backend.COVER_MAX_AGE_SECONDS - 1,) * 2)
        os.utime(older, (now - 10,) * 2)
        with patch.object(backend, "COVER_LIMIT_BYTES", 5):
            backend.prune_cover_cache()
        self.assertFalse(old.exists())
        self.assertFalse(older.exists())
        self.assertEqual(newest.read_bytes(), b"cover")

    def test_late_device_is_not_played_after_discovery_deadline(self):
        self.responses.append((200, {"devices": [{"id": "late-device", "is_active": True}]}, {}, 0.2))
        with patch.object(backend, "DEVICE_WAIT_SECONDS", 0.05, create=True):
            with self.assertRaises(backend.SpotifyApiError) as failure:
                backend.play("track", "track1")
        self.assertEqual(failure.exception.status, 404)
        self.assertEqual([(method, path) for method, path, _ in self.calls], [("GET", "/me/player/devices")])

    def test_token_refresh_uses_the_same_discovery_deadline(self):
        self.write_token(datetime.now(timezone.utc) - timedelta(hours=1))
        self.responses.append((200, {"access_token": "refreshed", "expires_in": 3600}, {}, 0.2))
        with patch.object(backend, "DEVICE_WAIT_SECONDS", 0.05, create=True):
            with self.assertRaises(backend.SpotifyApiError) as failure:
                backend.play("track", "track1")
        self.assertEqual(failure.exception.status, 404)
        self.assertEqual([(method, path) for method, path, _ in self.calls], [("POST", "/token")])


if __name__ == "__main__":
    unittest.main()
