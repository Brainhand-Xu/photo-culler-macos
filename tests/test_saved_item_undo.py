"""单张撤销保存只能搬回目标照片，且不能覆盖后来出现的文件。"""
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import server
from culler.actions import ActionError, ActionRunner


class FakeProject:
    def __init__(self, event):
        self.events = [event]
        self.freed = 0
        self.restored = {}

    def restore_item(self, item_id, state):
        self.restored[item_id] = state

    def add_event(self, op, **fields):
        event = {"id": "undo-event", "op": op, **fields}
        self.events.append(event)
        return event

    def mark_event_undone(self, event, by_event):
        event["undone"] = True
        event["undone_by"] = by_event["id"]


class FakeSession:
    def __init__(self, project, items, root):
        self.project = project
        self.root = str(root)
        self.index = {item["id"]: item for item in items}

    def get(self, item_id):
        if item_id not in self.index:
            raise ActionError("找不到这张照片")
        return self.index[item_id]


class SavedItemUndoTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        root = Path(self.temp.name)
        self.card = root / "card"
        self.dest = root / "dest"
        self.card.mkdir()
        self.dest.mkdir()
        runner = ActionRunner()
        items = []
        records = []
        states = {}
        for name in ("A", "B"):
            kind = "jpg" if name == "A" else "raw"
            photo = self.card / (name + (".JPG" if name == "A" else ".RAW"))
            photo.write_bytes(name.encode() * 8)
            item = {"id": name, "stem": name, "assign": None,
                    "trash": [], "kept": False, "log": []}
            rec = runner.move(item, [{"path": str(photo), "name": photo.name,
                                      "kind": kind, "size": 8}], str(self.dest), "精选")
            item["log"].append({"op": "move", "at": rec["at"], "kinds": [kind]})
            items.append(item)
            records.append(server._persist_move(rec))
            states[name] = {"before": {"assign": {"preset": "精选"},
                                       "trash": [], "log": []},
                            "after": server._marker_state(item)}
        event = {"id": "save-event", "op": "save",
                 "undo": {"type": "save", "moves": records, "items": states}}
        project = FakeProject(event)
        project.freed = 16
        self.event = event
        self.project = project
        self.runner_patch = mock.patch.object(server, "runner", runner)
        self.session_patch = mock.patch.object(server, "session", FakeSession(project, items, self.card))
        self.dupes_patch = mock.patch.object(server.DUPES, "invalidate")
        self.history_patch = mock.patch.object(server.HIST, "record")
        for patcher in (self.runner_patch, self.session_patch, self.dupes_patch,
                        self.history_patch):
            patcher.start()
            self.addCleanup(patcher.stop)

    def test_one_photo_only_does_not_undo_rest_of_save_batch(self):
        result = server._undo_saved_item("A")
        self.assertEqual(result["files"], 1)
        self.assertEqual((self.card / "A.JPG").read_bytes(), b"A" * 8)
        self.assertTrue((self.dest / "B.RAW").exists())
        self.assertFalse((self.card / "B.RAW").exists())
        self.assertEqual(self.project.freed, 8)
        server.HIST.record.assert_called_with(str(self.card), filed=-1, freed=-8)
        self.assertIsNone(self.project.restored["A"]["assign"])
        self.assertNotIn("A", self.event["undo"]["items"])
        self.assertIn("B", self.event["undo"]["items"])
        self.assertFalse(self.event.get("undone", False))

        server._undo_saved_item("B")
        self.assertEqual((self.card / "B.RAW").read_bytes(), b"B" * 8)
        self.assertTrue(self.event["undone"])

    def test_existing_origin_refuses_without_moving_anything(self):
        (self.card / "A.JPG").write_bytes(b"new photo")
        with self.assertRaisesRegex(ActionError, "原位置已有同名文件"):
            server._undo_saved_item("A")
        self.assertEqual((self.card / "A.JPG").read_bytes(), b"new photo")
        self.assertEqual((self.dest / "A.JPG").read_bytes(), b"A" * 8)
        self.assertEqual(self.project.restored, {})

    def test_changed_destination_refuses_without_moving_anything(self):
        (self.dest / "A.JPG").write_bytes(b"changed")
        with self.assertRaisesRegex(ActionError, "文件已变化"):
            server._undo_saved_item("A")
        self.assertFalse((self.card / "A.JPG").exists())
        self.assertEqual((self.dest / "A.JPG").read_bytes(), b"changed")
        self.assertEqual(self.project.restored, {})


if __name__ == "__main__":
    unittest.main()
