#!/usr/bin/env python3
"""Open-source HTTPS internet speed measurement helper for archguima/speedtest.

Measures unloaded latency, jitter, live download throughput, and live upload
throughput against Cloudflare's public speed measurement endpoints over TLS,
streaming newline-delimited JSON events to stdout.
"""

from __future__ import annotations

import http.client
import json
import os
import signal
import ssl
import statistics
import sys
import threading
import time

HOST = "speed.cloudflare.com"
PORT = 443
CONNECT_TIMEOUT = 8.0
PING_SAMPLES = 10
DOWNLOAD_DURATION = 6.2
UPLOAD_DURATION = 6.0
WARMUP_SECONDS = 0.6
REPORT_INTERVAL = 0.2
WORKERS = 6
DOWN_BYTES_PER_REQ = 25_000_000
CHUNK_SIZE = 65_536
MIN_UP_BYTES = 131_072
MAX_UP_BYTES = 2_097_152

COMMON_HEADERS = {
    "User-Agent": "noctalia-speedtest/1.1.1",
    "Origin": "https://speed.cloudflare.com",
    "Referer": "https://speed.cloudflare.com/",
}

stop_event = threading.Event()
emit_lock = threading.Lock()


def emit(payload: dict) -> None:
    with emit_lock:
        try:
            sys.stdout.write(json.dumps(payload, separators=(",", ":")) + "\n")
            sys.stdout.flush()
        except BrokenPipeError:
            stop_event.set()


def handle_signal(_signum: int, _frame: object) -> None:
    stop_event.set()


def watch_parent(parent_pid: int) -> None:
    while not stop_event.wait(0.5):
        if os.getppid() != parent_pid:
            stop_event.set()
            return


def make_ssl_context() -> ssl.SSLContext:
    ctx = ssl.create_default_context()
    ctx.minimum_version = ssl.TLSVersion.TLSv1_2
    return ctx


def open_connection(ctx: ssl.SSLContext, timeout: float = CONNECT_TIMEOUT) -> http.client.HTTPSConnection:
    conn = http.client.HTTPSConnection(HOST, PORT, timeout=timeout, context=ctx)
    conn.connect()
    return conn


def clean_str(val: object, max_len: int = 64) -> str:
    if not isinstance(val, str):
        return ""
    cleaned = "".join(ch if ch >= " " and ch != "\x7f" else " " for ch in val)
    cleaned = " ".join(cleaned.replace("<", "").replace(">", "").split())
    return cleaned[:max_len]


def fetch_metadata(ctx: ssl.SSLContext) -> tuple[str, str, str]:
    conn: http.client.HTTPSConnection | None = None
    try:
        conn = open_connection(ctx, timeout=5.0)
        conn.request("GET", "/meta", headers=COMMON_HEADERS)
        resp = conn.getresponse()
        raw = resp.read(16_384)
        if resp.status != 200:
            return ("Cloudflare", "", "")
        data = json.loads(raw.decode("utf-8", errors="replace"))
        if not isinstance(data, dict):
            return ("Cloudflare", "", "")
        colo = data.get("colo") if isinstance(data.get("colo"), dict) else {}
        iata = clean_str(colo.get("iata"), 12)
        colo_city = clean_str(colo.get("city"), 32)
        isp = clean_str(data.get("asOrganization"), 40)
        if isp == "V tal":
            isp = "V.tal"
        server_name = f"Cloudflare {iata}".strip() if iata else "Cloudflare"
        return (server_name, colo_city, isp)
    except Exception:
        return ("Cloudflare", "", "")
    finally:
        if conn is not None:
            try:
                conn.close()
            except Exception:
                pass


def compute_latency_and_jitter(samples: list[float]) -> tuple[float, float]:
    if not samples:
        return (0.0, 0.0)
    med = statistics.median(samples)
    # Filter isolated worker/scheduling stalls (> 2.5x median + 15 ms)
    filtered = [s for s in samples if s <= med * 2.5 + 15.0]
    if len(filtered) < 2:
        filtered = samples
    latency = min(filtered) if len(filtered) <= 2 else statistics.median(filtered)
    if len(filtered) >= 2:
        diffs = [abs(filtered[j] - filtered[j - 1]) for j in range(1, len(filtered))]
        jitter = statistics.median(diffs) if len(diffs) >= 3 else (sum(diffs) / len(diffs))
    else:
        jitter = 0.0
    return (round(latency, 3), round(jitter, 3))


