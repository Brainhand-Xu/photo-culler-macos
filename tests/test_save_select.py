"""保存时只搬选中的文件夹（任务 004 验收测试）。

场景：两个候选文件夹 A、B，三组照片：
  IMG_1  JPG → A
  IMG_2  JPG → B
  IMG_3  JPG → A，RAW → B（同一组拆到两个文件夹）
"""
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
from culler.actions import ActionError, ActionRunner  # noqa: E402


class SaveSelectedDestinationsTests(unittest.TestCase):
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

        self.src = self.base / "source"
        self.a = self.base / "A"
        self.b = self.base / "B"
        for d in (self.src, self.a, self.b):
            d.mkdir()
        for name in ("IMG_1.JPG", "IMG_2.JPG", "IMG_3.JPG", "IMG_3.NEF"):
            (self.src / name).write_bytes(name.encode())
        server.session.load(str(self.src), True)
        self.items = {it["stem"]: it for it in server.session.items}
        self._assign("IMG_1", [["jpg", str(self.a)]], {"jpg": "A"})
        self._assign("IMG_2", [["jpg", str(self.b)]], {"jpg": "B"})
        self._assign("IMG_3", [["jpg", str(self.a)], ["raw", str(self.b)]],
                     {"jpg": "A", "raw": "B"})

    def _restore_globals(self):
        server.session = self.old_session
        server.runner = self.old_runner

    def _assign(self, stem, moves, labels):
        item = self.items[stem]
        item["assign"] = {
            "preset": "/".join(sorted(set(labels.values()))), "at": 1.0,
            "moves": moves, "labels": dict(labels),
            "slots": {k: (1 if v == "A" else 2) for k, v in labels.items()},
            "bytes": sum(f["size"] for k, _d in moves for f in item[k]),
        }
        server.session.sync(item)

    def _pending_paths(self, pending):
        return sorted(d["path"] for d in pending["destinations"])

    # ── 正常路径 ──────────────────────────────────────────────

    def test_only_selected_folder_is_moved(self):
        r = self.handler._api_post("/api/save", {"dests": [str(self.a)]})
        self.assertEqual(r["groups"], 2)
        self.assertEqual(r["saved"], 2)
        self.assertTrue((self.a / "IMG_1.JPG").exists())
        self.assertTrue((self.a / "IMG_3.JPG").exists())
        # B 的文件一个都没动
        self.assertTrue((self.src / "IMG_2.JPG").exists())
        self.assertTrue((self.src / "IMG_3.NEF").exists())
        self.assertEqual(list(self.b.iterdir()), [])

        self.assertIsNone(self.items["IMG_1"]["assign"])
        self.assertEqual(self.items["IMG_2"]["assign"]["moves"], [["jpg", str(self.b)]])
        # 拆开的那组：只剩 RAW → B 还待保存，标签和槽位也只留 raw
        rest = self.items["IMG_3"]["assign"]
        self.assertEqual(rest["moves"], [["raw", str(self.b)]])
        self.assertEqual(sorted(rest["labels"]), ["raw"])
        self.assertEqual(sorted(rest["slots"]), ["raw"])
        self.assertEqual(rest["bytes"], len(b"IMG_3.NEF"))

        self.assertEqual(r["pending"]["groups"], 2)
        self.assertEqual(self._pending_paths(r["pending"]), [str(self.b)])

    def test_partial_assign_is_persisted(self):
        self.handler._api_post("/api/save", {"dests": [str(self.a)]})
        stored = server.session.project.assign_of(self.items["IMG_3"]["id"])
        self.assertEqual(stored["moves"], [["raw", str(self.b)]])
        self.assertIsNone(server.session.project.assign_of(self.items["IMG_1"]["id"]))

    def test_second_save_finishes_the_rest(self):
        self.handler._api_post("/api/save", {"dests": [str(self.a)]})
        r = self.handler._api_post("/api/save", {"dests": [str(self.b)]})
        self.assertEqual(r["groups"], 2)
        self.assertEqual(r["pending"]["groups"], 0)
        self.assertTrue((self.b / "IMG_2.JPG").exists())
        self.assertTrue((self.b / "IMG_3.NEF").exists())
        for it in self.items.values():
            self.assertIsNone(it["assign"])

    def test_without_dests_saves_everything(self):
        r = self.handler._api_post("/api/save", {})
        self.assertEqual(r["groups"], 3)
        self.assertEqual(r["saved"], 4)
        self.assertEqual(r["pending"]["groups"], 0)

    def test_selecting_all_folders_equals_saving_everything(self):
        r = self.handler._api_post("/api/save", {"dests": [str(self.a), str(self.b)]})
        self.assertEqual(r["groups"], 3)
        self.assertEqual(r["pending"]["groups"], 0)

    def test_undo_partial_save_restores_full_assignment(self):
        self.handler._api_post("/api/save", {"dests": [str(self.a)]})
        event = next(e for e in reversed(server.session.project.events)
                     if e.get("op") == "save" and e.get("undo"))
        self.handler._undo_log_event({"event_id": event["id"]})
        self.assertTrue((self.src / "IMG_1.JPG").exists())
        self.assertTrue((self.src / "IMG_3.JPG").exists())
        it3 = server.session.index[self.items["IMG_3"]["id"]]
        self.assertEqual(len(it3["assign"]["moves"]), 2)
        _plan, pending = server.session.save_plan()
        self.assertEqual(pending["groups"], 3)

    def test_conflict_in_unselected_folder_does_not_block(self):
        (self.b / "IMG_2.JPG").write_bytes(b"something else")
        # 没给冲突处理方式；冲突只在 B，这次只存 A，应当直接成功
        r = self.handler._api_post("/api/save", {"dests": [str(self.a)]})
        self.assertEqual(r["groups"], 2)
        self.assertEqual(r["skipped"], 0)

    def test_conflict_in_selected_folder_still_requires_choice(self):
        (self.a / "IMG_1.JPG").write_bytes(b"something else")
        with self.assertRaisesRegex(ActionError, "选择处理方式"):
            self.handler._api_post("/api/save", {"dests": [str(self.a)]})
        self.assertTrue((self.src / "IMG_1.JPG").exists())

    # ── 故意出错 ──────────────────────────────────────────────

    def test_empty_selection_is_rejected_and_moves_nothing(self):
        with self.assertRaisesRegex(ActionError, "至少选择一个文件夹"):
            self.handler._api_post("/api/save", {"dests": []})
        self.assertEqual(len(list(self.src.iterdir())), 4)
        _plan, pending = server.session.save_plan()
        self.assertEqual(pending["groups"], 3)

    def test_unknown_folder_is_rejected_and_moves_nothing(self):
        with self.assertRaisesRegex(ActionError, "至少选择一个文件夹"):
            self.handler._api_post("/api/save", {"dests": [str(self.base / "nope")]})
        self.assertEqual(len(list(self.src.iterdir())), 4)

    def test_bad_dests_type_is_rejected(self):
        with self.assertRaises(ActionError):
            self.handler._api_post("/api/save", {"dests": str(self.a)})
        self.assertEqual(len(list(self.src.iterdir())), 4)

    def test_failed_job_in_selection_keeps_its_move(self):
        # A 在保存前被删掉：这次选 A，A 的那部分失败，归类标记必须原样留着
        for f in self.a.iterdir():
            f.unlink()
        self.a.rmdir()
        r = self.handler._api_post("/api/save", {"dests": [str(self.a)]})
        self.assertEqual(r["groups"], 0)
        self.assertTrue(r["failed"])
        self.assertEqual(self.items["IMG_1"]["assign"]["moves"], [["jpg", str(self.a)]])
        self.assertEqual(len(self.items["IMG_3"]["assign"]["moves"]), 2)


if __name__ == "__main__":
    unittest.main()
