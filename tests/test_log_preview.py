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
from culler import scanner  # noqa: E402
from culler.actions import ActionRunner  # noqa: E402


class LogPreviewTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        base = Path(self.tmp.name)
        self.patchers = [
            mock.patch.object(project_module, "PROJECT_DIR", str(base / "projects")),
            mock.patch.object(server.C, "CONFIG_DIR", str(base)),
            mock.patch.object(server.C, "CONFIG_PATH", str(base / "config.json")),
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

    def _source(self, name="IMG_4001.JPG"):
        root = Path(self.tmp.name) / "source"
        root.mkdir(exist_ok=True)
        photo = root / name
        photo.write_bytes(b"jpeg-placeholder")
        server.session.load(str(root), True)
        return root, photo, server.session.items[0]

    def _handler(self):
        handler = object.__new__(server.Handler)
        handler._json = lambda obj, code=200: obj
        return handler

    def test_live_photo_event_is_previewable_without_exposing_item_key(self):
        _root, photo, item = self._source()
        handler = self._handler()
        handler._mark_trash(item, "both")
        server.session.sync(item)
        event = next(e for e in server.session.project.events if e["op"] == "trash")

        self.assertEqual(event["item"], item["id"])
        self.assertEqual(server._log_preview_source(event), str(photo))

        response = handler._api_get("/api/log", {})
        public = next(e for e in response["events"] if e["id"] == event["id"])
        self.assertTrue(public["previewable"])
        self.assertNotIn("item", public)
        self.assertNotIn("undo", public)

    def test_event_tracks_photo_after_save_restart_and_physical_undo(self):
        root, original, item = self._source("IMG_4002.JPG")
        dest = Path(self.tmp.name) / "selected"
        dest.mkdir()
        before = server._marker_state(item)
        item["assign"] = {"preset": "精选", "at": 123.0,
                          "moves": [["jpg", str(dest)]],
                          "bytes": item["jpg"][0]["size"]}
        after = server._marker_state(item)
        action_event = server.session.project.add_event(
            "assign", item=item["id"], stem=item["stem"], day=item.get("day"),
            preset="精选", kinds=["jpg"],
            undo={"type": "item_state", "item": item["id"],
                  "before": before, "after": after})

        full_before = server._full_item_state(item)
        rec = server.runner.move(item, list(item["jpg"]), str(dest), "精选")
        item["assign"] = None
        scanner.refresh_item(item)
        server.session.sync(item)
        server.session.project.add_event(
            "save", groups=1, files=1, bytes=rec["bytes"],
            undo={"type": "save", "moves": [server._persist_move(rec)],
                  "items": {item["id"]: {"before": full_before,
                                          "after": server._marker_state(item)}}})
        server.session.project.save()
        landed = Path(rec["files"][0]["now"])
        self.assertFalse(original.exists())
        self.assertEqual(server._log_preview_source(action_event), str(landed))

        # 来源目录已经扫不到这张照片，重启后仍从保存日志找归档路径。
        server.session = server.Session()
        server.runner = ActionRunner()
        server.session.load(str(root), True)
        restored = server.session.project.event(action_event["id"])
        self.assertEqual(server._log_preview_source(restored), str(landed))

        # 文件精确搬回原位后，同一条日志会自动退回原路径。
        server.runner.undo_records([copy.deepcopy(rec)])
        self.assertTrue(original.exists())
        self.assertEqual(server._log_preview_source(restored), str(original))

    def test_missing_photo_is_not_advertised_as_previewable(self):
        _root, photo, item = self._source("IMG_4003.JPG")
        event = server.session.project.add_event(
            "trash", item=item["id"], stem=item["stem"], day=item.get("day"))
        photo.unlink()
        scanner.refresh_item(item)
        server.session.sync(item)

        self.assertEqual(server._log_preview_source(event), "")
        response = self._handler()._api_get("/api/log", {})
        public = next(e for e in response["events"] if e["id"] == event["id"])
        self.assertFalse(public["previewable"])

    def test_log_rows_link_back_to_photo_and_list_batch_members(self):
        root, original, item = self._source("IMG_4004.JPG")
        handler = self._handler()
        handler._mark_trash(item, "both")
        server.session.sync(item)
        trash_event = next(e for e in server.session.project.events if e["op"] == "trash")

        dest = Path(self.tmp.name) / "picked"
        dest.mkdir()
        full_before = server._full_item_state(item)
        rec = server.runner.move(item, list(item["jpg"]), str(dest), "精选")
        scanner.refresh_item(item)
        server.session.project.add_event(
            "save", groups=1, files=1, bytes=rec["bytes"],
            undo={"type": "save", "moves": [server._persist_move(rec)],
                  "items": {item["id"]: {"before": full_before,
                                          "after": server._marker_state(item)}}})

        events = {e["op"]: e for e in handler._api_get("/api/log", {})["events"]}
        # 照片还在当前来源里：给出页面里本来就有的 id，日志页才能跳回筛查
        self.assertEqual(events["trash"]["item_id"], item["id"])
        self.assertNotIn("item", events["trash"])
        # 保存事件列出搬走了哪些照片，成员预览从搬到的新位置取
        self.assertEqual(events["save"]["members"], [{"id": item["id"], "stem": "IMG_4004"}])
        self.assertEqual(events["save"]["member_total"], 1)
        save_event = server.session.project.event(events["save"]["id"])
        self.assertEqual(server._log_member_source(save_event, item["id"]),
                         rec["files"][0]["now"])
        self.assertEqual(server._log_member_source(save_event, "not-a-member"), "")

        # 时间线的缩略图尺寸
        with mock.patch.object(server.engine, "get", return_value=str(original)) as get, \
             mock.patch.object(server.Handler, "_file", lambda self, path, ctype=None, cache=False: path):
            handler._api_get("/api/log/preview", {"event_id": [trash_event["id"]], "size": ["thumb"]})
            self.assertEqual(get.call_args.args[1], "thumb")
            handler._api_get("/api/log/preview", {"event_id": [save_event["id"]],
                                                  "member": [item["id"]], "size": ["thumb"]})
            self.assertEqual(get.call_args.args[0], rec["files"][0]["now"])

    def test_purge_event_remembers_which_photos_were_deleted(self):
        _root, photo, item = self._source("IMG_4005.JPG")
        handler = self._handler()
        handler._mark_trash(item, "both")
        server.session.sync(item)
        handler._api_post("/api/trash/confirm", {"confirm": "删除", "mode": "permanent", "expect_files": 1})
        self.assertFalse(photo.exists())

        purge = next(e for e in server.session.project.events if e["op"] == "purge")
        self.assertEqual(purge["stems"], ["IMG_4005"])
        public = next(e for e in handler._api_get("/api/log", {})["events"] if e["op"] == "purge")
        self.assertEqual(public["members"], [{"id": "", "stem": "IMG_4005"}])
        self.assertNotIn("stems", public)


if __name__ == "__main__":
    unittest.main()
