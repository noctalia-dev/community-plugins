"""Display transactions and systemd-owned rollback."""
from contextlib import contextmanager, nullcontext
import fcntl
import hashlib
import json
import math
import os
from pathlib import Path
import subprocess
import sys
import time
import uuid

from .backends import select_backend
from .capabilities import can_persist, can_recover, capability_view
from .config_editor import atomic, read
from .hotplug import watch
from .interface import DisplayBackend, OutputManagerActive, OutputReader
from .matching import ProfileIssue, resolve_profile
from .outputs import check_replacement, describe, has_replacement, losing_outputs
from .process import check_deadline, command, preview_deadline
from .profiles import profile_request
from .rollback_session import (SessionReplaced, capture_endpoints, endpoint_paths, pinned_endpoints,
                               verify_endpoints)
from .verification import verify_layout
from .state import eligible, identity, matches, rollback_layout, save_values, snapshot, target_states, validate_layout


class StaleDraft(ValueError):
    pass


def layout_token(backend, detected, current):
    # Do not invalidate drafts for instantaneous VRR activity or mode-list ordering.
    fields = ("enabled", "mode", "scale", "x", "y", "width", "height", "transform", "mirror",
              "vrrPolicy", "vrrOverride", "vrrSelector")
    context = {
        "backend": [backend.id, backend.session_key],
        "outputs": {name: [identity(output), {key: current[name].get(key) for key in fields}]
                    for name, output in detected.items()},
    }
    return hashlib.sha256(json.dumps(context, sort_keys=True).encode()).hexdigest()


def timer_environment(keys):
    common = ("HOME", "XDG_RUNTIME_DIR", "XDG_CONFIG_HOME", "XDG_DATA_HOME",
              "DBUS_SESSION_BUS_ADDRESS", "LANG", "LC_ALL")
    env = {key: os.environ[key] for key in (*common, *keys) if os.environ.get(key) and key != "PATH"}
    # User units may start with a different PATH and working directory.
    env["PATH"] = os.pathsep.join(os.path.abspath(part) for part in os.get_exec_path())
    return env


