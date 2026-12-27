"""缩略图优先读相机附带的小预览，而不是把整张原图从卡里读出来。

JPG 读 MPF（CIPA DC-007）登记的「大缩略图」，RAW 读 TIFF IFD 里的内嵌 JPEG。
这些测试守住几条底线：
  - 够用的最小那张才用；都不够大就退回原来的整图解码，绝不放大小图凑数。
  - 附带预览的像素没转过方向，要按原文件 EXIF 转正。
  - 增益图 / 深度图、形状不对、偏移量坏掉的附带图一律不用，退回原图。
  - 读元数据时不能按卡报的 1MB 块整块读（exFAT 卡上会把扫描拖慢二十倍）。
"""
import io
import os
import struct
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from PIL import Image, ImageOps

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from culler import preview as preview_module  # noqa: E402
from culler import rawtools as R  # noqa: E402

RED, GREEN, BLUE = (220, 30, 30), (30, 200, 60), (40, 60, 230)
VGA, FULL_HD, UNDEFINED = 0x010001, 0x010002, 0x000000   # MP 类型码；增益图用的是「未定义」
CHILD = 0x40000000                                        # 「从属子图」标志位


def picture(size, color):
    """纯色图，左上角放一条噪点让文件够大（小于 1KB 的内嵌图会被当成垃圾跳过）。"""
    im = Image.new("RGB", size, color)
    w = size[0]
    strip = Image.frombytes("RGB", (w, 6), os.urandom(w * 6 * 3))
    im.paste(strip, (0, 0))
    return im


