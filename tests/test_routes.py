# -*- coding: utf-8 -*-
"""归类去向的历史走向：按操作流水回放。"""
import os
import shutil
import sys
import tempfile
import time
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from culler import project as project_module
from culler.project import Project


class RoutesTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="routes-")
        project_module.PROJECT_DIR = os.path.join(self.tmp, "projects")
        os.makedirs(project_module.PROJECT_DIR)
        self.p = Project(os.path.join(self.tmp, "card"))
        self.p.save = lambda *a, **k: None      # 测的是回放，不测落盘
        self.t = 1000.0

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def ev(self, op, **kw):
        self.t += 10
        e = self.p.add_event(op, **kw)
        e["t"] = self.t
        return e

    def lanes_and_last(self):
        r = self.p.routes()
        return ([l["name"] for l in r["lanes"]],
                (r["points"][-1][1:] if r["points"] else []))

    def test_lane_colour_follows_the_slot_not_the_rank(self):
        # 一号槽只归了一组、二号槽归了两组：名次是二号在前，但槽位号要各归各的，
        # 前端按槽位配色，名次变来变去也不会把线的颜色换掉
        self.ev("assign", item="a", preset="精选", slot=1)
        self.ev("assign", item="b", preset="底片", slot=2)
        self.ev("assign", item="c", preset="底片", slot=2)
        lanes = {l["name"]: l["slot"] for l in self.p.routes()["lanes"]}
        self.assertEqual(lanes["精选"], 1)
        self.assertEqual(lanes["底片"], 2)
        self.assertEqual(lanes[Project.TRASH_LANE], 0)

    def test_two_destinations_accumulate(self):
        self.ev("assign", item="a", preset="精选")
        self.ev("assign", item="b", preset="精选")
        self.ev("assign", item="c", preset="底片")
        lanes, last = self.lanes_and_last()
        self.assertEqual(lanes, ["精选", "底片", Project.TRASH_LANE])
        self.assertEqual(last, [2, 1, 0])

    def test_reassign_moves_the_count_over(self):
        self.ev("assign", item="a", preset="精选")
        self.ev("assign", item="a", preset="底片")     # 改主意，换个文件夹
        lanes, last = self.lanes_and_last()
        self.assertEqual(dict(zip(lanes, last)), {"精选": 0, "底片": 1,
                                                  Project.TRASH_LANE: 0})

    def test_unassign_falls_back(self):
        self.ev("assign", item="a", preset="精选")
        self.ev("assign", item="b", preset="精选")
        self.ev("unassign", item="a")
        _lanes, last = self.lanes_and_last()
        self.assertEqual(last[0], 1)

    def test_trash_lane(self):
        self.ev("assign", item="a", preset="精选")
        self.ev("trash", item="b")
        self.ev("trash", item="c")
        self.ev("untrash", item="b")
        lanes, last = self.lanes_and_last()
        self.assertEqual(lanes[-1], Project.TRASH_LANE)
        self.assertEqual(last[-1], 1)

    def test_undone_events_are_skipped(self):
        self.ev("assign", item="a", preset="精选")
        bad = self.ev("assign", item="b", preset="精选")
        bad["undone"] = True
        self.ev("assign", item="c", preset="精选")
        _lanes, last = self.lanes_and_last()
        self.assertEqual(last[0], 2)

    def test_bulk_clears(self):
        self.ev("assign", item="a", preset="精选")
        self.ev("assign", item="b", preset="精选")
        self.ev("trash", item="c")
        self.ev("assign_clear", undo={"type": "bulk_item_state",
                                      "items": {"a": {}, "b": {}}})
        self.ev("trash_clear", undo={"type": "bulk_item_state", "items": {"c": {}}})
        _lanes, last = self.lanes_and_last()
        self.assertEqual(last, [0, 0])

    def test_save_and_purge_do_not_move_the_lines(self):
        self.ev("assign", item="a", preset="精选")
        self.ev("assign", item="b", preset="精选")
        self.ev("save", groups=2, files=4, bytes=100)
        self.ev("purge", groups=1, files=1, bytes=50)
        r = self.p.routes()
        self.assertEqual(len(r["points"]), 2)     # 保存和彻底删除不新增拐点
        self.assertEqual(r["points"][-1][1], 2)   # 搬走了也还算这个去向的

    def test_needs_two_points(self):
        self.ev("assign", item="a", preset="精选")
        self.assertEqual(self.p.routes(), {"lanes": [], "points": []})

    def test_only_four_lanes_by_default(self):
        # 候选文件夹一共四个槽，前端也只备了四套线型配色。
        # 名字更多时（槽位改过名之类）多出来的并进「其它」，绝不循环复用颜色
        for i, name in enumerate("ABCDEF"):
            for j in range(6 - i):
                self.ev("assign", item="%s%d" % (name, j), preset=name)
        names = [l["name"] for l in self.p.routes()["lanes"]]
        self.assertEqual(names, ["A", "B", "C", "D", "其它", Project.TRASH_LANE])

    def test_extra_destinations_merge_into_other(self):
        for i, name in enumerate("ABCDEFGH"):
            for j in range(8 - i):                # A 最多、H 最少
                self.ev("assign", item="%s%d" % (name, j), preset=name)
        r = self.p.routes(max_lanes=3)
        names = [l["name"] for l in r["lanes"]]
        self.assertEqual(names[:3], ["A", "B", "C"])
        self.assertEqual(names[3], "其它")
        self.assertEqual(names[-1], Project.TRASH_LANE)
        self.assertEqual([l["kind"] for l in r["lanes"]][-2:], ["other", "trash"])
        tail = dict(zip(names, r["points"][-1][1:]))
        self.assertEqual(tail["其它"], 5 + 4 + 3 + 2 + 1)     # D..H

    def test_thinning_keeps_both_ends(self):
        for i in range(500):
            self.ev("assign", item="i%d" % i, preset="精选")
        r = self.p.routes(max_points=40)
        self.assertLessEqual(len(r["points"]), 40)
        self.assertEqual(r["points"][0][1], 1)      # 第一笔
        self.assertEqual(r["points"][-1][1], 500)   # 最后一笔一定在

    def test_replay_is_fast_enough_for_every_keypress(self):
        for i in range(2000):
            self.ev("assign", item="i%d" % i, preset="精选")
        start = time.perf_counter()
        self.p.routes()
        self.assertLess(time.perf_counter() - start, 0.05)


if __name__ == "__main__":
    unittest.main()
