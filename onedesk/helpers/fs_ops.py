#!/usr/bin/env python3
"""Safe filesystem helper for OneDesk (atomic import and Wayland/X11 file clipboard)."""

import argparse
import array
import errno
import json
import os
from pathlib import Path
import secrets
import select
import shutil
import signal
import socket
import stat
import struct
import subprocess
import sys
import tempfile
import time


CHUNK_SIZE = 1024 * 1024
MAX_COLLISIONS = 999
MAX_BASENAME_BYTES = 255
_ACTIVE_TEMP_PATHS: set[str] = set()
_ACTIVE_TEMP_DIRS: set[str] = set()


def _cleanup_temp_paths() -> None:
    """Remove any active hidden staging files and private staging dirs created during interrupted imports."""
    for path in list(_ACTIVE_TEMP_PATHS):
        try:
            os.unlink(path)
        except OSError:
            pass
        _ACTIVE_TEMP_PATHS.discard(path)
    for stage_dir in list(_ACTIVE_TEMP_DIRS):
        try:
            os.rmdir(stage_dir)
        except OSError:
            pass
        _ACTIVE_TEMP_DIRS.discard(stage_dir)


def is_safe_basename(name: str) -> bool:
    """Validate that a filename is a safe single path component."""
    if not name or name in (".", ".."):
        return False
    if "/" in name or "\x00" in name:
        return False
    if any((ord(ch) < 32 and ch != "\n") or ord(ch) == 127 for ch in name):
        return False
    try:
        raw_bytes = os.fsencode(name)
    except UnicodeEncodeError:
        return False
    if len(raw_bytes) > MAX_BASENAME_BYTES:
        return False
    return True


def split_ext(name: str) -> tuple[str, str]:
    """Split filename into (stem, ext), keeping leading-dot dotfiles intact."""
    last_dot = name.rfind(".")
    if last_dot <= 0 or last_dot == len(name) - 1:
        return name, ""
    return name[:last_dot], name[last_dot:]


def utf8_truncate_bytes(text: str, max_bytes: int) -> str:
    """Truncate text to at most max_bytes filesystem bytes without splitting UTF-8 codepoints."""
    if max_bytes <= 0 or not text:
        return ""
    try:
        encoded = os.fsencode(text)
    except UnicodeEncodeError:
        encoded = text.encode("utf-8", errors="replace")
    if len(encoded) <= max_bytes:
        return text
    cut = max_bytes
    while cut > 0 and (encoded[cut] & 0xC0) == 0x80:
        cut -= 1
    return os.fsdecode(encoded[:cut])


def candidate_names(base_name: str):
    """Yield base_name followed by 'stem (1).ext' .. 'stem (999).ext', bounded to 255 filesystem bytes."""
    yield base_name
    stem, ext = split_ext(base_name)
    ext_bytes = len(os.fsencode(ext))
    for index in range(1, MAX_COLLISIONS + 1):
        suffix = f" ({index})"
        suffix_bytes = len(suffix.encode("utf-8"))
        budget = MAX_BASENAME_BYTES - suffix_bytes - ext_bytes
        if budget >= 1:
            trimmed_stem = utf8_truncate_bytes(stem, budget)
            if trimmed_stem:
                yield f"{trimmed_stem}{suffix}{ext}"
                continue
        fallback_stem = utf8_truncate_bytes(base_name, MAX_BASENAME_BYTES - suffix_bytes)
        yield f"{fallback_stem}{suffix}"


def _read_process_umask() -> int:
    cur = os.umask(0o077)
    os.umask(cur)
    return cur


def _copy_stage_fallback(stage_path: str, dest_path: str, safe_mode: int, atime_ns: int, mtime_ns: int) -> None:
    """Fallback exclusive copy when os.link is unsupported on destination filesystem."""
    flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_CLOEXEC", 0)
    dst_fd = os.open(dest_path, flags, 0o600)
    try:
        os.fchmod(dst_fd, 0o600)
        with os.fdopen(dst_fd, "wb", closefd=False) as dst_file, open(stage_path, "rb") as src_file:
            shutil.copyfileobj(src_file, dst_file, length=CHUNK_SIZE)
            dst_file.flush()
            os.fsync(dst_file.fileno())
        try:
            os.utime(dest_path, ns=(atime_ns, mtime_ns))
        except OSError:
            pass
        os.fchmod(dst_fd, safe_mode)
    except OSError:
        try:
            os.unlink(dest_path)
        except OSError:
            pass
        raise
    finally:
        try:
            os.close(dst_fd)
        except OSError:
            pass


