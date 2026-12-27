# -*- coding: utf-8 -*-
"""归档清理的只读核对，以及最终删除前的副本复验。

所有文件均为临时目录中的合成字节，不读取或操作真实照片。
"""
import copy
import os
import sys
import tempfile
import threading
import unittest
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from culler import archived as A
from culler import dupes as D
from culler import scanner


class _ArchiveFixture(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="archived-cleanup-")
        self.card = os.path.join(self.tmp.name, "card")
        self.jpg_root = os.path.join(self.tmp.name, "照片", "JPG")
        self.raw_root = os.path.join(self.tmp.name, "照片", "RAW")
        for directory in (self.card, self.jpg_root, self.raw_root):
            os.makedirs(directory)

    def tearDown(self):
        self.tmp.cleanup()

    @staticmethod
    def write(path, contents):
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "wb") as stream:
            stream.write(contents)
        return path

    def source(self, name, contents=b"source-photo"):
        return self.write(os.path.join(self.card, name), contents)

    def archive(self, name, contents=b"source-photo", kind="jpg", region="京都"):
        root = self.raw_root if kind == "raw" else self.jpg_root
        return self.write(os.path.join(root, "2026", region, name), contents)

    def items(self):
        items, _ = scanner.scan(self.card)
        return items

    def index(self, roots=None):
        roots = roots or (self.jpg_root, self.raw_root)
        return D.build([{"slot": number, "name": "归档%d" % number, "path": path}
                        for number, path in enumerate(roots, 1)])

    def verified(self, items=None, index=None):
        return A.verified_copies(items if items is not None else self.items(),
                                 index if index is not None else self.index(), self.card)

    @staticmethod
    def plan(item, kinds):
        files = [file for kind in kinds for file in item.get(kind, [])]
        return [{"item": item["id"], "stem": item["stem"], "day": item.get("day", ""),
                 "kinds": list(kinds), "files": files, "at": 123,
                 "bytes": sum(file["size"] for file in files)}]

    def protected_item(self, kinds=("jpg",), sidecar=False):
        self.source("DSC001.JPG", b"jpg-original")
        self.archive("DSC001.JPG", b"jpg-original")
        if "raw" in kinds:
            self.source("DSC001.NEF", b"raw-original")
            self.archive("DSC001.NEF", b"raw-original", kind="raw")
        if sidecar:
            self.source("DSC001.xmp", b"synthetic-sidecar")
        item = self.items()[0]
        rows, _ = self.verified([item])
        self.assertEqual(len(rows), 1)
        item["archive_proof"] = rows[0]["proofs"]
        item["trash"] = list(kinds) + (["sidecar"] if sidecar else [])
        return item

    def validate(self, item, kinds=None):
        return A.validate_trash_plan(self.plan(item, kinds or item["trash"]),
                                     {item["id"]: item}, self.card)