def quadrants(size):
    """四个象限四种颜色，用来检查方向。"""
    w, h = size
    im = Image.new("RGB", size, RED)
    im.paste(BLUE, (w // 2, 0, w, h // 2))
    im.paste(GREEN, (0, h // 2, w // 2, h))
    im.paste((240, 240, 240), (w // 2, h // 2, w, h))
    return im


def jpeg(im, orientation=None):
    buf = io.BytesIO()
    if orientation:
        exif = Image.Exif()
        exif[274] = orientation
        im.save(buf, "JPEG", quality=95, exif=exif)
    else:
        im.save(buf, "JPEG", quality=95)
    return buf.getvalue()


def mpf_jpeg(primary, children, orientation=None):
    """拼一个相机直出式 JPG：主图 + APP2 MPF 索引 + 末尾附带的子图。

    children 是 [(PIL 图, 属性码)] 或 [(原始字节, 属性码)]。
    """
    base = jpeg(primary, orientation)
    kids = [(c if isinstance(c, bytes) else jpeg(c), attr) for c, attr in children]
    count = 1 + len(kids)
    entries_at = 8 + 2 + 3 * 12 + 4          # TIFF 头 + 3 条目的 IFD + next 指针

    def segment(offsets, primary_size):
        tiff = b"II*\x00" + struct.pack("<I", 8)
        ifd = struct.pack("<H", 3)
        ifd += struct.pack("<HHI", 0xB000, 7, 4) + b"0100"
        ifd += struct.pack("<HHII", 0xB001, 4, 1, count)
        ifd += struct.pack("<HHII", 0xB002, 7, 16 * count, entries_at)
        ifd += struct.pack("<I", 0)
        table = struct.pack("<IIIHH", 0x20030000, primary_size, 0, 0, 0)
        for (data, attr), off in zip(kids, offsets):
            table += struct.pack("<IIIHH", attr, len(data), off, 0, 0)
        payload = b"MPF\x00" + tiff + ifd + table
        return b"\xff\xe2" + struct.pack(">H", len(payload) + 2) + payload

    seg_len = len(segment([0] * len(kids), 0))
    primary_total = len(base) + seg_len
    mp_header = 2 + 4 + 4                     # SOI + FFE2 长度 + "MPF\0"
    offsets, pos = [], primary_total
    for data, _attr in kids:
        offsets.append(pos - mp_header)
        pos += len(data)
    return base[:2] + segment(offsets, primary_total) + base[2:] + b"".join(d for d, _ in kids)


def tiny_raw(jpegs, orientation=1):
    """最小的 TIFF 系 RAW：IFD 链上每一层挂一张内嵌 JPEG，IFD0 带方向标签。"""
    sizes = [2 + (3 if k == 0 else 2) * 12 + 4 for k in range(len(jpegs))]
    ifd_at, pos = [], 8
    for s in sizes:
        ifd_at.append(pos)
        pos += s
    data_at = []
    for j in jpegs:
        data_at.append(pos)
        pos += len(j)
    out = b"II*\x00" + struct.pack("<I", 8)
    for k, j in enumerate(jpegs):
        rows = []
        if k == 0:
            rows.append(struct.pack("<HHIHH", 0x0112, 3, 1, orientation, 0))
        rows.append(struct.pack("<HHII", 0x0201, 4, 1, data_at[k]))
        rows.append(struct.pack("<HHII", 0x0202, 4, 1, len(j)))
        nxt = ifd_at[k + 1] if k + 1 < len(jpegs) else 0
        out += struct.pack("<H", len(rows)) + b"".join(rows) + struct.pack("<I", nxt)
    return out + b"".join(jpegs)


def near(pixel, color, tol=40):
    return max(abs(a - b) for a, b in zip(pixel, color)) <= tol


class EmbeddedPreviewTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.dir = Path(self.tmp.name)
        self.engine = preview_module.PreviewEngine.__new__(preview_module.PreviewEngine)

    def write(self, name, data):
        path = self.dir / name
        path.write_bytes(data)
        return str(path)

    def render(self, path, size):
        out = str(self.dir / ("out-%s-%s.jpg" % (Path(path).name, size)))
        self.assertTrue(self.engine._render(path, size, out))
        im = Image.open(out)
        im.load()
        return im

    def center(self, im):
        return im.getpixel((im.width // 2, im.height // 2))

    # ------------------------------------------------------------ JPG + MPF

    def camera_jpg(self, orientation=None, children=None):
        children = children if children is not None else [
            (picture((600, 400), BLUE), CHILD | VGA),
            (picture((1200, 800), GREEN), CHILD | FULL_HD),
        ]
        return self.write("DSC_0001.JPG",
                          mpf_jpeg(picture((1800, 1200), RED), children, orientation))

    def test_jpeg_previews_lists_large_thumbnails_smallest_first(self):
        path = self.camera_jpg()
        info = R.jpeg_previews(path)
        self.assertEqual(info["size"], (1800, 1200))
        self.assertEqual(len(info["previews"]), 2)
        small, big = info["previews"]
        self.assertLess(small[0], big[0])
        with open(path, "rb") as f:
            f.seek(small[1])
            self.assertEqual(Image.open(io.BytesIO(f.read(small[0]))).size, (600, 400))

    def test_thumb_reads_the_small_camera_preview(self):
        im = self.render(self.camera_jpg(), "thumb")
        self.assertEqual(max(im.size), 260)
        self.assertTrue(near(self.center(im), BLUE), self.center(im))

    def test_peek_takes_the_next_size_up(self):
        im = self.render(self.camera_jpg(), "peek")
        self.assertEqual(im.size, (960, 640))
        self.assertTrue(near(self.center(im), GREEN), self.center(im))

    def test_view_falls_back_to_the_full_image_when_previews_are_too_small(self):
        im = self.render(self.camera_jpg(), "view")
        self.assertEqual(im.size, (1800, 1200))       # 原图比 2560 小，不放大
        self.assertTrue(near(self.center(im), RED), self.center(im))

    def test_camera_preview_is_turned_upright_like_the_primary(self):
        for orientation in range(1, 9):
            with self.subTest(orientation=orientation):
                child = quadrants((600, 400))
                path = self.write("o%d.JPG" % orientation, mpf_jpeg(
                    picture((1800, 1200), RED), [(child, CHILD | VGA)], orientation))
                tagged = Image.open(io.BytesIO(jpeg(child, orientation)))
                expected = ImageOps.exif_transpose(tagged)
                expected.thumbnail((260, 260))
                actual = self.render(path, "thumb")
                self.assertEqual(actual.size, expected.size)
                for x, y in ((.25, .25), (.75, .25), (.25, .75), (.75, .75)):
                    a = actual.getpixel((int(x * actual.width), int(y * actual.height)))
                    e = expected.getpixel((int(x * expected.width), int(y * expected.height)))
                    self.assertTrue(near(a, e), (orientation, x, y, a, e))

    def test_gain_maps_and_odd_shaped_previews_are_ignored(self):
        cases = {
            "gain-map": [(picture((600, 400), BLUE), CHILD | UNDEFINED)],
            "disparity": [(picture((600, 400), BLUE), CHILD | 0x020002)],
            "square": [(picture((600, 600), BLUE), CHILD | VGA)],
            "letterboxed-16x9": [(picture((640, 360), BLUE), CHILD | VGA)],
            "already-rotated": [(picture((400, 600), BLUE), CHILD | VGA)],
            "not-jpeg-format": [(picture((600, 400), BLUE), CHILD | 0x01000000 | VGA)],
        }
        for name, children in cases.items():
            with self.subTest(name):
                path = self.write(name + ".JPG",
                                  mpf_jpeg(picture((1800, 1200), RED), children))
                im = self.render(path, "thumb")
                self.assertTrue(near(self.center(im), RED), (name, self.center(im)))

    def test_broken_preview_data_falls_back_to_the_full_image(self):
        good = mpf_jpeg(picture((1800, 1200), RED), [(picture((600, 400), BLUE), CHILD | VGA)])
        child = jpeg(picture((600, 400), BLUE))
        cases = {
            "truncated": good[:-len(child) // 2],          # 偏移 + 长度超出文件末尾
            "garbage": good[:-len(child)] + b"\x00" * len(child),
            "half-garbage": good[:-len(child)] + child[:300] + b"\x00" * (len(child) - 300),
        }
        for name, data in cases.items():
            with self.subTest(name):
                im = self.render(self.write(name + ".JPG", data), "thumb")
                self.assertEqual(max(im.size), 260)
                self.assertTrue(near(self.center(im), RED), (name, self.center(im)))

    def test_plain_jpeg_without_mpf_still_renders(self):
        path = self.write("plain.jpg", jpeg(picture((1800, 1200), RED), orientation=6))
        self.assertIsNone(R.jpeg_previews(path))
        im = self.render(path, "thumb")
        self.assertEqual(im.size, (173, 260))
        self.assertTrue(near(self.center(im), RED))

    # ------------------------------------------------------------ RAW

    def camera_raw(self, orientation=1, mid=None):
        mid = mid if mid is not None else picture((600, 400), BLUE)
        return self.write("DSC_0001.NEF", tiny_raw([
            jpeg(picture((160, 107), GREEN)),
            jpeg(mid),
            jpeg(picture((1800, 1200), RED)),
        ], orientation))

    def test_raw_thumb_uses_the_smallest_preview_that_is_big_enough(self):
        path = self.camera_raw()
        im = self.render(path, "thumb")             # 160 太小，600 够用，不用去读 1800 那张
        self.assertEqual(max(im.size), 260)
        self.assertTrue(near(self.center(im), BLUE), self.center(im))
        im = self.render(path, "peek")              # 600 不够 960，取最大的
        self.assertEqual(im.size, (960, 640))
        self.assertTrue(near(self.center(im), RED), self.center(im))
        im = self.render(path, "full")
        self.assertEqual(im.size, (1800, 1200))
        self.assertTrue(near(self.center(im), RED), self.center(im))

    def test_raw_preview_follows_raw_orientation(self):
        im = self.render(self.camera_raw(orientation=8), "thumb")
        self.assertEqual(im.size, (173, 260))
        self.assertTrue(near(self.center(im), BLUE), self.center(im))

    def test_raw_mid_preview_with_wrong_shape_is_skipped(self):
        path = self.camera_raw(mid=picture((640, 360), BLUE))     # 16:9 带黑边那种
        im = self.render(path, "thumb")
        self.assertTrue(near(self.center(im), RED), self.center(im))

    # ------------------------------------------------------------ 读文件的方式

    def test_metadata_reads_do_not_use_the_cards_huge_default_buffer(self):
        # exFAT 卡报 1MB 的块大小，Python 默认按它缓冲：读个 GPS 也要从卡里读满 1MB，
        # 一张两千张照片的卡光扫描就要二十秒。这里守住「元数据一律显式小缓冲」。
        jpg = self.camera_jpg(orientation=6)
        raw = self.camera_raw()
        seen = []
        real_open = open

        def recording_open(path, mode="r", buffering=-1, *args, **kwargs):
            seen.append(buffering)
            return real_open(path, mode, buffering, *args, **kwargs)

        with mock.patch.object(R, "open", recording_open, create=True):
            R.read_gps(jpg)
            R.read_exif(jpg)
            R.jpeg_previews(jpg)
            R.pick_embedded(jpg, R.jpeg_previews(jpg)["previews"], 260)
            R.embedded_jpegs(raw)
            R.read_embedded(raw)
        self.assertTrue(seen)
        for buffering in seen:
            self.assertTrue(0 < buffering <= 64 * 1024, seen)


if __name__ == "__main__":
    unittest.main()