def copy_with_collision_handling(raw_src: str, dest_dir: str) -> tuple[dict | None, str | None]:
    """Copy a single regular file into dest_dir via private 0700 dir + 0600 staging without overwriting."""
    if not raw_src or "\x00" in raw_src:
        return None, "Invalid source path"

    try:
        src_real = os.path.realpath(raw_src)
    except OSError as exc:
        return None, str(exc)

    src_flags = os.O_RDONLY | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_CLOEXEC", 0)
    try:
        src_fd = os.open(src_real, src_flags)
    except OSError as exc:
        return None, str(exc)

    stage_dir: str | None = None
    stage_path: str | None = None
    try:
        try:
            src_stat = os.fstat(src_fd)
        except OSError as exc:
            os.close(src_fd)
            return None, str(exc)

        if stat.S_ISFIFO(src_stat.st_mode) or not stat.S_ISREG(src_stat.st_mode):
            os.close(src_fd)
            return None, "Source is not a regular file"

        preferred_name = os.path.basename(raw_src)
        if not is_safe_basename(preferred_name):
            preferred_name = os.path.basename(src_real)
        if not is_safe_basename(preferred_name):
            os.close(src_fd)
            return None, "Unsafe source filename"

        try:
            stage_dir = tempfile.mkdtemp(prefix=".onedesk-stage-", dir=dest_dir)
            os.chmod(stage_dir, 0o700)
        except OSError as exc:
            os.close(src_fd)
            return None, str(exc)
        _ACTIVE_TEMP_DIRS.add(stage_dir)

        stage_path = os.path.join(stage_dir, "payload.tmp")
        stage_flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_CLOEXEC", 0)
        _ACTIVE_TEMP_PATHS.add(stage_path)
        try:
            stage_fd = os.open(stage_path, stage_flags, 0o600)
            os.fchmod(stage_fd, 0o600)
        except OSError as exc:
            os.close(src_fd)
            return None, str(exc)

        try:
            with os.fdopen(src_fd, "rb") as src_file, os.fdopen(stage_fd, "wb") as stage_file:
                shutil.copyfileobj(src_file, stage_file, length=CHUNK_SIZE)
                stage_file.flush()
                os.fsync(stage_file.fileno())
        except OSError as exc:
            return None, str(exc)

        try:
            os.utime(stage_path, ns=(src_stat.st_atime_ns, src_stat.st_mtime_ns))
        except OSError:
            pass

        cur_umask = _read_process_umask()
        safe_mode = (stat.S_IMODE(src_stat.st_mode) & 0o755) & (~cur_umask)

        unsupported_link_errnos = {
            errno.EPERM,
            errno.ENOTSUP,
            getattr(errno, "EOPNOTSUPP", errno.ENOTSUP),
            errno.EXDEV,
            errno.ENOSYS,
        }

        for candidate in candidate_names(preferred_name):
            if not is_safe_basename(candidate):
                continue
            dest_path = os.path.join(dest_dir, candidate)
            if os.path.realpath(os.path.dirname(dest_path)) != dest_dir:
                return None, "Destination path escaped root directory"

            try:
                os.chmod(stage_path, safe_mode)
            except OSError:
                pass

            try:
                os.link(stage_path, dest_path)
            except FileExistsError:
                try:
                    os.chmod(stage_path, 0o600)
                except OSError:
                    pass
                continue
            except OSError as exc:
                try:
                    os.chmod(stage_path, 0o600)
                except OSError:
                    pass
                if exc.errno in unsupported_link_errnos:
                    try:
                        _copy_stage_fallback(
                            stage_path, dest_path, safe_mode, src_stat.st_atime_ns, src_stat.st_mtime_ns
                        )
                    except FileExistsError:
                        continue
                    except OSError as fallback_exc:
                        return None, str(fallback_exc)
                else:
                    return None, str(exc)

            return {
                "source": raw_src,
                "name": candidate,
                "path": dest_path,
                "renamed": candidate != preferred_name,
            }, None

        return None, f"Too many filename collisions (>{MAX_COLLISIONS})"
    finally:
        if stage_path is not None:
            try:
                os.unlink(stage_path)
            except OSError:
                pass
            _ACTIVE_TEMP_PATHS.discard(stage_path)
        if stage_dir is not None:
            try:
                os.rmdir(stage_dir)
            except OSError:
                pass
            _ACTIVE_TEMP_DIRS.discard(stage_dir)


