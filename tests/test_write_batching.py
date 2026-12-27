# -*- coding: utf-8 -*-
"""整批保存 / 整批删除只应该落盘一次，而不是每处理一组就重写一份存档。

存档里带着完整操作日志，实测能到 1.5 MB；按组各写一次会让几百组的保存卡上
好几秒。这里守住的一条不变量是：写入次数不随组数线性增长。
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
from culler.actions import ActionRunner  # noqa: E402


class WriteBatchingTests(unittest.TestCase):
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

    def _restore_globals(self):
        server.session = self.old_session
        server.runner = self.old_runner

    def _load_groups(self, groups):
        source = self.base / "source"
        dest = self.base / "dest"
        source.mkdir(exist_ok=True)
        dest.mkdir(exist_ok=True)
        for i in range(groups):
            (source / ("IMG_%04d.JPG" % i)).write_bytes(b"photo-bytes")
        server.session.load(str(source), True)
        return source, dest

    def _count_saves(self, call):
        counter = {"n": 0}
        real_save = project_module.Project.save

        def counting(project):
            counter["n"] += 1
            return real_save(project)

        with mock.patch.object(project_module.Project, "save", counting):
            result = call()
        return counter["n"], result

    def test_save_does_not_rewrite_archive_per_group(self):
        groups = 4
        _source, dest = self._load_groups(groups)
        for item in server.session.items:
            item["assign"] = {
                "preset": "东京", "at": 1.0,
                "moves": [["jpg", str(dest)]],
                "labels": {"jpg": "东京"}, "slots": {"jpg": 1},
                "bytes": item["jpg"][0]["size"],
            }
            server.session.sync(item)

        writes, result = self._count_saves(
            lambda: self.handler._api_post("/api/save", {"conflict": "rename"}))

        self.assertTrue(result["ok"])
        self.assertEqual(result["groups"], groups)
        self.assertLess(writes, groups)

    def test_trash_confirm_does_not_rewrite_archive_per_group(self):
        groups = 4
        _source, _dest = self._load_groups(groups)
        for item in server.session.items:
            item["trash"] = ["jpg"]
            server.session.sync(item)

        writes, result = self._count_saves(
            lambda: self.handler._api_post(
                "/api/trash/confirm", {"confirm": "删除", "mode": "permanent", "expect_files": groups}))

        self.assertTrue(result["ok"])
        self.assertEqual(result["groups"], groups)
        self.assertLess(writes, groups)


if __name__ == "__main__":
    unittest.main()