@contextmanager
def runtime_lock(directory):
    with (directory / "lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        yield


@contextmanager
def rollback_environment(environment):
    old = dict(os.environ)
    try:
        os.environ.clear()
        os.environ.update(environment)
        yield
    finally:
        os.environ.clear()
        os.environ.update(old)


def defer_recovery(path, pending):
    # A failed probe does not authorize any writes. Preserve the exact original
    # endpoint and journal for a bounded, independently reverified retry.
    now = time.monotonic()
    pending.setdefault("retryUntil", now + 120)
    if now < pending["retryUntil"]:
        atomic(path, json.dumps(pending))
    else:
        path.unlink(missing_ok=True)


def pinned_timeout(directory, transaction):
    """Read from the exact directory of the staged copy, not ambient session discovery."""
    with runtime_lock(directory):
        marker = directory / "pending.json"
        if not marker.exists():
            return None
        pending = json.loads(read(marker))
        if pending["id"] != transaction:
            return None
        try:
            pinned = pending["rollback"]
            verify_endpoints(pinned["endpoints"])
            with rollback_environment(pinned["environment"]):
                backend = select_backend(pinned["backend"])
                if backend.id != pinned["backend"] or not backend.can_edit:
                    raise ValueError("The original writable backend is no longer available")
                if set(endpoint_paths(backend)) != set(pinned["endpoints"]):
                    raise ValueError("The original compositor endpoints no longer match")
                session = Session(backend)
                if session.path.resolve() != directory.resolve():
                    raise ValueError("The rollback runtime does not match the original session")
                with pinned_endpoints(pending):
                    session.restore(pending)
        except (OSError, ValueError, KeyError, TypeError) as exc:
            if isinstance(exc, OSError):
                defer_recovery(directory / "recovery.json", pending)
            else:
                (directory / "recovery.json").unlink(missing_ok=True)
            atomic(directory / "status.json", json.dumps({"status": "restore_failed",
                   "detail": f"Could not restore the original compositor session: {exc}"}))
            marker.unlink(missing_ok=True)
    return None


def output_view(backend: OutputReader, detected, *, persist=None):
    current = snapshot(detected)
    return {"detected": describe(detected), "current": current, "topologyToken": layout_token(backend, detected, current),
            "compositor": backend.id, "mirror": backend.mirror_view(detected),
            "capabilities": capability_view(backend, persist=persist),
            "profileFile": backend.profile_file}


class Session:
    def __init__(self, backend: DisplayBackend | None = None):
        self.backend = backend if backend is not None else select_backend()
        if not self.backend.can_edit:
            raise ValueError("This display backend is read-only")
        self.path = Path(os.environ["XDG_RUNTIME_DIR"]) / ("display-manager-" + hashlib.sha256(
            self.backend.session_key.encode()).hexdigest()[:16])
        self.path.mkdir(mode=0o700, exist_ok=True)
        self.backend.bind_runtime(self.path)
        self.marker = self.path / "pending.json"
        self.recovery = self.path / "recovery.json"
        self.status = self.path / "status.json"
        self.saved = self.path / "saved.json"

    def detect(self):
        return self.backend.outputs()

    def lock(self):
        return runtime_lock(self.path)

    def check_rollback_session(self, pending):
        pinned = pending.get("rollback")
        if pinned is not None:
            if self.backend.id != pinned["backend"]:
                raise SessionReplaced("The original compositor backend is no longer active")
            verify_endpoints(pinned["endpoints"])

    def restore_owned(self, pending, **options):
        try:
            self.check_rollback_session(pending)
        except (OSError, ValueError) as exc:
            if isinstance(exc, OSError) and pending.get("rollback"):
                defer_recovery(self.recovery, pending)
            else:
                self.recovery.unlink(missing_ok=True)
            self.finish(pending, "restore_failed", f"Could not restore the original compositor session: {exc}")
            return
        with pinned_endpoints(pending):
            return self.restore(pending, **options)

    def pending(self):
        return json.loads(read(self.marker)) if self.marker.exists() else None

    def record(self, pending):
        atomic(self.marker, json.dumps(pending))

    def recovery_record(self):
        try:
            pending = json.loads(read(self.recovery))
        except FileNotFoundError:
            return None
        if time.monotonic() >= pending["retryUntil"]:
            self.recovery.unlink(missing_ok=True)
            return None
        return pending

    def record_step(self, journal, pending, name, fields):
        pending.setdefault("steps", {}).setdefault(name, []).append(fields)
        atomic(journal, json.dumps(pending))

    def finish(self, pending, status, detail="", **extra):
        atomic(self.status, json.dumps({"status": status, "detail": detail, **extra}))
        self.marker.unlink(missing_ok=True)

    def preview_valid(self, pending):
        detected = self.detect()
        if ({name: identity(output) for name, output in detected.items()} != pending["identities"]
                or not matches(pending["desired"], snapshot(detected))):
            return False
        if (losing_outputs(pending["before"], pending["desired"])
                and not has_replacement(detected, pending["desired"])):
            return False
        if not pending["files"]:
            return True
        try:
            return self.backend.config_matches(pending["files"])
        except (OSError, ValueError):
            return False

    def stop_timer(self, pending):
        subprocess.run(["systemctl", "--user", "stop", pending["unit"] + ".timer"],
                       capture_output=True, timeout=3, check=False)

    def restore(self, pending, *, interrupted=False, retry=False):
        failures = []
        blocked = False
        journal = self.recovery if retry else self.marker
        repair = getattr(self.backend, "apply_recovery", None) if pending.get("rollback") else None
        retryable = retry  # A temporary read failure does not consume a valid retry.
        file_io_failed = False
        for filename, change in reversed(list(pending.get("writes", {}).items())):
            path = Path(filename)
            try:
                if path.is_symlink():
                    failures.append(f"Preserved newer configuration: {path} is now a symbolic link")
                    continue
                live = read(path)
                original = read(Path(change["backup"]))
                if live == change["new"] and live != original:
                    self.check_rollback_session(pending)
                    atomic(path, original, change["permissions"])
                elif live != original:
                    failures.append(f"Preserved newer configuration: {path} changed after the plugin's write")
            except SessionReplaced as exc:
                # Never touch the remaining backed-up files after a definite replacement.
                self.recovery.unlink(missing_ok=True)
                self.finish(pending, "restore_failed", str(exc))
                return
            except (OSError, ValueError) as exc:
                file_io_failed |= isinstance(exc, OSError)
                failures.append(f"{path}: {exc}")
        try:
            self.check_rollback_session(pending)
            self.backend.after_restore_files(pending)
            detected = self.detect()
            current = snapshot(detected)
            before = pending["before"]
            matching = {name for name in before
                        if name in detected and identity(detected[name]) == pending["identities"][name]}
            wanted, conflicts = rollback_layout(before, pending.get("desired", before), current, detected,
                                                matching, pending.get("steps"))
            failures.extend(conflicts)
            if wanted:
                # The adapter may need the complete layout to resolve related outputs
                # (for example, native mirror sources). Only mutated heads are writable.
                context = {name: wanted.get(name, current[name]).copy() for name in matching}
                self.backend.adjust_restore(context, pending)
                wanted = {name: context[name] for name in wanted}
            if not has_replacement(detected, current | wanted, planned=True):
                for name in losing_outputs(current, wanted):
                    wanted.pop(name)
                    failures.append(f"Kept {name} enabled because no replacement display was available")
            affected = [name for name, state in wanted.items() if not matches({name: state}, current)]
            if affected:
                target = current | wanted
                validate_layout(target)
                if repair is not None:
                    # The same adapter stages multiple moves during recovery. Keep
                    # these in the write-ahead record too, even if a reply is lost.
                    retryable = True
                    failures.extend(repair(target, current, affected,
                                           lambda name, fields: self.record_step(journal, pending, name, fields)))
                else:
                    failures.extend(self.backend.apply(target, current, affected, best_effort=True))
            restored = verify_layout(self.detect, current, wanted, pending["identities"], restoring=True)
            if restored is None:
                failures.append("The compositor did not restore all available displays")
                # A failed layout must not skip independent window-mirror cleanup.
                restored = self.detect()
            else:
                retryable = file_io_failed
            self.check_rollback_session(pending)
            active = snapshot(restored)
            if self.backend.mirror_mode == "window" and "mirrorBefore" in pending:
                now_matching = {name for name in matching if name in restored and active[name]["enabled"]
                                and identity(restored[name]) == pending["identities"][name]}
                prior = eligible(pending["mirrorBefore"], now_matching)
                initial_active = {name for name in matching if current[name]["enabled"]}
                live = self.backend.duplication(restored)
                expected = [eligible(pending["mirrorBefore"], initial_active), prior]
                if pending.get("mirrorWriteStarted"):
                    expected.extend((eligible(pending.get("mirrorAfter"), now_matching), None))
                if live in expected:
                    if prior != live:
                        self.backend.apply_window_mirror(prior, restored)
                        self.check_rollback_session(pending)
                else:
                    failures.append("Preserved a newer display duplication setup")
        except SessionReplaced as exc:
            retryable = False
            failures.append(str(exc))
        except OutputManagerActive as exc:
            failures.append(str(exc))
            blocked = True
        except (ValueError, OSError, subprocess.SubprocessError) as exc:
            retryable |= file_io_failed or isinstance(exc, (OSError, subprocess.TimeoutExpired))
            failures.append(str(exc))
        if retryable and not blocked and pending.get("rollback"):
            defer_recovery(self.recovery, pending)
        else:
            self.recovery.unlink(missing_ok=True)
        if failures:
            self.finish(pending, "restore_blocked" if blocked else "restore_failed", "\n".join(failures))
        elif interrupted:
            self.finish(pending, "interrupted", "Outputs or configuration changed during preview")
        else:
            self.finish(pending, "restored")

    def view(self):
        detected = self.detect()
        pending = self.pending()
        public_pending = None
        if pending:
            public_pending = {key: pending[key] for key in ("id", "deadline", "approvals", "desired")}
            remaining = max(0, math.ceil((pending["deadline"] - time.monotonic()) * 1000))
            public_pending["remainingMs"] = remaining
            public_pending["remaining"] = math.ceil(remaining / 1000)
            public_pending["profile"] = pending.get("profile", False)
            if coverage := pending.get("profileCoverage"):
                public_pending["profileCoverage"] = coverage
            public_pending["duplicationChanged"] = pending.get("mirrorBefore") != pending.get("mirrorAfter")
            public_pending["duplication"] = pending.get("mirrorAfter")
            public_pending["outputSetChanged"] = any(
                state["enabled"] != pending["desired"][name]["enabled"]
                for name, state in pending["before"].items()
            )
        persist = can_persist(self.backend, pending) if pending and "changed" in pending else None
        retry = None if pending else self.recovery_record()
        retry_ms = math.floor((retry["retryUntil"] - time.monotonic()) * 1000) if retry else 0
        return {**output_view(self.backend, detected, persist=persist), "pending": public_pending,
                "retryRestore": {"id": retry["id"], "remainingMs": retry_ms} if retry_ms > 0 else None,
                "saved": json.loads(read(self.saved)) if self.saved.exists() else {},
                **(json.loads(read(self.status)) if self.status.exists() else {"status": "ready"})}

    def stage_rollback(self):
        # The plugin store can replace its checkout while the timer is armed.
        source = Path(__file__).resolve().parent
        rollback = self.path / "rollback"
        rollback.mkdir(mode=0o700, exist_ok=True)
        package = rollback / "backend"
        package.mkdir(mode=0o700, exist_ok=True)
        for module in source.glob("*.py"):
            if module.name != "canvas.py":
                atomic(package / module.name, read(module))
        entry = rollback / "display_manager.py"
        atomic(entry, 'from pathlib import Path\nfrom backend.display_manager import cli\n'
                      'cli(rollback_directory=Path(__file__).resolve().parents[1])\n')
        return entry

    def preview(self, edits, *, profile=False, duplication=None, mirror_action=False,
                draft_token=None, profile_coverage=None, profile_spec=None) -> bool:
        if self.pending():
            raise ValueError("A preview is already in progress")
        pinned = {"backend": self.backend.id, "endpoints": capture_endpoints(self.backend),
                  "environment": timer_environment(self.backend.timer_env)}
        detected = self.detect()
        if draft_token is not None and draft_token != layout_token(self.backend, detected, snapshot(detected)):
            raise StaleDraft("Displays changed since the draft was created")
        if profile_spec is not None:
            edits, duplication, coverage = resolve_profile(self.backend, profile_spec, detected)
            if profile_coverage is None:
                profile_coverage = {}
            profile_coverage.update(coverage)
        before, desired = target_states(detected, edits, check_layout=False)
        mirror_before = self.backend.duplication(detected)
        enabled_after = {name for name, state in desired.items() if state["enabled"]}
        # A partial profile cannot take ownership of another display's mirror group.
        if profile and mirror_before and not {mirror_before["source"], *mirror_before["targets"]} <= edits.keys():
            if (duplication or mirror_before["source"] not in enabled_after
                    or any(name in edits for name in mirror_before["targets"])):
                raise ValueError("Stop duplication before applying a profile that conflicts with unmatched displays")
            mirror_after = mirror_before
        elif profile or mirror_action:
            mirror_after = self.backend.check_group(duplication, enabled_after)
        else:
            mirror_after = eligible(mirror_before, enabled_after)
        self.backend.prepare_layout(desired, mirror_after, before, edits)
        check_replacement(detected, before, desired, planned=True)
        changed = self.backend.changed(before, desired)
        if not changed and mirror_after == mirror_before:
            return False
        changes = {name: desired[name] for name in changed}
        persisted = {name: save_values(state, before[name], detected[name]) for name, state in changes.items()}
        approvals, files = self.backend.stage_config(changes, persisted, detected)
        transaction = uuid.uuid4().hex
        unit = "display-manager-rollback-" + transaction
        pending = {"id": transaction, "unit": unit,
                   "approvals": approvals, "persisted": persisted, "before": before, "desired": desired, "changed": list(changed),
                   "identities": {name: identity(output) for name, output in detected.items()},
                   "files": files, "profile": profile, "mirrorBefore": mirror_before, "mirrorAfter": mirror_after}
        if profile and profile_coverage:
            pending["profileCoverage"] = profile_coverage
        pending["rollback"] = pinned
        rollback_entry = self.stage_rollback()
        pending["deadline"] = time.monotonic() + 15
        self.recovery.unlink(missing_ok=True)  # The next preview supersedes an old recovery.
        self.record(pending)
        armed = False
        try:
            command("systemd-run", "--user", "--quiet", f"--unit={unit}", "--on-active=15s",
                    "--timer-property=AccuracySec=100ms",
                    sys.executable, "-E", "-s", str(rollback_entry), "timeout", transaction)
            armed = True
            with preview_deadline(pending["deadline"]), pinned_endpoints(pending):
                self.check_rollback_session(pending)
                check_deadline()
                apply_preview = getattr(self.backend, "apply_preview", None)
                if apply_preview is None:
                    self.backend.apply(desired, before, changed)
                else:
                    def record_step(name, fields):
                        check_deadline()
                        self.record_step(self.marker, pending, name, fields)

                    apply_preview(pending, record_step)
                    self.record(pending)
                readback = verify_layout(self.detect, before, desired, pending["identities"])
                self.check_rollback_session(pending)
                check_deadline()
                if readback is None:
                    raise ValueError("The compositor did not apply the requested mode, scale or layout")
                atomic(self.status, json.dumps({"status": "preview", "detail": ""}))
            return True
        except Exception:
            if armed:
                self.restore_owned(pending)
                self.stop_timer(pending)
            else:
                self.marker.unlink(missing_ok=True)
            raise

    def keep(self, pending, approved):
        if pending["approvals"] and not approved:
            raise ValueError("Approve the listed configuration paths first")
        try:
            with pinned_endpoints(pending):
                detected = self.detect()
                if ({name: identity(o) for name, o in detected.items()} != pending["identities"]
                        or not matches(pending["desired"], snapshot(detected))):
                    raise ValueError("Outputs changed during preview")
                self.check_rollback_session(pending)
                check_replacement(detected, pending["before"], pending["desired"])
                saved = self.write_layout(pending) if pending["changed"] else None
                if self.backend.mirror_mode == "window" and pending.get("mirrorBefore") != pending.get("mirrorAfter"):
                    pending["mirrorWriteStarted"] = True
                    self.record(pending)
                    self.backend.apply_window_mirror(pending.get("mirrorAfter"), self.detect())
                self.check_rollback_session(pending)
                if saved:
                    atomic(self.saved, json.dumps(saved))
                self.finish(pending, "saved", keptForSession=not can_persist(self.backend, pending))
        except Exception:
            self.restore_owned(pending)
            raise
        finally:
            self.stop_timer(pending)

    def write_layout(self, pending):
        def record(writes):
            self.check_rollback_session(pending)
            pending["writes"] = writes
            self.record(pending)

        return self.backend.persist(pending, record)


def read_profile_coverage(request):
    coverage = request.get("profileCoverage", {})
    if not isinstance(coverage, dict):
        raise ValueError("Invalid display profile coverage")
    result = {}
    for key in ("missing", "unmatched"):
        names = coverage.get(key, [])
        if not isinstance(names, list) or not all(isinstance(name, str) and name for name in names):
            raise ValueError("Invalid display profile coverage")
        if names:
            result[key] = sorted(set(names))
    return result


def main(action, raw=None):
    backend = select_backend()
    if action == "profiles":
        return profile_request(backend, json.loads(raw))
    if not backend.can_edit:
        if action != "view":
            raise ValueError("This display backend is read-only")
        return {**output_view(backend, backend.outputs()), "pending": None, "status": "ready"}
    session = Session(backend)
    if action != "timeout":
        session.backend.check_ready()
    with session.lock():
        pending = session.pending()
        if action == "timeout":
            if pending and pending["id"] == raw:
                session.restore_owned(pending)
            return None
        if pending and pending.get("rollback"):
            try:
                session.check_rollback_session(pending)
            except OSError:
                # A failed foreground probe does not end the preview or disarm
                # its timer. Explicit restore and overdue previews can defer
                # recovery below if the original peer is still unavailable.
                if action != "restore" and time.monotonic() < pending["deadline"]:
                    raise
            except ValueError as exc:
                session.finish(pending, "restore_failed", f"Could not restore the original compositor session: {exc}")
                session.stop_timer(pending)
                pending = None
        if pending and time.monotonic() >= pending["deadline"]:
            session.restore_owned(pending)
            session.stop_timer(pending)
            pending = None
        if action == "view":
            if pending and not session.preview_valid(pending):
                session.restore_owned(pending, interrupted=True)
                session.stop_timer(pending)
        elif action in ("preview", "preview-profile", "preview-draft"):
            request = json.loads(raw)
            profile = action == "preview-profile"
            draft = action == "preview-draft"
            named = profile and "profileName" in request
            token = request.get("topologyToken") if draft or profile else None
            if (draft or named) and not isinstance(token, str):
                raise ValueError("The display draft is missing its layout token")
            # Legacy CLI clients may still provide pre-resolved profile edits.
            edits, duplication, coverage = request, None, {}
            if named:
                edits = None
            elif profile or draft:
                edits = request["edits"]
                if profile:
                    duplication = request.get("duplication") or None
                    coverage = read_profile_coverage(request)
            try:
                changed = session.preview(edits, profile=profile, duplication=duplication, draft_token=token,
                                          profile_coverage=coverage, profile_spec=request if named else None)
            except StaleDraft:
                return {**session.view(), "status": "draft_stale", "detail": ""}
            except ProfileIssue as exc:
                return {**session.view(), "status": exc.status, "detail": str(exc)}
            if not changed:
                return {**session.view(), "status": "unchanged", "detail": "",
                        **({"profileCoverage": coverage} if coverage else {})}
        elif action == "mirror-start":
            if session.backend.mirror_mode == "none":
                raise ValueError("Display duplication is unavailable")
            if pending:
                raise ValueError("Finish confirming the display settings before starting a mirror")
            request = json.loads(raw)
            targets = request.get("targets", [request.get("target")])
            group = {"source": request["source"], "targets": targets}
            native = session.backend.mirror_mode == "native"
            # A direct window launch has no preview to pin its IPC endpoints.
            scope = nullcontext() if native else pinned_endpoints(
                {"rollback": {"endpoints": capture_endpoints(session.backend)}})
            with scope:
                detected = session.detect()
                if session.backend.duplication(detected):
                    raise ValueError("Stop the active duplication before selecting a new group")
                if native:
                    session.preview({request["source"]: {"enabled": True}}, duplication=group, mirror_action=True)
                else:
                    session.backend.apply_window_mirror(group, detected)
        elif action == "mirror-stop":
            if session.backend.mirror_mode == "none":
                raise ValueError("Display duplication is unavailable")
            if pending:
                raise ValueError("Finish confirming the display settings before stopping duplication")
            if session.backend.mirror_mode == "native":
                group = session.backend.duplication(session.detect())
                if group:
                    session.preview({group["source"]: {"enabled": True}}, mirror_action=True)
            else:
                session.backend.stop_window_mirror()
        elif action == "retry-restore":
            request = json.loads(raw)
            retry = session.recovery_record() if not pending else None
            if retry is None or retry["id"] != request["id"]:
                raise ValueError("This display recovery is no longer available")
            session.restore_owned(retry, retry=True)
        elif action in ("keep", "restore"):
            request = json.loads(raw)
            if not pending or pending["id"] != request["id"]:
                raise ValueError("This preview has already ended")
            if action == "keep":
                session.keep(pending, request.get("approved") is True)
            else:
                session.restore_owned(pending)
                session.stop_timer(pending)
        else:
            raise ValueError("Unknown action")
        return session.view()


def cli(*, rollback_directory=None):
    try:
        if rollback_directory is not None:
            if len(sys.argv) != 3 or sys.argv[1] != "timeout":
                raise ValueError("The staged helper only accepts its timeout transaction")
            print(json.dumps(pinned_timeout(rollback_directory, sys.argv[2])))
        elif sys.argv[1] == "watch":
            backend = select_backend()
            if can_recover(backend):
                watch(Session(backend))
            else:
                backend.events()
        elif sys.argv[1] == "events":
            select_backend().events()
        elif sys.argv[1] == "hypr-template":
            backend = select_backend()
            template = getattr(backend, "template", None)
            if template is None:
                raise ValueError("Run this command inside the target Hyprland session")
            print(template(sys.argv[2:]), end="")
        else:
            print(json.dumps(main(*sys.argv[1:]), ensure_ascii=False))
    except (ValueError, OSError, KeyError, TypeError, subprocess.SubprocessError) as exc:
        print(str(exc), file=sys.stderr)
        sys.exit(1)