class ArchivedCleanupTest(_ArchiveFixture):
    def test_two_archive_roots_find_nested_copies_across_regions(self):
        for stem, region in (("DSC001", "京都"), ("DSC002", "横滨")):
            self.source(stem + ".JPG", (stem + "jpg").encode())
            self.source(stem + ".NEF", (stem + "raw").encode())
            self.archive(stem.lower() + ".jpg", (stem + "jpg").encode(), region=region)
            self.archive(stem + ".NEF", (stem + "raw").encode(), kind="raw", region=region)
        rows, stats = self.verified()
        self.assertEqual(len(rows), 2)
        self.assertEqual(stats["groups"], 2)
        self.assertEqual(stats["files"], 4)
        self.assertEqual(stats["bytes"], sum(file["size"] for item in self.items()
                                            for file in item["files"]))
        for row in rows:
            self.assertEqual(set(row["kinds"]), {"jpg", "raw"})
            for proofs in row["proofs"].values():
                self.assertEqual(len(proofs), 1)
                self.assertTrue(os.path.isabs(proofs[0]["source"]))
                self.assertTrue(os.path.isabs(proofs[0]["archive"]))
                self.assertIn(os.path.join("2026", "京都") if "DSC001" in proofs[0]["source"]
                              else os.path.join("2026", "横滨"), proofs[0]["archive"])

    def test_same_name_and_size_with_different_contents_is_not_cleanable(self):
        self.source("DSC001.JPG", b"original")
        self.archive("DSC001.JPG", b"modified")
        item = self.items()[0]
        index = self.index()
        self.assertEqual(D.match(item, index)["state"], D.SAME)
        rows, stats = self.verified([item], index)
        self.assertEqual(rows, [])
        self.assertEqual(stats["files"], 0)

    def test_only_verified_format_is_selected(self):
        self.source("DSC001.JPG", b"jpg-original")
        self.source("DSC001.NEF", b"raw-original")
        self.archive("DSC001.JPG", b"jpg-original")
        self.archive("DSC001.NEF", b"raw-modified", kind="raw")
        rows, stats = self.verified()
        self.assertEqual(rows[0]["kinds"], ["jpg"])
        self.assertEqual(set(rows[0]["proofs"]), {"jpg"})
        self.assertEqual(stats["files"], 1)
        self.assertEqual(stats["bytes"], len(b"jpg-original"))

    def test_all_source_files_of_one_kind_need_verified_copies(self):
        self.source("DSC001.JPG", b"first-original")
        self.source("DSC001.JPEG", b"second-original")
        self.archive("DSC001.JPG", b"first-original")
        rows, _ = self.verified()
        self.assertEqual(rows, [])

    def test_duplicate_inside_source_root_is_not_an_archive_copy(self):
        self.source("DSC001.JPG")
        inner = os.path.join(self.card, "already-sorted")
        self.write(os.path.join(inner, "DSC001.JPG"), b"source-photo")
        item = next(item for item in self.items() if item["dir"] == self.card)
        rows, _ = self.verified([item], self.index((inner,)))
        self.assertEqual(rows, [])

    def test_same_source_path_is_not_an_archive_copy(self):
        self.source("DSC001.JPG")
        rows, _ = self.verified(index=self.index((self.card,)))
        self.assertEqual(rows, [])

    def test_hardlink_is_not_an_independent_archive_copy(self):
        source = self.source("DSC001.JPG")
        archive = os.path.join(self.jpg_root, "DSC001.JPG")
        os.link(source, archive)
        rows, _ = self.verified()
        self.assertEqual(rows, [])

    def test_archive_symlink_is_not_an_independent_archive_copy(self):
        source = self.source("DSC001.JPG")
        os.symlink(source, os.path.join(self.jpg_root, "DSC001.JPG"))
        rows, _ = self.verified()
        self.assertEqual(rows, [])

    def test_source_symlink_cannot_be_cleaned(self):
        archive = self.archive("DSC001.JPG")
        os.symlink(archive, os.path.join(self.card, "DSC001.JPG"))
        rows, _ = self.verified()
        self.assertEqual(rows, [])

    def test_gone_items_are_not_selected(self):
        self.source("DSC001.JPG")
        self.archive("DSC001.JPG")
        item = self.items()[0]
        item["status"] = "gone"
        rows, _ = self.verified([item])
        self.assertEqual(rows, [])

    def test_existing_trash_and_assign_decisions_are_not_overwritten(self):
        for ext, kind in (("JPG", "jpg"), ("NEF", "raw")):
            self.source("DSC001." + ext)
            self.archive("DSC001." + ext, kind=kind)
        item = self.items()[0]
        item["trash"] = ["jpg"]
        item["assign"] = {"preset": "别处", "moves": [["raw", self.raw_root]]}
        before = copy.deepcopy(item)
        rows, _ = self.verified([item])
        self.assertEqual(rows, [])
        self.assertEqual(item, before)

    def test_existing_trash_only_excludes_its_own_format(self):
        for ext, kind in (("JPG", "jpg"), ("NEF", "raw")):
            self.source("DSC001." + ext)
            self.archive("DSC001." + ext, kind=kind)
        item = self.items()[0]
        item["trash"] = ["jpg"]
        rows, _ = self.verified([item])
        self.assertEqual(rows[0]["kinds"], ["raw"])
        self.assertEqual(item["trash"], ["jpg"])

    def test_existing_assignment_only_excludes_its_own_format(self):
        for ext, kind in (("JPG", "jpg"), ("NEF", "raw")):
            self.source("DSC001." + ext)
            self.archive("DSC001." + ext, kind=kind)
        item = self.items()[0]
        assignment = {"preset": "别处", "moves": [["jpg", self.jpg_root]]}
        item["assign"] = copy.deepcopy(assignment)
        rows, _ = self.verified([item])
        self.assertEqual(rows[0]["kinds"], ["raw"])
        self.assertEqual(item["assign"], assignment)

    def test_read_only_verification_does_not_change_files_or_items(self):
        source = self.source("DSC001.JPG")
        archive = self.archive("DSC001.JPG")
        items = self.items()
        before = copy.deepcopy(items)
        metadata = {path: (os.stat(path).st_mtime_ns, os.stat(path).st_size)
                    for path in (source, archive)}
        with mock.patch("os.remove", side_effect=AssertionError("verification deleted a file")), \
             mock.patch("os.unlink", side_effect=AssertionError("verification deleted a file")), \
             mock.patch("os.rename", side_effect=AssertionError("verification moved a file")), \
             mock.patch("os.replace", side_effect=AssertionError("verification replaced a file")):
            rows, _ = self.verified(items)
        self.assertEqual(len(rows), 1)
        self.assertEqual(items, before)
        for path in (source, archive):
            self.assertEqual((os.stat(path).st_mtime_ns, os.stat(path).st_size), metadata[path])
            with open(path, "rb") as stream:
                self.assertEqual(stream.read(), b"source-photo")

    def test_delete_plan_allows_intact_verified_copies(self):
        item = self.protected_item(("jpg", "raw"), sidecar=True)
        original = self.plan(item, item["trash"])
        before = copy.deepcopy(original)
        allowed, failed = A.validate_trash_plan(original, {item["id"]: item}, self.card)
        self.assertEqual(failed, [])
        self.assertEqual({file["kind"] for file in allowed[0]["files"]},
                         {"jpg", "raw", "sidecar"})
        self.assertEqual(original, before)

    def test_delete_plan_blocks_missing_archive_copy(self):
        item = self.protected_item()
        os.unlink(item["archive_proof"]["jpg"][0]["archive"])
        allowed, failed = self.validate(item)
        self.assertEqual(allowed, [])
        self.assertTrue(failed)
        self.assertTrue(os.path.exists(item["jpg"][0]["path"]))

    def test_delete_plan_blocks_changed_archive_contents_even_if_size_matches(self):
        item = self.protected_item()
        archive = item["archive_proof"]["jpg"][0]["archive"]
        self.write(archive, b"jpg-modified")
        allowed, failed = self.validate(item)
        self.assertEqual(allowed, [])
        self.assertTrue(failed)

    def test_delete_plan_requires_proof_for_every_source_file_of_kind(self):
        self.source("DSC001.JPG", b"first-original")
        self.source("DSC001.JPEG", b"second-original")
        self.archive("DSC001.JPG", b"first-original")
        self.archive("DSC001.JPEG", b"second-original")
        item = self.items()[0]
        rows, _ = self.verified([item])
        item["archive_proof"] = {"jpg": rows[0]["proofs"]["jpg"][:1]}
        item["trash"] = ["jpg"]
        allowed, failed = self.validate(item)
        self.assertEqual(allowed, [])
        self.assertTrue(failed)

    def test_manual_trash_without_archive_proof_is_still_allowed(self):
        self.source("DSC001.JPG")
        item = self.items()[0]
        item["trash"] = ["jpg"]
        original = self.plan(item, ["jpg"])
        allowed, failed = A.validate_trash_plan(original, {item["id"]: item}, self.card)
        self.assertEqual(allowed, original)
        self.assertEqual(failed, [])

    def test_blocked_protected_format_preserves_sidecar_but_allows_manual_format(self):
        item = self.protected_item(sidecar=True)
        raw = self.source("DSC001.NEF", b"manual-trash-raw")
        # 新增文件后重新扫描，确保使用 scanner 的完整文件清单。
        refreshed = self.items()[0]
        refreshed["archive_proof"] = item["archive_proof"]
        refreshed["trash"] = ["jpg", "raw", "sidecar"]
        self.write(item["archive_proof"]["jpg"][0]["archive"], b"jpg-modified")
        allowed, failed = self.validate(refreshed)
        self.assertTrue(failed)
        self.assertEqual([file["path"] for file in allowed[0]["files"]], [raw])
        self.assertEqual(allowed[0]["bytes"], len(b"manual-trash-raw"))
        self.assertTrue(os.path.exists(refreshed["sidecar"][0]["path"]))

    def test_blocked_protected_jpg_keeps_valid_protected_raw_in_plan(self):
        item = self.protected_item(("jpg", "raw"), sidecar=True)
        os.unlink(item["archive_proof"]["jpg"][0]["archive"])
        allowed, failed = self.validate(item)
        self.assertTrue(failed)
        self.assertEqual([file["kind"] for file in allowed[0]["files"]], ["raw"])
        self.assertEqual(allowed[0]["bytes"], len(b"raw-original"))

    def test_blocked_main_format_preserves_sidecar(self):
        item = self.protected_item(sidecar=True)
        os.unlink(item["archive_proof"]["jpg"][0]["archive"])
        allowed, failed = self.validate(item)
        self.assertEqual(allowed, [])
        self.assertTrue(failed)
        self.assertTrue(os.path.exists(item["sidecar"][0]["path"]))

    def test_delete_plan_rejects_archive_replaced_with_hardlink(self):
        item = self.protected_item()
        proof = item["archive_proof"]["jpg"][0]
        os.unlink(proof["archive"])
        os.link(proof["source"], proof["archive"])
        allowed, failed = self.validate(item)
        self.assertEqual(allowed, [])
        self.assertTrue(failed)

    def test_delete_plan_rejects_archive_replaced_with_symlink(self):
        item = self.protected_item()
        proof = item["archive_proof"]["jpg"][0]
        os.unlink(proof["archive"])
        os.symlink(proof["source"], proof["archive"])
        allowed, failed = self.validate(item)
        self.assertEqual(allowed, [])
        self.assertTrue(failed)

    def test_wrong_kind_archive_proof_cannot_downgrade_to_manual_trash(self):
        item = self.protected_item()
        item["archive_proof"] = {"raw": item["archive_proof"]["jpg"]}
        allowed, failed = self.validate(item)
        self.assertEqual(allowed, [])
        self.assertTrue(failed)

    def test_last_guard_blocks_archive_identity_changes_after_plan_validation(self):
        from culler.actions import ActionRunner

        item = self.protected_item()
        allowed, failed = self.validate(item)
        self.assertEqual(failed, [])
        self.assertIn(item["jpg"][0]["path"], allowed[0]["archive_checks"])
        archive = item["archive_proof"]["jpg"][0]["archive"]
        self.write(archive, b"jpg-modified")
        result = ActionRunner().purge(allowed, before_remove=A.check_before_remove)
        self.assertEqual(result["count"], 0)
        self.assertTrue(result["failed"])
        self.assertEqual(open_bytes(item["jpg"][0]["path"]), b"jpg-original")

    def test_last_guard_blocks_source_replaced_after_plan_validation(self):
        from culler.actions import ActionRunner

        item = self.protected_item()
        allowed, _ = self.validate(item)
        source = item["jpg"][0]["path"]
        replacement = self.write(os.path.join(self.tmp.name, "replacement.JPG"), b"jpg-original")
        os.replace(replacement, source)
        result = ActionRunner().purge(allowed, before_remove=A.check_before_remove)
        self.assertEqual(result["count"], 0)
        self.assertTrue(result["failed"])
        self.assertEqual(open_bytes(source), b"jpg-original")

    def test_last_guard_blocked_main_photo_also_preserves_sidecar(self):
        from culler.actions import ActionRunner

        item = self.protected_item(sidecar=True)
        allowed, _ = self.validate(item)
        archive = item["archive_proof"]["jpg"][0]["archive"]
        self.write(archive, b"jpg-modified")
        result = ActionRunner().purge(allowed, before_remove=A.check_before_remove)
        self.assertEqual(result["count"], 0)
        self.assertTrue(os.path.exists(item["sidecar"][0]["path"]))


