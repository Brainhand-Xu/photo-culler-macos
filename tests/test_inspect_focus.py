# -*- coding: utf-8 -*-
"""预检的清晰度判断：好照片不能被标出来，真糊、手抖、连拍里偏糊的要能抓到。

图都是现场画的（随机几何图形当「有硬边缘的场景」，放大的低频噪声当「云」），
尺寸按相机预览的量级（长边 2400），模糊量按「缩到 1280 宽看」换算。
"""
import math
import os
import random
import shutil
import sys
import tempfile
import unittest

from PIL import Image, ImageChops, ImageDraw, ImageEnhance, ImageFilter

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))

from culler import inspect as I  # noqa: E402
from culler import project as P  # noqa: E402

W, H = 2400, 1600
K = W / 1280.0          # 分析尺寸下 1 像素 = 原图 K 像素


def scene(seed):
    """有很多硬边缘的场景：大小不一的方块、圆、线条，明暗各不相同。"""
    rnd = random.Random(seed)
    im = Image.new("RGB", (W, H), (rnd.randint(90, 160),) * 3)
    d = ImageDraw.Draw(im)
    for _ in range(140):
        x, y = rnd.randint(0, W), rnd.randint(0, H)
        s = rnd.randint(20, 260)
        c = tuple(rnd.randint(10, 245) for _ in range(3))
        kind = rnd.random()
        if kind < 0.4:
            d.rectangle((x, y, x + s, y + s * rnd.uniform(0.3, 1.5)), fill=c)
        elif kind < 0.75:
            d.ellipse((x, y, x + s, y + s), fill=c)
        else:
            d.line((x, y, x + rnd.randint(-300, 300), y + rnd.randint(-300, 300)),
                   fill=c, width=rnd.randint(2, 8))
    return im


def clouds(seed):
    """没有硬边缘的画面：放大的低频噪声，像云、像雾。"""
    rnd = random.Random(seed)
    small = Image.new("L", (24, 16))
    small.putdata([rnd.randint(60, 230) for _ in range(24 * 16)])
    big = small.resize((W, H), Image.BICUBIC).filter(ImageFilter.GaussianBlur(30))
    return Image.merge("RGB", [big, big, big.point(lambda v: min(255, v + 30))])


def portrait(seed):
    """浅景深：整张大部分是虚掉的背景，只有偏到一边的一小块主体是清楚的。"""
    bg = scene(seed).filter(ImageFilter.GaussianBlur(10 * K))
    subject = scene(seed + 1).crop((0, 0, 520, 640))
    bg.paste(subject, (1500, 400))
    return bg


def motion(im, length, angle):
    dx, dy = math.cos(math.radians(angle)), math.sin(math.radians(angle))
    n = max(3, int(length))
    acc = None
    for i in range(n):
        t = i - (n - 1) / 2
        sh = ImageChops.offset(im, int(round(t * dx)), int(round(t * dy)))
        acc = sh if acc is None else Image.blend(acc, sh, 1.0 / (i + 1))
    return acc


def flat(level, noise=2):
    n = Image.effect_noise((W, H), noise).point(lambda v: max(0, min(255, v - 128 + level)))
    return Image.merge("RGB", [n, n, n])


class FocusTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.dir = tempfile.mkdtemp(prefix="pc-inspect-")
        cls.shots = {}
        imgs = {
            "sharp": scene(1),
            "sharp2": scene(2),
            "dim": ImageEnhance.Brightness(scene(3)).enhance(0.3),
            "noisy": ImageChops.add(scene(4), Image.merge("RGB", [Image.effect_noise((W, H), 20)] * 3),
                                    scale=1.0, offset=-128),
            "clouds": clouds(5),
            "gradient": Image.linear_gradient("L").resize((W, H)).convert("RGB"),
            "portrait": portrait(6),
            "defocus": scene(7).filter(ImageFilter.GaussianBlur(2.4 * K)),
            "shake": motion(scene(8), 9 * K, 0),
            "burst_a": scene(9),
            "burst_b": scene(9).filter(ImageFilter.GaussianBlur(1.0 * K)),
            "black": flat(6),
            "white": flat(251),
            "blank": flat(128),
        }
        for name, im in imgs.items():
            path = os.path.join(cls.dir, name + ".jpg")
            im.save(path, quality=90)
            cls.shots[name] = path
        cls.m = I.measure_many(list(cls.shots.values()))

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.dir, ignore_errors=True)

    def verdict(self, name):
        return I.judge(self.m[self.shots[name]])

    def test_good_photos_are_not_flagged(self):
        # 旧算法最大的误报：天空 / 云 / 渐变、浅景深人像、暗调、高感噪点
        for name in ("sharp", "sharp2", "dim", "noisy", "clouds", "gradient", "portrait"):
            with self.subTest(name=name):
                self.assertIsNone(self.verdict(name))

    def test_featureless_scenes_are_not_judged(self):
        # 没有硬边缘可看的画面不下「糊」的结论
        for name in ("clouds", "gradient"):
            self.assertLess(len(self.m[self.shots[name]]["dirs"]), 2, name)

    def test_defocus_is_flagged(self):
        v = self.verdict("defocus")
        self.assertIsNotNone(v)
        self.assertEqual(v["flag"], "soft")
        self.assertNotIn(v["flag"], I.SURE_FLAGS)

    def test_camera_shake_is_flagged_with_direction(self):
        v = self.verdict("shake")
        self.assertIsNotNone(v)
        self.assertIn(v["flag"], ("shake", "soft"))
        if v["flag"] == "shake":
            self.assertIn("左右", v["why"])

    def test_sure_flags_only_for_truly_empty_frames(self):
        self.assertEqual(self.verdict("black")["flag"], "dark")
        self.assertEqual(self.verdict("white")["flag"], "blown")
        self.assertEqual(self.verdict("blank")["flag"], "empty")

    def test_burst_flags_the_softer_frame_only(self):
        a, b = self.shots["burst_a"], self.shots["burst_b"]
        # 单看都过得去
        self.assertIsNone(I.judge(self.m[a]))
        self.assertIsNone(I.judge(self.m[b]))
        flags = I.classify({a: self.m[a], b: self.m[b]}, groups=[[a, b]])
        self.assertNotIn(a, flags)
        self.assertEqual(flags[b]["flag"], "softer")
        # 组内排序：清楚的排第一
        rows = [(p, self.m[p]["hash"], i, self.m[p]["focus"]) for i, p in enumerate((b, a))]
        self.assertEqual(I.group_similar(rows, gap=10, dist=64)[0][0], a)

    def test_burst_of_equally_sharp_frames_is_quiet(self):
        a, b = self.shots["sharp"], self.shots["noisy"]
        self.assertEqual(I.classify({a: self.m[a], b: self.m[b]}, groups=[[a, b]]), {})

    def test_labels_cover_every_flag(self):
        for flag in ("dark", "blown", "empty", "soft", "shake", "softer"):
            self.assertIn(flag, I.FLAG_LABEL)


class DismissTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="pc-proj-")
        self._old = P.PROJECT_DIR
        P.PROJECT_DIR = os.path.join(self.tmp, "projects")

    def tearDown(self):
        P.PROJECT_DIR = self._old
        shutil.rmtree(self.tmp, ignore_errors=True)

    def test_dismissed_photo_stays_dismissed_after_redetect(self):
        root = os.path.join(self.tmp, "card")
        os.makedirs(root)
        pr = P.Project(root)
        verdict = {"flag": "soft", "why": "x", "level": "medium", "score": 1, "at": 0}
        pr.set_checks({"a": dict(verdict), "b": dict(verdict)})
        self.assertTrue(pr.dismiss_check("a"))
        # 重新检测（全量）又把 a 判了出来，也不能再提示
        pr.set_checks({"a": dict(verdict), "b": dict(verdict)}, clear_first=True)
        self.assertIsNone(pr.check_of("a"))
        self.assertIsNotNone(pr.check_of("b"))
        # 存档读回来仍然记得
        again = P.Project(root)
        again.set_checks({"a": dict(verdict)})
        self.assertIsNone(again.check_of("a"))

    def test_inspected_set_and_similar_meta_persist(self):
        root = os.path.join(self.tmp, "album")
        os.makedirs(root)
        pr = P.Project(root)
        pr.set_checks({"clean1": None, "blur1": {"flag": "soft", "why": "x", "level": "medium", "score": 0.2, "at": 0}})
        self.assertTrue(pr.is_inspected("clean1"))
        self.assertTrue(pr.is_inspected("blur1"))
        self.assertFalse(pr.is_inspected("new1"))
        self.assertEqual(pr.stats()["checked"], 2)
        key = P.Project._similar_key(["g1", "g2", "g3"])
        pr.set_similar([["g1", "g2", "g3"]], meta={key: {"kind": "duplicate", "similarity": 97, "reason": "重复"}})
        reloaded = P.Project(root)
        self.assertTrue(reloaded.is_inspected("clean1"))
        self.assertEqual(reloaded.similar_meta_of(["g1", "g2", "g3"])["kind"], "duplicate")
        reloaded.drop_from_similar(["g3"])
        self.assertEqual(reloaded.similar, [["g1", "g2"]])
        self.assertEqual(reloaded.similar_meta_of(["g1", "g2"])["similarity"], 97)


class UpgradedAlgorithmTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="pc-inspect-up-")

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def test_cross_time_duplicate_and_interleaved_burst_without_overlap(self):
        base = scene(31)
        other = scene(32)
        p_orig = os.path.join(self.tmp, "orig.jpg")
        p_copy = os.path.join(self.tmp, "copy_days_later.jpg")
        p_other = os.path.join(self.tmp, "other_mid.jpg")
        p_soft = os.path.join(self.tmp, "burst_soft.jpg")
        base.save(p_orig, quality=94)
        base.save(p_copy, quality=68)
        other.save(p_other, quality=90)
        base.filter(ImageFilter.GaussianBlur(1.2 * K)).save(p_soft, quality=90)

        # copy_days_later 相隔 3 天（259200s），other_mid 插在 orig 和 burst_soft 中间
        entries = [
            {"path": p_orig, "mtime": 1_700_000_000.0, "size": os.path.getsize(p_orig)},
            {"path": p_other, "mtime": 1_700_000_005.0, "size": os.path.getsize(p_other)},
            {"path": p_soft, "mtime": 1_700_000_012.0, "size": os.path.getsize(p_soft)},
            {"path": p_copy, "mtime": 1_700_259_200.0, "size": os.path.getsize(p_copy)},
        ]
        batch = I.analyze_batch(entries, workers=2)
        groups = I.group_similar_rich(entries, measures=batch)
        # 所有属于同一场景的副本与连拍被归拢且不重复出现在多个分组中，other_mid 不混入
        seen = [p for g in groups for p in g["paths"]]
        self.assertEqual(len(seen), len(set(seen)), "同一照片不应重复出现在多个分组中")
        self.assertNotIn(p_other, seen)
        self.assertEqual(len(groups), 1)
        self.assertEqual(set(groups[0]["paths"]), {p_orig, p_copy, p_soft})
        self.assertEqual(groups[0]["paths"][0], p_orig)
        self.assertGreaterEqual(groups[0]["similarity"], 60)

    def test_pure_cross_time_duplicate_labeled_duplicate(self):
        base = scene(41)
        p_hi = os.path.join(self.tmp, "hi.jpg")
        p_lo = os.path.join(self.tmp, "lo.jpg")
        base.save(p_hi, quality=95)
        base.save(p_lo, quality=60)
        entries = [
            {"path": p_hi, "mtime": 1_700_000_000.0, "size": os.path.getsize(p_hi)},
            {"path": p_lo, "mtime": 1_700_500_000.0, "size": os.path.getsize(p_lo)},
        ]
        batch = I.analyze_batch(entries, workers=2)
        groups = I.group_similar_rich(entries, measures=batch)
        self.assertEqual(len(groups), 1)
        self.assertEqual(groups[0]["kind"], "duplicate")
        self.assertEqual(groups[0]["paths"][0], p_hi)

    def test_exif_orientation_shake_direction_and_screenshot_skip(self):
        # 像素里水平拖影 + EXIF Orientation=6（顺时针旋转 90°）→ 人眼看到的是上下拖影
        shaken = motion(scene(51), 9 * K, 0)
        p_rot = os.path.join(self.tmp, "rot_shake.jpg")
        exif = shaken.getexif()
        exif[274] = 6
        shaken.save(p_rot, quality=90, exif=exif)
        m = I.measure(p_rot)
        self.assertIsNotNone(m)
        v = I.judge(m)
        self.assertIsNotNone(v)
        self.assertEqual(v["flag"], "shake")
        self.assertIn("上下", v["why"])
        # 若为系统相册截屏，则跳过模糊/手抖误报
        m_shot = dict(m, is_screenshot=True)
        self.assertIsNone(I.judge(m_shot))

    def test_face_backfocus_is_flagged_even_with_sharp_background(self):
        # 模拟主体人像面部模糊、背景锐利的典型跑焦样本
        fake = {
            "mean": 120.0, "sd": 45.0, "p02": 18, "p98": 235, "struct": 80,
            "dirs": {0: (0.42, 0.72), 45: (0.44, 0.74), 90: (0.43, 0.71), 135: (0.45, 0.75)},
            "best_sigma": 0.42, "hc_sigma": 0.71, "sigma_eff": 0.74,
            "ellipse": (0.75, 0.71, 20.0), "focus": 1.19,
            "face_sigma": 2.15, "face_background_sigma": 0.65,
            "face_quality": 0.25, "face_count": 1, "face_area": 0.08,
        }
        v = I.judge(fake)
        self.assertIsNotNone(v)
        self.assertEqual(v["flag"], "soft")
        self.assertIn("面部", v["why"])

    def test_burst_id_groups_photos_library_assets(self):
        a = scene(61)
        b = scene(62)
        pa = os.path.join(self.tmp, "burst_1.jpg")
        pb = os.path.join(self.tmp, "burst_2.jpg")
        a.save(pa, quality=92)
        b.filter(ImageFilter.GaussianBlur(1.5 * K)).save(pb, quality=92)
        entries = [
            {"path": pa, "mtime": 100.0, "burst_id": "APPLE-BURST-XYZ", "size": os.path.getsize(pa)},
            {"path": pb, "mtime": 101.0, "burst_id": "APPLE-BURST-XYZ", "size": os.path.getsize(pb)},
        ]
        batch = I.analyze_batch(entries, workers=2)
        groups = I.group_similar_rich(entries, measures=batch)
        self.assertEqual(len(groups), 1)
        self.assertEqual(groups[0]["kind"], "burst")
        self.assertEqual(groups[0]["paths"], [pa, pb])


class PhotosModeInspectTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="pc-photos-inspect-")
        self._old_proj = P.PROJECT_DIR
        P.PROJECT_DIR = os.path.join(self.tmp, "projects")

    def tearDown(self):
        P.PROJECT_DIR = self._old_proj
        shutil.rmtree(self.tmp, ignore_errors=True)

    def test_photos_workspace_inspect_and_incremental_only_new(self):
        import json
        import server
        root = os.path.join(self.tmp, "photos_batch")
        d1 = os.path.join(root, "asset_a")
        d2 = os.path.join(root, "asset_b")
        d3 = os.path.join(root, "asset_c")
        for d in (d1, d2, d3):
            os.makedirs(d)
        base = scene(71)
        base.save(os.path.join(d1, "IMG_1001.JPG"), quality=94)
        base.save(os.path.join(d2, "IMG_1002.JPG"), quality=72)
        scene(72).filter(ImageFilter.GaussianBlur(2.6 * K)).save(os.path.join(d3, "IMG_1003.JPG"), quality=90)
        with open(os.path.join(d1, ".photoculler-meta.json"), "w", encoding="utf-8") as f:
            json.dump({"shot_at": 1_700_000_000.0, "is_screenshot": False}, f)
        with open(os.path.join(d2, ".photoculler-meta.json"), "w", encoding="utf-8") as f:
            json.dump({"shot_at": 1_700_500_000.0, "is_screenshot": False}, f)
        with open(os.path.join(d3, ".photoculler-meta.json"), "w", encoding="utf-8") as f:
            json.dump({"shot_at": 1_700_600_000.0, "is_screenshot": False}, f)

        from culler import scanner
        items, stats = scanner.scan(root, True)
        items, stats = server._photos_only_items(items, stats)
        pr = P.Project(root)
        server.run_inspect(items, pr, only_new=False, photos_only=True)
        self.assertEqual(len(pr.inspected), 3)
        self.assertEqual(len(pr.similar), 1)
        self.assertEqual(pr.similar_meta_of(pr.similar[0])["kind"], "duplicate")
        # 糊图被标出
        flagged_stems = {it["stem"] for it in items if pr.check_of(it["id"])}
        self.assertIn("IMG_1003", flagged_stems)

        # 模拟本地相册滚动补入 1 张新照片，再跑 only_new=True 应只测新增且保留旧分组
        d4 = os.path.join(root, "asset_d")
        os.makedirs(d4)
        scene(73).save(os.path.join(d4, "IMG_1004.JPG"), quality=90)
        with open(os.path.join(d4, ".photoculler-meta.json"), "w", encoding="utf-8") as f:
            json.dump({"shot_at": 1_700_700_000.0, "is_screenshot": False}, f)
        items2, stats2 = scanner.scan(root, True)
        items2, stats2 = server._photos_only_items(items2, stats2)
        server.run_inspect(items2, pr, only_new=True, photos_only=True)
        self.assertEqual(server.inspect_job.total, 1)
        self.assertEqual(len(pr.inspected), 4)
        self.assertEqual(len(pr.similar), 1)


if __name__ == "__main__":
    unittest.main()
