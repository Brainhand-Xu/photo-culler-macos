"""Photos 保留只记项目状态，不触碰原片或工作副本。"""
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import server
from culler import project as project_module


class PhotoKeepTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.asset = self.root / "0123456789abcdef"
        self.asset.mkdir()
        self.photo = self.asset / "IMG_1.HEIC"
        self.photo.write_bytes(b"unchanged photo copy")
        self.old_session = server.session
        self.addCleanup(setattr, server, "session", self.old_session)
        project_dir_patch = mock.patch.object(project_module, "PROJECT_DIR", str(self.root / "projects"))
        project_dir_patch.start()
        self.addCleanup(project_dir_patch.stop)
        self.session = server.session = server.Session()
        self.session.root = str(self.root)
        self.session.photos_only = True
        self.session.project = project_module.Project(str(self.root))
        self.item = {"id": "photo-1", "stem": "IMG_1", "day": "2026-09-23",
                     "status": "live", "trash": [], "assign": None, "kept": False,
                     "log": [], "files": [{"path": str(self.photo)}]}
        self.session.items = [self.item]
        self.session.index = {self.item["id"]: self.item}
        self.history = mock.patch.object(server.HIST, "record")
        self.history_record = self.history.start()
        self.addCleanup(self.history.stop)
        self.config = mock.patch.object(server.C, "load", return_value={"source_kind": "photos"})
        self.config.start()
        self.addCleanup(self.config.stop)
        self.handler = object.__new__(server.Handler)

    def test_keep_stays_visible_persists_and_can_be_unkept(self):
        original = self.photo.read_bytes()
        record = self.handler._keep_photo(self.item)
        self.session.sync(self.item)
        self.assertEqual(record["op"], "keep")
        self.assertTrue(record["undoable"])
        self.assertTrue(self.item["kept"])
        self.assertIn(self.item, self.session.items)
        self.assertEqual(self.photo.read_bytes(), original)
        self.assertTrue(project_module.Project(str(self.root)).kept_of(self.item["id"]))
        self.assertTrue(server._event_can_undo(self.session.project.event(record["event_id"])))
        with mock.patch.object(server.HIST, "card_stats", return_value={"kept": 1}), \
             mock.patch.object(server.HIST, "sync_progress"):
            self.session.note_progress()
        self.assertEqual(self.session.project.trend[-1][1:], [1, 1],
                         "kept photos must not be counted twice while they remain visible")

        undone = self.handler._keep_photo(self.item, keep=False)
        self.session.sync(self.item)
        self.assertEqual(undone["op"], "unkeep")
        self.assertFalse(project_module.Project(str(self.root)).kept_of(self.item["id"]))
        self.assertEqual(self.photo.read_bytes(), original)
        self.assertEqual([call.kwargs["kept"] for call in self.history_record.call_args_list], [1, -1])

    def test_log_undo_restores_keep_marker_without_touching_photo(self):
        record = self.handler._keep_photo(self.item)
        self.session.sync(self.item)
        self.handler._json = lambda payload: payload
        with mock.patch.object(server.S, "refresh_item"), \
             mock.patch.object(self.session, "note_progress"), \
             mock.patch.object(self.session, "brief", return_value={"id": self.item["id"], "kept": False}), \
             mock.patch.object(self.session, "save_plan", return_value=([], {})), \
             mock.patch.object(self.session, "trash_plan", return_value=([], {})), \
             mock.patch.object(self.session, "archive_stats", return_value={}), \
             mock.patch.object(server.runner, "summary", return_value={}), \
             mock.patch.object(server, "volume_free", return_value={}):
            result = self.handler._undo_log_event({"event_id": record["event_id"]})
        self.assertTrue(result["ok"])
        self.assertFalse(self.item["kept"])
        self.assertFalse(server._event_can_undo(self.session.project.event(record["event_id"])))
        self.assertEqual(self.photo.read_bytes(), b"unchanged photo copy")
        self.assertEqual([call.kwargs["kept"] for call in self.history_record.call_args_list], [1, -1])

    def test_k_toggle_restores_the_previous_trash_choice(self):
        self.item["trash"] = ["jpg"]
        self.handler._keep_photo(self.item)
        self.assertEqual(self.item["trash"], [])
        self.handler._keep_photo(self.item, keep=False)
        self.assertEqual(self.item["trash"], ["jpg"])
        self.assertFalse(self.item["kept"])


if __name__ == "__main__":
    unittest.main()
