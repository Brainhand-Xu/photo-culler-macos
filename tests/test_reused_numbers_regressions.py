"""编号重用的缓存、归档清理、格式配对与竞争写入回归；仅使用临时合成文件。"""
import errno
import os
import unittest
from unittest import mock

import server
from culler import actions, archived, dupes, scanner
from culler import history as hist_module
from culler import project as project_module
from tests import test_reused_numbers as fixtures


class IdentityRegressions(fixtures.Base):
    def item_and_index(self):
        items, _ = scanner.scan(str(self.card))
        return items[0], dupes.build(self.folders())

    def test_no_stem_hit_does_not_read_exif(self):
        fixtures.photo(self.card / "DSC_2911.JPG", fixtures.NEW)
        fixtures.photo(self.arch / "DSC_9999.JPG", fixtures.OLD)
        item, index = self.item_and_index()
        with mock.patch.object(dupes.R, "read_exif") as read:
            self.assertIsNone(dupes.match(item, index))
        read.assert_not_called()

    def test_cache_survives_index_invalidation_and_tracks_size_and_mtime(self):
        fixtures.photo(self.card / "DSC_2911.JPG", fixtures.NEW)
        target = fixtures.photo(self.arch / "DSC_2911.JPG", fixtures.OLD)
        item, index = self.item_and_index()
        with mock.patch.object(dupes.R, "read_exif", wraps=dupes.R.read_exif) as read:
            self.assertIsNone(dupes.match(item, index))
            dupes.invalidate()
            self.assertIsNone(dupes.match(item, index))
            self.assertEqual(read.call_count, 2)
            st = target.stat()
            os.utime(target, ns=(st.st_atime_ns, st.st_mtime_ns + 1_000_000))
            self.assertIsNone(dupes.match(item, index))
            self.assertEqual(read.call_count, 3)
            target.write_bytes(target.read_bytes() + b"padding")
            self.assertIsNone(dupes.match(item, index))
            self.assertEqual(read.call_count, 4)

    def test_exif_exception_is_cached_and_keeps_original_hint(self):
        fixtures.photo(self.card / "DSC_2911.JPG", fixtures.NEW)
        fixtures.photo(self.arch / "DSC_2911.JPG", fixtures.OLD, pad=10)
        item, index = self.item_and_index()
        with mock.patch.object(dupes.R, "read_exif", side_effect=ValueError("bad EXIF")) as read:
            for _ in range(2):
                self.assertEqual(dupes.match(item, index)["state"], dupes.CLASH)
            self.assertEqual(read.call_count, 1)

    def test_video_identity_is_used_after_unreadable_jpg_and_raw(self):
        fixtures.photo(self.card / "DSC_2911.JPG")
        fixtures.photo(self.card / "DSC_2911.NEF")
        fixtures.photo(self.card / "DSC_2911.MOV", fixtures.NEW)
        fixtures.photo(self.arch / "DSC_2911.JPG", fixtures.OLD)
        self.assertIsNone(self.verdict())

    def test_cleanup_uses_first_jpg_identity_even_for_byte_identical_raw(self):
        fixtures.photo(self.card / "DSC_2911.JPG", fixtures.NEW)
        fixtures.photo(self.card / "DSC_2911.NEF", fixtures.OLD)
        fixtures.photo(self.arch / "DSC_2911.NEF", fixtures.OLD)
        item, index = self.item_and_index()
        self.assertIsNone(dupes.match(item, index))
        rows, stats = archived.verified_copies([item], index, str(self.card))
        self.assertEqual(rows, [])
        self.assertEqual(stats["files"], 0)
        self.assertEqual(stats["failed"], [])