def measure_ping(ctx: ssl.SSLContext) -> tuple[float, float]:
    conn = open_connection(ctx, timeout=6.0)
    samples: list[float] = []
    try:
        # Warm-up request on static edge endpoint (avoids JS Worker cold start)
        conn.request("GET", "/cdn-cgi/trace", headers=COMMON_HEADERS)
        warm = conn.getresponse()
        warm.read(2048)

        for i in range(PING_SAMPLES):
            if stop_event.is_set():
                break
            t0 = time.perf_counter()
            conn.request("GET", "/cdn-cgi/trace", headers=COMMON_HEADERS)
            resp = conn.getresponse()
            resp.read(2048)
            elapsed_ms = (time.perf_counter() - t0) * 1000.0
            rtt_ms = max(0.2, elapsed_ms)
            samples.append(rtt_ms)

            latency, jitter = compute_latency_and_jitter(samples)

            emit({
                "type": "ping",
                "ping": {
                    "latency": latency,
                    "jitter": jitter,
                    "progress": round((i + 1) / PING_SAMPLES, 3),
                },
            })
            stop_event.wait(0.04)
    finally:
        try:
            conn.close()
        except Exception:
            pass

    if not samples:
        raise RuntimeError("Ping measurement failed")

    return compute_latency_and_jitter(samples)


class ByteCounter:
    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._total = 0
        self._errors = 0

    def add(self, n: int) -> None:
        with self._lock:
            self._total += n

    def add_error(self) -> None:
        with self._lock:
            self._errors += 1

    def snapshot(self) -> tuple[int, int]:
        with self._lock:
            return (self._total, self._errors)


def download_worker(ctx: ssl.SSLContext, deadline: float, phase_stop: threading.Event, counter: ByteCounter) -> None:
    buf = bytearray(CHUNK_SIZE)
    view = memoryview(buf)
    conn: http.client.HTTPSConnection | None = None
    try:
        conn = open_connection(ctx, timeout=CONNECT_TIMEOUT)
        while not stop_event.is_set() and not phase_stop.is_set() and time.monotonic() < deadline:
            path = f"/__down?bytes={DOWN_BYTES_PER_REQ}&r={time.monotonic_ns()}"
            conn.request("GET", path, headers=COMMON_HEADERS)
            resp = conn.getresponse()
            if resp.status != 200:
                resp.read(4096)
                counter.add_error()
                break
            while not stop_event.is_set() and not phase_stop.is_set() and time.monotonic() < deadline:
                n = resp.readinto(view)
                if not n:
                    break
                counter.add(n)
            if time.monotonic() >= deadline or phase_stop.is_set() or stop_event.is_set():
                break
    except Exception:
        counter.add_error()
    finally:
        if conn is not None:
            try:
                conn.close()
            except Exception:
                pass


def upload_worker(ctx: ssl.SSLContext, deadline: float, phase_stop: threading.Event, counter: ByteCounter, payload: memoryview) -> None:
    conn: http.client.HTTPSConnection | None = None
    req_size = MIN_UP_BYTES
    try:
        conn = open_connection(ctx, timeout=CONNECT_TIMEOUT)
        while not stop_event.is_set() and not phase_stop.is_set() and time.monotonic() < deadline:
            t_req = time.monotonic()
            conn.putrequest("POST", "/__up")
            for k, v in COMMON_HEADERS.items():
                conn.putheader(k, v)
            conn.putheader("Content-Type", "application/octet-stream")
            conn.putheader("Content-Length", str(req_size))
            conn.putheader("Connection", "keep-alive")
            conn.endheaders()

            sock = conn.sock
            if sock is None:
                break

            sent_in_req = 0
            aborted = False
            while sent_in_req < req_size:
                if stop_event.is_set() or phase_stop.is_set() or time.monotonic() >= deadline:
                    aborted = True
                    break
                step = min(CHUNK_SIZE, req_size - sent_in_req)
                sock.sendall(payload[sent_in_req : sent_in_req + step])
                sent_in_req += step

            if aborted:
                break

            resp = conn.getresponse()
            resp.read(4096)
            if resp.status != 200:
                counter.add_error()
                break

            # Count bytes once acknowledged by server 200 OK to prevent kernel SO_SNDBUF inflation
            counter.add(req_size)
            dt = time.monotonic() - t_req
            if dt < 0.22 and req_size < MAX_UP_BYTES:
                req_size = min(MAX_UP_BYTES, req_size * 2)
    except Exception:
        counter.add_error()
    finally:
        if conn is not None:
            try:
                conn.close()
            except Exception:
                pass


