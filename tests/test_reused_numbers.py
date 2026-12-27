"""相机编号重用：同名但拍摄时间不同的照片不算冲突（任务 005 验收测试）。

相机计数器满了会从头编号，于是新拍的 DSC_2911 和半年前归档的 DSC_2911 同名，
其实是两张不同的照片。规则：同名时先比「拍摄时间 + 相机型号」——
  - 都读得到且不一样 → 编号重用，不提示、保存时自动加后缀，不弹窗；
  - 一样 → 按原来的规则（同大小=已归档，不同大小=同名冲突）；
  - 任一边读不到 → 保守，按原来的规则。
加后缀时，同一组照片落进同一个文件夹的所有文件共用一个后缀，JPG 和 RAW 永远配对。
"""
import io
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

import server  # noqa: E402
from culler import dupes  # noqa: E402
from culler import history as hist_module  # noqa: E402
from culler import project as project_module  # noqa: E402
from culler import scanner  # noqa: E402
from culler.actions import ActionError, ActionRunner  # noqa: E402

OLD = "2026:01:29 19:12:47"   # 半年前那张
NEW = "2026:08:10 12:40:53"   # 卡上新拍的


def photo(path, shot=None, model="NIKON Z6_3", pad=0, color=(10, 20, 30)):
    """写一张带 EXIF 的小 JPEG。RAW 也用 JPEG 字节冒充，只换扩展名。
    shot=None 时不写任何 EXIF（模拟读不到拍摄时间）。pad 用来改变文件大小。"""
    buf = io.BytesIO()
    im = Image.new("RGB", (8, 6), color)
    if shot is None:
        im.save(buf, "JPEG")
    else:
        ex = Image.Exif()
        ex[0x010F] = "NIKON CORPORATION"
        ex[0x0110] = model
        ex.get_ifd(0x8769)[0x9003] = shot
        im.save(buf, "JPEG", exif=ex)
    Path(path).write_bytes(buf.getvalue() + b"\0" * pad)
    return Path(path)


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.base = Path(self.tmp.name)
        self.card = self.base / "card"
        self.arch = self.base / "archive"
        self.card.mkdir()
        self.arch.mkdir()
        dupes.invalidate()
        self.addCleanup(dupes.invalidate)

    def folders(self):
        return [{"slot": 1, "name": "归档", "path": str(self.arch)}]

    def verdict(self, stem="DSC_2911"):
        items, _stats = scanner.scan(str(self.card))
        item = next(it for it in items if it["stem"] == stem)
        return dupes.match(item, dupes.build(self.folders()))


class ArchivedHintTests(Base):
    def test_same_name_different_shot_is_not_flagged(self):
        photo(self.card / "DSC_2911.JPG", NEW)
        photo(self.arch / "DSC_2911.JPG", OLD, pad=100)
        self.assertIsNone(self.verdict())

    def test_same_name_same_shot_different_size_is_still_a_clash(self):
        photo(self.card / "DSC_2911.JPG", NEW)
        photo(self.arch / "DSC_2911.JPG", NEW, pad=100)
        self.assertEqual(self.verdict()["state"], dupes.CLASH)

    def test_same_name_same_shot_same_size_is_archived(self):
        photo(self.card / "DSC_2911.JPG", NEW)
        photo(self.arch / "DSC_2911.JPG", NEW)
        self.assertEqual(self.verdict()["state"], dupes.SAME)

    def test_different_camera_same_time_is_a_different_photo(self):
        photo(self.card / "DSC_2911.JPG", NEW)
        photo(self.arch / "DSC_2911.JPG", NEW, model="NIKON Z8", pad=100)
        self.assertIsNone(self.verdict())

    def test_other_format_with_different_shot_is_not_flagged(self):
        photo(self.card / "DSC_2911.JPG", NEW)
        photo(self.arch / "DSC_2911.NEF", OLD)
        self.assertIsNone(self.verdict())

    def test_other_format_with_same_shot_is_kin(self):
        photo(self.card / "DSC_2911.JPG", NEW)
        photo(self.arch / "DSC_2911.NEF", NEW)
        self.assertEqual(self.verdict()["state"], dupes.KIN)

    def test_only_the_reused_number_is_dropped_when_both_exist(self):
        # 归档里同一个编号有两张：一张是这次拍的另一个格式，一张是半年前的
        photo(self.card / "DSC_2911.JPG", NEW)
        photo(self.arch / "DSC_2911.NEF", NEW)
        sub = self.arch / "旧"
        sub.mkdir()
        photo(sub / "DSC_2911.JPG", OLD, pad=100)
        got = self.verdict()
        self.assertEqual(got["state"], dupes.KIN)
        self.assertEqual([h["ext"] for h in got["hits"]], [".nef"])

    def test_card_jpg_unreadable_but_raw_readable_still_compares(self):
        # 卡上这组 JPG 没有 EXIF，但 NEF 有 —— 用同组任何一个读得到的文件
        photo(self.card / "DSC_2911.JPG", None)
        photo(self.card / "DSC_2911.NEF", NEW)
        photo(self.arch / "DSC_2911.JPG", OLD, pad=100)
        self.assertIsNone(self.verdict())

    # ── 故意出错：读不到时间就保守处理 ──────────────────────────

    def test_archive_without_exif_falls_back_to_old_rule(self):
        photo(self.card / "DSC_2911.JPG", NEW)
        photo(self.arch / "DSC_2911.JPG", None, pad=100)
        self.assertEqual(self.verdict()["state"], dupes.CLASH)

    def test_card_without_exif_falls_back_to_old_rule(self):
        photo(self.card / "DSC_2911.JPG", None)
        photo(self.arch / "DSC_2911.JPG", OLD, pad=100)
        self.assertEqual(self.verdict()["state"], dupes.CLASH)

    def test_corrupt_archive_file_does_not_crash(self):
        photo(self.card / "DSC_2911.JPG", NEW)
        (self.arch / "DSC_2911.JPG").write_bytes(b"\xff\xd8\xff\xe1\x00\x10Exif\x00\x00MM\x00*garbage")
        self.assertEqual(self.verdict()["state"], dupes.CLASH)

    def test_unreadable_heif_export_keeps_kin_hint(self):
        photo(self.card / "DSC_2911.JPG", NEW)
        (self.arch / "DSC_2911.heif").write_bytes(b"\0\0\0\x18ftypheic not really")
        self.assertEqual(self.verdict()["state"], dupes.KIN)


