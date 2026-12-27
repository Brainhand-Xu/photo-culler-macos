# -*- coding: utf-8 -*-
"""归档根配置和跨地区目录索引；所有文件仅在临时夹具中创建。"""
import json
import os
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from culler import config
from culler import dupes as D


class ArchiveRootsTest(unittest.TestCase):
    def setUp(self):
        self.fixture = tempfile.TemporaryDirectory(prefix="archive-roots-")
        self.tmp = self.fixture.name
        self.card = os.path.join(self.tmp, "card")
        self.root = os.path.join(self.tmp, "JPG")
        self.kyoto = os.path.join(self.root, "trip", "Kyoto")
        self.nara = os.path.join(self.root, "trip", "Nara")
        for directory in (self.card, self.kyoto, self.nara):
            os.makedirs(directory)
        D.invalidate()

    def tearDown(self):
        D.invalidate()
        self.fixture.cleanup()

    def touch(self, path, data=b"photo"):
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "wb") as stream:
            stream.write(data)
        return path

    def item(self, name, data=b"photo"):
        path = self.touch(os.path.join(self.card, name), data)
        stem = os.path.splitext(name)[0]
        return {"id": stem, "stem": stem, "jpg": [{"name": name, "path": path,
                "size": len(data), "kind": "jpg"}], "raw": [], "video": []}

    def archive(self, path=None, name="JPG", slot=None):
        return {"path": path or self.root, "name": name, "slot": slot,
                "archive_root": True}

    def test_fixed_slots_preserve_invalid_and_empty_values(self):
        self.assertEqual(config.DEFAULTS["archive_roots"], [None, None])
        self.assertEqual(config.clean_archive_roots(None), [None, None])
        cleaned = config.clean_archive_roots([None, {"name": "  JPG  ", "path": self.root},
                                              {"name": "ignored", "path": self.card}])
        self.assertEqual(cleaned, [None, {"name": "JPG", "path": self.root}])
        for invalid in ({}, {"path": 42}, {"path": " "}, {"path": "bad\x00path"}, "folder"):
            self.assertEqual(config.clean_archive_roots([invalid]), [None, None])

    def test_names_and_paths_are_normalized(self):
        cleaned = config.clean_archive_roots([{"name": "a" * 40, "path": "~/archive"},
                                              {"path": self.root + "/../JPG"}])
        self.assertEqual(cleaned[0]["name"], "a" * 32)
        self.assertEqual(cleaned[0]["path"], os.path.abspath(os.path.expanduser("~/archive")))
        self.assertEqual(cleaned[1], {"name": "JPG", "path": self.root})
        self.assertEqual(config.clean_archive_roots([{"path": "relative-folder"}])[0]["path"],
                         os.path.abspath("relative-folder"))

    def test_load_and_save_clean_only_fixture_config(self):
        cfg_path = os.path.join(self.tmp, "config.json")
        with open(cfg_path, "w", encoding="utf-8") as stream:
            json.dump({"archive_roots": [{"path": " "}, {"name": " JPG ", "path": self.root,
                                                           "ignored": True}]}, stream)
        with patch.object(config, "CONFIG_DIR", self.tmp), patch.object(config, "CONFIG_PATH", cfg_path):
            loaded = config.load()
            self.assertEqual(loaded["archive_roots"], [None, {"name": "JPG", "path": self.root}])
            saved = config.save({**loaded, "archive_roots": [{"path": self.root}]})
            self.assertEqual(saved["archive_roots"], [{"name": "JPG", "path": self.root}, None])
            self.assertEqual(config.load()["archive_roots"], saved["archive_roots"])

    def test_parent_wins_in_either_input_order_and_counts_once(self):
        item = self.item("DSC001.JPG")
        self.touch(os.path.join(self.kyoto, "DSC001.JPG"))
        self.touch(os.path.join(self.nara, "DSC002.JPG"))
        small = {"slot": 1, "name": "京都", "path": self.kyoto}
        for folders in ([small, self.archive()], [self.archive(), small]):
            index = D.build(folders)
            self.assertEqual(index.files, 2)
            self.assertEqual(len(index.folders), 1)
            got = D.match(item, index)
            self.assertEqual(len(got["hits"]), 1)
            self.assertEqual(got["folders"], ["JPG / trip / Kyoto"])

    def test_realpath_alias_is_scanned_once(self):
        self.touch(os.path.join(self.kyoto, "DSC001.JPG"))
        alias = os.path.join(self.tmp, "alias")
        os.symlink(self.root, alias)
        index = D.build([self.archive(), self.archive(alias, "alias")])
        self.assertEqual(index.files, 1)
        self.assertEqual(len(index.folders), 1)
        self.assertEqual(len(index.by_stem["dsc001"]), 1)

    def test_archive_marker_wins_when_same_path_is_a_candidate(self):
        item = self.item("DSC001.JPG")
        self.touch(os.path.join(self.kyoto, "DSC001.JPG"))
        candidate = {"slot": 1, "name": "selected", "path": self.root}
        index = D.build([candidate, self.archive()])
        self.assertEqual(D.match(item, index)["folders"], ["JPG / trip / Kyoto"])

    def test_different_regions_match_and_candidate_switch_reuses_cache(self):
        kyoto = self.item("DSC001.JPG")
        nara = self.item("DSC002.JPG")
        self.touch(os.path.join(self.kyoto, "DSC001.JPG"))
        self.touch(os.path.join(self.nara, "DSC002.JPG"))
        folders = [{"slot": 1, "name": "京都", "path": self.kyoto}, self.archive()]
        first = D.index_for(folders)
        switched = [{"slot": 1, "name": "奈良", "path": self.nara}, self.archive()]
        self.assertIs(first, D.index_for(switched))
        self.assertEqual(D.match(kyoto, first)["folders"], ["JPG / trip / Kyoto"])
        self.assertEqual(D.match(nara, first)["folders"], ["JPG / trip / Nara"])

    def test_regular_candidates_keep_slot_and_label(self):
        item = self.item("DSC001.JPG")
        self.touch(os.path.join(self.kyoto, "DSC001.JPG"))
        got = D.match(item, D.build([{"slot": 3, "name": "京都", "path": self.kyoto}]))
        self.assertEqual(got["folders"], ["京都"])
        self.assertEqual(got["hits"][0]["slot"], 3)

    def test_card_alias_does_not_match_source_with_itself(self):
        item = self.item("DSC001.JPG")
        alias = os.path.join(self.tmp, "card-alias")
        os.symlink(self.card, alias)
        self.assertIsNone(D.match(item, D.build([self.archive(alias, "card alias")])))
        archive_item = {**item, "jpg": [{**item["jpg"][0],
                        "path": os.path.join(alias, "DSC001.JPG")}]}
        self.assertIsNone(D.match(archive_item, D.build([self.archive(self.card, "card")])))

    def test_sibling_with_same_path_prefix_is_not_covered(self):
        sibling = self.root + "-other"
        self.touch(os.path.join(self.kyoto, "DSC001.JPG"))
        self.touch(os.path.join(sibling, "DSC002.JPG"))
        index = D.build([self.archive(), {"slot": 2, "name": "other", "path": sibling}])
        self.assertEqual(index.files, 2)
        self.assertEqual(len(index.folders), 2)
        self.assertEqual(set(index.by_stem), {"dsc001", "dsc002"})

    def test_commonpath_error_does_not_drop_scan_root(self):
        self.touch(os.path.join(self.kyoto, "DSC001.JPG"))
        sibling = self.root + "-other"
        self.touch(os.path.join(sibling, "DSC002.JPG"))
        with patch.object(D.os.path, "commonpath", side_effect=ValueError("different roots")):
            index = D.build([self.archive(), {"slot": 2, "name": "other", "path": sibling}])
        self.assertEqual(index.files, 2)
        self.assertEqual(len(index.folders), 2)

    def test_file_and_nested_directory_symlinks_are_excluded(self):
        self.touch(os.path.join(self.kyoto, "DSC001.JPG"))
        os.symlink(os.path.join(self.kyoto, "DSC001.JPG"), os.path.join(self.nara, "DSC002.JPG"))
        outside = os.path.join(self.tmp, "outside")
        self.touch(os.path.join(outside, "DSC003.JPG"))
        os.symlink(outside, os.path.join(self.root, "outside"))
        index = D.build([self.archive()])
        self.assertEqual(index.files, 1)
        self.assertEqual(set(index.by_stem), {"dsc001"})

    def test_missing_child_is_reported_even_under_valid_root(self):
        missing = os.path.join(self.root, "missing")
        index = D.build([self.archive(), {"slot": 2, "name": "缺失", "path": missing}])
        self.assertEqual(len(index.folders), 2)
        self.assertTrue(index.folders[1]["missing"])

    def test_cache_key_includes_output_markers(self):
        self.touch(os.path.join(self.kyoto, "DSC001.JPG"))
        ordinary = {"slot": 1, "name": "JPG", "path": self.root}
        first = D.index_for([ordinary])
        marked = {**ordinary, "archive_root": True}
        second = D.index_for([marked])
        self.assertIsNot(first, second)
        third = D.index_for([{**marked, "slot": 2}])
        self.assertIsNot(second, third)


if __name__ == "__main__":
    unittest.main()