def cmd_import(dest_dir_raw: str, sources: list[str]) -> int:
    """Import one or more source files into dest_dir and emit JSON summary."""
    if not dest_dir_raw or "\x00" in dest_dir_raw:
        print(json.dumps({"imported": [], "errors": [{"source": dest_dir_raw, "error": "Invalid destination directory"}]}))
        return 1

    dest_dir = os.path.realpath(dest_dir_raw)
    if not os.path.isdir(dest_dir):
        print(json.dumps({"imported": [], "errors": [{"source": dest_dir_raw, "error": "Destination is not a directory"}]}))
        return 1

    prev_sigterm = signal.getsignal(signal.SIGTERM)
    prev_sigint = signal.getsignal(signal.SIGINT)

    def handle_abort(signum, _frame):
        _cleanup_temp_paths()
        sys.exit(128 + signum)

    signal.signal(signal.SIGTERM, handle_abort)
    signal.signal(signal.SIGINT, handle_abort)

    try:
        imported: list[dict] = []
        errors: list[dict] = []

        for raw_src in sources:
            item, err = copy_with_collision_handling(raw_src, dest_dir)
            if item is not None:
                imported.append(item)
            else:
                errors.append({"source": raw_src, "error": err or "Import failed"})

        print(json.dumps({"imported": imported, "errors": errors}))
        return 0
    finally:
        _cleanup_temp_paths()
        signal.signal(signal.SIGTERM, prev_sigterm)
        signal.signal(signal.SIGINT, prev_sigint)


def _wl_pack_str(value: str) -> bytes:
    encoded = value.encode("utf-8") + b"\x00"
    pad = (4 - (len(encoded) % 4)) % 4
    return struct.pack("<I", len(encoded)) + encoded + (b"\x00" * pad)


def _wl_msg(obj_id: int, opcode: int, payload: bytes = b"") -> bytes:
    size = 8 + len(payload)
    return struct.pack("<II", obj_id, (size << 16) | opcode) + payload


def _wl_recv(sock: socket.socket, fds_q: list[int], timeout: float) -> bytes | None:
    readable, _, _ = select.select([sock], [], [], timeout)
    if not readable:
        return None
    data, ancdata, _, _ = sock.recvmsg(65536, socket.CMSG_SPACE(64))
    for cmsg_level, cmsg_type, cmsg_data in ancdata:
        if cmsg_level == socket.SOL_SOCKET and cmsg_type == socket.SCM_RIGHTS:
            arr = array.array("i")
            usable = len(cmsg_data) - (len(cmsg_data) % arr.itemsize)
            arr.frombytes(cmsg_data[:usable])
            fds_q.extend(arr)
    return data


def _stop_previous_clipboard_owner(pid_file: str | None) -> None:
    if not pid_file:
        return
    try:
        with open(pid_file, "r", encoding="utf-8") as fp:
            old_pid = int(fp.read().strip())
    except (OSError, ValueError):
        return
    if old_pid <= 1 or old_pid == os.getpid():
        return
    try:
        proc_stat = os.stat(f"/proc/{old_pid}")
        if proc_stat.st_uid != os.getuid():
            return
        with open(f"/proc/{old_pid}/cmdline", "rb") as fp:
            cmdline = fp.read()
        args = [part for part in cmdline.split(b"\x00") if part]
        is_self_owner = any(part.endswith(b"fs_ops.py") for part in args) and b"copy-file" in args
        is_wl_copy_owner = bool(args) and os.path.basename(args[0]) == b"wl-copy" and b"x-special/gnome-copied-files" in args
        if not (is_self_owner or is_wl_copy_owner):
            return
        os.kill(old_pid, signal.SIGTERM)
    except OSError:
        return
    for _ in range(10):
        try:
            os.kill(old_pid, 0)
            time.sleep(0.02)
        except OSError:
            break


