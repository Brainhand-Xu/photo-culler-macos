import os
import sys
import tempfile
import time
import unittest
from unittest import mock
from pathlib import Path
from PIL import Image, ImageOps


ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from culler import preview as preview_module


class PreviewOrientationTests(unittest.TestCase):
    def test_system_conversion_applies_all_exif_orientations_once(self):
        # HEIC decoding falls back to sips on machines without a Pillow HEIF plugin.
        # Simulate sips' tagged JPEG, including already-upright output (orientation 1).
        with tempfile.TemporaryDirectory() as directory:
            engine = preview_module.PreviewEngine.__new__(preview_module.PreviewEngine)
            for orientation in range(1, 9):
                with self.subTest(orientation=orientation):
                    source = Path(directory) / 'converted.jpg'
                    canvas = Image.new('RGB', (80, 40), 'red')
                    canvas.paste('blue', (40, 0, 80, 40))
                    canvas.paste('green', (0, 20, 40, 40))
                    exif = Image.Exif()
                    exif[274] = orientation
                    canvas.save(source, exif=exif, quality=100, subsampling=0)
                    with Image.open(source) as tagged:
                        expected = ImageOps.exif_transpose(tagged)
                    def converted(_path, output, _size):
                        Path(output).write_bytes(source.read_bytes())
                        return True
                    output = str(Path(directory) / 'preview.jpg')
                    with mock.patch.object(engine, '_open_display', return_value=None), \
                         mock.patch.object(preview_module.R, 'sips_preview', side_effect=converted):
                        self.assertTrue(engine._render('input.heic', 'view', output))
                    with Image.open(output) as actual:
                        self.assertEqual(actual.size, expected.size)
                        self.assertNotIn(actual.getexif().get(274), range(2, 9))
                        for x, y in ((.25, .25), (.75, .25), (.25, .75), (.75, .75)):
                            point = (int(x * actual.width), int(y * actual.height))
                            self.assertLess(max(abs(a - b) for a, b in
                                zip(actual.getpixel(point), expected.getpixel(point))), 15)

    def test_both_disk_and_http_preview_keys_change_with_renderer_version(self):
        import server
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'portrait.jpg'
            Image.new('RGB', (20, 40)).save(path)
            engine = preview_module.PreviewEngine.__new__(preview_module.PreviewEngine)
            item = {'jpg':[{'path':str(path)}], 'raw':[], 'video':[]}
            before_disk = engine._key(str(path), 'view', path.stat())
            before_http = server._preview_rev(item)
            with mock.patch.object(preview_module, 'PREVIEW_VERSION', 'next'), \
                 mock.patch.object(server, 'PREVIEW_VERSION', 'next'):
                self.assertNotEqual(engine._key(str(path), 'view', path.stat()), before_disk)
                self.assertNotEqual(server._preview_rev(item), before_http)

    def test_preview_preserves_embedded_icc_profile_on_jpeg_and_sips_paths(self):
        from PIL import ImageCms
        import server

        p3_like_icc = ImageCms.ImageCmsProfile(ImageCms.createProfile("sRGB")).tobytes()
        with tempfile.TemporaryDirectory() as directory:
            engine = preview_module.PreviewEngine.__new__(preview_module.PreviewEngine)

            # 1) Direct JPEG with EXIF rotation + ICC profile
            src_jpg = Path(directory) / "wide_gamut.jpg"
            out_jpg = str(Path(directory) / "preview_direct.jpg")
            exif = Image.Exif()
            exif[274] = 6
            Image.new("RGB", (60, 40), (220, 40, 20)).save(
                src_jpg, "JPEG", quality=95, exif=exif, icc_profile=p3_like_icc
            )
            self.assertTrue(engine._render(str(src_jpg), "view", out_jpg))
            with Image.open(out_jpg) as actual:
                self.assertEqual(actual.size, (40, 60))
                self.assertEqual(actual.info.get("icc_profile"), p3_like_icc)

            # 2) HEIC via sips fallback preserves ICC profile
            out_heic = str(Path(directory) / "preview_sips.jpg")

            def fake_sips(_path, output, _size):
                Path(output).write_bytes(src_jpg.read_bytes())
                return True

            with mock.patch.object(engine, "_open_display", return_value=None), \
                 mock.patch.object(preview_module.R, "sips_preview", side_effect=fake_sips):
                self.assertTrue(engine._render("IMG_HDR.HEIC", "view", out_heic))
            with Image.open(out_heic) as actual:
                self.assertEqual(actual.size, (40, 60))
                self.assertEqual(actual.info.get("icc_profile"), p3_like_icc)

            # 3) Session.brief exposes local paths for native HDR ImageIO decoding
            sess = server.Session()
            item = {
                "id": "item-1", "stem": "wide_gamut", "rel": "", "day": "2026-12-23",
                "trash": [], "kept": False, "gps": None, "place": None, "assign": None,
                "check": None, "status": "live", "log": [],
                "jpg": [{"path": str(src_jpg), "ext": ".jpg", "size": src_jpg.stat().st_size, "mtime": 1}],
                "raw": [], "video": [], "sidecar": [],
            }
            brief = sess.brief(item)
            self.assertEqual(brief["jpg_path"], str(src_jpg))
            self.assertEqual(brief["raw_path"], "")
            self.assertEqual(brief["preview_path"], str(src_jpg))

    def test_native_preview_scan_skips_server_prefetch_for_direct_formats_only(self):
        import server
        from culler import history as history_module
        from culler import project as project_module

        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory)
            support = base / "support"
            photos = base / "photos"
            photos.mkdir()
            heic = photos / "IMG_0001.HEIC"
            heic.write_bytes(b"heic")
            raw = photos / "DSC_0002.NEF"
            raw.write_bytes(b"nef")

            prefetched = []
            handler = object.__new__(server.Handler)
            handler._json = lambda payload, code=200: payload

            with mock.patch.object(server.C, "CONFIG_DIR", str(support)), \
                 mock.patch.object(server.C, "CONFIG_PATH", str(support / "config.json")), \
                 mock.patch.object(project_module, "PROJECT_DIR", str(support / "projects")), \
                 mock.patch.object(history_module, "HISTORY_PATH", str(support / "history.json")), \
                 mock.patch.object(server, "session", server.Session()), \
                 mock.patch.object(server, "runner", server.ActionRunner()), \
                 mock.patch.object(server.engine, "prefetch", side_effect=lambda paths, size: prefetched.append((size, list(paths)))), \
                 mock.patch.object(server, "volume_free", return_value={}):
                res = handler._api_post("/api/scan", {
                    "dir": str(photos), "recursive": True, "native_preview": True,
                })
                self.assertTrue(res["ok"])
                self.assertEqual(prefetched, [("view", [str(raw)]), ("thumb", [str(raw)])])


class PreviewEvictionTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.old = preview_module.PREVIEW_DIR
        preview_module.PREVIEW_DIR = str(Path(self.tmp.name) / "previews")
        os.makedirs(preview_module.PREVIEW_DIR, exist_ok=True)

    def tearDown(self):
        preview_module.PREVIEW_DIR = self.old

    def _mk(self, rel, size, age):
        path = Path(preview_module.PREVIEW_DIR) / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(b"x" * size)
        mtime = time.time() - age
        os.utime(path, (mtime, mtime))
        return path

    def test_evicts_oldest_until_under_limit_and_keeps_fresh(self):
        old1 = self._mk("aa/1.jpg", 1000, age=7200)
        old2 = self._mk("aa/2.jpg", 1000, age=3601)
        fresh = self._mk("bb/3.jpg", 1000, age=60)

        freed = preview_module.evict_previews(
            limit=1500, min_age=3600, now=time.time())

        self.assertFalse(old1.exists())
        self.assertFalse(old2.exists())
        self.assertTrue(fresh.exists())
        self.assertEqual(freed, 2000)

    def test_does_not_evict_files_younger_than_min_age(self):
        fresh = self._mk("cc/1.jpg", 1000, age=300)

        freed = preview_module.evict_previews(
            limit=100, min_age=3600, now=time.time())

        self.assertTrue(fresh.exists())
        self.assertEqual(freed, 0)

    def test_under_limit_is_a_noop(self):
        self._mk("dd/1.jpg", 500, age=10000)
        self._mk("dd/2.jpg", 500, age=20000)

        freed = preview_module.evict_previews(
            limit=2000, min_age=1, now=time.time())

        self.assertEqual(freed, 0)
        self.assertEqual(len(list(Path(preview_module.PREVIEW_DIR).rglob("*.jpg"))), 2)


if __name__ == "__main__":
    unittest.main()
