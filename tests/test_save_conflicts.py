import copy
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock


ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

import server  # noqa: E402
from culler import history as hist_module  # noqa: E402
from culler import project as project_module  # noqa: E402
from culler.actions import ActionError, ActionRunner, same_file_contents  # noqa: E402


class SaveConflictTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.base = Path(self.tmp.name)
        self.patchers = [
            mock.patch.object(project_module, "PROJECT_DIR", str(self.base / "projects")),
            mock.patch.object(server.C, "CONFIG_DIR", str(self.base)),
            mock.patch.object(server.C, "CONFIG_PATH", str(self.base / "config.json")),
            # 跨卡累计账本也必须隔离：HISTORY_PATH 是 import 时就算好的常量，
            # 只patch CONFIG_DIR 拦不住它 —— 不隔离的话每跑一次测试，
            # 都会往用户真实的 history.json 里塞一张临时目录当"用过的卡"。
            mock.patch.object(hist_module, "HISTORY_PATH",
                              str(self.base / "history.json")),
        ]
        for patcher in self.patchers:
            patcher.start()
            self.addCleanup(patcher.stop)
        self.old_session = server.session
        self.old_runner = server.runner
        self.addCleanup(self._restore_globals)
        server.session = server.Session()
        server.runner = ActionRunner()
        self.handler = object.__new__(server.Handler)
        self.handler._json = lambda obj, code=200: obj

    def _restore_globals(self):
        server.session = self.old_session
        server.runner = self.old_runner

    def _prepare(self, source_bytes=b"photo", target_bytes=b"photo", name="IMG_5001.JPG"):
        source = self.base / "source"
        destination = self.base / "destination"
        source.mkdir(exist_ok=True)
        destination.mkdir(exist_ok=True)
        original = source / name
        target = destination / name
        original.write_bytes(source_bytes)
        if target_bytes is not None:
            target.write_bytes(target_bytes)
        server.session.load(str(source), True)
        item = server.session.items[0]
        item["assign"] = {
            "preset": "东京", "at": 123.0,
            "moves": [["jpg", str(destination)]],
            "labels": {"jpg": "东京"}, "slots": {"jpg": 1},
            "bytes": item["jpg"][0]["size"],
        }
        server.session.sync(item)
        return source, destination, original, target, item

    def test_content_check_is_not_fooled_by_same_size(self):
        left = self.base / "left.jpg"
        right = self.base / "right.jpg"
        left.write_bytes(b"abcd")
        right.write_bytes(b"abce")
        self.assertFalse(same_file_contents(str(left), str(right)))
        right.write_bytes(b"abcd")
        self.assertTrue(same_file_contents(str(left), str(right)))

    def test_preflight_distinguishes_identical_and_different_conflicts(self):
        _source, _destination, _original, target, _item = self._prepare()
        response = self.handler._api_get("/api/save/conflicts", {})
        self.assertEqual(response["conflicts"]["count"], 1)
        self.assertEqual(response["conflicts"]["identical"], 1)
        self.assertEqual(response["conflicts"]["reusable"], 1)
        self.assertTrue(response["conflicts"]["items"][0]["identical"])
        self.assertNotIn("source_path", response["conflicts"]["items"][0])

        target.write_bytes(b"other")
        response = self.handler._api_get("/api/save/conflicts", {})
        self.assertEqual(response["conflicts"]["different"], 1)
        self.assertFalse(response["conflicts"]["items"][0]["identical"])

    def test_conflict_requires_an_explicit_choice(self):
        self._prepare()
        with self.assertRaisesRegex(ActionError, "选择处理方式"):
            self.handler._api_post("/api/save", {})

    def test_skip_keeps_source_and_assignment(self):
        _source, _destination, original, target, item = self._prepare(
            source_bytes=b"new-photo", target_bytes=b"old-photo")
        response = self.handler._api_post("/api/save", {"conflict": "skip"})
        self.assertEqual(response["saved"], 0)
        self.assertEqual(response["skipped"], 1)
        self.assertEqual(response["pending"]["groups"], 1)
        self.assertEqual(original.read_bytes(), b"new-photo")
        self.assertEqual(target.read_bytes(), b"old-photo")
        self.assertIsNotNone(item["assign"])

    def test_keep_both_auto_renames_new_file_without_overwrite(self):
        _source, destination, original, target, _item = self._prepare(
            source_bytes=b"new-photo", target_bytes=b"old-photo")
        response = self.handler._api_post("/api/save", {"conflict": "rename"})
        renamed = destination / "IMG_5001-1.JPG"
        self.assertEqual(response["saved"], 1)
        self.assertEqual(response["skipped"], 0)
        self.assertFalse(original.exists())
        self.assertEqual(target.read_bytes(), b"old-photo")
        self.assertEqual(renamed.read_bytes(), b"new-photo")

    def test_use_existing_is_reversible_without_moving_existing_target(self):
        _source, _destination, original, target, _item = self._prepare()
        response = self.handler._api_post("/api/save", {"conflict": "use_existing"})
        self.assertEqual(response["deduplicated"], 1)
        self.assertFalse(original.exists())
        self.assertEqual(target.read_bytes(), b"photo")

        event = next(e for e in reversed(server.session.project.events)
                     if e.get("op") == "save" and e.get("undo"))
        persisted = event["undo"]["moves"][0]["files"][0]
        self.assertTrue(persisted["existing"])
        self.assertTrue(server._event_can_undo(event))

        result = self.handler._undo_log_event({"event_id": event["id"]})
        self.assertIn("1 个文件回到原位置", result["message"])
        self.assertEqual(original.read_bytes(), b"photo")
        self.assertEqual(target.read_bytes(), b"photo")

    def test_use_existing_skips_same_name_with_different_content(self):
        _source, _destination, original, target, item = self._prepare(
            source_bytes=b"new-photo", target_bytes=b"old-photo")
        response = self.handler._api_post("/api/save", {"conflict": "use_existing"})
        self.assertEqual(response["deduplicated"], 0)
        self.assertEqual(response["skipped"], 1)
        self.assertTrue(original.exists())
        self.assertEqual(target.read_bytes(), b"old-photo")
        self.assertIsNotNone(item["assign"])


if __name__ == "__main__":
    unittest.main()
