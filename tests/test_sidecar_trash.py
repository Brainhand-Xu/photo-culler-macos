"""007 · 附属文件不该单独留在待删里（验收测试）。

规则（和「排进待删」本来的规则一致）：附属文件（.xmp 等）只在这一组的主文件全部待删时才跟着待删。
以前整组排进待删后，再把其中一份收进文件夹或移出待删，.xmp 仍留在待删里，确认删除时会被单独删掉。
现在只要还有一份主文件不在待删里，.xmp 就移出待删，原样留在卡上。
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
from culler.actions import ActionError, ActionRunner  # noqa: E402


class SidecarTrashTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        base = Path(self.tmp.name)
        for patcher in (
            mock.patch.object(project_module, "PROJECT_DIR", str(base / "projects")),
            mock.patch.object(server.C, "CONFIG_DIR", str(base)),
            mock.patch.object(server.C, "CONFIG_PATH", str(base / "config.json")),
            mock.patch.object(hist_module, "HISTORY_PATH", str(base / "history.json")),
        ):
            patcher.start()
            self.addCleanup(patcher.stop)
        old_session, old_runner = server.session, server.runner
        self.addCleanup(lambda: setattr(server, "session", old_session))
        self.addCleanup(lambda: setattr(server, "runner", old_runner))
        server.session = server.Session()
        server.runner = ActionRunner()

        source = base / "source"
        source.mkdir()
        (source / "IMG_0001.JPG").write_bytes(b"j" * 13)
        (source / "IMG_0001.ARW").write_bytes(b"r" * 100)
        (source / "IMG_0001.XMP").write_bytes(b"sidecar")
        (source / "IMG_0002.ARW").write_bytes(b"r" * 50)       # 只有 RAW + .xmp 的一组
        (source / "IMG_0002.XMP").write_bytes(b"sidecar")
        server.session.load(str(source), True)
        by_stem = {it["stem"]: it for it in server.session.items}
        self.item = by_stem["IMG_0001"]
        self.raw_only = by_stem["IMG_0002"]
        self.destinations = []
        for name, scope in (("Tokyo JPG", "jpg"), ("Tokyo RAW", "raw"), ("Yokohama", "both")):
            path = base / name
            path.mkdir()
            self.destinations.append({"name": name, "path": str(path), "scope": scope})
        server.session.project.set_destinations(self.destinations)
        self.handler = object.__new__(server.Handler)
        self.handler._json = lambda obj, code=200: obj
        self.handler._err = lambda msg, code=400: {"ok": False, "error": str(msg)}

    # ── 小工具 ──
    def _trash_all(self, item=None):
        item = item or self.item
        self.handler._mark_trash(item, "both")
        server.session.sync(item)
        self.assertIn("sidecar", item["trash"])          # 前提：整组待删时 .xmp 跟着待删

    def _route(self, slot, item=None, **extra):
        item = item or self.item
        body = {"slot": slot}
        body.update(extra)
        rec = self.handler._route_to_destination(item, body, server.C.load())
        server.session.sync(item)
        return rec

    def _untrash(self, kinds, item=None):
        item = item or self.item
        rec = self.handler._unmark_trash(item, kinds)
        server.session.sync(item)
        return rec

    def _files_to_delete(self):
        plan, _stats = server.session.trash_plan()
        return sorted(Path(f["path"]).name for row in plan for f in row["files"])

    # ── A. 收进文件夹 ─────────────────────────────────────────────────
    def test_route_raw_out_of_whole_trash_releases_sidecar(self):
        self._trash_all()
        self._route(1, kinds=["raw"])
        self.assertEqual(sorted(self.item["trash"]), ["jpg"])
        self.assertEqual(self._files_to_delete(), ["IMG_0001.JPG"])

    def test_route_jpg_out_of_whole_trash_releases_sidecar(self):
        self._trash_all()
        self._route(0)                                    # 只收 JPG 的文件夹，不带 kinds 的旧调用
        self.assertEqual(sorted(self.item["trash"]), ["raw"])
        self.assertEqual(self._files_to_delete(), ["IMG_0001.ARW"])

    def test_route_both_kinds_still_takes_sidecar_along(self):
        self._trash_all()
        self._route(2)
        self.assertEqual(self.item["trash"], [])
        moves = dict(self.item["assign"]["moves"])
        self.assertEqual(moves.get("sidecar"), self.destinations[2]["path"])

    def test_route_release_is_undone_from_log(self):
        self._trash_all()
        rec = self._route(1, kinds=["raw"])
        self.handler._undo_log_event({"event_id": rec["event_id"]})
        self.assertEqual(sorted(self.item["trash"]), ["jpg", "raw", "sidecar"])

    # ── B. 移出待删 ───────────────────────────────────────────────────
    def test_untrash_raw_only_releases_sidecar(self):
        self._trash_all()
        self._untrash(["raw"])                           # 不带 sidecar 的旧调用也要对
        self.assertEqual(sorted(self.item["trash"]), ["jpg"])
        self.assertEqual(self._files_to_delete(), ["IMG_0001.JPG"])

    def test_untrash_jpg_only_releases_sidecar(self):
        self._trash_all()
        self._untrash(["jpg", "video"])
        self.assertEqual(self.item["trash"], ["raw"])
        self.assertEqual(self._files_to_delete(), ["IMG_0001.ARW"])

    def test_untrash_never_leaves_only_the_sidecar(self):
        self._trash_all()
        self._untrash(["jpg", "raw"])
        self.assertEqual(self.item["trash"], [])
        self.assertEqual(self._files_to_delete(), [])

    # ── C. 原来就对的情况保持不变 ─────────────────────────────────────
    def test_whole_group_trash_still_deletes_sidecar(self):
        self._trash_all()
        self.assertEqual(self._files_to_delete(), ["IMG_0001.ARW", "IMG_0001.JPG", "IMG_0001.XMP"])

    def test_one_format_trash_still_leaves_sidecar(self):
        self.handler._mark_trash(self.item, "raw")
        server.session.sync(self.item)
        self.assertEqual(self.item["trash"], ["raw"])

    def test_raw_only_group_untrash_other_kind_keeps_sidecar_with_raw(self):
        # 只有 RAW 的一组：移出不存在的 JPG 不该把 .xmp 拿出来（RAW 还在待删）
        self._trash_all(self.raw_only)
        self._untrash(["jpg", "video"], self.raw_only)
        self.assertEqual(sorted(self.raw_only["trash"]), ["raw", "sidecar"])

    # ── D. 故意出错：失败的操作不改待删 ───────────────────────────────
    def test_error_route_refused_keeps_whole_trash(self):
        self._trash_all()
        with self.assertRaisesRegex(ActionError, "只收 RAW"):
            self._route(1, kinds=["jpg"])
        self.assertEqual(sorted(self.item["trash"]), ["jpg", "raw", "sidecar"])

    def test_error_bad_kinds_keeps_whole_trash(self):
        self._trash_all()
        with self.assertRaisesRegex(ActionError, "格式不对"):
            self._route(2, kinds=["sidecar"])
        self.assertEqual(sorted(self.item["trash"]), ["jpg", "raw", "sidecar"])


if __name__ == "__main__":
    unittest.main()
