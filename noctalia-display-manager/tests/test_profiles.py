import json
import multiprocessing
from pathlib import Path
import tempfile
from types import SimpleNamespace
import unittest

from backend.profiles import profile_request


BACKEND = SimpleNamespace(can_edit=True, profile_file="profiles.json")


def item(x=0):
    return {"displays": {"DP-1": {"connector": "DP-1", "state": {"x": x}}}, "duplication": False}


def send(root, action, **fields):
    return profile_request(BACKEND, {"dataDir": root, "profileFile": BACKEND.profile_file,
                                     "action": action, **fields})


def concurrent_create(root, start, name):
    start.wait(5)
    assert send(root, "saveProfile", name=name, profile=item())["status"] == "ready"


class ProfileRequestTest(unittest.TestCase):
    def test_two_independent_writers_keep_both_new_names(self):
        with tempfile.TemporaryDirectory() as root:
            context = multiprocessing.get_context("fork")
            start = context.Event()
            processes = [context.Process(target=concurrent_create, args=(root, start, name))
                         for name in ("laptop", "desk")]
            for worker in processes:
                worker.start()
            try:
                start.set()
                for worker in processes:
                    worker.join(5)
                self.assertEqual([worker.exitcode for worker in processes], [0, 0])
                self.assertEqual(set(send(root, "read")["profiles"]), {"laptop", "desk"})
            finally:
                for worker in processes:
                    if worker.is_alive():
                        worker.terminate()
                        worker.join()

    def test_rename_delete_and_overwrite_cannot_destroy_a_newer_version(self):
        with tempfile.TemporaryDirectory() as root:
            original = send(root, "saveProfile", name="desk", profile=item())
            revision = original["revisions"]["desk"]
            latest = send(root, "saveProfile", name="desk", old="desk", expected=revision, profile=item(80))
            self.assertEqual(latest["status"], "ready")
            for action, kwargs in (("renameProfile", {"name": "other"}), ("deleteProfile", {}),
                                   ("saveProfile", {"name": "desk", "profile": item(90)})):
                result = send(root, action, old="desk", expected=revision, **kwargs)
                self.assertEqual(result["status"], "profile_error")
                self.assertEqual(result["profiles"], {"desk": item(80)})
            renamed = send(root, "renameProfile", name="work", old="desk",
                           expected=latest["revisions"]["desk"])
            self.assertEqual(renamed["profiles"], {"work": item(80)})
            deleted = send(root, "deleteProfile", old="work", expected=renamed["revisions"]["work"])
            self.assertEqual(deleted["profiles"], {})

    def test_invalid_store_is_not_overwritten(self):
        with tempfile.TemporaryDirectory() as root:
            path = Path(root) / BACKEND.profile_file
            for bad in ('{"desk":', '{"desk": {"displays":[]}, "desk":{}}', '{"desk":{"displays":null}}'):
                with self.subTest(bad=bad):
                    path.write_text(bad)
                    for action in ("read", "saveProfile"):
                        with self.assertRaisesRegex(ValueError, "invalid and has not been changed"):
                            send(root, action, name="new", profile=item())
                    self.assertEqual(path.read_text(), bad)

    def test_empty_legacy_catalog_can_be_updated(self):
        with tempfile.TemporaryDirectory() as root:
            path = Path(root) / BACKEND.profile_file
            path.write_text("[]")
            updated = send(root, "saveProfile", name="desk", profile=item())
            self.assertEqual(json.loads(path.read_text()), updated["profiles"])
            self.assertEqual(set(path.parent.iterdir()), {path, path.with_suffix(".lock")})

    def test_read_does_not_create_a_directory_and_rejects_backend_mismatch(self):
        with tempfile.TemporaryDirectory() as root:
            destination = Path(root) / "missing"
            self.assertEqual(send(str(destination), "read")["profiles"], {})
            self.assertFalse(destination.exists())
            with self.assertRaisesRegex(ValueError, "compositor changed"):
                send(str(destination), "saveProfile", profileFile="profiles-sway.json",
                     name="desk", profile=item())
            self.assertFalse(destination.exists())


if __name__ == "__main__":
    unittest.main()
