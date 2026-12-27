"""选定目标保存的格式级失败、视频计数及单张撤销回归。"""
import copy
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import server
from culler import history as hist_module
from culler import project as project_module
from culler.actions import ActionError, ActionRunner


class SaveSelectionRegressionTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.base = Path(self.tmp.name)
        for target, name, value in (
                (project_module, "PROJECT_DIR", str(self.base / "projects")),
                (server.C, "CONFIG_DIR", str(self.base)),
                (server.C, "CONFIG_PATH", str(self.base / "config.json")),
                (hist_module, "HISTORY_PATH", str(self.base / "history.json")),
                (server, "session", server.Session()),
                (server, "runner", ActionRunner())):
            patcher = mock.patch.object(target, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)
        self.src = self.base / "source"
        self.a = self.base / "A"
        self.b = self.base / "B"
        for folder in (self.src, self.a, self.b):
            folder.mkdir()
        for name in ("IMG_1.JPG", "IMG_1.MOV", "IMG_1.NEF"):
            (self.src / name).write_bytes(name.encode())
        server.session.load(str(self.src), True)
        self.item = server.session.items[0]
        self.item["assign"] = server._build_assignment(
            self.item, {"jpg": str(self.a), "raw": str(self.b)},
            {"jpg": "A", "raw": "B"}, {"jpg": 1, "raw": 2}, at=1.0)
        server.session.sync(self.item)
        self.before = copy.deepcopy(self.item["assign"])
        self.handler = object.__new__(server.Handler)
        self.handler._json = lambda obj, code=200: obj

    def test_save_plan_filters_stats_and_keeps_video_with_jpg(self):
        plan, stats = server.session.save_plan([str(self.a)])
        self.assertEqual([j["kind"] for j in plan[0]["jobs"]], ["jpg"])
        self.assertEqual(stats["files"], 2)
        self.assertEqual(stats["bytes"], len(b"IMG_1.JPG") + len(b"IMG_1.MOV"))
        self.assertEqual([d["path"] for d in stats["destinations"]], [str(self.a)])
        self.assertEqual(self.item["assign"], self.before)

    def test_remaining_jpg_bytes_include_video_and_are_persisted_on_disk(self):
        result = self.handler._api_post("/api/save", {"dests": [str(self.b)]})
        self.assertEqual(result["saved"], 1)
        expected = copy.deepcopy(self.before)
        expected.update(moves=[["jpg", str(self.a)]], labels={"jpg": "A"},
                        slots={"jpg": 1}, bytes=len(b"IMG_1.JPG") + len(b"IMG_1.MOV"))
        self.assertEqual(self.item["assign"], expected)
        reloaded = project_module.Project(str(self.src))
        self.assertEqual(reloaded.assign_of(self.item["id"]), expected)

    def test_skip_keeps_incomplete_kind_and_removes_completed_kind(self):
        target = self.a / "IMG_1.JPG"
        target.write_bytes(b"existing different photo")
        result = self.handler._api_post("/api/save", {
            "dests": [str(self.a), str(self.b)], "conflict": "skip"})
        self.assertEqual(result["saved"], 2)  # MOV 与 RAW 成功，JPG 跳过。
        self.assertEqual(result["skipped"], 1)
        self.assertEqual(target.read_bytes(), b"existing different photo")
        self.assertTrue((self.src / "IMG_1.JPG").exists())
        self.assertEqual(self.item["assign"]["moves"], [["jpg", str(self.a)]])
        self.assertEqual(self.item["assign"]["labels"], {"jpg": "A"})
        self.assertEqual(self.item["assign"]["slots"], {"jpg": 1})
        self.assertEqual(self.item["assign"]["bytes"], len(b"IMG_1.JPG"))

    def test_failed_selected_kind_is_preserved_after_other_kind_succeeds(self):
        with mock.patch.object(server.runner, "move", wraps=server.runner.move) as move:
            real_move = move._mock_wraps

            def fail_raw(item, files, dest, label, **kwargs):
                if dest == str(self.b):
                    raise ActionError("模拟 RAW 搬运失败")
                return real_move(item, files, dest, label, **kwargs)

            move.side_effect = fail_raw
            result = self.handler._api_post("/api/save", {
                "dests": [str(self.a), str(self.b)]})
        self.assertEqual(result["saved"], 2)
        self.assertEqual(len(result["failed"]), 1)
        self.assertEqual(self.item["assign"]["moves"], [["raw", str(self.b)]])
        self.assertEqual(self.item["assign"]["bytes"], len(b"IMG_1.NEF"))
        self.assertTrue((self.src / "IMG_1.NEF").exists())

    def test_single_item_undo_unassigns_saved_part_and_keeps_unsaved_part(self):
        self.handler._api_post("/api/save", {"dests": [str(self.a)]})
        remaining = copy.deepcopy(self.item["assign"])
        self.assertEqual(remaining["moves"], [["raw", str(self.b)]])
        result = self.handler._api_post("/api/save/undo_item", {"id": self.item["id"]})
        self.assertTrue(result["ok"])
        self.assertEqual(self.item["assign"], remaining)
        self.assertEqual(server.session.project.assign_of(self.item["id"]), remaining)
        self.assertEqual(result["pending"]["files"], 1)
        self.assertTrue(all((self.src / name).exists()
                            for name in ("IMG_1.JPG", "IMG_1.MOV", "IMG_1.NEF")))
        self.assertEqual(list(self.a.iterdir()), [])

    def test_null_dests_is_rejected_before_any_move(self):
        with self.assertRaises(ActionError):
            self.handler._api_post("/api/save", {"dests": None})
        self.assertEqual(len(list(self.src.iterdir())), 3)
        self.assertEqual(self.item["assign"], self.before)


if __name__ == "__main__":
    unittest.main()
