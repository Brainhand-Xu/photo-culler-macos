"""历史账本拆分明细、内存缓存，以及“整块系统盘不能当来源”的保护。"""

import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock


ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

import server  # noqa: E402
from culler import history  # noqa: E402


class HistoryLedgerTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.base = Path(self.tmp.name)
        self.path = self.base / "history.json"
        patcher = mock.patch.object(history, "HISTORY_PATH", str(self.path))
        patcher.start()
        self.addCleanup(patcher.stop)
        self.card = str(self.base / "card" / "DCIM")
        self.other = str(self.base / "disk")

    def _legacy(self):
        key, other = history.card_key(self.card), history.card_key(self.other)
        return {
            "started": 1,
            "cards": {
                key: {"root": self.card, "label": "card/DCIM", "first": 1, "last": 5,
                      "sessions": 2, "filed": 1, "purged": 0, "kept": 0, "freed": 0,
                      "checked": 0, "daily": {},
                      "progress_items": {
                          "a": {"day": "2026-07-01", "state": "filed"},
                          "b": {"day": "2026-07-01", "state": "pending"}}},
                other: {"root": self.other, "label": "disk", "first": 1, "last": 2,
                        "sessions": 1, "filed": 0, "purged": 0, "kept": 0, "freed": 0,
                        "checked": 0, "daily": {},
                        "progress_items": {str(i): {"day": "2026-01-01", "state": "pending"}
                                           for i in range(500)}},
            },
            "daily": {},
        }

    def test_inline_ledgers_move_to_per_card_files_without_changing_summary(self):
        self.path.write_text(json.dumps(self._legacy()), encoding="utf-8")

        before = history.summary()
        on_disk = json.loads(self.path.read_text(encoding="utf-8"))

        for card in on_disk["cards"].values():
            self.assertNotIn("progress_items", card)
        ledger = self.base / "progress" / ("%s.json" % history.card_key(self.other))
        self.assertEqual(len(json.loads(ledger.read_text(encoding="utf-8"))["items"]), 500)
        self.assertEqual(history.summary(), before)
        # 旧账本原样备份一份，且只备份一次。
        backup = self.base / "history.backup-before-split.json"
        self.assertIn("progress_items", backup.read_text(encoding="utf-8"))
        progress = {c["root"]: c["progress"] for c in before["cards"]}
        self.assertEqual(progress[self.card]["done"], 1)
        self.assertEqual(progress[self.other]["total"], 500)
        for card in before["cards"]:
            self.assertNotIn("progress_summary", card)

    def test_single_row_sync_only_rewrites_that_cards_ledger(self):
        self.path.write_text(json.dumps(self._legacy()), encoding="utf-8")
        history.summary()                      # 触发迁移
        big = self.base / "progress" / ("%s.json" % history.card_key(self.other))
        big_mtime = big.stat().st_mtime_ns

        history.sync_progress(self.card, [
            {"id": "b", "day": "2026-07-01", "state": "trash", "status": "live"}])

        self.assertEqual(big.stat().st_mtime_ns, big_mtime)
        progress = {c["root"]: c["progress"] for c in history.summary()["cards"]}
        self.assertEqual(progress[self.card]["trash"], 1)
        self.assertEqual(progress[self.card]["left"], 0)
        # 全局账本里只剩聚合数字，不再带逐组明细。
        self.assertNotIn('"b"', self.path.read_text(encoding="utf-8"))

    def test_unchanged_file_is_served_from_memory_and_external_edits_are_seen(self):
        history.touch_card(self.card, items=3)
        with mock.patch.object(history, "_read_disk", wraps=history._read_disk) as reader:
            history.card_stats(self.card)
            history.summary()
            self.assertEqual(reader.call_count, 0)

            data = json.loads(self.path.read_text(encoding="utf-8"))
            data["cards"][history.card_key(self.card)]["filed"] = 42
            self.path.write_text(json.dumps(data) + " ", encoding="utf-8")
            self.assertEqual(history.card_stats(self.card)["filed"], 42)
            self.assertEqual(reader.call_count, 1)

    def test_clearing_a_card_also_removes_its_ledger_file(self):
        key = history.touch_card(self.card, items=1)
        history.sync_progress(self.card, [
            {"id": "a", "day": "2026-07-01", "state": "filed", "status": "live"}])
        ledger = self.base / "progress" / ("%s.json" % key)
        self.assertTrue(ledger.exists())

        history.reset_card(key)

        self.assertFalse(ledger.exists())
        self.assertEqual(history.summary()["cards"][0]["progress"]["total"], 0)

    def test_note_progress_only_syncs_the_changed_item(self):
        session = server.Session()
        session.root = self.card
        session.project = mock.Mock()
        session.items = [
            {"id": "one", "day": "2026-09-24", "status": "live", "jpg": [{}], "raw": [],
             "video": [], "trash": ["jpg"], "assign": None, "kept": False},
            {"id": "two", "day": "2026-09-24", "status": "live", "jpg": [{}], "raw": [],
             "video": [], "trash": [], "assign": None, "kept": False},
        ]
        with mock.patch.object(server.HIST, "card_stats", return_value={}), \
             mock.patch.object(server.HIST, "sync_progress") as sync:
            session.note_progress([session.items[0]])
        rows = sync.call_args.args[1]
        self.assertEqual([r["id"] for r in rows], ["one"])
        self.assertEqual(rows[0]["state"], "trash")
        session.project.note_progress.assert_called_once_with(1, 2)


class BroadSourceGuardTests(unittest.TestCase):
    def test_whole_disk_and_home_are_refused(self):
        self.assertTrue(server._too_broad_source("/"))
        self.assertTrue(server._too_broad_source(os.path.expanduser("~")))
        with tempfile.TemporaryDirectory() as tmp:
            self.assertEqual(server._too_broad_source(tmp), "")

    def test_scan_route_rejects_the_system_disk(self):
        handler = object.__new__(server.Handler)
        handler._err = lambda msg, code=400: {"error": str(msg), "code": code}
        with mock.patch.object(server.session, "load") as load:
            result = handler._api_post("/api/scan", {"dir": "/"})
        load.assert_not_called()
        self.assertIn("系统盘", result["error"])


class DisplayFixServerTests(unittest.TestCase):
    def test_rebuilt_trend_never_stamps_today_in_the_future(self):
        import time
        today = time.strftime("%Y-%m-%d")
        with mock.patch.object(server.HIST, "card_daily",
                               return_value=[("2026-01-02", 3, 1, 0), (today, 2, 0, 0)]):
            trend = server._rebuild_trend("/fixture/card", on_card_now=10)
        self.assertEqual([p[1] for p in trend], [4, 6])
        self.assertLessEqual(trend[-1][0], time.time() + 1)
        self.assertEqual(trend, sorted(trend))

    def test_preview_route_serves_the_peek_size_used_by_hover_cards(self):
        session = server.Session()
        session.index = {"g1": {"id": "g1", "jpg": [{"path": "/fixture/a.jpg"}], "raw": [], "video": []}}
        handler = object.__new__(server.Handler)
        with mock.patch.object(server, "session", session), \
             mock.patch.object(server.engine, "get", return_value="/fixture/peek.jpg") as get, \
             mock.patch.object(server.Handler, "_file", lambda self, path, ctype=None, cache=False: path):
            out = handler._api_get("/api/preview", {"id": ["g1"], "size": ["peek"]})
        self.assertEqual(out, "/fixture/peek.jpg")
        get.assert_called_once_with("/fixture/a.jpg", "peek")


if __name__ == "__main__":
    unittest.main()
