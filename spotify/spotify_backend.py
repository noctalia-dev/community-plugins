#!/usr/bin/env python3
"""Spotify Web API backend for the Noctalia artwork launcher plugin."""

from __future__ import annotations

import fcntl
import hashlib
import json
import math
import os
import stat
import subprocess
import sys
import tempfile
import time
import tomllib
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, timezone
from http.client import HTTPException
from pathlib import Path
from typing import Any
from urllib.error import HTTPError, URLError
from urllib.parse import urlencode
from urllib.request import Request, urlopen

SPOTIFY_DESKTOP = "com.spotify.Client"
SPOTIFY_API = "https://api.spotify.com/v1"
SPOTIFY_TOKEN_URL = "https://accounts.spotify.com/api/token"
PLAYER_CONFIG_PATH = Path.home() / ".config/spotify-player/app.toml"
TOKEN_PATH = Path.home() / ".cache/spotify-player/user_client_token.json"
COVER_CACHE = Path(os.environ.get("XDG_CACHE_HOME", Path.home() / ".cache")) / "noctalia-spotify" / "covers"
COVER_LIMIT_BYTES = 100 * 1024 * 1024
COVER_MAX_AGE_SECONDS = 30 * 24 * 60 * 60
PLAYLIST_COVER_MAX_AGE_SECONDS = 60 * 60
RATE_LIMIT_PATH = COVER_CACHE.parent / "rate-limit.json"
DEVICE_WAIT_SECONDS = 30.0
SEARCH_LIMIT = 10
SPOTIFY_TYPES = ("track", "album", "playlist")


