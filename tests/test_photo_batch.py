import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock


ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from culler import config  # noqa: E402
import server  # noqa: E402


class PhotoBatchConfigTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.path = Path(temp.name) / "config.json"
        for name, value in (("CONFIG_DIR", temp.name), ("CONFIG_PATH", str(self.path))):
            patcher = mock.patch.object(config, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)

    def test_batch_cursor_survives_restart(self):
        batch = {
            "album_id": "trip", "album_name": "关西旅行",
            "path": "/tmp/photos/batch-00000100", "last_asset_id": "asset-200",
            "head_asset_id": "asset-101", "refresh_anchor_id": "",
            "refresh_after_id": "", "refresh_pending": False,
            "batch_start": 100, "batch_count": 100, "batch_size": 100,
            "next_offset": 200, "total": 438, "has_more": True,
        }
        config.save({**config.DEFAULTS, "photo_batch": batch})
        self.assertEqual(config.load()["photo_batch"], batch)

    def test_unknown_or_complex_cursor_fields_are_discarded(self):
        self.path.write_text(json.dumps({"photo_batch": {
            "album_id": "trip", "next_offset": 100,
            "unknown": "ignored", "path": ["not", "a", "path"],
        }}), encoding="utf-8")
        self.assertEqual(config.load()["photo_batch"], {
            "album_id": "trip", "next_offset": 100,
        })

    def test_photo_album_shortcuts_are_sanitized_and_padded(self):
        self.path.write_text(json.dumps({"photo_album_slots": [
            {"id": "album-1", "name": "  关西  ", "ignored": "field"},
            {"id": "", "name": "不应保留"},
            "not-an-album",
            {"id": "album-4", "name": ""},
            {"id": "album-5", "name": "超出四个"},
        ]}), encoding="utf-8")
        self.assertEqual(config.load()["photo_album_slots"], [
            {"id": "album-1", "name": "关西"}, None, None,
            {"id": "album-4", "name": "未命名相册"},
        ])

    def test_photo_album_shortcuts_survive_restart(self):
        slots = [{"id": "album-1", "name": "东京"}, None,
                 {"id": "album-3", "name": "家人"}, None]
        config.save({**config.DEFAULTS, "photo_album_slots": slots})
        self.assertEqual(config.load()["photo_album_slots"], slots)


class NativePhotoSourceTests(unittest.TestCase):
    def setUp(self):
        self.swift = (ROOT / "app/Studio/Core/PhotoLibraryBridge.swift").read_text(
            encoding="utf-8")

    def _function(self, name):
        return self.swift.split(f"func {name}(", 1)[1].split("\n    }", 1)[0]

    def test_native_import_requests_images_and_never_exports_motion_resources(self):
        fetch = self._function("photoFetchOptions")
        resources = self._function("originalResources")
        albums = self._function("fetchAlbums")
        self.assertIn("PHAssetMediaType.image.rawValue", fetch)
        self.assertNotIn("PHAssetMediaType.video.rawValue", fetch)
        self.assertNotIn(".video", resources)
        self.assertNotIn("pairedVideo", resources)
        self.assertNotIn("fullSizeVideo", resources)
        self.assertNotIn("smartAlbumVideos", albums)

    def test_native_album_routing_uses_editable_photo_collections(self):
        self.assertIn("collection.canPerform(.addContent)", self._function("fetchEditableAlbums"))
        self.assertIn("creationRequestForAssetCollection", self._function("createAlbum"))
        add = self._function("addAssets")
        self.assertIn("album.canPerform(.addContent)", add)
        self.assertIn("?.addAssets(resolved.assets", add)
        self.assertIn("resolved.missing == 0", add)

    def test_native_import_prefers_adjusted_fullsize_render_with_primary_stem(self):
        resources = self._function("originalResources")
        build = self._function("buildJobs")
        self.assertIn(".fullSizePhoto", resources)
        self.assertIn("if !adjusted.isEmpty { return adjusted + alternates }", resources)
        self.assertIn("resource.type == .fullSizePhoto, let primaryStem", build)

    def test_native_hdr_and_wide_gamut_rendering_pipeline(self):
        api_swift = (ROOT / "app/Studio/Core/APIClient.swift").read_text(encoding="utf-8")
        theme_swift = (ROOT / "app/Studio/UI/Theme.swift").read_text(encoding="utf-8")
        cull_swift = (ROOT / "app/Studio/Views/CullView.swift").read_text(encoding="utf-8")
        self.assertIn("kCGImageSourceDecodeToHDR", api_swift)
        self.assertIn("kCGImageSourceCreateThumbnailWithTransform", api_swift)
        self.assertIn("cgImage.contentHeadroom", api_swift)
        self.assertIn("Image(decorative: displayImage.cgImage, scale: 1.0)", theme_swift)
        self.assertIn(".allowedDynamicRange(dynamicRange)", theme_swift)
        self.assertIn('case "view", "full":', theme_swift)
        self.assertIn("return .high", theme_swift)
        self.assertIn('photoChip("HDR", bold: true)', cull_swift)
        # 阴影放在背景底板上，避免 CoreAnimation 将 HDR Image 离屏光栅化为 8-bit SDR。
        photo_block = cull_swift.split("StudioAsyncPhoto(", 1)[1].split(".frame(width: photoSize.width", 1)[0]
        self.assertIn(".background {", photo_block)
        self.assertIn(".shadow(", photo_block.split(".background {", 1)[1])

    def test_priority_decode_scheduler_and_directional_preloader_contract(self):
        api_swift = (ROOT / "app/Studio/Core/APIClient.swift").read_text(encoding="utf-8")
        theme_swift = (ROOT / "app/Studio/UI/Theme.swift").read_text(encoding="utf-8")
        store_swift = (ROOT / "app/Studio/Core/AppStore.swift").read_text(encoding="utf-8")
        # 缩略图走 Display P3 SDR + .standard，避免几十张缩略图叠加 EDR 压垮 WindowServer。
        self.assertIn("kCGImageSourceDecodeToSDR", api_swift)
        self.assertIn("kCGImageSourceCreateThumbnailFromImageIfAbsent", api_swift)
        self.assertIn("actor StudioDecodeScheduler", api_swift)
        self.assertIn("func cancelPrefetches(keeping activeKeys: Set<String>)", api_swift)
        self.assertIn("return .standard", theme_swift)
        self.assertIn("fallbackImage", theme_swift)
        # 方向感知滑动窗口预加载与可取消去抖任务。
        self.assertIn("static func prefetchOffsets(direction: Int)", store_swift)
        self.assertIn("StudioImageCache.shared.cancelPrefetches(keeping: keepKeys)", store_swift)
        self.assertIn('"native_preview": true', store_swift)


