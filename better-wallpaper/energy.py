"""Generate display-sized, rate-limited copies without editing original media."""
import fcntl
import hashlib
import json
import os
from fractions import Fraction
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time


def probe(path):
    result = subprocess.check_output([
        "ffprobe", "-v", "error", "-select_streams", "v:0",
        "-show_entries", "stream=width,height,avg_frame_rate,color_transfer,pix_fmt:format=duration",
        "-of", "json", str(path)], timeout=10)
    data = json.loads(result)
    return data["streams"][0], float(data["format"].get("duration", 0))


def plan(stream, width, height, fps):
    w, h = stream["width"], stream["height"]
    if stream.get("color_transfer") in ("smpte2084", "arib-std-b67") or stream.get("pix_fmt","").startswith("yuva"):
        return None
    rate = Fraction(stream["avg_frame_rate"])
    scale = min(1, max(width / w, height / h)) if width and height else 1
    filters = []
    if fps and rate > fps:
        filters.append(f"fps={fps}")
    if scale < 1:
        filters.append(f"scale={max(2, round(w * scale / 2)*2)}:{max(2, round(h * scale / 2)*2)}:flags=bilinear")
    if not filters:
        return None
    return ",".join(filters + ["pad=ceil(iw/2)*2:ceil(ih/2)*2"])


def trim(root, budget):
    files = sorted(root.glob("eco-*.mp4"), key=lambda f: f.stat().st_mtime_ns)
    total = sum(f.stat().st_size for f in files)
    for file in files:
        if total <= budget:
            break
        total -= file.stat().st_size
        file.unlink()


def selected(job, path):
    if not job:
        return True
    try:
        request = json.loads(Path(job).read_text())
        return request.get("original") == str(path) and request.get("eco") and not request.get("paused")
    except (OSError, ValueError):
        return False


def encode(cmd, job, path, output, limit):
    with subprocess.Popen(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL) as child:
        try:
            while child.poll() is None:
                if not selected(job, path) or (output.exists() and output.stat().st_size > limit):
                    return False
                time.sleep(.25)
            return child.returncode == 0
        finally:
            if child.poll() is None:
                child.kill()


def prepare(root, path, width, height, fps, limit, job=""):
    stat = path.stat()
    key = json.dumps([str(path), stat.st_size, stat.st_mtime_ns, width, height, fps, 1])
    dest = root / ("eco-" + hashlib.sha256(key.encode()).hexdigest() + ".mp4")
    if dest.exists() and dest.stat().st_size <= limit:
        dest.touch()
        trim(root, limit)
        return dest
    if path.suffix.lower() == ".gif" or not selected(job, path):
        return path
    stream, duration = probe(path)
    vf = plan(stream, width, height, fps)
    if not vf or not duration or shutil.disk_usage(root).free < 256 * 1024**2:
        return path
    limit = min(limit, shutil.disk_usage(root).free - 128 * 1024**2)
    base = ["ffmpeg", "-nostdin", "-loglevel", "error", "-y", "-threads", "2", "-filter_threads", "1"]
    devices = sorted(Path("/dev/dri").glob("renderD*"))
    with tempfile.TemporaryDirectory(dir=root) as tmp:
        out = Path(tmp) / "encode.mp4"
        for device in [*devices, None]:
            if not selected(job, path):
                break
            hw = ["-vaapi_device", str(device)] if device else []
            codec = (["-vf", vf + ",format=nv12,hwupload", "-c:v", "h264_vaapi", "-qp", "21"]
                     if device else ["-vf", vf + ",format=yuv420p", "-c:v", "libx264", "-threads", "2",
                                     "-preset", "veryfast", "-crf", "20"])
            cmd = base + hw + ["-i", str(path), "-map", "0:v:0", "-map", "0:a:0?", "-c:a", "aac"] + codec + [str(out)]
            if encode(cmd, job, path, out, limit) and out.stat().st_size <= limit:
                _, length = probe(out)
                if abs(duration - length) <= max(.3, duration * .01):
                    trim(root, limit - out.stat().st_size)
                    out.replace(dest)
                    return dest
    return path


def main():
    action, folder, *args = sys.argv[1:]
    root = Path(folder) / "energy"
    root.mkdir(parents=True, exist_ok=True)
    os.nice(12)
    with (root / ".lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if action == "clear":
            trim(root, 0)
        elif action == "prepare":
            path, width, height, fps, mib, *job = args
            print(prepare(root, Path(path), int(width), int(height), int(fps), int(mib)*1024**2, *job))


if __name__ == "__main__":
    main()