class ArchivedCleanupIntegrationTest(_ArchiveFixture):
    """通过服务端 API 流程检查状态、落盘、撤销和最终删除。

    配置、项目、历史账本及缓存都隔离到合成 fixture；真实运行会话不受影响。
    """

    def setUp(self):
        super().setUp()
        import server
        from culler import history as history_module
        from culler import project as project_module
        from culler.actions import ActionRunner

        self.server = server
        self.project_module = project_module
        settings = os.path.join(self.tmp.name, "settings")
        patchers = [
            mock.patch.object(project_module, "PROJECT_DIR", os.path.join(settings, "projects")),
            mock.patch.object(server.C, "CONFIG_DIR", settings),
            mock.patch.object(server.C, "CONFIG_PATH", os.path.join(settings, "config.json")),
            mock.patch.object(history_module, "HISTORY_PATH", os.path.join(settings, "history.json")),
            mock.patch.object(history_module, "_cache", {"path": None, "sig": None, "data": None}),
            mock.patch.object(history_module, "_ledger_cache", {}),
            mock.patch.object(D, "_cache", {"key": None, "at": 0.0, "index": None}),
            mock.patch.object(server, "session", server.Session()),
            mock.patch.object(server, "runner", ActionRunner()),
            mock.patch.object(server, "volume_free", return_value={}),
        ]
        for patcher in patchers:
            patcher.start()
            self.addCleanup(patcher.stop)
        server.C.save({**copy.deepcopy(server.C.DEFAULTS), "source_kind": "folder",
                       "archive_roots": [{"name": "照片", "path": self.jpg_root},
                                         {"name": "底片", "path": self.raw_root}]})
        self.handler = object.__new__(server.Handler)
        self.handler._json = lambda payload, code=200: payload
        # 正常 HTTP handler 把错误写入响应，不返回 payload；此处仅适配传输层。
        self.handler._err = lambda message, code=400: {"ok": False, "error": str(message)}

    def load(self):
        self.server.session.load(self.card)
        return {item["stem"]: item for item in self.server.session.items}

    def queue(self):
        return self.handler._api_post("/api/archived/cleanup",
                                      {"confirm": "queue", "expect_root": self.card})

    def confirm(self, files):
        return self.handler._api_post("/api/trash/confirm",
                                      {"confirm": "删除", "mode": "permanent", "expect_files": files,
                                       "expect_root": self.card})

    def test_bulk_queue_marks_only_verified_formats_without_deleting_files(self):
        self.source("DSC001.JPG", b"jpg-original")
        self.source("DSC001.NEF", b"raw-original")
        self.source("DSC002.JPG", b"other-original")
        self.source("DSC003.JPG", b"not-identical")
        self.archive("DSC001.JPG", b"jpg-original")
        self.archive("DSC001.NEF", b"raw-original", kind="raw")
        self.archive("DSC002.JPG", b"other-original", region="横滨")
        self.archive("DSC003.JPG", b"now-identical")
        items = self.load()
        before = {file["path"]: open_bytes(file["path"])
                  for item in items.values() for file in item["files"]}
        result = self.queue()
        self.assertTrue(result["ok"])
        self.assertEqual((result["groups"], result["files"]), (2, 3))
        self.assertEqual(set(items["DSC001"]["trash"]), {"jpg", "raw"})
        self.assertEqual(items["DSC002"]["trash"], ["jpg"])
        self.assertEqual(items["DSC003"]["trash"], [])
        self.assertNotIn("archive_proof", items["DSC003"])
        self.assertEqual(result["trash"]["files"], 3)
        event = self.server.session.project.event(result["event_id"])
        self.assertEqual(event["undo"]["type"], "bulk_item_state")
        self.assertTrue(self.server._event_can_undo(event))
        for path, contents in before.items():
            self.assertEqual(open_bytes(path), contents)

    def test_project_proofs_and_bulk_event_survive_save_and_reopen(self):
        self.source("DSC001.JPG")
        self.archive("DSC001.JPG")
        item = self.load()["DSC001"]
        result = self.queue()
        proof = copy.deepcopy(item["archive_proof"])
        reopened_project = self.project_module.Project(self.card)
        self.assertEqual(reopened_project.archive_proof_of(item["id"]), proof)
        self.assertEqual(reopened_project.trash_kinds(item["id"]), ["jpg"])
        self.assertEqual(reopened_project.event(result["event_id"])["undo"]["type"],
                         "bulk_item_state")
        self.server.session = self.server.Session()
        reopened_item = self.load()["DSC001"]
        self.assertEqual(reopened_item["archive_proof"], proof)
        self.assertTrue(self.server._event_can_undo(
            self.server.session.project.event(result["event_id"])))

    def test_bulk_undo_restores_prior_assignment_and_preserves_all_files(self):
        self.source("DSC001.JPG")
        self.source("DSC002.JPG")
        self.source("DSC002.NEF", b"raw-original")
        self.archive("DSC001.JPG")
        self.archive("DSC002.JPG", region="横滨")
        self.archive("DSC002.NEF", b"raw-original", kind="raw")
        items = self.load()
        items["DSC002"]["assign"] = {"preset": "底片", "at": 1,
                                     "moves": [["raw", self.raw_root]]}
        self.server.session.sync(items["DSC002"])
        before = {item["id"]: self.server._marker_state(item) for item in items.values()}
        original_files = {file["path"]: open_bytes(file["path"])
                          for item in items.values() for file in item["files"]}
        queued = self.queue()
        self.assertEqual(queued["files"], 2)
        undone = self.handler._api_post("/api/log/undo", {"event_id": queued["event_id"]})
        self.assertTrue(undone["ok"])
        for item in items.values():
            self.assertEqual(self.server._marker_state(item), before[item["id"]])
        self.assertEqual(undone["trash"]["files"], 0)
        self.assertFalse(self.server._event_can_undo(
            self.server.session.project.event(queued["event_id"])))
        for path, contents in original_files.items():
            self.assertEqual(open_bytes(path), contents)
        saved = self.project_module.Project(self.card)
        self.assertEqual(saved.assign_of(items["DSC002"]["id"]),
                         before[items["DSC002"]["id"]]["assign"])
        self.assertIsNone(saved.archive_proof_of(items["DSC002"]["id"]))

    def test_final_confirm_refuses_missing_archive_and_keeps_source_marked(self):
        source = self.source("DSC001.JPG")
        archive = self.archive("DSC001.JPG")
        item = self.load()["DSC001"]
        self.queue()
        os.unlink(archive)
        result = self.confirm(1)
        self.assertFalse(result["ok"])
        self.assertIn("归档副本", result["error"])
        self.assertEqual(open_bytes(source), b"source-photo")
        self.assertEqual(item["trash"], ["jpg"])
        self.assertEqual(self.server.runner.summary()["deleted"], 0)

    def test_final_confirm_refuses_archive_changed_after_reopen(self):
        source = self.source("DSC001.JPG", b"jpg-original")
        archive = self.archive("DSC001.JPG", b"jpg-original")
        self.load()
        self.queue()
        self.write(archive, b"jpg-modified")
        self.server.session = self.server.Session()
        self.load()
        result = self.confirm(1)
        self.assertFalse(result["ok"])
        self.assertEqual(open_bytes(source), b"jpg-original")
        self.assertEqual(self.server.session.trash_plan()[1]["files"], 1)

    def test_invalid_archive_does_not_block_unprotected_manual_trash(self):
        protected_source = self.source("DSC001.JPG", b"jpg-original")
        archive = self.archive("DSC001.JPG", b"jpg-original")
        manual_source = self.source("DSC002.JPG", b"manual-trash")
        items = self.load()
        self.queue()
        marked = self.handler._api_post("/api/action", {"id": items["DSC002"]["id"],
                                                       "op": "trash", "scope": "jpg"})
        self.assertTrue(marked["ok"])
        self.assertNotIn("archive_proof", items["DSC002"])
        self.write(archive, b"jpg-modified")
        result = self.confirm(2)
        self.assertTrue(result["ok"])
        self.assertEqual((result["removed"], result["groups"]), (1, 1))
        self.assertTrue(result["failed"])
        self.assertEqual(open_bytes(protected_source), b"jpg-original")
        self.assertFalse(os.path.exists(manual_source))
        self.assertEqual(result["trash"]["files"], 1)

    def test_valid_final_confirm_deletes_only_synthetic_source_copy(self):
        source = self.source("DSC001.JPG")
        archive = self.archive("DSC001.JPG")
        self.load()
        self.queue()
        result = self.confirm(1)
        self.assertTrue(result["ok"])
        self.assertEqual((result["removed"], result["groups"]), (1, 1))
        self.assertEqual(result["failed"], [])
        self.assertFalse(os.path.exists(source))
        self.assertEqual(open_bytes(archive), b"source-photo")
        self.assertEqual(result["trash"]["files"], 0)

    def test_wrong_kind_proof_stays_protected_through_sync_save_and_reopen(self):
        source = self.source("DSC001.JPG")
        archive = self.archive("DSC001.JPG")
        item = self.load()["DSC001"]
        item["trash"] = ["jpg"]
        item["archive_proof"] = {"raw": [{"source": source, "archive": archive}]}
        self.server.session.sync(item)
        saved = self.project_module.Project(self.card)
        self.assertEqual(saved.archive_proof_of(item["id"]), {"jpg": []})
        self.server.session = self.server.Session()
        self.load()
        result = self.confirm(1)
        self.assertFalse(result["ok"])
        self.assertEqual(open_bytes(source), b"source-photo")

    def test_both_config_apis_reject_invalid_archive_roots_without_changing_config(self):
        original = copy.deepcopy(self.server.C.load()["archive_roots"])
        invalid = ([{"path": "/"}], [{"path": os.path.expanduser("~")}],
                   [{"path": os.path.join(self.tmp.name, "new-missing-root")}],
                   [{"path": " "}], [False], ["not-an-object"],
                   [{"path": self.jpg_root}] * 3, {"path": self.jpg_root})
        for path in ("/api/archive-roots", "/api/config"):
            for roots in invalid:
                body = ({"roots": copy.deepcopy(roots)} if path == "/api/archive-roots"
                        else {"config": {"archive_roots": copy.deepcopy(roots)}})
                with self.subTest(api=path, roots=roots):
                    with self.assertRaises(self.server.ActionError):
                        self.handler._api_post(path, body)
                    self.assertEqual(self.server.C.load()["archive_roots"], original)

    def test_both_config_apis_preserve_disconnected_old_roots(self):
        missing = os.path.join(self.tmp.name, "previously-connected-drive")
        existing = [{"name": "旧归档", "path": missing}, None]
        self.server.C.save({**self.server.C.load(), "archive_roots": existing})
        for path in ("/api/archive-roots", "/api/config"):
            body = ({"roots": existing} if path == "/api/archive-roots"
                    else {"config": {"archive_roots": existing}})
            with self.subTest(api=path):
                result = self.handler._api_post(path, copy.deepcopy(body))
                self.assertTrue(result["ok"])
                self.assertEqual(self.server.C.load()["archive_roots"], existing)

    def test_cleanup_request_requires_expected_source(self):
        self.source("DSC001.JPG")
        self.archive("DSC001.JPG")
        self.load()
        result = self.handler._api_post("/api/archived/cleanup", {"confirm": "queue"})
        self.assertFalse(result["ok"])
        self.assertEqual(self.server.session.trash_plan()[1]["files"], 0)

    def test_stale_source_cleanup_request_is_rejected_after_source_switch(self):
        source = self.source("DSC001.JPG")
        self.archive("DSC001.JPG")
        self.load()
        new_root = os.path.join(self.tmp.name, "other-card")
        other_source = self.write(os.path.join(new_root, "DSC002.JPG"), b"other-card-original")
        self.server.session.load(new_root)
        with self.assertRaises(self.server.ActionError):
            self.queue()
        self.assertEqual(self.server.session.trash_plan()[1]["files"], 0)
        self.assertEqual(open_bytes(source), b"source-photo")
        self.assertEqual(open_bytes(other_source), b"other-card-original")

    def test_stale_source_final_confirmation_is_rejected_even_with_same_file_count(self):
        source = self.source("DSC001.JPG")
        self.archive("DSC001.JPG")
        self.load()
        self.queue()
        new_root = os.path.join(self.tmp.name, "other-card")
        other_source = self.write(os.path.join(new_root, "DSC002.JPG"), b"other-card-original")
        self.server.session.load(new_root)
        other = self.server.session.items[0]
        self.handler._api_post("/api/action", {"id": other["id"], "op": "trash", "scope": "jpg"})
        result = self.confirm(1)
        self.assertFalse(result["ok"])
        self.assertIn("来源已变化", result["error"])
        self.assertEqual(open_bytes(source), b"source-photo")
        self.assertEqual(open_bytes(other_source), b"other-card-original")

    def test_unmarking_protected_jpg_does_not_protect_remaining_manual_raw(self):
        jpg = self.source("DSC001.JPG", b"jpg-original")
        raw = self.source("DSC001.NEF", b"manual-trash-raw")
        self.archive("DSC001.JPG", b"jpg-original")
        item = self.load()["DSC001"]
        self.queue()
        self.handler._api_post("/api/action", {"id": item["id"], "op": "trash", "scope": "raw"})
        self.assertEqual(set(item["trash"]), {"jpg", "raw"})
        self.handler._api_post("/api/action", {"id": item["id"], "op": "untrash", "kinds": ["jpg"]})
        self.assertEqual(item["trash"], ["raw"])
        self.assertNotIn("archive_proof", item)
        self.assertIsNone(self.project_module.Project(self.card).archive_proof_of(item["id"]))
        result = self.confirm(1)
        self.assertTrue(result["ok"])
        self.assertEqual(result["removed"], 1)
        self.assertFalse(os.path.exists(raw))
        self.assertEqual(open_bytes(jpg), b"jpg-original")

    def test_first_archive_changed_while_second_photo_is_verified_is_not_deleted(self):
        first_source = self.source("DSC001.JPG", b"jpg-original")
        first_archive = self.archive("DSC001.JPG", b"jpg-original")
        second_source = self.source("DSC002.JPG", b"other-original")
        second_archive = self.archive("DSC002.JPG", b"other-original")
        self.load()
        self.queue()
        verifying_second = threading.Event()
        archive_changed = threading.Event()
        thread_errors = []
        real_compare = A.same_file_contents

        def mutate_earlier_archive():
            try:
                if not verifying_second.wait(3):
                    raise AssertionError("second photo verification did not start")
                self.write(first_archive, b"jpg-modified")
            except Exception as error:
                thread_errors.append(error)
            finally:
                archive_changed.set()

        def compare_with_concurrent_change(source, archive):
            if source == second_source:
                verifying_second.set()
                if not archive_changed.wait(3):
                    raise AssertionError("archive mutation did not finish")
            return real_compare(source, archive)

        worker = threading.Thread(target=mutate_earlier_archive, daemon=True)
        worker.start()
        try:
            with mock.patch.object(A, "same_file_contents", side_effect=compare_with_concurrent_change):
                result = self.confirm(2)
        finally:
            verifying_second.set()
            worker.join(3)
        self.assertFalse(worker.is_alive())
        self.assertEqual(thread_errors, [])
        self.assertTrue(result["ok"])
        self.assertEqual(result["removed"], 1)
        self.assertTrue(result["failed"])
        self.assertEqual(open_bytes(first_source), b"jpg-original")
        self.assertFalse(os.path.exists(second_source))
        self.assertEqual(open_bytes(second_archive), b"other-original")
        self.assertEqual(result["trash"]["files"], 1)

    def test_untrash_action_waits_for_source_lock_before_changing_decision(self):
        source = self.source("DSC001.JPG")
        self.archive("DSC001.JPG")
        item = self.load()["DSC001"]
        self.queue()
        real_lock = self.server.session.lock
        main_thread = threading.get_ident()
        attempted_lock = threading.Event()
        entered_action = threading.Event()
        results, errors = [], []
        real_unmark = self.handler._unmark_trash

        class LockProbe:
            def __enter__(probe):
                if threading.get_ident() != main_thread:
                    attempted_lock.set()
                real_lock.acquire()
                return probe

            def __exit__(probe, exception_type, exception, traceback):
                real_lock.release()

        def observed_unmark(*args, **kwargs):
            entered_action.set()
            return real_unmark(*args, **kwargs)

        def untrash_worker():
            try:
                results.append(self.handler._api_post("/api/action", {
                    "id": item["id"], "op": "untrash", "kinds": ["jpg"]}))
            except Exception as error:
                errors.append(error)

        worker = threading.Thread(target=untrash_worker, daemon=True)
        started = False
        try:
            with mock.patch.object(self.server.session, "lock", LockProbe()), \
                 mock.patch.object(self.handler, "_unmark_trash", side_effect=observed_unmark):
                with real_lock:
                    worker.start()
                    started = True
                    self.assertTrue(attempted_lock.wait(3), "action never reached source lock")
                    self.assertFalse(entered_action.is_set(),
                                     "untrash changed its decision while source lock was held")
                    self.assertEqual(item["trash"], ["jpg"])
                worker.join(3)
        finally:
            if started:
                worker.join(3)
        self.assertFalse(worker.is_alive())
        self.assertEqual(errors, [])
        self.assertTrue(entered_action.is_set())
        self.assertTrue(results[0]["ok"])
        self.assertEqual(item["trash"], [])
        self.assertEqual(open_bytes(source), b"source-photo")


def open_bytes(path):
    with open(path, "rb") as stream:
        return stream.read()


if __name__ == "__main__":
    unittest.main()
