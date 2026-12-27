"""临时照片副本重建后，稳定路径仍能接上 App Support 中的决定记录。"""
import shutil
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import server
from culler import history as history_module
from culler import project as project_module


class PhotoBatchRebuildTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.base = Path(temp.name)
        support = self.base / "support"
        self.root = self.base / "cache" / "0123456789abcdef" / "batch-00000000"
        for patcher in (
            mock.patch.object(server.C, "CONFIG_DIR", str(support)),
            mock.patch.object(server.C, "CONFIG_PATH", str(support / "config.json")),
            mock.patch.object(project_module, "PROJECT_DIR", str(support / "projects")),
            mock.patch.object(history_module, "HISTORY_PATH", str(support / "history.json")),
            mock.patch.object(server, "session", server.Session()),
            mock.patch.object(server, "runner", server.ActionRunner()),
            mock.patch.object(server.engine, "prefetch"),
            mock.patch.object(server, "volume_free", return_value={}),
        ):
            patcher.start()
            self.addCleanup(patcher.stop)
        self.handler = object.__new__(server.Handler)
        self.codes = []

        def respond(payload, code=200):
            self.codes.append(code)
            return payload

        self.handler._json = respond

    def scan(self):
        return self.handler._api_post("/api/scan", {
            "dir": str(self.root), "recursive": True,
            "source_kind": "photos", "source_name": "照片 · 测试相册",
        })

    def create_batch(self):
        for index in range(1, 4):
            asset = self.root / ("%016x" % index)
            asset.mkdir(parents=True)
            (asset / ".photoculler-asset-id").write_text(
                "asset-%d/local-id" % index, encoding="utf-8")
            (asset / ("IMG_%04d.HEIC" % index)).write_bytes(b"photo copy")

    def test_missing_scan_preserves_the_original_error_and_adds_a_flag(self):
        response = self.scan()
        self.assertFalse(response["ok"])
        self.assertIs(response["missing"], True)
        self.assertTrue(response["error"].startswith("目录不存在："))
        self.assertEqual(response["error"], "目录不存在：" + str(self.root))
        self.assertEqual(self.codes[-1], 400)

    def test_recreated_batch_restores_trash_keep_and_pending_by_stable_id(self):
        self.create_batch()
        before = {item["stem"]: item for item in self.scan()["items"]}
        self.assertEqual(len(before), 3)
        for stem, op in (("IMG_0001", "trash"), ("IMG_0002", "keep")):
            result = self.handler._api_post("/api/action", {
                "id": before[stem]["id"], "op": op, "scope": "both",
            })
            self.assertTrue(result["ok"])
        snapshot = project_module.Project(str(self.root)).items
        project_path = Path(server.session.project.path)
        self.assertFalse(project_path.is_relative_to(self.root))

        # 只删除本测试创建的缓存；配置、项目和历史目录都在另一个临时位置。
        shutil.rmtree(self.root)
        self.assertIs(self.scan()["missing"], True)
        self.assertEqual(project_module.Project(str(self.root)).items, snapshot,
                         "目录不存在时不能把历史决定对账成空")
        self.create_batch()
        server.session = server.Session()  # 强制从磁盘读档，不能只靠旧内存状态
        after = {item["stem"]: item for item in self.scan()["items"]}
        self.assertEqual({stem: item["id"] for stem, item in before.items()},
                         {stem: item["id"] for stem, item in after.items()})
        self.assertEqual(after["IMG_0001"]["trash"], ["jpg"])
        self.assertFalse(after["IMG_0001"]["kept"])
        self.assertTrue(after["IMG_0002"]["kept"])
        self.assertEqual(after["IMG_0002"]["trash"], [])
        self.assertEqual(after["IMG_0003"]["trash"], [])
        self.assertFalse(after["IMG_0003"]["kept"])
        self.assertTrue(all(item["assign"] is None for item in after.values()))
        self.assertTrue(all(item["status"] == "live" for item in after.values()))
        linked = server._photo_assets_for_items([item["id"] for item in after.values()])
        self.assertEqual({entry["id"] for entry in linked["assets"]},
                         {"asset-%d/local-id" % i for i in range(1, 4)})
        self.assertEqual(linked["unlinked_items"], [])


if __name__ == "__main__":
    unittest.main()
