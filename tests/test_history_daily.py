import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock


ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from culler import history  # noqa: E402


class PerCardDailyHistoryTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.base = Path(self.tmp.name)
        self.source = self.base / "card" / "DCIM"
        self.source.mkdir(parents=True)
        patcher = mock.patch.object(history, "HISTORY_PATH",
                                    str(self.base / "history.json"))
        patcher.start()
        self.addCleanup(patcher.stop)

    def test_every_execution_day_stays_with_its_card(self):
        with mock.patch.object(history, "_today", return_value="2026-09-01"):
            history.touch_card(str(self.source), items=120)
            history.record(str(self.source), filed=9, freed=900, checked=4)
        with mock.patch.object(history, "_today", return_value="2026-09-03"):
            history.touch_card(str(self.source), items=80)
            history.record(str(self.source), filed=3, purged=2,
                           freed=500, checked=1)

        result = history.summary()
        self.assertEqual(len(result["cards"]), 1)
        card = result["cards"][0]
        self.assertEqual(card["items_seen"], 120)
        self.assertEqual(card["active_days"], 2)
        self.assertEqual([row["day"] for row in card["daily"]],
                         ["2026-09-03", "2026-09-01"])
        self.assertEqual(card["daily"][0], {
            "day": "2026-09-03", "filed": 3, "purged": 2,
            "kept": 0, "freed": 500, "checked": 1, "sessions": 1, "total": 5,
        })
        self.assertEqual(card["daily"][1]["sessions"], 1)
        self.assertEqual(result["totals"]["checked"], 5)

    def test_old_daily_rows_are_upgraded_without_losing_counts(self):
        key = history.card_key(str(self.source))
        legacy = {
            "started": 1,
            "cards": {key: {
                "root": str(self.source), "label": "card/DCIM",
                "first": 1, "last": 2, "sessions": 1,
                "filed": 7, "purged": 1, "freed": 80, "checked": 0,
                "daily": {"2026-08-30": {"filed": 7, "purged": 1,
                                           "freed": 80}},
            }},
            "daily": {},
        }
        Path(history.HISTORY_PATH).write_text(json.dumps(legacy), encoding="utf-8")

        card = history.summary()["cards"][0]
        self.assertEqual(card["daily"][0]["total"], 8)
        self.assertEqual(card["daily"][0]["checked"], 0)
        self.assertEqual(card["daily"][0]["sessions"], 0)

    def test_shooting_day_progress_survives_missing_files_and_tracks_undo(self):
        history.touch_card(str(self.source), items=3)
        history.sync_progress(str(self.source), [
            {"id": "a", "day": "2026-07-01", "state": "filed", "status": "live"},
            {"id": "b", "day": "2026-07-01", "state": "trash", "status": "live"},
            {"id": "c", "day": "2026-07-02", "state": "pending", "status": "live"},
        ])

        progress = history.summary()["cards"][0]["progress"]
        self.assertEqual(progress["total"], 3)
        self.assertEqual(progress["done"], 2)
        self.assertEqual(progress["pct"], 67)
        self.assertEqual(progress["days"][0]["trash"], 1)

        # 文件离开卡后，临时标记会被清掉；gone 不能覆盖之前记住的决定。
        history.sync_progress(str(self.source), [
            {"id": "b", "day": "2026-07-01", "state": "filed", "status": "gone"},
        ])
        progress = history.summary()["cards"][0]["progress"]
        self.assertEqual(progress["trash"], 1)

        # 真正撤销后文件重新出现，live 状态则应正常把进度退回来。
        history.sync_progress(str(self.source), [
            {"id": "b", "day": "2026-07-01", "state": "pending", "status": "live"},
        ])
        progress = history.summary()["cards"][0]["progress"]
        self.assertEqual(progress["done"], 1)
        self.assertEqual(progress["left"], 2)

    def test_clearing_one_card_removes_all_of_its_daily_progress(self):
        with mock.patch.object(history, "_today", return_value="2026-09-03"):
            key = history.touch_card(str(self.source), items=12)
            history.record(str(self.source), filed=4, freed=40)
        history.sync_progress(str(self.source), [
            {"id": "a", "day": "2026-07-01", "state": "filed", "status": "live"},
        ])

        self.assertTrue(history.reset_card(key))
        card = history.summary()["cards"][0]
        self.assertEqual(card["total"], 0)
        self.assertEqual(card["daily"], [])
        self.assertEqual(card["active_days"], 0)
        self.assertEqual(card["progress"]["total"], 0)


if __name__ == "__main__":
    unittest.main()
