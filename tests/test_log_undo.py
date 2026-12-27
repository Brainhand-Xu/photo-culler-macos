import copy
import os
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
from culler import scanner as scanner  # noqa: E402
from culler.actions import ActionError, ActionRunner  # noqa: E402


class ActionUndoTests(unittest.TestCase):
    def test_undo_records_restores_exact_original_path(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            source = root / "source"
            dest = root / "dest"
            source.mkdir()
            dest.mkdir()
            original = source / "IMG_0001.JPG"
            original.write_bytes(b"photo-data")
            item = {"id": "item-1", "stem": "IMG_0001"}
            file_info = {"path": str(original), "name": original.name,
                         "kind": "jpg", "size": original.stat().st_size}

            runner = ActionRunner()
            rec = runner.move(item, [file_info], str(dest), "精选")
            landed = Path(rec["files"][0]["now"])
            self.assertFalse(original.exists())
            self.assertTrue(landed.exists())

            result = runner.undo_records([copy.deepcopy(rec)])
            self.assertEqual(result["files"], 1)
            self.assertEqual(original.read_bytes(), b"photo-data")
            self.assertFalse(landed.exists())

    def test_undo_refuses_to_overwrite_original_path(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            source = root / "source"
            dest = root / "dest"
            source.mkdir()
            dest.mkdir()
            original = source / "IMG_0002.JPG"
            original.write_bytes(b"old")
            info = {"path": str(original), "name": original.name,
                    "kind": "jpg", "size": 3}
            runner = ActionRunner()
            rec = runner.move({"id": "item-2", "stem": "IMG_0002"},
                              [info], str(dest), "精选")
            original.write_bytes(b"new-file")

            ok, reason = runner.can_undo_records([rec])
            self.assertFalse(ok)
            self.assertIn("同名文件", reason)
            with self.assertRaises(ActionError):
                runner.undo_records([rec])
            self.assertEqual(original.read_bytes(), b"new-file")
            self.assertTrue(Path(rec["files"][0]["now"]).exists())


class LogUndoTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        base = Path(self.tmp.name)
        self.projects = base / "projects"
        self.config = base / "config.json"
        self.patchers = [
            mock.patch.object(project_module, "PROJECT_DIR", str(self.projects)),
            mock.patch.object(server.C, "CONFIG_DIR", str(base)),
            mock.patch.object(server.C, "CONFIG_PATH", str(self.config)),
            # 跨卡累计账本也必须隔离：HISTORY_PATH 是 import 时就算好的常量，
            # 只patch CONFIG_DIR 拦不住它 —— 不隔离的话每跑一次测试，
            # 都会往用户真实的 history.json 里塞一张临时目录当"用过的卡"。
            mock.patch.object(hist_module, "HISTORY_PATH",
                              str(base / "history.json")),
        ]
        for patcher in self.patchers:
            patcher.start()
            self.addCleanup(patcher.stop)
        self.old_session = server.session
        self.old_runner = server.runner
        self.addCleanup(self._restore_globals)
        server.session = server.Session()
        server.runner = ActionRunner()

    def _restore_globals(self):
        server.session = self.old_session
        server.runner = self.old_runner

    def _handler(self):
        handler = object.__new__(server.Handler)
        handler._json = lambda obj, code=200: obj
        return handler

    def _source(self, name="IMG_1001.JPG"):
        root = Path(self.tmp.name) / "source"
        root.mkdir(exist_ok=True)
        (root / name).write_bytes(b"jpeg-placeholder")
        server.session.load(str(root), True)
        return root, server.session.items[0]

    def test_metadata_log_undo_restores_previous_state(self):
        _root, item = self._source()
        handler = self._handler()
        handler._mark_trash(item, "both")
        server.session.sync(item)
        event = next(e for e in server.session.project.events if e["op"] == "trash")
        self.assertTrue(server._event_can_undo(event))
        self.assertEqual(item["trash"], ["jpg"])

        response = handler._undo_log_event({"event_id": event["id"]})
        self.assertEqual(server.session.index[item["id"]]["trash"], [])
        self.assertTrue(event["undone"])
        self.assertIn("已撤销加入待删", response["message"])
        self.assertEqual(server.session.project.events[-1]["target"], event["id"])

    def test_old_log_cannot_overwrite_a_later_decision(self):
        _root, item = self._source("IMG_1002.JPG")
        handler = self._handler()
        handler._mark_trash(item, "both")
        server.session.sync(item)
        old = next(e for e in server.session.project.events if e["op"] == "trash")
        handler._unmark_trash(item, None)
        server.session.sync(item)

        self.assertFalse(server._event_can_undo(old))
        with self.assertRaises(ActionError):
            handler._undo_log_event({"event_id": old["id"]})

    def test_saved_files_can_be_undone_after_a_new_session(self):
        root, item = self._source("IMG_2001.JPG")
        dest = Path(self.tmp.name) / "selected"
        dest.mkdir()
        assign = {"preset": "精选", "at": 123.0,
                  "moves": [["jpg", str(dest)]], "bytes": item["jpg"][0]["size"]}
        item["assign"] = copy.deepcopy(assign)
        server.session.sync(item)
        before = server._full_item_state(item)

        rec = server.runner.move(item, list(item["jpg"]), str(dest), "精选")
        item["log"].append({"op": "move", "at": rec["at"], "preset": "精选",
                            "dest": str(dest), "slot": "精选", "kinds": ["jpg"]})
        item["assign"] = None
        scanner.refresh_item(item)
        server.session.project.add_freed(rec["bytes"])
        server.session.sync(item)
        event = server.session.project.add_event(
            "save", groups=1, files=1, bytes=rec["bytes"],
            undo={"type": "save", "moves": [server._persist_move(rec)],
                  "items": {item["id"]: {"before": before,
                                              "after": server._marker_state(item)}}})
        server.session.project.save()
        original = root / "IMG_2001.JPG"
        landed = Path(rec["files"][0]["now"])
        self.assertFalse(original.exists())
        self.assertTrue(landed.exists())

        # 模拟退出再打开：运行器撤销栈为空，来源目录里这一组也暂时扫描不到。
        server.session = server.Session()
        server.runner = ActionRunner()
        server.session.load(str(root), True)
        restored_event = server.session.project.event(event["id"])
        self.assertTrue(server._event_can_undo(restored_event))

        response = self._handler()._undo_log_event({"event_id": event["id"]})
        self.assertTrue(original.exists())
        self.assertFalse(landed.exists())
        restored = server.session.items[0]
        self.assertEqual(restored["assign"], assign)
        self.assertEqual(response["pending"]["groups"], 1)
        self.assertIn("1 个文件回到原位置", response["message"])


if __name__ == "__main__":
    unittest.main()
