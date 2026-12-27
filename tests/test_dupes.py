# -*- coding: utf-8 -*-
"""已归档提醒：索引 + 比对。"""
import os
import shutil
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from culler import dupes as D
from culler import scanner


def touch(path, blob=b"x"):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f:
        f.write(blob)


class DupeTest(unittest.TestCase):
    def setUp(self):
        D.invalidate()
        self.tmp = tempfile.mkdtemp(prefix="dupes-")
        self.card = os.path.join(self.tmp, "card")
        self.keep = os.path.join(self.tmp, "精选")
        self.raws = os.path.join(self.tmp, "底片")
        for d in (self.card, self.keep, self.raws):
            os.makedirs(d)
        # 卡上四组
        touch(os.path.join(self.card, "DSC001.JPG"), b"a" * 100)
        touch(os.path.join(self.card, "DSC001.ARW"), b"A" * 300)
        touch(os.path.join(self.card, "DSC002.JPG"), b"b" * 100)
        touch(os.path.join(self.card, "DSC003.JPG"), b"c" * 100)
        touch(os.path.join(self.card, "DSC004.JPG"), b"d" * 100)
        self.items, _ = scanner.scan(self.card)
        self.by_stem = {i["stem"]: i for i in self.items}

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)
        D.invalidate()

    def folders(self):
        return [{"slot": 1, "name": "精选", "path": self.keep},
                {"slot": 2, "name": "底片", "path": self.raws}, None, None]

    def test_same_name_same_size_is_filed(self):
        touch(os.path.join(self.keep, "DSC001.JPG"), b"a" * 100)
        index = D.build(self.folders())
        got = D.match(self.by_stem["DSC001"], index)
        self.assertEqual(got["state"], D.SAME)
        self.assertEqual(got["filed"], ["jpg"])
        self.assertEqual(got["folders"], ["精选"])
        # RAW 还没归档，整组就不算归完
        self.assertFalse(got["all_filed"])

    def test_all_kinds_filed(self):
        touch(os.path.join(self.keep, "DSC001.JPG"), b"a" * 100)
        touch(os.path.join(self.raws, "DSC001.ARW"), b"A" * 300)
        got = D.match(self.by_stem["DSC001"], D.build(self.folders()))
        self.assertTrue(got["all_filed"])
        self.assertEqual(sorted(got["filed"]), ["jpg", "raw"])
        self.assertEqual(sorted(got["folders"]), ["底片", "精选"])

    def test_same_name_other_size_is_clash(self):
        touch(os.path.join(self.keep, "DSC002.JPG"), b"z" * 999)
        got = D.match(self.by_stem["DSC002"], D.build(self.folders()))
        self.assertEqual(got["state"], D.CLASH)
        self.assertEqual(got["clash"], ["jpg"])
        self.assertFalse(got["all_filed"])

    def test_same_stem_other_ext_is_kin(self):
        touch(os.path.join(self.raws, "DSC003.ARW"), b"C" * 300)
        got = D.match(self.by_stem["DSC003"], D.build(self.folders()))
        self.assertEqual(got["state"], D.KIN)
        self.assertEqual(got["kin"], [".arw"])

    def test_sidecar_in_folder_is_not_a_trace(self):
        # 归档夹里只有个 .xmp，照片本身还没搬过去 —— 不该报「已经归档」
        touch(os.path.join(self.raws, "DSC004.xmp"), b"<x/>")
        self.assertIsNone(D.match(self.by_stem["DSC004"], D.build(self.folders())))

    def test_no_trace(self):
        self.assertIsNone(D.match(self.by_stem["DSC004"], D.build(self.folders())))

    def test_nested_folder_counts(self):
        touch(os.path.join(self.keep, "2024", "冲绳", "DSC004.JPG"), b"d" * 100)
        got = D.match(self.by_stem["DSC004"], D.build(self.folders()))
        self.assertEqual(got["state"], D.SAME)

    def test_folder_inside_card_does_not_match_itself(self):
        inner = os.path.join(self.card, "已选")
        os.makedirs(inner)
        folders = [{"slot": 1, "name": "已选", "path": self.card}, None, None, None]
        got = D.match(self.by_stem["DSC001"], D.build(folders))
        self.assertIsNone(got)   # 卡上的文件不能跟自己算重复

    def test_missing_folder_is_reported(self):
        gone = os.path.join(self.tmp, "不存在")
        index = D.build([{"slot": 1, "name": "不存在", "path": gone}, None, None, None])
        self.assertTrue(index.folders[0]["missing"])
        self.assertEqual(index.files, 0)

    def test_cache_reuses_and_invalidates(self):
        touch(os.path.join(self.keep, "DSC001.JPG"), b"a" * 100)
        first = D.index_for(self.folders())
        self.assertIs(first, D.index_for(self.folders()))     # TTL 内复用
        touch(os.path.join(self.keep, "DSC002.JPG"), b"b" * 100)
        self.assertIsNone(D.match(self.by_stem["DSC002"], D.index_for(self.folders())))
        D.invalidate()
        fresh = D.index_for(self.folders())
        self.assertIsNot(first, fresh)
        self.assertIsNotNone(D.match(self.by_stem["DSC002"], fresh))

    def test_two_slots_same_folder_scanned_once(self):
        touch(os.path.join(self.keep, "DSC001.JPG"), b"a" * 100)
        index = D.build([{"slot": 1, "name": "精选", "path": self.keep},
                         {"slot": 2, "name": "另一个名字", "path": self.keep},
                         None, None])
        self.assertEqual(len(index.folders), 1)
        self.assertEqual(len(D.match(self.by_stem["DSC001"], index)["hits"]), 1)

    def test_scan_items_batch(self):
        touch(os.path.join(self.keep, "DSC001.JPG"), b"a" * 100)
        touch(os.path.join(self.keep, "DSC002.JPG"), b"z" * 999)
        index, hits = D.scan_items(self.items, self.folders(), force=True)
        self.assertEqual(set(hits), {self.by_stem["DSC001"]["id"],
                                     self.by_stem["DSC002"]["id"]})
        self.assertTrue(index.usable)


if __name__ == "__main__":
    unittest.main()