def run_transfer_phase(
    phase_name: str,
    duration: float,
    ctx: ssl.SSLContext,
    payload: memoryview | None = None,
) -> float:
    counter = ByteCounter()
    phase_stop = threading.Event()
    start = time.monotonic()
    deadline = start + duration

    threads: list[threading.Thread] = []
    for _ in range(WORKERS):
        if phase_name == "download":
            t = threading.Thread(target=download_worker, args=(ctx, deadline, phase_stop, counter), daemon=True)
        else:
            assert payload is not None
            t = threading.Thread(target=upload_worker, args=(ctx, deadline, phase_stop, counter, payload), daemon=True)
        t.start()
        threads.append(t)

    history: list[tuple[float, int]] = [(start, 0)]
    warmup_mark: tuple[float, int] | None = None
    last_bw = 0.0

    while not stop_event.is_set():
        now = time.monotonic()
        if now >= deadline:
            break
        stop_event.wait(min(REPORT_INTERVAL, max(0.01, deadline - now)))
        now = time.monotonic()
        total_bytes, errors = counter.snapshot()
        if total_bytes == 0 and errors >= WORKERS:
            phase_stop.set()
            raise RuntimeError(f"{phase_name.capitalize()} connection failed")

        history.append((now, total_bytes))
        if warmup_mark is None and (now - start) >= WARMUP_SECONDS:
            warmup_mark = (now, total_bytes)

        # Sliding window (~1.4s) for responsive yet smooth live gauge readings
        win_idx = max(0, len(history) - 8)
        t_prev, b_prev = history[win_idx]
        dt = max(0.001, now - t_prev)
        bw = max(0.0, (total_bytes - b_prev) / dt)
        if bw > 0:
            last_bw = bw

        progress = min(1.0, max(0.0, (now - start) / duration))
        emit({
            "type": phase_name,
            phase_name: {
                "bandwidth": round(bw, 2),
                "bytes": total_bytes,
                "progress": round(progress, 3),
            },
        })

    phase_stop.set()
    for t in threads:
        t.join(timeout=1.0)

    end_time = time.monotonic()
    final_bytes, _ = counter.snapshot()
    if final_bytes <= 0:
        raise RuntimeError(f"No data transferred during {phase_name}")

    if warmup_mark is not None and final_bytes > warmup_mark[1] and (end_time - warmup_mark[0]) >= 0.8:
        steady_bw = (final_bytes - warmup_mark[1]) / (end_time - warmup_mark[0])
    else:
        steady_bw = final_bytes / max(0.001, end_time - start)

    return round(max(steady_bw, last_bw * 0.85 if steady_bw == 0 else steady_bw), 2)


def main() -> int:
    signal.signal(signal.SIGTERM, handle_signal)
    signal.signal(signal.SIGINT, handle_signal)

    parent_env = os.environ.get("NOCTALIA_SPEEDTEST_PARENT_PID", "")
    parent_pid = int(parent_env) if parent_env.isdigit() else os.getppid()
    if parent_pid > 1:
        watcher = threading.Thread(target=watch_parent, args=(parent_pid,), daemon=True)
        watcher.start()

    ctx = make_ssl_context()

    try:
        server_name, server_loc, isp = fetch_metadata(ctx)
        if stop_event.is_set():
            return 0

        emit({
            "type": "testStart",
            "server": {"name": server_name, "location": server_loc},
            "isp": isp,
        })

        latency_ms, jitter_ms = measure_ping(ctx)
        if stop_event.is_set():
            return 0

        down_bw = run_transfer_phase("download", DOWNLOAD_DURATION, ctx)
        if stop_event.is_set():
            return 0

        upload_buf = bytearray(MAX_UP_BYTES)
        upload_view = memoryview(upload_buf)
        up_bw = run_transfer_phase("upload", UPLOAD_DURATION, ctx, payload=upload_view)
        if stop_event.is_set():
            return 0

        emit({
            "type": "result",
            "ping": {"latency": latency_ms, "jitter": jitter_ms},
            "download": {"bandwidth": down_bw},
            "upload": {"bandwidth": up_bw},
        })
        return 0
    except Exception as exc:
        if not stop_event.is_set():
            msg = clean_str(str(exc), 120) or "Network measurement failed"
            emit({"type": "log", "level": "error", "message": msg})
            return 1
        return 0


if __name__ == "__main__":
    sys.exit(main())
