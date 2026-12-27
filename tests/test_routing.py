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


class FormatDestinationTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        base = Path(self.tmp.name)
        self.patchers = [
            mock.patch.object(project_module, "PROJECT_DIR", str(base / "projects")),
            mock.patch.object(server.C, "CONFIG_DIR", str(base)),
            mock.patch.object(server.C, "CONFIG_PATH", str(base / "config.json")),
            # 跨卡累计账本也必须隔离：HISTORY_PATH 是 import 时就算好的常量，
            # 只patch CONFIG_DIR 拦不住它 —— 不隔离的话每跑一次测试，
            # 都会往用户真实的 history.json 里塞一张临时目录当"用过的卡"。
            mock.patch.object(hist_module, "HISTORY_PATH",
                              str(base / "history.json")),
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
        (self.source / "IMG_0001.JPG").write_bytes(b"jpg")
        (self.source / "IMG_0001.ARW").write_bytes(b"raw")
        (self.source / "IMG_0001.XMP").write_bytes(b"sidecar")
        server.session.load(str(self.source), True)
        self.item = server.session.items[0]
        self.destinations = []
        for name, scope in (("Tokyo JPG", "jpg"), ("Tokyo RAW", "raw"),
                            ("Yokohama", "both"), ("Archive RAW", "raw")):
            path = base / name
            path.mkdir()
            self.destinations.append({"name": name, "path": str(path), "scope": scope})
        server.session.project.set_destinations(self.destinations)
        self.handler = object.__new__(server.Handler)

    def _restore_globals(self):
        server.session = self.old_session
        server.runner = self.old_runner

    def _route(self, slot, **extra):
        body = {"slot": slot}
        body.update(extra)
        result = self.handler._route_to_destination(self.item, body, server.C.load())
        server.session.sync(self.item)
        return result

    def test_four_scoped_slots_persist_with_project(self):
        reloaded = project_module.Project(str(self.source))
        self.assertEqual(len(reloaded.destinations), 4)
        self.assertEqual([d["scope"] for d in reloaded.destinations],
                         ["jpg", "raw", "both", "raw"])
        self.assertEqual(server.public_destinations(reloaded)[3]["slot"], 4)

    def test_slot_scope_ignores_old_global_scope_and_routes_one_format(self):
        result = self._route(0, scope="both")
        self.assertEqual(result["kinds"], ["jpg"])
        self.assertEqual(self.item["assign"]["moves"],
                         [["jpg", self.destinations[0]["path"]]])
        self.assertNotIn("raw", dict(self.item["assign"]["moves"]))

    def test_jpg_and_raw_can_be_completed_with_two_number_keys(self):
        first = self._route(0)
        self.assertTrue(first["event_id"])
        self.assertFalse(server._item_decided(self.item))
        self.assertEqual(dict(self.item["assign"]["moves"]),
                         {"jpg": self.destinations[0]["path"]})

        second = self._route(1)
        self.assertTrue(second["event_id"])
        self.assertTrue(server._item_decided(self.item))
        self.assertEqual(dict(self.item["assign"]["moves"]), {
            "jpg": self.destinations[0]["path"],
            "raw": self.destinations[1]["path"],
        })
        self.assertNotIn("sidecar", dict(self.item["assign"]["moves"]))
        _plan, stats = server.session.save_plan()
        self.assertEqual(stats["groups"], 1)
        self.assertEqual(stats["files"], 2)
        self.assertEqual({d["name"] for d in stats["destinations"]},
                         {"Tokyo JPG", "Tokyo RAW"})

        old_moves = list(self.item["assign"]["moves"])
        replacement = Path(self.tmp.name) / "replacement"
        replacement.mkdir()
        slots = list(self.destinations)
        slots[0] = {"name": "New JPG", "path": str(replacement), "scope": "jpg"}
        server.session.project.set_destinations(slots)
        self.assertEqual(self.item["assign"]["moves"], old_moves)

    def test_both_scope_moves_sidecar_when_all_primary_files_share_destination(self):
        result = self._route(2)
        self.assertEqual(set(result["kinds"]), {"jpg", "raw"})
        self.assertEqual(dict(self.item["assign"]["moves"]), {
            "jpg": self.destinations[2]["path"],
            "raw": self.destinations[2]["path"],
            "sidecar": self.destinations[2]["path"],
        })

    def test_trash_scope_only_replaces_conflicting_route(self):
        self._route(0)
        self._route(1)
        self.handler._mark_trash(self.item, "raw")
        server.session.sync(self.item)
        self.assertTrue(server._item_decided(self.item))
        self.assertEqual(dict(self.item["assign"]["moves"]),
                         {"jpg": self.destinations[0]["path"]})
        self.assertIn("raw", self.item["trash"])

    def test_fourth_slot_and_missing_folder_guard(self):
        result = self._route(3)
        self.assertEqual(result["slot"], 4)
        os.rmdir(self.destinations[3]["path"])
        with self.assertRaisesRegex(ActionError, "目标文件夹已不存在"):
            self._route(3)


if __name__ == "__main__":
    unittest.main()