class SaveRegressions(fixtures.Base):
    def setUp(self):
        super().setUp()
        for target, name, value in (
                (project_module, "PROJECT_DIR", str(self.base / "projects")),
                (server.C, "CONFIG_DIR", str(self.base)),
                (server.C, "CONFIG_PATH", str(self.base / "config.json")),
                (hist_module, "HISTORY_PATH", str(self.base / "history.json")),
                (server, "session", server.Session()),
                (server, "runner", actions.ActionRunner())):
            patcher = mock.patch.object(target, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)
        self.handler = object.__new__(server.Handler)
        self.handler._json = lambda obj, code=200: obj

    def load(self, moves=None):
        server.session.load(str(self.card), True)
        item = server.session.items[0]
        moves = moves or {k: str(self.arch) for k in ("jpg", "raw", "sidecar") if item[k]}
        item["assign"] = server._build_assignment(
            item, moves, {k: "archive" for k in moves}, {k: 1 for k in moves}, at=1.0)
        server.session.sync(item)
        return item

    def save(self, policy=None):
        return self.handler._api_post("/api/save", {"conflict": policy} if policy else {})

    def test_sidecar_in_separate_job_reserves_the_shared_suffix(self):
        fixtures.photo(self.arch / "DSC_2911.JPG", fixtures.OLD)
        (self.arch / "DSC_2911-1.xmp").write_bytes(b"existing sidecar")
        fixtures.photo(self.card / "DSC_2911.JPG", fixtures.NEW)
        fixtures.photo(self.card / "DSC_2911.NEF", fixtures.NEW)
        (self.card / "DSC_2911.xmp").write_bytes(b"new sidecar")
        self.load()
        result = self.save()
        self.assertEqual((result["saved"], result["renamed"]), (3, 3))
        for ext in ("JPG", "NEF", "xmp"):
            self.assertTrue((self.arch / ("DSC_2911-2." + ext)).is_file())
        self.assertEqual((self.arch / "DSC_2911-1.xmp").read_bytes(), b"existing sidecar")

    def test_each_destination_chooses_its_own_smallest_suffix(self):
        other = self.base / "other"
        other.mkdir()
        fixtures.photo(self.arch / "DSC_2911.JPG", fixtures.OLD)
        fixtures.photo(self.arch / "DSC_2911-1.JPG", fixtures.OLD)
        fixtures.photo(other / "DSC_2911.NEF", fixtures.OLD)
        fixtures.photo(self.card / "DSC_2911.JPG", fixtures.NEW)
        fixtures.photo(self.card / "DSC_2911.NEF", fixtures.NEW)
        (self.card / "DSC_2911.xmp").write_bytes(b"new sidecar")
        self.load({"jpg": str(self.arch), "raw": str(other), "sidecar": str(other)})
        result = self.save()
        self.assertEqual(result["renamed"], 3)
        self.assertTrue((self.arch / "DSC_2911-2.JPG").is_file())
        self.assertTrue((other / "DSC_2911-1.NEF").is_file())
        self.assertTrue((other / "DSC_2911-1.xmp").is_file())

    def test_skip_excludes_true_conflict_from_reused_number_suffix(self):
        fixtures.photo(self.card / "DSC_2911.JPG", fixtures.NEW)
        fixtures.photo(self.card / "DSC_2911.NEF", fixtures.NEW)
        fixtures.photo(self.arch / "DSC_2911.JPG", fixtures.NEW, pad=10)
        fixtures.photo(self.arch / "DSC_2911.NEF", fixtures.OLD)
        fixtures.photo(self.arch / "DSC_2911-1.JPG", fixtures.OLD)
        self.load()
        result = self.save("skip")
        self.assertEqual((result["saved"], result["skipped"], result["renamed"]), (1, 1, 1))
        self.assertTrue((self.card / "DSC_2911.JPG").is_file())
        self.assertTrue((self.arch / "DSC_2911-1.NEF").is_file())

    def test_existing_copy_is_excluded_from_suffix_and_both_files_undo(self):
        for ext in ("JPG", "NEF"):
            fixtures.photo(self.card / ("DSC_2911." + ext), fixtures.NEW)
        original = fixtures.photo(self.arch / "DSC_2911.JPG", fixtures.NEW).read_bytes()
        fixtures.photo(self.arch / "DSC_2911.NEF", fixtures.OLD)
        fixtures.photo(self.arch / "DSC_2911-1.JPG", fixtures.OLD)
        item = self.load()
        result = self.save("use_existing")
        self.assertEqual((result["saved"], result["deduplicated"], result["renamed"]), (2, 1, 1))
        self.assertTrue((self.arch / "DSC_2911-1.NEF").is_file())
        self.handler._api_post("/api/save/undo_item", {"id": item["id"]})
        for ext in ("JPG", "NEF"):
            self.assertTrue((self.card / ("DSC_2911." + ext)).is_file())
        self.assertEqual((self.arch / "DSC_2911.JPG").read_bytes(), original)
        self.assertFalse((self.arch / "DSC_2911-1.NEF").exists())

    def test_unknown_sidecar_still_requires_choice_when_jpg_number_is_reused(self):
        fixtures.photo(self.card / "DSC_2911.JPG", fixtures.NEW)
        fixtures.photo(self.arch / "DSC_2911.JPG", fixtures.OLD)
        (self.card / "DSC_2911.xmp").write_bytes(b"new metadata")
        (self.arch / "DSC_2911.xmp").write_bytes(b"old metadata")
        self.load()
        check = self.handler._api_get("/api/save/conflicts", {})
        self.assertEqual(check["conflicts"]["count"], 1)
        with self.assertRaisesRegex(actions.ActionError, "选择处理方式"):
            self.save()
        self.assertTrue((self.card / "DSC_2911.JPG").is_file())

    def test_raw_identity_can_pair_a_jpg_without_readable_exif(self):
        fixtures.photo(self.card / "DSC_2911.JPG")
        fixtures.photo(self.card / "DSC_2911.NEF", fixtures.NEW)
        fixtures.photo(self.arch / "DSC_2911.JPG", fixtures.OLD)
        self.load()
        result = self.save()
        self.assertEqual((result["saved"], result["renamed"]), (2, 2))
        self.assertTrue((self.arch / "DSC_2911-1.JPG").is_file())
        self.assertTrue((self.arch / "DSC_2911-1.NEF").is_file())

    def test_first_jpg_identity_controls_a_raw_destination_conflict(self):
        fixtures.photo(self.card / "DSC_2911.JPG", fixtures.NEW)
        fixtures.photo(self.card / "DSC_2911.NEF", fixtures.OLD)
        fixtures.photo(self.arch / "DSC_2911.NEF", fixtures.OLD)
        self.load()
        result = self.save()
        self.assertEqual((result["saved"], result["renamed"]), (2, 2))
        self.assertTrue((self.arch / "DSC_2911-1.JPG").is_file())

    def test_single_item_undo_restores_all_renamed_original_names(self):
        fixtures.photo(self.arch / "DSC_2911.JPG", fixtures.OLD)
        fixtures.photo(self.card / "DSC_2911.JPG", fixtures.NEW)
        fixtures.photo(self.card / "DSC_2911.NEF", fixtures.NEW)
        (self.card / "DSC_2911.xmp").write_bytes(b"metadata")
        item = self.load()
        original = {f.name: f.read_bytes() for f in self.card.iterdir()}
        self.assertEqual(self.save()["renamed"], 3)
        self.handler._api_post("/api/save/undo_item", {"id": item["id"]})
        self.assertEqual({f.name: f.read_bytes() for f in self.card.iterdir()}, original)
        self.assertEqual(sorted(f.name for f in self.arch.iterdir()), ["DSC_2911.JPG"])

    def test_empty_plan_returns_zero_renamed(self):
        self.assertEqual(self.save()["renamed"], 0)

    def race_target(self):
        source = fixtures.photo(self.card / "DSC_2911.JPG", fixtures.NEW)
        original = source.read_bytes()
        fixtures.photo(self.arch / "DSC_2911.JPG", fixtures.OLD)
        self.load()
        return source, original, self.arch / "DSC_2911-1.JPG"

    def assert_race_preserved(self, result, source, original, target):
        self.assertEqual((result["saved"], result["renamed"]), (0, 0))
        self.assertEqual(len(result["failed"]), 1)
        self.assertEqual(source.read_bytes(), original)
        self.assertEqual(target.read_bytes(), b"other process")

    def test_hardlink_race_reports_error_without_overwrite(self):
        source, original, target = self.race_target()
        real_link = actions.os.link

        def occupy(src, dest):
            target.write_bytes(b"other process")
            return real_link(src, dest)

        with mock.patch.object(actions.os, "link", side_effect=occupy):
            result = self.save()
        self.assert_race_preserved(result, source, original, target)

    def test_cross_volume_exclusive_create_preserves_competing_file(self):
        source, original, target = self.race_target()
        real_open = actions.os.open

        def occupy(path, flags, *args, **kwargs):
            if str(path) == str(target):
                target.write_bytes(b"other process")
            return real_open(path, flags, *args, **kwargs)

        with mock.patch.object(actions, "_same_volume", return_value=False), \
                mock.patch.object(actions.os, "open", side_effect=occupy):
            result = self.save()
        self.assert_race_preserved(result, source, original, target)

    def test_unsupported_hardlink_fallback_preserves_competing_file(self):
        source, original, target = self.race_target()

        def occupy(src, dest):
            target.write_bytes(b"other process")
            raise OSError(errno.EPERM, "hardlinks unavailable")

        with mock.patch.object(actions.os, "link", side_effect=occupy):
            result = self.save()
        self.assert_race_preserved(result, source, original, target)


if __name__ == "__main__":
    unittest.main()