def rate_limit_deadline(new_deadline: float = 0.0) -> float:
    RATE_LIMIT_PATH.parent.mkdir(parents=True, exist_ok=True)
    with RATE_LIMIT_PATH.with_suffix(".lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        try:
            retry_at = float(json.loads(RATE_LIMIT_PATH.read_text(encoding="utf-8"))["retry_at"])
            if not math.isfinite(retry_at):
                retry_at = 0.0
        except (FileNotFoundError, ValueError, TypeError, KeyError):
            retry_at = 0.0
        if new_deadline > retry_at:
            with tempfile.NamedTemporaryFile(
                mode="w", encoding="utf-8", dir=RATE_LIMIT_PATH.parent, delete=False
            ) as temporary:
                temporary_path = Path(temporary.name)
                json.dump({"retry_at": new_deadline}, temporary)
                temporary.write("\n")
            try:
                temporary_path.replace(RATE_LIMIT_PATH)
            finally:
                temporary_path.unlink(missing_ok=True)
            retry_at = new_deadline
        return retry_at


def check_rate_limit() -> None:
    remaining = math.ceil(rate_limit_deadline() - time.time())
    if remaining > 0:
        raise SpotifyApiError(429, f"Spotify rate limit reached. Try again in {remaining} seconds.")


def rate_limit_error(error: HTTPError) -> SpotifyApiError:
    try:
        seconds = int(error.headers.get("Retry-After", ""))
        if seconds < 0:
            seconds = 30
    except (TypeError, ValueError):
        seconds = 30
    retry_at = rate_limit_deadline(time.time() + max(1, seconds))
    remaining = max(1, math.ceil(retry_at - time.time()))
    return SpotifyApiError(429, f"Spotify rate limit reached. Try again in {remaining} seconds.")


class SpotifyApiError(RuntimeError):
    def __init__(self, status: int, detail: str) -> None:
        super().__init__(detail)
        self.status = status


def notify(summary: str, body: str) -> None:
    subprocess.run(
        ["notify-send", "--app-name=Spotify", summary, body],
        check=False,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )


def display(value: Any) -> str:
    if not isinstance(value, str):
        return ""
    return value.replace("\t", " ").replace("\n", " ").replace("\r", " ").strip()


def valid_spotify_id(value: Any) -> bool:
    return isinstance(value, str) and value.isascii() and value.isalnum()


def validate_type(kind: str) -> None:
    if kind not in SPOTIFY_TYPES:
        raise SpotifyApiError(400, "Invalid Spotify type. Use track, album, or playlist.")


def token_expiring(token: dict[str, Any]) -> bool:
    expires_at = token.get("expires_at")
    if not isinstance(expires_at, str):
        return True
    try:
        expiry = datetime.fromisoformat(expires_at.replace("Z", "+00:00"))
    except ValueError:
        return True
    return expiry <= datetime.now(timezone.utc) + timedelta(seconds=30)


def save_token(token: dict[str, Any]) -> None:
    TOKEN_PATH.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(
        mode="w", encoding="utf-8", dir=TOKEN_PATH.parent, delete=False
    ) as temporary:
        json.dump(token, temporary)
        temporary.write("\n")
        temporary.flush()
        os.fchmod(temporary.fileno(), 0o600)
        temporary_path = Path(temporary.name)
    temporary_path.replace(TOKEN_PATH)


def request_timeout(deadline: float | None, maximum: float) -> float:
    if deadline is None:
        return maximum
    remaining = deadline - time.monotonic()
    if remaining <= 0:
        raise SpotifyApiError(408, "Timed out waiting for a Spotify playback device.")
    return min(maximum, remaining)


def player_client_id() -> str:
    try:
        with PLAYER_CONFIG_PATH.open("rb") as handle:
            config = tomllib.load(handle)
    except (OSError, tomllib.TOMLDecodeError) as error:
        raise SpotifyApiError(
            401, "Could not read Spotify player configuration. Set client_id in ~/.config/spotify-player/app.toml."
        ) from error
    value = config.get("client_id")
    if config.get("client_id_command") is not None or not isinstance(value, str) or not value.strip():
        raise SpotifyApiError(
            401, "Set client_id directly in ~/.config/spotify-player/app.toml, then run spotify_player authenticate."
        )
    return value.strip()


def refresh_token(token: dict[str, Any], *, deadline: float | None = None) -> dict[str, Any]:
    check_rate_limit()
    refresh = token.get("refresh_token")
    if not isinstance(refresh, str) or not refresh:
        raise SpotifyApiError(401, "Spotify authorization expired. Run spotify_player authenticate.")
    data = urlencode(
        {
            "grant_type": "refresh_token",
            "refresh_token": refresh,
            "client_id": player_client_id(),
        }
    ).encode()
    request = Request(SPOTIFY_TOKEN_URL, data=data, method="POST")
    request.add_header("Content-Type", "application/x-www-form-urlencoded")
    try:
        with urlopen(request, timeout=request_timeout(deadline, 15)) as response:
            refreshed = json.load(response)
    except HTTPError as error:
        with error:
            if error.code == 429:
                raise rate_limit_error(error) from error
            raise SpotifyApiError(error.code, "Spotify authorization could not be refreshed.") from error
    except TimeoutError:
        request_timeout(deadline, 15)
        raise
    except URLError as error:
        request_timeout(deadline, 15)
        raise SpotifyApiError(0, f"Could not reach Spotify: {error.reason}") from error

    token.update(refreshed)
    token["refresh_token"] = refreshed.get("refresh_token", refresh)
    token["expires_at"] = (
        datetime.now(timezone.utc) + timedelta(seconds=int(token.get("expires_in", 3600)))
    ).isoformat()
    save_token(token)
    return token


def access_token(*, deadline: float | None = None) -> str:
    try:
        token = json.loads(TOKEN_PATH.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as error:
        raise SpotifyApiError(401, "Spotify is not authorized. Run spotify_player authenticate.") from error
    if token_expiring(token):
        token = refresh_token(token, deadline=deadline)
    access = token.get("access_token")
    if not isinstance(access, str) or not access:
        raise SpotifyApiError(401, "Spotify is not authorized. Run spotify_player authenticate.")
    return access


def api_request(
    method: str,
    path: str,
    *,
    query: dict[str, str] | None = None,
    payload: dict[str, Any] | None = None,
    deadline: float | None = None,
) -> Any:
    check_rate_limit()
    url = SPOTIFY_API + path
    if query:
        url += "?" + urlencode(query)
    data = json.dumps(payload).encode() if payload is not None else None
    request = Request(url, data=data, method=method)
    request.add_header("Authorization", f"Bearer {access_token(deadline=deadline)}")
    if data is not None:
        request.add_header("Content-Type", "application/json")
    try:
        check_rate_limit()
        with urlopen(request, timeout=request_timeout(deadline, 20)) as response:
            result = None if response.status == 204 else json.load(response)
            request_timeout(deadline, 20)
            return result
    except HTTPError as error:
        with error:
            if error.code == 429:
                raise rate_limit_error(error) from error
            detail = "Spotify rejected the request."
            try:
                body = json.load(error)
                detail = body.get("error", {}).get("message", detail)
            except (json.JSONDecodeError, AttributeError):
                pass
            raise SpotifyApiError(error.code, detail) from error
    except TimeoutError:
        request_timeout(deadline, 20)
        raise
    except URLError as error:
        request_timeout(deadline, 20)
        raise SpotifyApiError(0, f"Could not reach Spotify: {error.reason}") from error


def cache_cover(kind: str, item_id: str, image_url: str) -> str | None:
    if not valid_spotify_id(item_id) or not image_url.startswith("https://"):
        return None
    url_key = hashlib.sha256(image_url.encode()).hexdigest()[:16]
    destination = COVER_CACHE / f"{kind}-{item_id}-{url_key}.webp"
    try:
        if kind == "playlist":
            # Playlist image URLs are temporary. Reuse without extending the
            # lifetime of the file on every read.
            if time.time() - destination.stat().st_mtime <= PLAYLIST_COVER_MAX_AGE_SECONDS:
                return str(destination)
        else:
            os.utime(destination, None)
            return str(destination)
    except FileNotFoundError:
        pass
    except OSError:
        return None

    try:
        COVER_CACHE.mkdir(parents=True, exist_ok=True)
        request = Request(image_url, headers={"Accept": "image/webp,image/*"})
        with urlopen(request, timeout=15) as response:
            content = response.read(2 * 1024 * 1024 + 1)
        if not content or len(content) > 2 * 1024 * 1024:
            return None
        with tempfile.NamedTemporaryFile(dir=COVER_CACHE, delete=False) as temporary:
            temporary.write(content)
            temporary_path = Path(temporary.name)
        temporary_path.replace(destination)
        return str(destination)
    except HTTPError as error:
        error.close()
        return None
    except (HTTPException, OSError, ValueError):
        return None


def prune_cover_cache() -> None:
    try:
        paths = list(COVER_CACHE.iterdir())
    except OSError:
        return
    now = time.time()
    sized = []
    for path in paths:
        try:
            metadata = path.stat()
            if not stat.S_ISREG(metadata.st_mode):
                continue
            max_age = (
                PLAYLIST_COVER_MAX_AGE_SECONDS if path.name.startswith("playlist-") else COVER_MAX_AGE_SECONDS
            )
            if now - metadata.st_mtime > max_age:
                path.unlink()
                continue
            sized.append((metadata.st_mtime, metadata.st_size, path))
        except OSError:
            continue
    sized.sort(key=lambda item: item[0])
    total = sum(size for _, size, _ in sized)
    for _, size, path in sized:
        if total <= COVER_LIMIT_BYTES:
            break
        try:
            path.unlink()
            total -= size
        except FileNotFoundError:
            total -= size
        except OSError:
            pass


def artist_names(value: Any) -> str:
    if not isinstance(value, list):
        return ""
    names = (display(artist.get("name")) for artist in value if isinstance(artist, dict))
    return ", ".join(name for name in names if name)


def cover_url(value: Any) -> str | None:
    if isinstance(value, list):
        for image in value:
            url = image.get("url") if isinstance(image, dict) else None
            if isinstance(url, str) and url.startswith("https://"):
                return url
    return None


def search(query: str, kind: str = "track") -> list[dict[str, str]]:
    validate_type(kind)
    if not query.strip():
        raise SpotifyApiError(400, "Enter a Spotify search term.")
    response = api_request(
        "GET",
        "/search",
        query={"q": query, "type": kind, "limit": str(SEARCH_LIMIT)},
    )
    page = response.get(f"{kind}s") if isinstance(response, dict) else response
    if not isinstance(page, dict) and page is not None:
        raise SpotifyApiError(502, "Spotify returned an invalid search response.")
    items = page.get("items") if page is not None else None
    if items is None:
        items = []
    if not isinstance(items, list):
        raise SpotifyApiError(502, "Spotify returned an invalid search response.")

    results: list[dict[str, str]] = []
    selected_albums: set[str] = set()
    covers: list[tuple[dict[str, str], str, str, str]] = []
    for item in items:
        if not isinstance(item, dict):
            continue
        item_id = item.get("id")
        title = display(item.get("name"))
        if not valid_spotify_id(item_id) or not title:
            continue

        art_kind, art_id, art = kind, item_id, item
        if kind == "track":
            album = item.get("album")
            album_id = album.get("id") if isinstance(album, dict) else None
            if not valid_spotify_id(album_id) or album_id in selected_albums:
                continue
            selected_albums.add(album_id)
            art_kind, art_id, art = "album", album_id, album
            subtitle = " — ".join(
                part for part in (artist_names(item.get("artists")), display(album.get("name"))) if part
            )
        elif kind == "album":
            subtitle = artist_names(item.get("artists"))
        else:
            owner = item.get("owner")
            subtitle = display(owner.get("display_name")) if isinstance(owner, dict) else ""

        result = {"id": f"{kind}:{item_id}", "title": title, "subtitle": subtitle}
        results.append(result)
        if image_url := cover_url(art.get("images")):
            covers.append((result, art_kind, art_id, image_url))
        if len(results) == SEARCH_LIMIT:
            break

    if covers:
        with ThreadPoolExecutor(max_workers=4) as executor:
            pending = [
                (result, executor.submit(cache_cover, art_kind, art_id, image_url))
                for result, art_kind, art_id, image_url in covers
            ]
            for result, future in pending:
                if path := future.result():
                    result["icon"] = path
    prune_cover_cache()
    return results


def choose_playback_device(*, deadline: float | None = None) -> str | None:
    devices = api_request("GET", "/me/player/devices", deadline=deadline).get("devices", [])
    valid = [device for device in devices if isinstance(device, dict) and device.get("id")]
    for device in valid:
        if device.get("is_active"):
            return str(device["id"])
    for device in valid:
        if device.get("type") == "Computer":
            return str(device["id"])
    return str(valid[0]["id"]) if valid else None


def spotify_desktop_running() -> bool:
    return subprocess.run(
        ["pgrep", "-x", "spotify"],
        check=False,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    ).returncode == 0


def ensure_playback_device() -> str | None:
    deadline = time.monotonic() + DEVICE_WAIT_SECONDS
    try:
        device = choose_playback_device(deadline=deadline)
        if device:
            return device
        if not spotify_desktop_running():
            subprocess.Popen(
                ["gtk-launch", SPOTIFY_DESKTOP],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                start_new_session=True,
            )
        while True:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                break
            time.sleep(min(1, remaining))
            if time.monotonic() >= deadline:
                break
            device = choose_playback_device(deadline=deadline)
            if device:
                return device
    except SpotifyApiError as error:
        if error.status != 408:
            raise
    return None


def play(kind: str, item_id: str) -> None:
    validate_type(kind)
    if not valid_spotify_id(item_id):
        raise SpotifyApiError(400, f"Invalid Spotify {kind} identifier.")
    device = ensure_playback_device()
    if not device:
        raise SpotifyApiError(404, "No Spotify playback device is available.")
    uri = f"spotify:{kind}:{item_id}"
    api_request(
        "PUT",
        "/me/player/play",
        query={"device_id": device},
        payload={"uris": [uri]} if kind == "track" else {"context_uri": uri},
    )


def main(arguments: list[str]) -> int:
    try:
        if len(arguments) == 3 and arguments[0] == "search":
            print(json.dumps(search(arguments[2], arguments[1]), ensure_ascii=False))
            return 0
        if len(arguments) == 3 and arguments[0] == "play":
            play(arguments[1], arguments[2])
            return 0
    except (SpotifyApiError, OSError, json.JSONDecodeError) as error:
        print(str(error), file=sys.stderr)
        return 1
    print("Usage: spotify_backend.py {search TYPE QUERY|play TYPE ID}", file=sys.stderr)
    return 2


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
