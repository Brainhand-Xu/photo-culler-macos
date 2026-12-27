"""006 · 按格式分别决定去向（后端验收测试）。

概览要让 RAW 和 JPG 各走各的：
- route 可以只把一种格式送进「两者都收」的候选文件夹；
- unassign 可以只撤回一种格式的归类，并且能从日志撤销；
- 照片列表要带上每种格式各自的大小，界面才能算「这些 RAW 共多大」。
不带新参数时，所有旧行为保持不变。
"""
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
from culler.actions import ActionError, ActionRunner  # noqa: E402

JPG_BYTES = b"j" * 13
RAW_BYTES = b"r" * 100


class FormatLaneTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        base = Path(self.tmp.name)
        self.patchers = [
            mock.patch.object(project_module, "PROJECT_DIR", str(base / "projects")),
            mock.patch.object(server.C, "CONFIG_DIR", str(base)),
            mock.patch.object(server.C, "CONFIG_PATH", str(base / "config.json")),
            mock.patch.object(hist_module, "HISTORY_PATH", str(base / "history.json")),
        ]
        for patcher in self.patchers:
            patcher.start()
            self.addCleanup(patcher.stop)
        self.old_session = server.session
        self.old_runner = server.runner
        self.addCleanup(self._restore_globals)
        server.session = server.Session()
        server.runner = ActionRunner()

        self.source = base / "source"
        self.source.mkdir()
        (self.source / "IMG_0001.JPG").write_bytes(JPG_BYTES)
        (self.source / "IMG_0001.ARW").write_bytes(RAW_BYTES)
        (self.source / "IMG_0001.XMP").write_bytes(b"sidecar")
        (self.source / "IMG_0002.JPG").write_bytes(b"x" * 7)     # 只有 JPG 的一组
        server.session.load(str(self.source), True)
        by_stem = {it["stem"]: it for it in server.session.items}
        self.item = by_stem["IMG_0001"]
        self.jpg_only = by_stem["IMG_0002"]
        self.destinations = []
        for name, scope in (("Tokyo JPG", "jpg"), ("Tokyo RAW", "raw"),
                            ("Yokohama", "both"), ("Archive RAW", "raw")):
            path = base / name
            path.mkdir()
            self.destinations.append({"name": name, "path": str(path), "scope": scope})
        server.session.project.set_destinations(self.destinations)
        self.handler = object.__new__(server.Handler)
        # 直接拿到 _do_action / _undo_log_event 想回给网页的内容，不走 HTTP
        self.handler._json = lambda obj, code=200: obj
        self.handler._err = lambda msg, code=400: {"ok": False, "error": str(msg)}

    def _restore_globals(self):
        server.session = self.old_session
        server.runner = self.old_runner

    def _path(self, slot):
        return self.destinations[slot]["path"]

    def _route(self, slot, item=None, **extra):
        item = item or self.item
        body = {"slot": slot}
        body.update(extra)
        result = self.handler._route_to_destination(item, body, server.C.load())
        server.session.sync(item)
        return result

    def _moves(self, item=None):
        asg = (item or self.item).get("assign") or {}
        return dict(asg.get("moves") or [])

    # ── A. route 只送一种格式 ─────────────────────────────────────────

    def test_both_folder_takes_only_jpg_when_asked(self):
        result = self._route(2, kinds=["jpg"])
        self.assertEqual(result["kinds"], ["jpg"])
        self.assertEqual(self._moves(), {"jpg": self._path(2)})
        self.assertEqual(self.item["assign"]["labels"], {"jpg": "Yokohama"})
        self.assertTrue(result["event_id"])

    def test_both_folder_takes_only_raw_and_keeps_existing_jpg_route(self):
        self._route(0)                                   # JPG → Tokyo JPG
        self._route(2, kinds=["raw"])                    # RAW → Yokohama（两者都收）
        self.assertEqual(self._moves(), {"jpg": self._path(0), "raw": self._path(2)})
        self.assertEqual(self.item["assign"]["labels"],
                         {"jpg": "Tokyo JPG", "raw": "Yokohama"})

    def test_kinds_with_both_formats_matches_old_behaviour(self):
        result = self._route(2, kinds=["jpg", "raw"])
        self.assertEqual(set(result["kinds"]), {"jpg", "raw"})
        self.assertEqual(self._moves(), {
            "jpg": self._path(2), "raw": self._path(2), "sidecar": self._path(2)})

    def test_no_kinds_keeps_old_behaviour(self):
        self._route(2)
        self.assertEqual(self._moves(), {
            "jpg": self._path(2), "raw": self._path(2), "sidecar": self._path(2)})

    def test_route_one_kind_only_takes_that_kind_out_of_trash(self):
        self.handler._mark_trash(self.item, "both")
        server.session.sync(self.item)
        self._route(2, kinds=["raw"])
        self.assertNotIn("raw", self.item["trash"])
        self.assertIn("jpg", self.item["trash"])
        self.assertEqual(self._moves(), {"raw": self._path(2)})

    # 故意出错：文件夹不收这种格式
    def test_error_folder_does_not_take_that_format(self):
        with self.assertRaisesRegex(ActionError, "只收 RAW"):
            self._route(1, kinds=["jpg"])
        with self.assertRaisesRegex(ActionError, "只收 JPG"):
            self._route(0, kinds=["raw"])
        self.assertIsNone(self.item.get("assign"))

    # 故意出错：格式写错
    def test_error_bad_kinds_value(self):
        for bad in (["video"], ["sidecar"], [], "jpg", ["jpg", "foo"], [None], {"jpg": 1}):
            with self.subTest(kinds=bad):
                with self.assertRaisesRegex(ActionError, "格式不对"):
                    self._route(2, kinds=bad)
        self.assertIsNone(self.item.get("assign"))

    # 故意出错：这一组根本没有这种格式
    def test_error_group_has_no_such_format(self):
        with self.assertRaisesRegex(ActionError, "没有 RAW"):
            self._route(2, item=self.jpg_only, kinds=["raw"])
        self.assertIsNone(self.jpg_only.get("assign"))

    def test_do_action_passes_kinds_to_route(self):
        out = self.handler._do_action({"id": self.item["id"], "op": "route",
                                       "slot": 2, "kinds": ["raw"]})
        self.assertTrue(out["ok"])
        self.assertEqual(self._moves(), {"raw": self._path(2)})
        self.assertEqual(out["item"]["raw_size"], len(RAW_BYTES))

    # ── B. unassign 只撤回一种格式 ───────────────────────────────────

    def test_unassign_one_kind_keeps_the_other(self):
        self._route(2)
        rec = self.handler._unassign(self.item, ["jpg"])
        server.session.sync(self.item)
        self.assertEqual(self._moves(), {"raw": self._path(2)})     # 附属文件不再跟着
        self.assertEqual(self.item["assign"]["labels"], {"raw": "Yokohama"})
        self.assertEqual(rec["kinds"], ["jpg"])
        self.assertTrue(rec["undoable"])
        self.assertTrue(rec["event_id"])

    def test_unassign_last_kind_clears_assignment(self):
        self._route(1)                                    # 只有 RAW → Tokyo RAW
        self.handler._unassign(self.item, ["raw"])
        server.session.sync(self.item)
        self.assertIsNone(self.item.get("assign"))

    def test_unassign_one_kind_can_be_undone_from_log(self):
        self._route(2)
        rec = self.handler._unassign(self.item, ["raw"])
        server.session.sync(self.item)
        self.assertEqual(self._moves(), {"jpg": self._path(2)})
        self.handler._undo_log_event({"event_id": rec["event_id"]})
        self.assertEqual(self._moves(), {
            "jpg": self._path(2), "raw": self._path(2), "sidecar": self._path(2)})

    def test_unassign_without_kinds_keeps_old_behaviour(self):
        self._route(2)
        self.handler._unassign(self.item)
        self.assertIsNone(self.item.get("assign"))

    def test_do_action_passes_kinds_to_unassign(self):
        self._route(2)
        out = self.handler._do_action({"id": self.item["id"], "op": "unassign",
                                       "kinds": ["jpg"]})
        self.assertTrue(out["ok"])
        self.assertEqual(self._moves(), {"raw": self._path(2)})

    # 故意出错：这种格式本来就没归类
    def test_error_unassign_kind_that_is_not_assigned(self):
        self._route(0)                                    # 只有 JPG 归类了
        before = dict(self._moves())
        with self.assertRaisesRegex(ActionError, "RAW 还没有归类"):
            self.handler._unassign(self.item, ["raw"])
        self.assertEqual(self._moves(), before)

    # 故意出错：格式写错
    def test_error_unassign_bad_kinds(self):
        self._route(2)
        for bad in (["video"], ["sidecar"], [], "raw", ["raw", "x"]):
            with self.subTest(kinds=bad):
                with self.assertRaisesRegex(ActionError, "格式不对"):
                    self.handler._unassign(self.item, bad)
        self.assertEqual(set(self._moves()), {"jpg", "raw", "sidecar"})

    # ── C. 每种格式各自的大小 ────────────────────────────────────────

    def test_brief_reports_size_per_format(self):
        brief = server.session.brief(self.item)
        self.assertEqual(brief["jpg_size"], len(JPG_BYTES))
        self.assertEqual(brief["raw_size"], len(RAW_BYTES))
        self.assertEqual(brief["size"], len(JPG_BYTES) + len(RAW_BYTES) + len(b"sidecar"))
        only = server.session.brief(self.jpg_only)
        self.assertEqual(only["jpg_size"], 7)
        self.assertEqual(only["raw_size"], 0)


if __name__ == "__main__":
    unittest.main()
