# -*- coding: utf-8 -*-
"""存档结构损坏时应安全降级，并保留可供人工恢复的现场。"""
import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock


ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from culler import history as hist_module  # noqa: E402
from culler import project as project_module  # noqa: E402


class ProjectArchiveRecoveryTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.base = Path(self.tmp.name)
        patcher = mock.patch.object(project_module, "PROJECT_DIR",
                                    str(self.base / "projects"))
        patcher.start()
        self.addCleanup(patcher.stop)
        self.root = self.base / "card"
        self.root.mkdir()

    def _project_path(self):
        key = project_module._key(str(self.root))
        return self.base / "projects" / (key + ".json")

    def test_non_object_archive_is_moved_aside_instead_of_crashing(self):
        projects = self.base / "projects"
        projects.mkdir()
        self._project_path().write_text("[1, 2, 3]", encoding="utf-8")

        project = project_module.Project(str(self.root))

        self.assertEqual(project.items, {})
        self.assertEqual(project.destinations, [None, None, None, None])
        self.assertFalse(self._project_path().exists())
        self.assertTrue(list(projects.glob("*.corrupt-*.json")))

    def test_valid_archive_still_loads(self):
        projects = self.base / "projects"
        projects.mkdir()
        self._project_path().write_text(json.dumps({
            "root": str(self.root),
            "destinations": [{"name": "精选", "path": str(self.base / "keep"),
                              "scope": "jpg"}],
            "items": {"g1": {"trash": ["raw"], "log": [], "assign": None}},
            "freed": 123,
        }), encoding="utf-8")

        project = project_module.Project(str(self.root))

        self.assertEqual(project.trash_kinds("g1"), ["raw"])
        self.assertEqual(project.freed, 123)
        self.assertEqual(project.destinations[0]["name"], "精选")


class HistoryArchiveRecoveryTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.base = Path(self.tmp.name)
        self.path = self.base / "history.json"
        patcher = mock.patch.object(hist_module, "HISTORY_PATH", str(self.path))
        patcher.start()
        self.addCleanup(patcher.stop)

    def test_non_object_history_is_quarantined_and_loads_empty(self):
        for index, raw in enumerate(("[1, 2, 3]", "null", '"text"')):
            with self.subTest(raw=raw):
                self.path.write_text(raw, encoding="utf-8")
                data = hist_module.load()
                self.assertEqual(data["cards"], {})
                self.assertEqual(hist_module.summary()["cards"], [])
                quarantined = list(self.base.glob("history.corrupt-*.json"))
                self.assertGreaterEqual(len(quarantined), index + 1)
                self.assertFalse(self.path.exists())

    def test_non_object_card_record_is_ignored(self):
        self.path.write_text(json.dumps({
            "started": 1,
            "cards": {"abc": [1, 2, 3]},
            "daily": {},
        }), encoding="utf-8")

        summary = hist_module.summary()

        self.assertEqual(summary["cards"], [])
        self.assertEqual(summary["totals"]["cards"], 0)

    def test_malformed_history_is_quarantined_before_next_save(self):
        self.path.write_text('{"cards":', encoding="utf-8")

        data = hist_module.load()

        self.assertEqual(data["cards"], {})
        self.assertFalse(self.path.exists())
        self.assertEqual(len(list(self.base.glob("history.corrupt-*.json"))), 1)


if __name__ == "__main__":
    unittest.main()