def _write_pid_file(pid_file: str | None, pid: int) -> None:
    if not pid_file:
        return
    tmp = pid_file + ".tmp"
    try:
        parent = os.path.dirname(pid_file)
        if parent:
            os.makedirs(parent, exist_ok=True)
        flags = os.O_WRONLY | os.O_CREAT | os.O_TRUNC | getattr(os, "O_CLOEXEC", 0)
        fd = os.open(tmp, flags, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as fp:
            fp.write(str(pid))
        os.chmod(tmp, 0o600)
        os.replace(tmp, pid_file)
    except OSError:
        try:
            os.unlink(tmp)
        except OSError:
            pass


def _wayland_socket_path() -> str | None:
    runtime_dir = os.environ.get("XDG_RUNTIME_DIR", "")
    wayland_display = os.environ.get("WAYLAND_DISPLAY", "")
    if not runtime_dir or not wayland_display:
        return None
    candidate = wayland_display if os.path.isabs(wayland_display) else os.path.join(runtime_dir, wayland_display)
    return candidate if os.path.exists(candidate) else None


def _serve_wayland_file_clipboard(
    sock: socket.socket,
    globals_map: dict[str, tuple[int, int]],
    mgr_iface: str,
    seat_name: int,
    seat_ver: int,
    payloads: dict[str, bytes],
    pid_file: str | None,
    ready_w: int,
) -> None:
    signal.signal(signal.SIGPIPE, signal.SIG_IGN)
    stopping = False

    def handle_term(_sig, _frame):
        nonlocal stopping
        stopping = True

    signal.signal(signal.SIGTERM, handle_term)
    signal.signal(signal.SIGINT, handle_term)

    mgr_name, _ = globals_map[mgr_iface]
    seat_id = 4
    mgr_id = 5
    device_id = 6
    source_id = 7
    sync_id = 8

    msgs = (
        _wl_msg(2, 0, struct.pack("<I", seat_name) + _wl_pack_str("wl_seat") + struct.pack("<II", min(seat_ver, 9), seat_id))
        + _wl_msg(2, 0, struct.pack("<I", mgr_name) + _wl_pack_str(mgr_iface) + struct.pack("<II", 1, mgr_id))
        + _wl_msg(mgr_id, 1, struct.pack("<II", device_id, seat_id))
        + _wl_msg(mgr_id, 0, struct.pack("<I", source_id))
    )
    for mime in payloads:
        msgs += _wl_msg(source_id, 0, _wl_pack_str(mime))
    msgs += _wl_msg(device_id, 0, struct.pack("<I", source_id)) + _wl_msg(1, 0, struct.pack("<I", sync_id))

    try:
        sock.sendall(msgs)
    except OSError as exc:
        os.write(ready_w, f"err:{exc}".encode("utf-8", errors="replace"))
        os.close(ready_w)
        sock.close()
        return

    buf = b""
    fds_q: list[int] = []
    ready_sent = False

    while not stopping:
        try:
            chunk = _wl_recv(sock, fds_q, 2.0)
        except OSError as exc:
            if not ready_sent:
                os.write(ready_w, f"err:{exc}".encode("utf-8", errors="replace"))
                os.close(ready_w)
            break
        if chunk is None:
            continue
        if chunk == b"":
            if not ready_sent:
                os.write(ready_w, b"err:Wayland connection closed")
                os.close(ready_w)
            break

        buf += chunk
        off = 0
        while off + 8 <= len(buf):
            obj, sz_op = struct.unpack_from("<II", buf, off)
            sz, op = sz_op >> 16, sz_op & 0xFFFF
            if sz < 8 or off + sz > len(buf):
                break
            body = buf[off + 8 : off + sz]
            off += sz

            if obj == 1 and op == 0:  # wl_display.error
                if len(body) >= 12:
                    slen = struct.unpack_from("<I", body, 8)[0]
                    msg = body[12 : 12 + max(0, slen - 1)].decode("utf-8", "replace")
                else:
                    msg = "Wayland protocol error"
                if not ready_sent:
                    os.write(ready_w, f"err:{msg}".encode("utf-8", errors="replace"))
                    os.close(ready_w)
                stopping = True
                break
            elif obj == sync_id and op == 0 and not ready_sent:
                ready_sent = True
                _write_pid_file(pid_file, os.getpid())
                os.write(ready_w, f"ok:{mgr_iface}".encode("utf-8"))
                os.close(ready_w)
            elif obj == device_id and op == 0 and len(body) >= 4:
                offer_id = struct.unpack_from("<I", body, 0)[0]
                if offer_id > 0:
                    try:
                        sock.sendall(_wl_msg(offer_id, 1))  # offer.destroy
                    except OSError:
                        stopping = True
                        break
            elif obj == device_id and op == 2:  # device.finished
                stopping = True
                break
            elif obj == source_id and op == 0:  # source.send(mime, fd)
                if len(body) < 4:
                    if fds_q:
                        try:
                            os.close(fds_q.pop(0))
                        except OSError:
                            pass
                    continue
                slen = struct.unpack_from("<I", body, 0)[0]
                if slen > len(body) - 4:
                    if fds_q:
                        try:
                            os.close(fds_q.pop(0))
                        except OSError:
                            pass
                    continue
                mime = body[4 : 4 + max(0, slen - 1)].decode("utf-8", "replace")
                if fds_q:
                    fd = fds_q.pop(0)
                    try:
                        data_bytes = payloads.get(mime, b"")
                        view = memoryview(data_bytes)
                        while view:
                            written = os.write(fd, view)
                            if written <= 0:
                                break
                            view = view[written:]
                    except OSError:
                        pass
                    finally:
                        try:
                            os.close(fd)
                        except OSError:
                            pass
            elif obj == source_id and op == 1:  # source.cancelled
                stopping = True
                break

        buf = buf[off:]

    for fd in fds_q:
        try:
            os.close(fd)
        except OSError:
            pass
    try:
        sock.close()
    except OSError:
        pass


def cmd_copy_file(raw_path: str, pid_file: str | None) -> int:
    """Publish a file URI to the Wayland/file-manager clipboard without copying file contents."""
    if not raw_path or "\x00" in raw_path:
        print(json.dumps({"ok": False, "error": "Invalid file path"}))
        return 1

    try:
        real_path = os.path.realpath(raw_path)
        st = os.stat(real_path)
    except OSError as exc:
        print(json.dumps({"ok": False, "error": str(exc)}))
        return 1

    if not (stat.S_ISREG(st.st_mode) or stat.S_ISDIR(st.st_mode)):
        print(json.dumps({"ok": False, "error": "Target is not a file or directory"}))
        return 1

    uri = Path(real_path).as_uri()
    gnome_payload = ("copy\n" + uri).encode("utf-8")
    payloads = {
        "x-special/gnome-copied-files": gnome_payload,
        "text/uri-list": (uri + "\r\n").encode("utf-8"),
        "application/x-kde-cutselection": b"0",
    }

    _stop_previous_clipboard_owner(pid_file)

    sock_path = _wayland_socket_path()
    if sock_path is not None:
        try:
            sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            sock.connect(sock_path)
            sock.sendall(_wl_msg(1, 1, struct.pack("<I", 2)) + _wl_msg(1, 0, struct.pack("<I", 3)))
            globals_map: dict[str, tuple[int, int]] = {}
            buf = b""
            fds_q: list[int] = []
            sync_done = False
            while not sync_done:
                chunk = _wl_recv(sock, fds_q, 1.5)
                if not chunk:
                    break
                buf += chunk
                off = 0
                while off + 8 <= len(buf):
                    obj, sz_op = struct.unpack_from("<II", buf, off)
                    sz, op = sz_op >> 16, sz_op & 0xFFFF
                    if sz < 8 or off + sz > len(buf):
                        break
                    body = buf[off + 8 : off + sz]
                    off += sz
                    if obj == 2 and op == 0 and len(body) >= 12:
                        gname, slen = struct.unpack_from("<II", body, 0)
                        iface = body[8 : 8 + max(0, slen - 1)].decode("utf-8", "replace")
                        ver_off = 8 + ((slen + 3) & ~3)
                        if ver_off + 4 <= len(body):
                            ver = struct.unpack_from("<I", body, ver_off)[0]
                            globals_map[iface] = (gname, ver)
                    elif obj == 3 and op == 0:
                        sync_done = True
                buf = buf[off:]

            mgr_iface = None
            if "ext_data_control_manager_v1" in globals_map:
                mgr_iface = "ext_data_control_manager_v1"
            elif "zwlr_data_control_manager_v1" in globals_map:
                mgr_iface = "zwlr_data_control_manager_v1"

            if mgr_iface is not None and "wl_seat" in globals_map:
                seat_name, seat_ver = globals_map["wl_seat"]
                ready_r, ready_w = os.pipe()
                pid = os.fork()
                if pid == 0:
                    os.close(ready_r)
                    try:
                        os.setsid()
                    except OSError:
                        pass
                    devnull = os.open(os.devnull, os.O_RDWR)
                    os.dup2(devnull, 0)
                    os.dup2(devnull, 1)
                    os.dup2(devnull, 2)
                    if devnull > 2:
                        os.close(devnull)
                    keep_fds = {sock.fileno(), ready_w}
                    closed_via_proc = False
                    open_fds: list[int] = []
                    try:
                        open_fds = [int(name) for name in os.listdir("/proc/self/fd")]
                        closed_via_proc = True
                    except (OSError, ValueError):
                        pass
                    if closed_via_proc:
                        for fd_num in open_fds:
                            if fd_num >= 3 and fd_num not in keep_fds:
                                try:
                                    os.close(fd_num)
                                except OSError:
                                    pass
                    else:
                        try:
                            max_fd = os.sysconf("SC_OPEN_MAX")
                        except (ValueError, OSError):
                            max_fd = 1024
                        for fd_num in range(3, min(max_fd, 65536)):
                            if fd_num not in keep_fds:
                                try:
                                    os.close(fd_num)
                                except OSError:
                                    pass
                    _serve_wayland_file_clipboard(
                        sock, globals_map, mgr_iface, seat_name, seat_ver, payloads, pid_file, ready_w
                    )
                    os._exit(0)

                os.close(ready_w)
                sock.close()
                readable, _, _ = select.select([ready_r], [], [], 3.0)
                status_raw = os.read(ready_r, 512).decode("utf-8", "replace") if readable else "err:Timed out setting Wayland clipboard"
                os.close(ready_r)

                if status_raw.startswith("ok:"):
                    proto = status_raw[3:]
                    print(json.dumps({
                        "ok": True,
                        "protocol": proto,
                        "mimes": list(payloads.keys()),
                        "uri": uri,
                        "path": real_path,
                    }))
                    return 0

                err_msg = status_raw[4:] if status_raw.startswith("err:") else "Failed to set Wayland clipboard"
                print(json.dumps({"ok": False, "error": err_msg}))
                return 1

            sock.close()
        except OSError:
            pass

    # Fallback: wl-copy (if installed) on Wayland without data-control
    wl_copy_bin = shutil.which("wl-copy")
    if sock_path is not None and wl_copy_bin:
        try:
            proc = subprocess.Popen(
                [wl_copy_bin, "--type", "x-special/gnome-copied-files"],
                stdin=subprocess.PIPE,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                start_new_session=True,
                close_fds=True,
            )
            assert proc.stdin is not None
            proc.stdin.write(gnome_payload)
            proc.stdin.close()
            _write_pid_file(pid_file, proc.pid)
            print(json.dumps({
                "ok": True,
                "protocol": "wl-copy",
                "mimes": ["x-special/gnome-copied-files"],
                "uri": uri,
                "path": real_path,
            }))
            return 0
        except OSError as exc:
            print(json.dumps({"ok": False, "error": f"wl-copy failed: {exc}"}))
            return 1

    # Fallback: xclip on X11
    xclip_bin = shutil.which("xclip")
    if os.environ.get("DISPLAY") and xclip_bin and sock_path is None:
        try:
            proc = subprocess.Popen(
                [xclip_bin, "-selection", "clipboard", "-t", "x-special/gnome-copied-files", "-i"],
                stdin=subprocess.PIPE,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                start_new_session=True,
                close_fds=True,
            )
            assert proc.stdin is not None
            proc.stdin.write(gnome_payload)
            proc.stdin.close()
            print(json.dumps({
                "ok": True,
                "protocol": "xclip",
                "mimes": ["x-special/gnome-copied-files"],
                "uri": uri,
                "path": real_path,
            }))
            return 0
        except OSError as exc:
            print(json.dumps({"ok": False, "error": f"xclip failed: {exc}"}))
            return 1

    print(json.dumps({
        "ok": False,
        "error": "No Wayland data-control clipboard or wl-copy available. On Fedora install wl-clipboard: sudo dnf install wl-clipboard",
    }))
    return 1


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="OneDesk safe filesystem helper")
    subparsers = parser.add_subparsers(dest="command", required=True)

    import_parser = subparsers.add_parser("import", help="Copy files into destination directory")
    import_parser.add_argument("dest_dir", help="Destination directory path")
    import_parser.add_argument("sources", nargs="+", help="Source file paths to import")

    copy_parser = subparsers.add_parser("copy-file", help="Copy file reference to OS file clipboard")
    copy_parser.add_argument("--pid-file", dest="pid_file", default=None, help="Optional PID file to replace prior owner")
    copy_parser.add_argument("path", help="Path to existing file or directory")

    args = parser.parse_args(argv)
    if args.command == "import":
        return cmd_import(args.dest_dir, args.sources)
    if args.command == "copy-file":
        return cmd_copy_file(args.path, args.pid_file)
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
