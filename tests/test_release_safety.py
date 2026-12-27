import os
import re
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock


ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

import server  # noqa: E402
from culler import actions  # noqa: E402
from culler import history as hist_module  # noqa: E402
from culler import project as project_module  # noqa: E402
from culler.actions import ActionError, ActionRunner  # noqa: E402


class TransferSafetyTests(unittest.TestCase):
    def test_same_size_corrupt_copy_never_removes_source(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            source = root / "source"
            destination = root / "destination"
            source.mkdir()
            destination.mkdir()
            original = source / "IMG_9001.JPG"
            original.write_bytes(b"important-photo-bytes")

            # 模拟跨磁盘复制后的内容校验失败。即使目标大小相同，来源也必须保留，
            # 不完整的目标副本则必须清掉。
            with mock.patch.object(actions, "_same_volume", return_value=False), \
                    mock.patch.object(actions, "same_file_contents", return_value=False):
                with self.assertRaisesRegex(ActionError, "内容不一致"):
                    actions.transfer(str(original), str(destination))

            self.assertEqual(original.read_bytes(), b"important-photo-bytes")
            self.assertFalse((destination / original.name).exists())

    def test_multi_file_move_rolls_back_when_later_file_fails(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            source = root / "source"
            destination = root / "destination"
            source.mkdir()
            destination.mkdir()
            first = source / "IMG_9003.JPG"
            second = source / "IMG_9003.RAF"
            first.write_bytes(b"jpeg")
            second.write_bytes(b"raw")
            files = [
                {"path": str(first), "name": first.name, "kind": "jpg", "size": 4},
                {"path": str(second), "name": second.name, "kind": "raw", "size": 3},
            ]
            real_transfer = actions.transfer
            calls = 0

            def fail_second(src, dest, allow_rename=True):
                nonlocal calls
                calls += 1
                if calls == 2:
                    raise ActionError("模拟第二个文件失败")
                return real_transfer(src, dest, allow_rename)

            with mock.patch.object(actions, "transfer", side_effect=fail_second):
                with self.assertRaisesRegex(ActionError, "第二个文件失败"):
                    ActionRunner().move({"id": "g", "stem": "IMG_9003"}, files,
                                        str(destination))

            self.assertEqual(first.read_bytes(), b"jpeg")
            self.assertEqual(second.read_bytes(), b"raw")
            self.assertEqual(list(destination.iterdir()), [])

    def test_purge_only_counts_fully_completed_groups(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            existing = root / "one.jpg"
            missing = root / "missing.raw"
            existing.write_bytes(b"one")
            plan = [{
                "item": "group-1", "stem": "one",
                "files": [
                    {"path": str(existing), "name": existing.name,
                     "kind": "jpg", "size": 3},
                    {"path": str(missing), "name": missing.name,
                     "kind": "raw", "size": 7},
                ],
            }]
            result = ActionRunner().purge(plan)

            self.assertEqual(result["count"], 1)
            self.assertEqual(result["groups"], 0)
            self.assertEqual(result["bytes"], 3)
            self.assertEqual(result["failed"][0]["kind"], "raw")


class StaticAssetSafetyTests(unittest.TestCase):
    def test_no_browser_entry(self):
        handler = object.__new__(server.Handler)
        handler._err = lambda msg, status: status
        for path in ("/", "/index.html", "/web/app.js"):
            handler.path = path
            self.assertEqual(handler.do_GET(), 404)

    def test_only_exact_local_origins_are_trusted(self):
        self.assertTrue(server._local_http_endpoint("http://localhost:8830"))
        self.assertTrue(server._local_http_endpoint("127.0.0.1:8830"))
        self.assertFalse(server._local_http_endpoint("http://localhost.evil:8830"))
        self.assertFalse(server._local_http_endpoint("https://localhost:8830"))


class ReleaseScriptTests(unittest.TestCase):
    def test_public_build_entry_uses_the_single_safe_builder(self):
        public = (ROOT / "构建APP.command").read_text(encoding="utf-8")

        self.assertNotIn('rm -rf "$APP"', public)
        version = re.search(r"<key>CFBundleShortVersionString</key><string>(1\.\d+(?:\.\d+)?)</string>", public)
        self.assertIsNotNone(version)
        readme = (ROOT / "README.md").read_text(encoding="utf-8")
        self.assertTrue(readme.splitlines()[0].endswith(" " + version.group(1)))
        self.assertIn(f"PhotoCuller-{version.group(1)}-source.zip", readme)
        # 独立公开版从 1.0（构建号 1）开始。
        self.assertRegex(public, r"<key>CFBundleVersion</key><string>[1-9]\d*</string>")
        self.assertIn("previous.app", public)
        self.assertIn('[ -f app/AppIcon.icns ]', public)


class PartialPurgeTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.base = Path(self.tmp.name)
        self.patchers = [
            mock.patch.object(project_module, "PROJECT_DIR", str(self.base / "projects")),
            mock.patch.object(server.C, "CONFIG_DIR", str(self.base)),
            mock.patch.object(server.C, "CONFIG_PATH", str(self.base / "config.json")),
            mock.patch.object(hist_module, "HISTORY_PATH", str(self.base / "history.json")),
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

    def test_failed_format_remains_marked_for_retry(self):
        source = self.base / "source"
        source.mkdir()
        jpg = source / "IMG_9002.JPG"
        raw = source / "IMG_9002.RAF"
        jpg.write_bytes(b"jpeg")
        raw.write_bytes(b"raw-data")
        server.session.load(str(source), True)
        item = server.session.items[0]
        item["trash"] = ["jpg", "raw"]
        server.session.sync(item)

        real_remove = os.remove

        def remove_except_raw(path):
            if str(path).lower().endswith(".raf"):
                raise PermissionError("RAW 正在被其它程序使用")
            return real_remove(path)

        with mock.patch.object(actions.os, "remove", side_effect=remove_except_raw):
            result = self.handler._api_post(
                "/api/trash/confirm", {"confirm": "删除", "mode": "permanent", "expect_files": 2})

        self.assertFalse(jpg.exists())
        self.assertTrue(raw.exists())
        self.assertEqual(item["trash"], ["raw"])
        self.assertEqual(result["trash"]["files"], 1)
        self.assertEqual(len(result["failed"]), 1)
        self.assertEqual(result["groups"], 0)

    def test_invalid_expected_file_count_is_a_client_error(self):
        source = self.base / "source"
        source.mkdir()
        photo = source / "IMG_9004.JPG"
        photo.write_bytes(b"jpeg")
        server.session.load(str(source), True)
        item = server.session.items[0]
        item["trash"] = ["jpg"]
        server.session.sync(item)
        responses = []
        self.handler._json = lambda obj, code=200: responses.append((obj, code))

        self.handler._api_post(
            "/api/trash/confirm", {"confirm": "删除", "mode": "permanent", "expect_files": "not-a-number"})

        self.assertEqual(len(responses), 1)
        result, code = responses[0]
        self.assertEqual(code, 400)
        self.assertFalse(result["ok"])
        self.assertIn("清单", result["error"])
        self.assertTrue(photo.exists())

        for bad in (1.5, True, [], {}):
            with self.subTest(bad=bad):
                responses.clear()
                self.handler._api_post(
                    "/api/trash/confirm", {"confirm": "删除", "mode": "permanent", "expect_files": bad})
                self.assertEqual(responses[0][1], 400)
                self.assertTrue(photo.exists())


if __name__ == "__main__":
    unittest.main()
