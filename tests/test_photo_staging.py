"""Photos 暂存、同步确认、重扫和缓存清理的本地契约。"""
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest import mock

import server
from culler import config
from culler import project


class PhotoStagingTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.base = Path(temp.name)
        self.cache = self.base / "Photos"
        self.root = self.cache / "album" / "batch-00000000"
        self.root.mkdir(parents=True)
        self.session = server.Session()
        self._patch(server, session=self.session, PHOTOS_CACHE_DIR=str(self.cache),
                    list_volumes=mock.Mock(return_value=[]), volume_free=mock.Mock(return_value={}))
        self._patch(config, CONFIG_DIR=str(self.base / "config"),
                    CONFIG_PATH=str(self.base / "config" / "config.json"))
        self._patch(project, PROJECT_DIR=str(self.base / "projects"))
        self.history = mock.Mock()
        self._patch(server.HIST, record=self.history, touch_card=mock.Mock(),
                    card_stats=mock.Mock(return_value={}), sync_progress=mock.Mock())
        self._patch(server.engine, prefetch=mock.Mock())
        self.handler = object.__new__(server.Handler)
        self.handler._json = lambda payload, code=200: payload
        config.save({"photo_album_slots": [{"id": "a", "name": "旅行"}]})

    def _patch(self, target, **values):
        patch = mock.patch.multiple(target, **values)
        patch.start()
        self.addCleanup(patch.stop)

    def _asset(self, key=1, meta=None, mtime=100, linked=True, raw=False):
        directory = self.root / (f"{key:016x}" if linked else f"unlinked-{key}")
        directory.mkdir(exist_ok=True)
        path = directory / f"IMG_{key}.jpg"
        path.write_bytes(b"photo")
        os.utime(path, (mtime, mtime))
        if raw:
            (directory / f"IMG_{key}.raf").write_bytes(b"raw")
        if linked:
            (directory / server.PHOTO_ASSET_MARKER).write_text(f"asset-{key}", encoding="utf-8")
        if meta is not None:
            (directory / server.PHOTO_META_MARKER).write_text(json.dumps(meta), encoding="utf-8")
        return directory

    def _post(self, path, **body):
        return self.handler._api_post(path, body)

    def _scan(self, source_kind="photos"):
        return self._post("/api/scan", dir=str(self.root), source_kind=source_kind)

    def _action(self, op, item=None, **body):
        return self._post("/api/action", op=op, id=(item or self.session.items[0])["id"], **body)

    def _undo(self, result):
        return self._post("/api/log/undo", event_id=result["record"]["event_id"])

    def _commit(self, **body):
        return self._post("/api/photos/commit-sync", **body)

    def test_per_album_cursors_clean_on_save_and_load(self):
        legacy = {"album_id": "a", "next_offset": True, "local_only": False,
                  "time_scope": "year", "skipped_cloud": 5}
        invalid = {"time_scope": 12, "local_only": 1, "skipped_cloud": True}
        batches = {"": legacy, " ": legacy, "x" * 161: legacy, 3: legacy,
                   "invalid": invalid, "bad": [], "a": legacy, "b": {"next_offset": 4},
                   "x" * 160: {"next_offset": 7}}
        batches.update({f"album-{i}": {"next_offset": i, "unknown": []} for i in range(30)})
        saved = config.save({"photo_batch": legacy, "photo_batches": batches})
        self.assertEqual(len(saved["photo_batches"]), 24)
        self.assertEqual(saved["photo_batches"]["a"], legacy)
        self.assertEqual(saved["photo_batches"]["b"], {"next_offset": 4})
        self.assertIn("x" * 160, saved["photo_batches"])
        self.assertIn("album-20", saved["photo_batches"])
        self.assertNotIn("album-21", saved["photo_batches"])
        self.assertNotIn("3", saved["photo_batches"])
        self.assertEqual(config.load()["photo_batch"], legacy)
        self.assertEqual(config.load()["photo_batches"], saved["photo_batches"])
        path = Path(config.CONFIG_PATH)
        path.write_text(json.dumps({"photo_batches": {"a": invalid, "b": legacy}}), encoding="utf-8")
        self.assertEqual(config.load()["photo_batches"], {"b": legacy})

    def test_scan_metadata_allowlist_and_shot_time_sort(self):
        self._asset(1, {"shot_at": 300.5, "is_live": True, "is_favorite": False,
                        "is_screenshot": True, "is_burst": False, "is_hdr": True,
                        "in_cloud": 1, "albums": [0] + [str(i) for i in range(80)],
                        "camera": "镜" * 70, "private": "discard"}, mtime=1)
        self._asset(2, {"shot_at": -10, "in_cloud": True}, mtime=200)
        bad = self._asset(3, mtime=100)
        (bad / server.PHOTO_META_MARKER).write_bytes(b"\xff")
        self._asset(4, {"shot_at": True, "camera": [], "albums": 12}, mtime=12)
        self._asset(5, mtime=10)
        items = self._scan()["items"]
        self.assertEqual([item["stem"] for item in items], [f"IMG_{i}" for i in range(1, 6)])
        self.assertEqual(items[0]["photo_meta"], {
            "shot_at": 300.5, "is_live": True, "is_favorite": False,
            "is_screenshot": True, "is_burst": False, "is_hdr": True,
            "albums": [str(i) for i in range(64)], "camera": "镜" * 64,
        })
        self.assertEqual([item["photo_meta"] for item in items[1:]],
                         [{"in_cloud": True}, None, {}, None])
        self.assertTrue(all(item["photo_meta"] is None for item in self._scan("folder")["items"]))

    def test_album_toggle_priority_trash_and_undo_after_reload(self):
        self._asset()
        self._scan()
        self._action("trash")
        album = self._action("photo_album", slot=0, album_id="fallback", album_name="备用")
        item = album["item"]
        self.assertEqual(item["photo_albums"], [{"slot": 1, "id": "a", "name": "旅行"}])
        self.assertEqual(item["trash"], [])
        self.assertEqual(album["record"]["preset"], "旅行")
        self.assertTrue(server._item_decided(self.session.items[0]))
        self._scan()
        undone = self._undo(album)
        self.assertEqual(undone["items"][0]["trash"], ["jpg"])
        self.assertEqual(undone["photo_pending"]["groups"], 0)
        self._action("photo_album", slot=2, album_id="fallback", album_name="备用")
        toggled = self._action("photo_album", slot=2, album_id="fallback", album_name="备用")
        self.assertEqual(toggled["item"]["photo_albums"], [])

    def test_invalid_album_slots_and_folder_actions(self):
        self._asset()
        self._scan()
        for slot in (-1, 4, True, "0", None, 1):
            with self.subTest(slot=slot), self.assertRaises(server.ActionError):
                self._action("photo_album", slot=slot)
        self.assertEqual(self.session.photo_sync_plan()["groups"], 0)
        self._scan("folder")
        for op in ("photo_album", "photo_fav", "photo_reset"):
            with self.subTest(op=op), self.assertRaises(server.ActionError):
                self._action(op, slot=0)
        self.session.items[0]["kept"] = True
        with self.assertRaisesRegex(server.ActionError, "请先取消保留"):
            self._action("trash")
        for endpoint in ("/api/photos/rescan", "/api/photos/commit-sync"):
            with self.assertRaises(server.ActionError):
                self._post(endpoint)

    def test_favorite_toggle_history_and_reset_undo(self):
        self._asset(meta={"is_favorite": False})
        self._scan()
        self._action("trash")
        fav = self._action("photo_fav")
        self.assertIs(fav["item"]["photo_fav"], True)
        self.assertTrue(fav["item"]["kept"])
        self.assertEqual(fav["item"]["trash"], [])
        returned = self._undo(fav)["items"][0]
        self.assertIsNone(returned["photo_fav"])
        self.assertFalse(returned["kept"])
        self.assertEqual(returned["trash"], ["jpg"])
        self._action("photo_album", slot=0)
        self._action("photo_fav", favorite=True)
        reset = self._action("photo_reset")
        self.assertFalse(reset["item"]["kept"])
        self.assertEqual(reset["item"]["photo_albums"], [])
        self.assertIsNone(reset["item"]["photo_fav"])
        restored = self._undo(reset)["items"][0]
        self.assertTrue(restored["kept"])
        self.assertIs(restored["photo_fav"], True)
        self.assertEqual(restored["photo_albums"][0]["id"], "a")
        self.assertEqual([call.kwargs["kept"] for call in self.history.call_args_list],
                         [1, -1, 1, -1, 1])
        self.assertIsNone(self._action("photo_fav")["item"]["photo_fav"])

    def test_favorite_false_persists_and_synced_false_overrides_metadata(self):
        self._asset(meta={"is_favorite": True})
        self._scan()
        self.assertIs(self._action("photo_fav", favorite=False)["item"]["photo_fav"], False)
        self.assertIs(self._scan()["items"][0]["photo_fav"], False)
        committed = self._commit(selected_albums=[])
        self.assertFalse(committed["items"][0]["kept"])
        self.assertIs(committed["items"][0]["synced_fav"], False)
        self.assertIs(self._scan()["items"][0]["synced_fav"], False)
        self.assertIs(self._action("photo_fav", favorite="toggle")["item"]["photo_fav"], True)
        self.assertIsNone(self._action("photo_fav", favorite=False)["item"]["photo_fav"])

    def test_photos_trash_is_one_undoable_change_and_invalid_scope_is_atomic(self):
        self._asset(raw=True)
        self._scan()
        self._action("photo_album", slot=0)
        self._action("photo_fav")
        item = self.session.items[0]
        before = server._marker_state(item)
        count = len(self.session.project.events)
        with self.assertRaises(server.ActionError):
            self._action("trash", scope="invalid")
        self.assertEqual(server._marker_state(item), before)
        trash = self._action("trash", scope="jpg")
        self.assertEqual(len(self.session.project.events), count + 1)
        self.assertEqual(trash["item"]["trash"], ["jpg"])
        self.assertFalse(trash["item"]["kept"])
        self.assertEqual(trash["item"]["photo_albums"], [])
        self.assertIsNone(trash["item"]["photo_fav"])
        self._undo(trash)
        self.assertEqual(server._marker_state(item), before)
        self.assertEqual([call.kwargs["kept"] for call in self.history.call_args_list],
                         [1, -1, 1])

    def test_sync_plan_selective_commit_dedup_and_persistence(self):
        self._asset(1, mtime=200)
        self._asset(2, meta={"is_favorite": True})
        self._scan()
        first, second = self.session.items
        album = self._action("photo_album", first, slot=0)
        self._action("photo_album", first, slot=1, album_id="b", album_name="工作")
        self._action("photo_album", second, slot=0)
        self._action("photo_fav", first)
        self._action("photo_fav", second)
        pending = self.handler._api_get("/api/photos/sync-plan", {})["photo_pending"]
        self.assertEqual(pending["groups"], 2)
        self.assertEqual(pending["albums"][0], {
            "id": "a", "name": "旅行", "slot": 1, "count": 2,
            "item_ids": [first["id"], second["id"]],
            "assets": [{"key": f"{i:016x}", "id": f"asset-{i}"} for i in (1, 2)],
        })
        self.assertEqual(pending["fav_on"]["item_ids"], [first["id"]])
        self.assertEqual(pending["fav_off"]["item_ids"], [second["id"]])
        self.assertEqual(self.handler._api_get("/api/state", {})["photo_pending"], pending)
        self.assertFalse(server._event_can_undo(self.session.project.event(album["record"]["event_id"])))
        partial = self._commit(selected_albums=["a"], include_fav=False)
        self.assertEqual(partial["groups"], 2)
        self.assertEqual(partial["photo_pending"]["albums"][0]["id"], "b")
        self.assertIs(partial["items"][1]["photo_fav"], False)
        self.assertTrue(partial["items"][1]["kept"])
        self._action("photo_album", second, slot=0)
        final = self._commit()
        self.assertEqual(final["groups"], 2)
        self.assertEqual(final["photo_pending"]["groups"], 0)
        self.assertEqual(self._commit()["groups"], 0)
        state = self._scan()["items"]
        self.assertEqual([a["id"] for a in state[0]["synced_albums"]], ["a", "b"])
        self.assertEqual(state[1]["synced_albums"], [{"id": "a", "name": "旅行"}])
        self.assertIs(state[0]["synced_fav"], True)
        self.assertIs(state[1]["synced_fav"], False)
        self.assertEqual([e["groups"] for e in self.session.project.events if e["op"] == "photo_sync"],
                         [2, 2])
        self.assertEqual([call.kwargs["kept"] for call in self.history.call_args_list], [1, 1])

    def test_unlinked_and_gone_items_stay_pending_and_invalid_commit_is_atomic(self):
        directory = self._asset(1)
        self._asset(2, linked=False)
        self._scan()
        first, second = self.session.items
        self._action("photo_album", first, slot=0)
        self._action("photo_fav", second)
        for body in ({"selected_albums": "a"}, {"selected_albums": [3]}, {"include_fav": 1}):
            with self.assertRaises(server.ActionError):
                self._commit(**body)
        self.assertEqual(self.session.photo_sync_plan()["groups"], 1)
        (directory / "IMG_1.jpg").rename(directory / "IMG_1.removed")
        first["status"] = "gone"
        self.assertEqual(self._commit()["groups"], 0)
        self.assertTrue(first["photo_albums"])
        self.assertIs(second["photo_fav"], True)

    def test_commit_blocks_undo_of_the_staged_album(self):
        self._asset()
        self._scan()
        staged = self._action("photo_album", slot=0)
        self.assertTrue(server._event_can_undo(
            self.session.project.event(staged["record"]["event_id"])))
        self._commit(include_fav=False)
        with self.assertRaisesRegex(server.ActionError, "不能再安全撤销"):
            self._undo(staged)
        self.assertEqual(self.session.items[0]["synced_albums"], [{"id": "a", "name": "旅行"}])

    def test_synced_state_survives_marker_undo_and_project_restore(self):
        self._asset(raw=True)
        self._scan()
        self._action("photo_album", slot=0)
        self._action("photo_fav")
        self._commit()
        reset = self._action("photo_reset")
        item = self.session.items[0]
        self.assertTrue(server._item_decided(item))
        trash = self._action("trash", scope="jpg")
        self.assertFalse(server._item_decided(item))
        self._undo(trash)
        self._undo(reset)
        state = server._full_item_state(item)
        self.assertNotIn("synced_albums", server._marker_state(item))
        store = self.session.project
        store.restore_item("new-id", state)
        store.save()
        saved = project.Project(str(self.root))
        self.assertEqual(saved.items["new-id"]["synced_albums"], [{"id": "a", "name": "旅行"}])
        self.assertIs(saved.items["new-id"]["synced_fav"], True)
        self.assertTrue(saved.kept_of("new-id"))
        saved.restore_item("synced-only", {"synced_fav": False})
        saved.restore_item("staged-only", {"photo_fav": False})
        saved.save()
        entries = project.Project(str(self.root)).items
        self.assertIs(entries["synced-only"]["synced_fav"], False)
        self.assertIs(entries["staged-only"]["photo_fav"], False)

    def test_rescan_updates_metadata_and_items_without_open_event(self):
        directory = self._asset(1, meta={"shot_at": 120})
        self._scan()
        self._action("photo_album", slot=0)
        self._action("photo_fav")
        self._commit(selected_albums=["a"], include_fav=False)
        sessions = self.session.project.sessions
        events = list(self.session.project.events)
        (directory / server.PHOTO_META_MARKER).write_text('{"shot_at": 150}', encoding="utf-8")
        self._asset(2, meta={"shot_at": 350})
        result = self._post("/api/photos/rescan")
        self.assertEqual(result["stats"]["items"], 2)
        self.assertEqual(result["stats"]["bytes"], 10)
        self.assertEqual(result["photo_pending"]["groups"], 1)
        self.assertEqual([i["stem"] for i in result["items"]], ["IMG_2", "IMG_1"])
        self.assertEqual(result["items"][1]["photo_meta"], {"shot_at": 150})
        self.assertEqual(result["items"][1]["synced_albums"], [{"id": "a", "name": "旅行"}])
        self.assertEqual(self.session.project.sessions, sessions)
        self.assertEqual(self.session.project.events, events)
        server.HIST.touch_card.assert_called_once()
        self.session.root = str(self.root / "missing")
        with self.assertRaises(server.ActionError):
            self._post("/api/photos/rescan")

    def test_cache_scopes_protect_active_batch_and_symlinks(self):
        active = self.root / "active.jpg"
        active.write_bytes(b"active")
        sibling = self.root.parent / "batch-00000001"
        other = self.cache / "other-album" / "batch-00000000"
        for path, data in ((sibling, b"sibling"), (other, b"other")):
            path.mkdir(parents=True)
            (path / "copy.jpg").write_bytes(data)
        outside = self.base / "outside"
        outside.mkdir()
        (outside / "original.jpg").write_bytes(b"original")
        (self.cache / "outside-link").symlink_to(outside, target_is_directory=True)
        (self.root / "link.jpg").symlink_to(outside / "original.jpg")
        alias = self.base / "active-link"
        alias.symlink_to(self.root, target_is_directory=True)
        self.session.root = str(alias)
        preview_clear = mock.Mock()
        self._patch(server, clear_cache=preview_clear, cache_size_bytes=mock.Mock(return_value=9))
        self.assertEqual(self.handler._api_get("/api/state", {})["photos_cache_bytes"], 18)
        self.assertEqual(self._post("/api/cache/clear"), {
            "ok": True, "cache_bytes": 9, "photos_cache_bytes": 18, "freed_photos_bytes": 0,
        })
        preview_clear.assert_called_once()
        result = self._post("/api/cache/clear", scope="photos_inactive")
        self.assertEqual((result["freed_photos_bytes"], result["photos_cache_bytes"]), (12, 6))
        preview_clear.assert_called_once()
        self.assertFalse(sibling.exists())
        self.assertFalse(other.exists())
        self.assertEqual(active.read_bytes(), b"active")
        self.assertEqual((outside / "original.jpg").read_bytes(), b"original")
        self.assertTrue((self.cache / "outside-link").is_symlink())
        self.assertEqual(self._post("/api/cache/clear", scope="all")["freed_photos_bytes"], 0)
        self.assertEqual(preview_clear.call_count, 2)
        with self.assertRaises(server.ActionError):
            self._post("/api/cache/clear", scope="invalid")

    def test_cache_protects_lexical_ancestors_of_alias_and_active_album_tree(self):
        (self.root / "active.jpg").write_bytes(b"active")
        alias_album = self.cache / "alias-album"
        alias_album.mkdir()
        active_alias = alias_album / "alias-batch"
        active_alias.symlink_to(self.root, target_is_directory=True)
        self.session.root = str(active_alias)
        self.assertEqual(self._post("/api/cache/clear", scope="photos_inactive")["freed_photos_bytes"], 0)
        self.assertTrue(active_alias.is_symlink())
        self.assertTrue(self.root.is_dir())
        self.session.root = str(self.root.parent)
        self.assertEqual(self._post("/api/cache/clear", scope="photos_inactive")["photos_cache_bytes"], 6)
        self.assertTrue((self.root / "active.jpg").is_file())

    def test_cache_protects_active_batch_with_alternate_case_on_mac_volumes(self):
        file = self.root / "active.jpg"
        file.write_bytes(b"active")
        alternate = self.root.with_name(self.root.name.upper())
        if not alternate.is_dir():
            self.skipTest("需要大小写不敏感卷")
        self.session.root = str(alternate)
        self.assertEqual(self._post("/api/cache/clear", scope="photos_inactive")["freed_photos_bytes"], 0)
        self.assertEqual(file.read_bytes(), b"active")


if __name__ == "__main__":
    unittest.main()