class SaveTests(Base):
    def setUp(self):
        super().setUp()
        self.patchers = [
            mock.patch.object(project_module, "PROJECT_DIR", str(self.base / "projects")),
            mock.patch.object(server.C, "CONFIG_DIR", str(self.base)),
            mock.patch.object(server.C, "CONFIG_PATH", str(self.base / "config.json")),
            mock.patch.object(hist_module, "HISTORY_PATH", str(self.base / "history.json")),
        ]
        for patcher in self.patchers:
            patcher.start()
            self.addCleanup(patcher.stop)
        self.old_session, self.old_runner = server.session, server.runner
        self.addCleanup(self._restore)
        server.session = server.Session()
        server.runner = ActionRunner()
        self.handler = object.__new__(server.Handler)
        self.handler._json = lambda obj, code=200: obj

    def _restore(self):
        server.session, server.runner = self.old_session, self.old_runner

    def load_and_assign(self, stem="DSC_2911"):
        server.session.load(str(self.card), True)
        item = next(it for it in server.session.items if it["stem"] == stem)
        kinds = [k for k in ("jpg", "raw") if item[k]]
        item["assign"] = {
            "preset": "归档", "at": 1.0,
            "moves": [[k, str(self.arch)] for k in kinds],
            "labels": {k: "归档" for k in kinds}, "slots": {k: 1 for k in kinds},
            "bytes": sum(f["size"] for k in kinds for f in item[k]),
        }
        server.session.sync(item)
        return item

    def names(self):
        return sorted(p.name for p in self.arch.iterdir())

    def test_reused_number_saves_without_asking_and_pairs_suffix(self):
        old_jpg = photo(self.arch / "DSC_2911.JPG", OLD, pad=100)
        old_bytes = old_jpg.read_bytes()
        photo(self.card / "DSC_2911.JPG", NEW)
        photo(self.card / "DSC_2911.NEF", NEW, pad=7)
        self.load_and_assign()

        check = self.handler._api_get("/api/save/conflicts", {})
        self.assertEqual(check["conflicts"]["count"], 0)

        r = self.handler._api_post("/api/save", {})       # 不给冲突处理方式也能存
        self.assertEqual(r["saved"], 2)
        self.assertEqual(r["skipped"], 0)
        self.assertEqual(r["renamed"], 2)
        # 旧照片原封不动；新的 JPG 和 NEF 共用 -1，即使 DSC_2911.NEF 这个名字本来空着
        self.assertEqual(self.names(), ["DSC_2911-1.JPG", "DSC_2911-1.NEF", "DSC_2911.JPG"])
        self.assertEqual(old_jpg.read_bytes(), old_bytes)
        self.assertEqual(list(self.card.iterdir()), [])

    def test_shared_suffix_skips_numbers_taken_by_any_file_of_the_group(self):
        photo(self.arch / "DSC_2911.JPG", OLD, pad=100)
        photo(self.arch / "DSC_2911-1.NEF", "2026:03:01 10:00:00")   # 另一次编号重用留下的
        photo(self.card / "DSC_2911.JPG", NEW)
        photo(self.card / "DSC_2911.NEF", NEW, pad=7)
        self.load_and_assign()
        r = self.handler._api_post("/api/save", {})
        self.assertEqual(r["saved"], 2)
        self.assertIn("DSC_2911-2.JPG", self.names())
        self.assertIn("DSC_2911-2.NEF", self.names())
        self.assertNotIn("DSC_2911-1.JPG", self.names())

    def test_no_conflict_keeps_original_names(self):
        photo(self.card / "DSC_2911.JPG", NEW)
        photo(self.card / "DSC_2911.NEF", NEW, pad=7)
        self.load_and_assign()
        r = self.handler._api_post("/api/save", {})
        self.assertEqual(r["renamed"], 0)
        self.assertEqual(self.names(), ["DSC_2911.JPG", "DSC_2911.NEF"])

    def test_real_conflict_still_requires_a_choice(self):
        photo(self.arch / "DSC_2911.JPG", NEW, pad=100)        # 同一次拍摄、大小不同
        photo(self.card / "DSC_2911.JPG", NEW)
        self.load_and_assign()
        check = self.handler._api_get("/api/save/conflicts", {})
        self.assertEqual(check["conflicts"]["count"], 1)
        with self.assertRaisesRegex(ActionError, "选择处理方式"):
            self.handler._api_post("/api/save", {})
        self.assertTrue((self.card / "DSC_2911.JPG").exists())

    def test_keep_both_on_real_conflict_also_pairs_suffix(self):
        photo(self.arch / "DSC_2911.JPG", NEW, pad=100)
        photo(self.card / "DSC_2911.JPG", NEW)
        photo(self.card / "DSC_2911.NEF", NEW, pad=7)
        self.load_and_assign()
        r = self.handler._api_post("/api/save", {"conflict": "rename"})
        self.assertEqual(r["saved"], 2)
        self.assertEqual(self.names(), ["DSC_2911-1.JPG", "DSC_2911-1.NEF", "DSC_2911.JPG"])

    def test_skip_on_real_conflict_moves_nothing_of_that_group_name(self):
        photo(self.arch / "DSC_2911.JPG", NEW, pad=100)
        photo(self.card / "DSC_2911.JPG", NEW)
        self.load_and_assign()
        r = self.handler._api_post("/api/save", {"conflict": "skip"})
        self.assertEqual(r["skipped"], 1)
        self.assertTrue((self.card / "DSC_2911.JPG").exists())

    def test_undo_brings_renamed_files_back_under_original_names(self):
        photo(self.arch / "DSC_2911.JPG", OLD, pad=100)
        photo(self.card / "DSC_2911.JPG", NEW)
        photo(self.card / "DSC_2911.NEF", NEW, pad=7)
        self.load_and_assign()
        self.handler._api_post("/api/save", {})
        event = next(e for e in reversed(server.session.project.events)
                     if e.get("op") == "save" and e.get("undo"))
        self.handler._undo_log_event({"event_id": event["id"]})
        self.assertEqual(sorted(p.name for p in self.card.iterdir()),
                         ["DSC_2911.JPG", "DSC_2911.NEF"])
        self.assertEqual(self.names(), ["DSC_2911.JPG"])

    # ── 故意出错：读不到拍摄时间时绝不自动改名 ─────────────────

    def test_unknown_time_on_archive_side_still_asks(self):
        photo(self.arch / "DSC_2911.JPG", None, pad=100)
        photo(self.card / "DSC_2911.JPG", NEW)
        self.load_and_assign()
        with self.assertRaisesRegex(ActionError, "选择处理方式"):
            self.handler._api_post("/api/save", {})
        self.assertEqual(self.names(), ["DSC_2911.JPG"])

    def test_unknown_time_on_card_side_still_asks(self):
        photo(self.arch / "DSC_2911.JPG", OLD, pad=100)
        photo(self.card / "DSC_2911.JPG", None)
        self.load_and_assign()
        check = self.handler._api_get("/api/save/conflicts", {})
        self.assertEqual(check["conflicts"]["count"], 1)


if __name__ == "__main__":
    unittest.main()
