"""筛查动作的快速进度路径仍保留 JPG/RAW 分组语义。"""

import sys
import unittest
from pathlib import Path
from unittest import mock


ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

import server  # noqa: E402


class ActionProgressFastPathTests(unittest.TestCase):
    def test_partial_jpg_trash_is_not_a_completed_raw_pair(self):
        session = server.Session()
        session.root = "/fixture/DCIM"
        session.project = mock.Mock()
        session.project.stats.return_value = {}
        session.items = [{
            "id": "pair", "day": "2026-09-24", "status": "live",
            "jpg": [{"size": 1}], "raw": [{"size": 1}], "video": [],
            "trash": ["jpg"], "assign": None, "kept": False,
        }]
        with mock.patch.object(server.HIST, "card_stats", return_value={}) as card_stats, \
             mock.patch.object(server.HIST, "sync_progress") as sync_progress:
            snapshot = session.note_progress()
            self.assertEqual(snapshot, {})
            session.project.note_progress.assert_called_once_with(0, 1)
            self.assertEqual(sync_progress.call_args.args[1][0]["state"], "pending")
            session.archive_stats(snapshot)
            card_stats.assert_called_once_with(session.root)


if __name__ == "__main__":
    unittest.main()
