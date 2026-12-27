"""按格式归类的原子校验、视频和日志持久化回归。"""
import copy
import unittest
from unittest import mock

import server
from culler.actions import ActionError
from tests import test_format_lanes


class FormatLaneRegressionTests(unittest.TestCase):
    def setUp(self):
        self.case = test_format_lanes.FormatLaneTests()
        self.addCleanup(self.case.doCleanups)
        self.case.setUp()

    def assert_rejected_unchanged(self, item, action, message):
        project = server.session.project
        before = copy.deepcopy((item, project.items, project.events))
        with self.assertRaisesRegex(ActionError, message):
            action()
        self.assertEqual((item, project.items, project.events), before)

    def test_invalid_route_preserves_complete_item_and_project_state(self):
        c = self.case
        c._route(0)
        c.handler._mark_trash(c.item, "raw")
        server.session.sync(c.item)
        for bad in ([], "jpg", {}, [None], [True], [1], [["jpg"]],
                    [{"raw": 1}], ["raw", "video"]):
            with self.subTest(kinds=bad):
                self.assert_rejected_unchanged(
                    c.item, lambda: c._route(2, kinds=bad), "格式不对")
        self.assert_rejected_unchanged(
            c.item, lambda: c._route(1, kinds=["jpg"]), "「Tokyo RAW」只收 RAW")
        self.assert_rejected_unchanged(
            c.jpg_only, lambda: c._route(2, item=c.jpg_only, kinds=["jpg", "raw"]),
            "这一组没有 RAW 可以归类")

    def test_invalid_unassign_preserves_complete_item_and_project_state(self):
        c = self.case
        c._route(0)
        for bad in ([], "raw", {}, [None], [False], [["raw"]], [{"jpg": 1}]):
            with self.subTest(kinds=bad):
                self.assert_rejected_unchanged(
                    c.item, lambda: c.handler._unassign(c.item, bad), "格式不对")
        self.assert_rejected_unchanged(
            c.item, lambda: c.handler._unassign(c.item, ["jpg", "raw"]),
            "RAW 还没有归类")
        self.assert_rejected_unchanged(
            c.jpg_only, lambda: c.handler._unassign(c.jpg_only, ["jpg"]),
            "JPG 还没有归类")

    def test_duplicate_kinds_are_ordered_in_routes_and_unassign_events(self):
        c = self.case
        rec = c._route(2, kinds=["raw", "jpg", "raw", "jpg"])
        self.assertEqual(rec["kinds"], ["jpg", "raw"])
        before = copy.deepcopy(c.item["assign"])
        with mock.patch.object(server.session.project, "clear_assign", wraps=
                               server.session.project.clear_assign) as clear:
            rec = c.handler._unassign(c.item, ["raw", "raw"])
            clear.assert_not_called()
        event = server.session.project.event(rec["event_id"])
        self.assertEqual(event["kinds"], ["raw"])
        self.assertEqual(event["undo"]["before"]["assign"], before)
        self.assertEqual(event["undo"]["after"]["assign"], c.item["assign"])
        self.assertEqual(c.item["assign"]["slots"], {"jpg": 3})
        with mock.patch.object(server.session.project, "clear_assign", wraps=
                               server.session.project.clear_assign) as clear:
            rec = c.handler._unassign(c.item, ["jpg", "jpg"])
            clear.assert_called_once_with(c.item["id"])
        self.assertEqual(rec["kinds"], ["jpg"])
        self.assertIsNone(c.item["assign"])

    def test_explicit_null_keeps_legacy_route_and_unassign_results(self):
        c = self.case
        c._route(2, kinds=None)
        self.assertEqual(set(c._moves()), {"jpg", "raw", "sidecar"})
        rec = c.handler._unassign(c.item, None)
        self.assertFalse(rec["undoable"])
        self.assertNotIn("kinds", rec)
        self.assertNotIn("event_id", rec)
        self.assertIsNone(c.item["assign"])
        self.assertNotIn("kinds", server.session.project.events[-1])

    def test_video_uses_jpg_lane_size_and_sidecar_rules(self):
        c = self.case
        (c.source / "CLIP_0001.MOV").write_bytes(b"v" * 23)
        (c.source / "CLIP_0001.XMP").write_bytes(b"metadata")
        server.session.load(str(c.source), True)
        item = next(it for it in server.session.items if it["stem"] == "CLIP_0001")
        brief = server.session.brief(item)
        self.assertEqual(brief["jpg_size"], 23)
        self.assertEqual(brief["raw_size"], 0)
        self.assertEqual(brief["size"], 31)
        c.handler._mark_trash(item, "both")
        c._route(2, item=item, kinds=["jpg"])
        self.assertEqual(c._moves(item), {"jpg": c._path(2), "sidecar": c._path(2)})
        self.assertEqual(item["trash"], [])
        rec = c.handler._unassign(item, ["jpg"])
        self.assertIsNone(item["assign"])
        server.session.sync(item)
        c.handler._undo_log_event({"event_id": rec["event_id"]})
        self.assertEqual(c._moves(item), {"jpg": c._path(2), "sidecar": c._path(2)})


if __name__ == "__main__":
    unittest.main()