class PhotoBatchContinuationTests(unittest.TestCase):
    def setUp(self):
        self.store = (ROOT / "app/Studio/Core/AppStore.swift").read_text(encoding="utf-8")
        self.cull = (ROOT / "app/Studio/Views/CullView.swift").read_text(encoding="utf-8")
        self.overview = (ROOT / "app/Studio/Views/OverviewView.swift").read_text(encoding="utf-8")

    def _fn(self, text, signature):
        return text.split(signature, 1)[1].split("\n    }\n", 1)[0]

    def test_after_cull_action_loads_next_batch_instead_of_wrapping_to_first(self):
        body = self._fn(self.store, "private func afterCullAction(")
        # 在系统图库仍有下一批时，必须在绕回 0..<currentIndex 之前先拦截并等待下一批。
        load_pos = body.find("if canLoadMorePhotos")
        wrap_pos = body.find("0..<min(currentIndex, list.count)")
        self.assertGreater(load_pos, -1)
        self.assertGreater(wrap_pos, -1)
        self.assertLess(load_pos, wrap_pos)
        self.assertIn("pendingAdvanceToNewBatch = true", body)
        self.assertIn("photoBatchWaitingForNext = true", body)

    def test_purge_trash_triggers_next_batch_refill_when_batch_is_cleaned(self):
        body = self._fn(self.store, "private func purgeCurrentTrash(")
        self.assertIn("checkPhotoBatchAutoRefill(force: shouldForcePhotoRefill)", body)
        self.assertIn("photoBatch.batch_count = liveItems.count", body)
        self.assertIn("pendingAdvanceToNewBatch = true", body)
        self.assertIn("photoBatchWaitingForNext = true", body)

    def test_tail_navigation_and_proactive_refill_continue_into_next_batch(self):
        go_body = self._fn(self.store, "func go(delta: Int)")
        refill_body = self._fn(self.store, "private func checkPhotoBatchAutoRefill(")
        apply_body = self._fn(self.store, "private func applyPhotosItems(")
        self.assertIn("canLoadMorePhotos", go_body)
        self.assertIn("checkPhotoBatchAutoRefill(force: true)", go_body)
        self.assertIn("remainingAhead <= 15", refill_body)
        self.assertIn("pendingAdvanceToNewBatch && !appendedIds.isEmpty", apply_body)
        self.assertIn("photoBatchTransitionToken &+= 1", apply_body)

    def test_batch_append_animations_respect_reduce_motion_and_avoid_nested_glass(self):
        self.assertIn("struct FilmstripThumbCell: View", self.cull)
        self.assertIn("struct FilmstripBatchLoadingTail: View", self.cull)
        self.assertIn("entranceOrder: store.photoBatchAnimatingIds[it.id]", self.cull)
        self.assertIn("accessibilityReduceMotion", self.cull)
        self.assertIn("struct OverviewBatchRevealModifier: ViewModifier", self.overview)
        self.assertIn("struct OverviewBatchLoadingStrip: View", self.overview)
        # 胶片条缩略图与占位条在液态玻璃容器内，严禁嵌套 .glassEffect。
        thumb_section = self.cull.split("private struct FilmstripThumbCell: View", 1)[1]
        self.assertNotIn(".glassEffect(", thumb_section)
        overview_mod = self.overview.split("private struct OverviewBatchRevealModifier: ViewModifier", 1)[1]
        self.assertNotIn(".glassEffect(", overview_mod)


class PhotoAssetLinkTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.asset = self.root / "0123456789abcdef"
        self.asset.mkdir()
        (self.asset / ".photoculler-asset-id").write_text("asset/local-id", encoding="utf-8")
        self.jpg = self.asset / "IMG_1.JPG"
        self.raw = self.asset / "IMG_1.RAF"
        self.jpg.write_bytes(b"jpg")
        self.raw.write_bytes(b"raw")
        self.old_session = server.session
        self.addCleanup(self._restore_session)
        server.session = server.Session()
        server.session.root = str(self.root)
        server.session.items = [{
            "id": "photo-1",
            "files": [{"path": str(self.jpg)}, {"path": str(self.raw)}],
            "jpg": [{"path": str(self.jpg)}],
            "raw": [{"path": str(self.raw)}],
            "video": [], "sidecar": [],
        }]
        server.session.index = {"photo-1": server.session.items[0]}

    def _restore_session(self):
        server.session = self.old_session

    def test_complete_asset_maps_to_exact_photos_identifier(self):
        plan = [{"files": [{"path": str(self.jpg)}, {"path": str(self.raw)}]}]
        linked = server._photo_assets_for_trash(plan)
        self.assertEqual(linked["assets"], [{
            "key": "0123456789abcdef", "id": "asset/local-id",
        }])
        self.assertEqual(linked["partial_assets"], 0)
        self.assertEqual(linked["unlinked_groups"], 0)

    def test_partial_raw_jpeg_asset_is_blocked(self):
        linked = server._photo_assets_for_trash([{"files": [{"path": str(self.jpg)}]}])
        self.assertEqual(linked["partial_assets"], 1)

    def test_current_item_maps_to_one_exact_asset_for_album_routing(self):
        linked = server._photo_assets_for_items(["photo-1"])
        self.assertEqual(linked, {
            "assets": [{"key": "0123456789abcdef", "id": "asset/local-id"}],
            "unlinked_items": [], "requested_items": 1,
        })

    def test_album_routing_rejects_missing_or_unlinked_items(self):
        outside = self.root / "loose.JPG"
        outside.write_bytes(b"outside")
        server.session.items[0]["files"] = [{"path": str(outside)}]
        linked = server._photo_assets_for_items(["photo-1", "missing"])
        self.assertEqual(linked["assets"], [])
        self.assertEqual(linked["unlinked_items"], ["photo-1", "missing"])

    def test_legacy_batch_without_marker_can_use_directory_hash(self):
        (self.asset / ".photoculler-asset-id").unlink()
        plan = [{"files": [{"path": str(self.jpg)}, {"path": str(self.raw)}]}]
        linked = server._photo_assets_for_trash(plan)
        self.assertEqual(linked["assets"], [{"key": "0123456789abcdef", "id": ""}])

    def test_photos_items_are_sorted_newest_first(self):
        items = [
            {"jpg": [{"mtime": 10}], "raw": [], "video": []},
            {"jpg": [], "raw": [{"mtime": 30}], "video": []},
            {"jpg": [], "raw": [], "video": [{"mtime": 20}]},
        ]
        server._sort_photo_items_newest(items)
        self.assertEqual([
            (item["jpg"] or item["raw"] or item["video"])[0]["mtime"] for item in items
        ], [30, 20, 10])

    def test_old_photos_batches_ignore_videos_and_live_photo_motion(self):
        jpg = {"kind": "jpg", "path": "/tmp/IMG_1.JPG", "size": 10, "mtime": 30}
        motion = {"kind": "video", "path": "/tmp/IMG_1.MOV", "size": 20, "mtime": 30}
        sidecar = {"kind": "sidecar", "path": "/tmp/IMG_1.XMP", "size": 2, "mtime": 30}
        movie = {"kind": "video", "path": "/tmp/CLIP_1.MOV", "size": 40, "mtime": 20}
        items = [
            {"id": "photo", "files": [jpg, motion, sidecar], "jpg": [jpg], "raw": [],
             "video": [motion], "sidecar": [sidecar]},
            {"id": "movie", "files": [movie], "jpg": [], "raw": [],
             "video": [movie], "sidecar": []},
        ]
        kept, stats = server._photos_only_items(
            items, {"files": 4, "bytes": 72, "items": 2, "dirs": 2, "skipped": 0})
        self.assertEqual([item["id"] for item in kept], ["photo"])
        self.assertEqual(kept[0]["video"], [])
        self.assertEqual([f["kind"] for f in kept[0]["files"]], ["jpg", "sidecar"])
        self.assertEqual((stats["items"], stats["files"], stats["bytes"]), (1, 2, 12))


if __name__ == "__main__":
    unittest.main()
