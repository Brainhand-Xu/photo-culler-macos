# -*- coding: utf-8 -*-
"""在统一的 1600px 观看尺寸下分析清晰度、构图和连拍。"""
import io
import json
import math
import os
import subprocess
import tempfile
from collections import defaultdict
from concurrent.futures import FIRST_COMPLETED, ThreadPoolExecutor, wait
from pathlib import Path
from queue import Empty, Queue
from threading import Thread

from PIL import Image, ImageChops, ImageFilter, ImageMath, ImageOps, ImageStat

from . import rawtools as R

ANALYZE = 1600
TILE = 64
BLUR_S, BLUR_L = 1.5, 3.0
SIGMA_CAP = 6.0
WORKERS = max(2, min(8, (os.cpu_count() or 4) - 2))

_X = (-1, 0, 1, -2, 0, 2, -1, 0, 1)
# Pillow 的卷积核从下向上应用。这里让正 y 指向图像下方。
_Y = (1, 2, 1, 0, 0, 0, -1, -2, -1)
_DIRS = {
    0: _X,
    45: tuple((x + y) / math.sqrt(2) for x, y in zip(_X, _Y)),
    90: _Y,
    135: tuple((y - x) / math.sqrt(2) for x, y in zip(_X, _Y)),
}
_KERNELS = {d: (ImageFilter.Kernel((3, 3), k, scale=4),
                ImageFilter.Kernel((3, 3), [-v for v in k], scale=4))
            for d, k in _DIRS.items()}
_LAPLACIAN = ImageFilter.Kernel((3, 3), (0, 1, 0, 1, -4, 1, 0, 1, 0), scale=2, offset=128)
_DCT = [[math.cos(math.pi * (x + 0.5) * u / 32) for x in range(32)] for u in range(8)]


def _image_rgb(im, orientation=None):
    if orientation is not None and im.getexif().get(274, 1) == 1:
        im.getexif()[274] = orientation
    im = ImageOps.exif_transpose(im)
    size = im.size
    if "A" in im.getbands() or "transparency" in im.info:
        rgba = im.convert("RGBA")
        im = Image.new("RGB", rgba.size)
        im.paste(rgba, mask=rgba.getchannel("A"))
    else:
        im = im.convert("RGB")
    im.thumbnail((ANALYZE, ANALYZE), Image.Resampling.LANCZOS)
    return im, size


def _load_image(path):
    """解码并转正，返回 RGB 分析图和原始尺寸。小 RAW 预览不用于清晰度分析。"""
    suffix = os.path.splitext(path)[1].lower()
    raw = R.categorize(suffix) == "raw"
    metadata = R.read_exif(path) if raw or suffix in (".heic", ".heif") else {}
    orientation = metadata.get("orientation", 1)
    orig = metadata.get("px_w"), metadata.get("px_h")
    if all(orig) and orientation in range(5, 9):
        orig = orig[::-1]

    if raw:
        data = R.pick_embedded(path, R.embedded_jpegs(path), min_side=1000)
        if data:
            try:
                with Image.open(io.BytesIO(data)) as preview:
                    # 有的 RAW 预览已经转正，却没有自己的方向标签。
                    already_upright = all(orig) and R._same_shape(preview.size, orig)
                    image, size = _image_rgb(preview, None if already_upright else orientation)
                    return image, orig if all(orig) and max(orig) >= max(size) else size
            except (OSError, ValueError):
                pass
    try:
        with Image.open(path) as im:
            if raw and (max(im.size) < 1000 or im.mode not in ("RGB", "RGBA")):
                raise OSError("RAW does not contain a usable RGB preview")
            return _image_rgb(im)
    except (OSError, ValueError):
        if not raw and suffix not in (".heic", ".heif", ".hif", ".avif"):
            raise

    with tempfile.TemporaryDirectory(prefix="pc-inspect-") as directory:
        preview_path = os.path.join(directory, "preview.jpg")
        if not R.sips_preview(path, preview_path, max_side=ANALYZE):
            preview_path = None
        if preview_path:
            try:
                with Image.open(preview_path) as im:
                    image, size = _image_rgb(im)
                    # ImageIO 在受限环境下可能写出全零预览，不能当成过暗原片。
                    if image.getbbox() is not None:
                        return image, _sips_size(path, orig if all(orig) else size)
            except (OSError, ValueError):
                pass
        preview_path = R.qlmanage_preview(path, directory, max_side=ANALYZE)
        if not preview_path:
            raise OSError("Cannot decode image")
        with Image.open(preview_path) as im:
            image, size = _image_rgb(im)
            if image.getbbox() is None:
                raise OSError("Preview contains no decoded pixels")
            return image, _sips_size(path, orig if all(orig) else size)


def _sips_size(path, upright):
    try:
        output = subprocess.check_output(
            ["sips", "-g", "pixelWidth", "-g", "pixelHeight", "-g", "orientation", path],
            stderr=subprocess.DEVNULL, text=True, timeout=10)
        fields = {k.strip(): v.strip() for k, _, v in
                  (line.partition(":") for line in output.splitlines() if line.startswith("  "))}
        width, height = int(fields["pixelWidth"]), int(fields["pixelHeight"])
        if int(fields.get("orientation", "0").replace("<nil>", "0")) in range(5, 9):
            width, height = height, width
        if width > 0 and height > 0:
            return width, height
    except (OSError, ValueError, KeyError, subprocess.SubprocessError):
        pass
    return upright


def _pack_hash(comparisons):
    bits = 0
    for greater in comparisons:
        bits = (bits << 1) | greater
    return "%016x" % bits


def _dhash(gray, vertical=False):
    w, h = (8, 9) if vertical else (9, 8)
    px = gray.resize((w, h), Image.Resampling.LANCZOS).load()
    dx, dy = (0, 1) if vertical else (1, 0)
    return _pack_hash(px[x, y] > px[x + dx, y + dy] for y in range(8) for x in range(8))


def _phash(gray):
    small = gray.resize((32, 32), Image.Resampling.LANCZOS).tobytes()
    rows = [[sum(small[32 * y + x] * basis[x] for x in range(32)) for basis in _DCT]
            for y in range(32)]
    low = [sum(rows[y][u] * basis[y] for y in range(32)) for basis in _DCT for u in range(8)]
    median = sorted(low[1:])[31]
    return _pack_hash(index != 0 and value > median + 1e-7 for index, value in enumerate(low))


def _hamming(a, b):
    try:
        return bin(int(a, 16) ^ int(b, 16)).count("1")
    except (TypeError, ValueError):
        return 64


def _flat(im):
    return list(im.get_flattened_data() if hasattr(im, "get_flattened_data") else im.getdata())


def _square(im):
    if hasattr(ImageMath, "lambda_eval"):
        return ImageMath.lambda_eval(lambda e: e["float"](e["a"]) * e["float"](e["a"]), a=im)
    return ImageMath.eval("float(a)*float(a)", a=im)


def _energy(gray, grid):
    """Sobel 梯度平方。卷积边缘是 Pillow 复制的像素，从统计中去掉。"""
    w, h = gray.size
    out = {}
    for d, (pos, neg) in _KERNELS.items():
        magnitude = ImageChops.add(gray.filter(pos), gray.filter(neg))
        squared = _square(magnitude).crop((1, 1, w - 1, h - 1))
        out[d] = _flat(squared.resize(grid, Image.Resampling.BOX))
    return out


def _percentile(hist, fraction):
    remaining = int(fraction * (sum(hist) - 1))
    for value, count in enumerate(hist):
        remaining -= count
        if remaining < 0:
            return value
    return 0


def _noise_sigma(gray):
    lap = gray.filter(_LAPLACIAN)
    hist = lap.crop((1, 1, gray.width - 1, gray.height - 1)).histogram()
    median = _percentile(hist, 0.5)
    absolute = [0] * 256
    for value, count in enumerate(hist):
        absolute[abs(value - median)] += count
    return 2 * _percentile(absolute, 0.5) / (0.67449 * math.sqrt(20))


def _radius(energy, blurred, blur):
    ratio = min(0.999, max(0.0, blurred / max(energy, 0.01)))
    return min(SIGMA_CAP, blur * ratio / math.sqrt(1 - ratio * ratio))


def _sigma(energy, small, large):
    return 0.4 * _radius(energy, small, BLUR_S) + 0.6 * _radius(energy, large, BLUR_L)


def _directions(gray, brightness, noise):
    """两尺度、四方向共用一套 tile，拖影方向的弱梯度仍参与拟合。"""
    w, h = gray.size
    if min(w, h) < 8:
        return {}, 0
    cols, rows = max(1, round((w - 2) / TILE)), max(1, round((h - 2) / TILE))
    grid = cols, rows
    sharp = _energy(gray, grid)
    small = _energy(gray.filter(ImageFilter.GaussianBlur(BLUR_S)), grid)
    large = _energy(gray.filter(ImageFilter.GaussianBlur(BLUR_L)), grid)
    interior = gray.crop((1, 1, w - 1, h - 1))
    mean = _flat(interior.convert("F").resize(grid, Image.Resampling.BOX))
    mean2 = _flat(_square(interior).resize(grid, Image.Resampling.BOX))
    structure = [sum(values) / 2 for values in zip(*small.values())]
    contrast = [sum(values) / 2 for values in zip(*large.values())]
    lum = min(1.0, max(0.2, brightness / 110))
    valid = []
    for i, (s, l) in enumerate(zip(structure, contrast)):
        if s < max(2.5 * lum**2, 0.035 * noise**2) or l < 0.3 * lum**2:
            continue
        if s - l < 0.10 * s or mean2[i] - mean[i] ** 2 < (8 * lum) ** 2:
            continue
        coherence = math.hypot(small[0][i] - small[90][i], small[45][i] - small[135][i]) / s
        if coherence >= 0.15 or s >= max(10 * lum**2, 0.2 * noise**2):
            valid.append(i)
    if len(valid) < 3:
        return {}, len(valid)
    top = sorted(valid, key=contrast.__getitem__, reverse=True)[:max(6, len(valid) * 15 // 100)]
    dirs = {}
    # Sobel 的噪声增益是 12/16，模糊后的残余噪声很小。
    noise_energy = 0.75 * noise**2
    for d in _DIRS:
        e, s, l = sharp[d], small[d], large[d]
        signal = {i: max(s[i], e[i] - noise_energy) for i in valid}
        hc = _sigma(sum(signal[i] for i in top), sum(s[i] for i in top), sum(l[i] for i in top))
        # 方向信号接近量化/噪声底时，用同一组 tile 的汇总值约束局部估计。
        weak = max(0.12 * lum**2, 0.015 * noise**2)
        best = []
        for i in valid:
            weight = min(1, s[i] / weak)
            best.append(weight * _sigma(signal[i], s[i], l[i]) + (1 - weight) * hc)
        best.sort()
        dirs[d] = best[min(2, len(best) - 1)], hc
    return dirs, len(valid)


def _ellipse(dirs, which=1):
    if not all(d in dirs for d in _DIRS):
        return None
    v = {d: dirs[d][which] ** 2 for d in _DIRS}
    a = sum(v.values()) / 4
    b = (v[0] - v[90]) / 2
    c = (v[45] - v[135]) / 2
    amp = math.hypot(b, c)
    return math.sqrt(a + amp), math.sqrt(max(0.0, a - amp)), (math.degrees(math.atan2(c, b)) / 2) % 180


def _measure_pillow(path):
    try:
        image, (width, height) = _load_image(path)
        gray = image.convert("L")
        hist = gray.histogram()
        whole = ImageStat.Stat(hist)
        mean, sd = whole.mean[0], whole.stddev[0]
        noise = _noise_sigma(gray) if min(gray.size) > 2 else 0
        dirs, struct = _directions(gray, mean, noise)
        scale = ANALYZE / max(gray.size)
        dirs = {d: (best * scale, hc * scale) for d, (best, hc) in dirs.items()}
        ellipse = _ellipse(dirs)
        sigma_eff = 0.65 * ellipse[0] + 0.35 * ellipse[1] if ellipse else None
        return {
            "hash": _dhash(gray), "vhash": _dhash(gray, vertical=True), "phash": _phash(gray),
            "color": list(image.resize((4, 4), Image.Resampling.BOX).tobytes()),
            "orig_w": width, "orig_h": height, "aspect": width / height,
            "mean": mean, "sd": sd, "p02": _percentile(hist, 0.02), "p98": _percentile(hist, 0.98),
            "struct": struct, "dirs": dirs, "best_sigma": min((v[0] for v in dirs.values()), default=None),
            "hc_sigma": min((v[1] for v in dirs.values()), default=None),
            "ellipse": ellipse, "sigma_eff": sigma_eff, "noise_sigma": noise,
            "subject_sigma": None, "face_sigma": None, "face_quality": None,
            "face_count": 0, "face_area": 0, "focus": round(1 / (sigma_eff + 0.1), 3) if ellipse else 0,
        }
    except Exception:
        return None


def _entry(value):
    """接受路径或包含 path、mtime、is_screenshot、burst_id、size 的字典。"""
    row = dict(value) if isinstance(value, dict) else {"path": value}
    row["path"] = path = os.fsdecode(row["path"])
    if any(row.get(k) is None for k in ("size", "mtime")):
        try:
            stat = os.stat(path)
        except OSError:
            stat = None
        if row.get("size") is None:
            row["size"] = stat.st_size if stat else 0
        if row.get("mtime") is None:
            row["mtime"] = stat.st_mtime if stat else None
    if row.get("is_screenshot") is None or row.get("burst_id") is None:
        # 旧调用方只传路径。Photos 导出在同一目录保存相册元数据。
        marker = Path(path).parent / ".photoculler-meta.json"
        try:
            if not marker.is_symlink() and marker.is_file():
                metadata = json.loads(marker.read_text(encoding="utf-8"))
                if row.get("is_screenshot") is None:
                    row["is_screenshot"] = metadata.get("is_screenshot") is True
                if row.get("burst_id") is None and isinstance(metadata.get("burst_id"), str):
                    row["burst_id"] = metadata["burst_id"]
        except (OSError, ValueError, AttributeError, RecursionError):
            pass
    row["is_screenshot"] = row.get("is_screenshot") is True
    return row


def _find_helper():
    if os.environ.get("PC_INSPECT_ENGINE", "").lower() == "pillow":
        return None
    root = Path(__file__).resolve().parents[1]
    override = os.environ.get("PC_INSPECT_HELPER")
    candidates = [Path(override).expanduser()] if override else []
    candidates.extend((root.parent / "MacOS" / "PhotoInspect", root / ".build" / "PhotoInspect"))
    return next((os.fspath(p.resolve()) for p in candidates if p.is_file() and os.access(p, os.X_OK)), None)


def _stop_process(process):
    if process.poll() is None:
        process.terminate()
        try:
            process.wait(timeout=1)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()


def _run_helper(helper, rows, workers, report, stopped):
    events = Queue()

    def read_lines(pipe):
        try:
            for line in pipe:
                events.put(line)
        finally:
            events.put(None)

    payload = [{k: row.get(k) for k in ("path", "mtime", "is_screenshot", "burst_id", "size")}
               for row in rows]
    # 用临时 stdin 文件避免大批量 JSON 写入管道时阻塞取消或进度读取。
    with tempfile.TemporaryFile() as source:
        source.write(json.dumps({"items": payload, "max_side": ANALYZE, "workers": workers},
                                ensure_ascii=True).encode("utf-8"))
        source.seek(0)
        try:
            process = subprocess.Popen([helper], stdin=source, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        except OSError:
            return None
        reader = Thread(target=read_lines, args=(process.stdout,), daemon=True)
        reader.start()
        result = None
        try:
            while not stopped():
                try:
                    line = events.get(timeout=0.05)
                except Empty:
                    continue
                if line is None:
                    return result
                try:
                    event = json.loads(line)
                except (ValueError, UnicodeError):
                    continue
                if not isinstance(event, dict):
                    continue
                if event.get("type") == "progress" and isinstance(event.get("done"), int):
                    report(event["done"])
                elif event.get("type") == "result" and isinstance(event.get("measures"), dict):
                    result = event
            return None
        finally:
            _stop_process(process)
            reader.join()
            process.stdout.close()


def _measure_rows(rows, workers, on_complete, stopped):
    out = {}
    pool = ThreadPoolExecutor(max_workers=workers)
    remaining = iter(rows)
    pending = {}
    try:
        while not stopped():
            while len(pending) < workers:
                row = next(remaining, None)
                if row is None:
                    break
                pending[pool.submit(_measure_pillow, row["path"])] = row["path"]
            if not pending:
                break
            ready, _ = wait(pending, timeout=0.05, return_when=FIRST_COMPLETED)
            for future in ready:
                if stopped():
                    break
                path = pending.pop(future)
                result = future.result()
                if result is not None:
                    out[path] = result
                on_complete()
    finally:
        pool.shutdown(wait=False, cancel_futures=True)
    return out


def analyze_batch(entries, workers=WORKERS, progress=None, should_stop=None):
    """返回 engine、measures、vision_pairs、failed 和 cancelled。

    entries 为路径或照片字典，结果按 path 索引。部分原生解码失败时只回退这些照片。
    """
    rows = []
    stopped = should_stop or (lambda: False)
    for value in entries:
        if stopped():
            return {"engine": "pillow", "measures": {}, "vision_pairs": [], "failed": [], "cancelled": True}
        rows.append(_entry(value))
    workers = max(1, int(workers))
    total, notified = len(rows), 0

    def report(done):
        nonlocal notified
        done = min(done, total)
        if done > notified:
            notified = done
            if progress:
                progress(done, total)

    helper = _find_helper() if rows else None
    native = _run_helper(helper, rows, workers, report, stopped) if helper else None
    native = native or {}
    measures = dict(native.get("measures", {}))
    paths = {row["path"] for row in rows}
    measures = {path: m for path, m in measures.items() if path in paths and isinstance(m, dict)}
    fallback = [row for row in rows if row["path"] not in measures] if not stopped() else []
    done = total - len(fallback)

    def complete():
        nonlocal done
        done += 1
        report(done)

    measures.update(_measure_rows(fallback, workers, complete, stopped) if fallback else {})
    for row in rows:
        m = measures.get(row["path"])
        if m is not None:
            m["dirs"] = {int(d): tuple(sigmas) for d, sigmas in m.get("dirs", {}).items()}
            if m.get("ellipse") is not None:
                m["ellipse"] = tuple(m["ellipse"])
            m.update({k: row[k] for k in ("is_screenshot", "mtime", "size")})
            m["burst_id"] = row.get("burst_id")
    cancelled = stopped()
    if not cancelled:
        report(total)
        if total == 0 and progress:
            progress(0, 0)
    failed = list(dict.fromkeys(row["path"] for row in rows if row["path"] not in measures))
    return {"engine": native.get("engine", "pillow"), "measures": measures,
            "vision_pairs": native.get("vision_pairs", []), "failed": failed if not cancelled else [],
            "cancelled": cancelled}


def measure(path):
    """量单张，失败返回 None。"""
    key = os.fsdecode(path)
    return analyze_batch([key], workers=1)["measures"].get(key)


def measure_many(paths, workers=WORKERS, progress=None, should_stop=None):
    """兼容旧接口，仍只返回逐张测量，并保留传进来的路径键类型。"""
    paths = list(paths)
    measures = analyze_batch(paths, workers, progress, should_stop)["measures"]
    return {p: measures[os.fsdecode(p)] for p in paths if os.fsdecode(p) in measures}


_ANGLE_WORD = ((18, "左右"), (72, "斜向"), (108, "上下"), (162, "斜向"), (180.1, "左右"))
_LEGACY_ANGLE_WORD = ((22.5, "左右"), (67.5, "斜向"), (112.5, "上下"), (157.5, "斜向"), (180.1, "左右"))


def _angle_word(angle, rich=True):
    return next(word for limit, word in (_ANGLE_WORD if rich else _LEGACY_ANGLE_WORD) if angle % 180 < limit)


def _hc(m):
    dirs = m.get("dirs") or {}
    return min((h for _m, h in dirs.values()), default=None) if len(dirs) >= 2 else None


def _effective(m):
    value = m.get("sigma_eff")
    return value if value is not None else _hc(m)


def judge(m):
    """返回带理由的单张判定；结构不足时不判断模糊。"""
    mean, sd, struct = m.get("mean", 128), m.get("sd", 50), m.get("struct", 0)
    p02, p98 = m.get("p02", mean), m.get("p98", mean)
    rich = "sigma_eff" in m
    color = m.get("color")
    flat_grid = not color or all(max(color[c::3]) - min(color[c::3]) <= 4 for c in range(3))
    if mean < 18 and sd < (6 if rich else 12) and p98 < 26 and struct <= 1 and flat_grid:
        return {"flag": "dark", "level": "high", "score": 0,
                "why": "几乎全黑、没有细节，像是误触快门或盖着镜头"}
    if mean > 238 and sd < (6 if rich else 14) and p02 > 230 and struct <= 1 and flat_grid:
        return {"flag": "blown", "level": "high", "score": 0,
                "why": "几乎全白、没有细节，像是对着强光误拍"}
    if sd < (4 if rich else 6) and p98 - p02 <= 13 and struct == 0 and flat_grid:
        return {"flag": "empty", "level": "high", "score": 0, "why": "整张几乎没有可辨内容"}
    if m.get("is_screenshot"):
        return None

    score = m.get("focus", 0)
    dirs = {int(d): v for d, v in (m.get("dirs") or {}).items()}
    if len(dirs) < 2:
        return None
    best = min(v[0] for v in dirs.values())
    hc = min(v[1] for v in dirs.values())
    if not rich and best >= 0.85 and hc >= 1.4:
        return {"flag": "soft", "level": "high" if best >= 1.2 else "medium", "score": score,
                "why": "整张找不到清楚的地方，连轮廓都是软的（铺满屏幕看约糊了 %.1f 像素）" % hc}
    fit, sharp_fit = m.get("ellipse") or _ellipse(dirs), _ellipse(dirs, 0)
    if fit and sharp_fit:
        major, minor, angle = fit
        sharp_major, sharp_minor, sharp_angle = sharp_fit
        delta = abs(angle - sharp_angle)
        aligned = min(delta, 180 - delta) <= 30
        if rich:
            nearest = (45 * round(angle / 45)) % 180
            sharp_along = dirs[nearest][0]
            # 长短轴明显分开，且拖影方向上就连清晰的块也有模糊。
            shake = (major >= 1.6 and major - minor >= 0.65 and major >= 1.55 * max(minor, 0.05)
                     and sharp_along >= 0.43
                     and (aligned or major - minor >= 0.82))
        else:
            shake = (major >= 1.1 and major >= 1.8 * max(minor, 0.05) and aligned
                     and sharp_major >= 0.45 and sharp_major >= 1.7 * max(sharp_minor, 0.05))
        if shake:
            return {"flag": "shake", "level": "medium", "score": score,
                    "why": "%s方向拖影明显，另一个方向还算清楚，可能是手抖或快门太慢" % _angle_word(angle, rich)}

    if rich:
        face, subject = m.get("face_sigma"), m.get("subject_sigma")
        for local, key, why in (
            (face, "face_background_sigma", "主体人像面部对焦发软，背景反而更清楚"),
            (subject if face is None else None, "subject_background_sigma", "显著主体对焦发软，背景反而更清楚"),
        ):
            background = m.get(key, best)
            if background is None:
                continue
            if local is not None and local >= 1.75 and local - background >= 0.8 and local >= 1.8 * background:
                return {"flag": "soft", "level": "medium", "score": score, "why": why}
        # 已确认有清晰人脸/主体时，保留浅景深照片。
        subject_clear = (face if face is not None else subject)
        if subject_clear is not None and subject_clear < 0.85:
            return None
    if rich and best >= 0.85 and hc >= 1.70:
        return {"flag": "soft", "level": "high" if best >= 1.55 else "medium",
                "score": score, "why": "整张找不到清楚的地方，连轮廓都是软的（铺满屏幕看约糊了 %.1f 像素）" % hc}
    return None


def classify(measures, groups=None):
    """先单张判断，再比较连拍内的整体和面部清晰度。"""
    out = {p: v for p, m in measures.items() if (v := judge(m))}
    for group in groups or []:
        if isinstance(group, dict) and group.get("kind") != "burst":
            continue
        paths = group["paths"] if isinstance(group, dict) else group
        good = {p: measures[p] for p in paths if p in measures and not measures[p].get("is_screenshot")}
        overall = {p: _effective(m) for p, m in good.items()}
        faces = {p: m.get("face_sigma") for p, m in good.items()}
        overall_ref = min((v for p, v in overall.items() if p not in out and v is not None), default=None)
        face_ref = min((v for p, v in faces.items() if p not in out and v is not None), default=None)
        for p, m in good.items():
            if p in out:
                continue
            focus = overall[p]
            minimum = 0.8 if "sigma_eff" in m else 0.55
            softer = (focus is not None and overall_ref is not None
                      and focus >= minimum and focus >= 1.7 * overall_ref)
            face = faces[p]
            if face is not None and face_ref is not None:
                face_softer = face >= 0.8 and face >= 1.7 * face_ref
                softer = face_softer or (softer and face >= 0.85 and face >= 1.2 * face_ref)
            if softer:
                out[p] = {"flag": "softer", "level": "medium", "score": m.get("focus", 0),
                          "why": "同一组连拍里有一张明显更清楚，这张单看也有点软"}
    return out


SIM_GAP = 60          # 相邻两张超过这么多秒就算两回事了
SIM_DIST = 12         # 64 位指纹里最多差这么多位，还算同一个场景


def group_similar(entries, gap=SIM_GAP, dist=SIM_DIST):
    """把「同一个场景连着拍的好几张」归成一组。

    单看时间不行：连着按快门也可能在拍完全不同的东西。
    单看画面也不行：同一处风景隔了两小时再拍一张，那是另一次创作，不该混在一起。
    所以两个条件都要满足 —— 跟上一张的间隔够近，且跟这一组的第一张长得够像。

    跟「第一张」比而不是跟「上一张」比，是为了防止链式漂移：
    A 像 B、B 像 C，但 A 和 C 可能已经完全不是一个画面了。

    entries: [(item_id, hash, mtime, score)]，score 越大越清楚。
    返回 [[item_id, ...], ...]，每组内部按清晰度从高到低排，第一个就是建议留下的那张。
    """
    rows = [e for e in entries if e[1]]
    rows.sort(key=lambda e: e[2])          # 按拍摄时间
    groups, cur = [], []
    for row in rows:
        if not cur:
            cur = [row]
            continue
        if row[2] - cur[-1][2] <= gap and _hamming(row[1], cur[0][1]) <= dist:
            cur.append(row)
        else:
            if len(cur) > 1:
                groups.append(cur)
            cur = [row]
    if len(cur) > 1:
        groups.append(cur)
    # 组内按清晰度排，最清楚的排第一
    return [[r[0] for r in sorted(g, key=lambda r: -(r[3] or 0))] for g in groups]


FLAG_LABEL = {
    "dark": "过暗", "blown": "过曝", "empty": "无内容",
    "soft": "可能没对上焦", "shake": "可能手抖", "softer": "连拍里不是最清楚的",
}
# 前三类是"几乎可以确定"，其余只是"值得看一眼"
SURE_FLAGS = ("dark", "blown", "empty")


def summarize(flags):
    counts = {}
    for v in flags.values():
        counts[v["flag"]] = counts.get(v["flag"], 0) + 1
    return counts


def _color_cos(a, b):
    if not a or not b or len(a) != 48 or len(b) != 48:
        return 0.0
    norm = math.sqrt(sum(x * x for x in a) * sum(y * y for y in b))
    return sum(x * y for x, y in zip(a, b)) / norm if norm else 0.0


def _quality(row, kind="burst"):
    m = row["measure"]
    face = m.get("face_sigma")
    subject = m.get("subject_sigma")
    overall = _effective(m)
    pixels = (m.get("orig_w") or 0) * (m.get("orig_h") or 0)
    flag = row.get("flag") or row.get("check") or judge(m)
    # 清晰度按 0.06px 分桶：人眼无法分辨 0.01px 级的微小波动，避免低质量压缩副本因
    # 振铃伪影拿到略低的 σ 而反超高清原图。
    def _bucket(val, step=0.06):
        return -round(val / step) if val is not None else -10**6

    if kind == "duplicate":
        return (bool(m.get("hash")), not flag, pixels,
                _bucket(overall, 0.10), row["size"],
                -(overall if overall is not None else math.inf))
    return (bool(m.get("hash")), not flag, face is not None,
            _bucket(face, 0.06) if face is not None else 0,
            round((m.get("face_quality") or 0) * 10),
            _bucket(subject if subject is not None else overall, 0.06),
            _bucket(overall, 0.06), pixels, row["size"])


def _feature_content(m):
    if not (m.get("phash") or m.get("hash")):
        return False
    color = m.get("color")
    return (m.get("struct", 0) > 0 or
            (m.get("sd", 0) >= 4 and m.get("p98", 255) - m.get("p02", 0) > 13) or
            (color and len(color) == 48 and any(max(color[c::3]) - min(color[c::3]) > 8 for c in range(3))))


def _match_score(left, right, vision, duplicate, seconds):
    a, b = left["measure"], right["measure"]
    aspect_a, aspect_b = a.get("aspect"), b.get("aspect")
    if not aspect_a or not aspect_b or max(aspect_a, aspect_b) / min(aspect_a, aspect_b) > 1.04:
        return 0
    color = _color_cos(a.get("color"), b.get("color"))
    phash = _hamming(a.get("phash"), b.get("phash"))
    dhash = _hamming(a.get("hash"), b.get("hash")) + _hamming(a.get("vhash"), b.get("vhash"))
    if duplicate:
        if color >= 0.96 and vision is not None and vision <= 0.11:
            return 1 - 2.5 * vision
        if color >= 0.96 and phash <= 5 and dhash <= 12:
            first, second = _effective(a), _effective(b)
            if first is not None and second is not None:
                sharp, soft = sorted((first, second))
                if soft - sharp >= (0.65 if seconds <= 300 else 1.4) and soft >= 1.7 * sharp:
                    return 0  # 低频哈希也会匹配清晰度差异很大的两次曝光。
            return 0.90 - 0.029 * phash - 0.007 * dhash
    else:
        if vision is not None and (vision <= 0.20 or (seconds <= 15 and vision <= 0.24 and color >= 0.96)):
            return 1 - vision
        if color >= 0.97 and (phash <= 8 or (phash <= 12 and dhash <= 26)):
            return 1 - 0.023 * phash - 0.003 * min(dhash, 32)
    return 0


def _phash_neighbors(rows, usable):
    """半径 5 内至少有一个相同的块，先用 6 个不重叠的块建索引。"""
    buckets = defaultdict(list)
    for i in usable:
        try:
            fingerprint = int(rows[i]["measure"].get("phash"), 16)
        except (TypeError, ValueError):
            continue
        keys = [(j, (fingerprint >> shift) & ((1 << width) - 1))
                for j, (shift, width) in enumerate(((0, 11), (11, 11), (22, 11),
                                                   (33, 11), (44, 10), (54, 10)))]
        for j in {previous for key in keys for previous in buckets[key]}:
            yield j, i
        for key in keys:
            buckets[key].append(i)


def _cluster(edges, minimum_mean):
    """每次合并仍须有一个与全组直接相似的中心，且组内平均相似度达标。"""
    neighbors = defaultdict(dict)
    for (i, j), score in edges.items():
        neighbors[i][j] = neighbors[j][i] = score
    owners = {i: i for i in neighbors}
    nodes = {i: ({i}, {i}, 0.0) for i in neighbors}
    for (i, j), _ in sorted(edges.items(), key=lambda edge: (-edge[1], edge[0])):
        root_a, root_b = owners[i], owners[j]
        if root_a == root_b:
            continue
        a, centers_a, total_a = nodes[root_a]
        b, centers_b, total_b = nodes[root_b]
        centers = {k for k in centers_a if b <= neighbors[k].keys()}
        centers.update(k for k in centers_b if a <= neighbors[k].keys())
        if not centers:
            continue
        cross = sum(neighbors[k].get(l, 0) for k in a for l in b)
        total = total_a + total_b + cross
        size = len(a) + len(b)
        if 2 * total / (size * (size - 1)) < minimum_mean:
            continue
        if len(a) < len(b):
            root_a, root_b, a, b = root_b, root_a, b, a
        for k in b:
            owners[k] = root_a
        a.update(b)
        nodes[root_a] = a, centers, total
        del nodes[root_b]
    return sorted((sorted(members) for members, _, _ in nodes.values() if len(members) > 1),
                  key=lambda members: members[0])


def group_similar_rich(entries, measures=None, vision_pairs=None, gap=300):
    """返回各组的 {"kind": "duplicate" | "burst", "paths": [最佳照片, ...]}。

    entries 与 analyze_batch 相同，可附 measure 字典或直接携带测量字段。
    measures 可传逐张测量，也可直接传 analyze_batch 的整个结果。
    同一张照片可有跨时间重复副本，同时属于拍摄当时的连拍。
    """
    if measures is not None and "measures" in measures and "vision_pairs" in measures:
        if vision_pairs is None:
            vision_pairs = measures["vision_pairs"]
        measures = measures["measures"]
    measurements = measures or {}
    rows = []
    by_path = {}
    for value in entries:
        raw = dict(value) if isinstance(value, dict) else {"path": value}
        path = os.fsdecode(raw["path"])
        if path in by_path:
            continue
        m = dict(raw.get("measure") or measurements.get(path) or raw)
        for key in ("mtime", "size", "is_screenshot", "burst_id"):
            if raw.get(key) is None and m.get(key) is not None:
                raw[key] = m[key]
        row = _entry(raw)
        m["is_screenshot"] = row["is_screenshot"]
        row["measure"] = m
        by_path[path] = len(rows)
        rows.append(row)

    explicit = defaultdict(list)
    for i, row in enumerate(rows):
        if row.get("burst_id"):
            explicit[row["burst_id"]].append(i)
    native_distances = {}
    for a, b, distance in vision_pairs or ():
        i, j = by_path.get(a), by_path.get(b)
        if i is not None and j is not None and i != j and 0 <= distance <= 0.35:
            native_distances[min(i, j), max(i, j)] = distance

    usable = [i for i, row in enumerate(rows) if _feature_content(row["measure"])]
    usable_set = set(usable)
    duplicate_edges = {}
    candidates = set(_phash_neighbors(rows, usable))
    candidates.update((i, j) for (i, j), d in native_distances.items()
                      if d <= 0.11 and i in usable_set and j in usable_set)
    for i, j in candidates:
        a, b = rows[i], rows[j]
        if a.get("burst_id") and a.get("burst_id") == b.get("burst_id"):
            continue
        ta, tb = a["mtime"], b["mtime"]
        seconds = abs(ta - tb) if ta is not None and tb is not None else math.inf
        score = _match_score(a, b, native_distances.get((i, j)), duplicate=True, seconds=seconds)
        if score:
            duplicate_edges[i, j] = score
    duplicates = _cluster(duplicate_edges, minimum_mean=0.66)
    duplicate_of = {i: group[0] for group in duplicates for i in group}

    given_bursts = [group for group in explicit.values() if len(group) > 1]
    given_members = {i for group in given_bursts for i in group}
    timed = sorted((i for i in usable if i not in given_members and rows[i]["mtime"] is not None),
                   key=lambda i: rows[i]["mtime"])
    burst_edges = {}
    for position, i in enumerate(timed):
        a = rows[i]
        for later in range(position + 1, len(timed)):
            j = timed[later]
            b = rows[j]
            seconds = b["mtime"] - a["mtime"]
            if seconds > gap:
                break
            if i in duplicate_of and duplicate_of[i] == duplicate_of.get(j):
                continue
            pair = min(i, j), max(i, j)
            score = _match_score(a, b, native_distances.get(pair), duplicate=False, seconds=seconds)
            if score:
                burst_edges[pair] = score
    bursts = given_bursts + _cluster(burst_edges, minimum_mean=0.64)

    # 避免同一张照片同时出现在「重复」和「连拍」两组里导致界面重复展示与空间重复统计：
    # 若某个重复组与连拍组有交集，合并为一个统一组（仍按质量排序，最佳排第一）。
    merged = [{"kind": "burst", "members": set(g), "explicit": idx < len(given_bursts)}
              for idx, g in enumerate(bursts)]
    for dup in duplicates:
        dup_set = set(dup)
        hits = [m for m in merged if m["members"] & dup_set]
        if not hits:
            merged.append({"kind": "duplicate", "members": dup_set, "explicit": False})
        else:
            primary = hits[0]
            primary["members"].update(dup_set)
            for other in hits[1:]:
                primary["members"].update(other["members"])
                primary["explicit"] = primary["explicit"] or other["explicit"]
                merged.remove(other)

    def _group_similarity(kind, members, is_explicit):
        if is_explicit:
            return 95
        edge_map = duplicate_edges if kind == "duplicate" else burst_edges
        scores = []
        ordered = sorted(members)
        for pos, a in enumerate(ordered):
            for b in ordered[pos + 1:]:
                pair = (a, b)
                sc = edge_map.get(pair) or duplicate_edges.get(pair) or burst_edges.get(pair)
                if sc:
                    scores.append(sc)
        if not scores:
            return 92 if kind == "duplicate" else 85
        mean_sc = sum(scores) / len(scores)
        return max(60, min(99, int(round(mean_sc * 100))))

    out = []
    for entry in merged:
        kind = entry["kind"]
        members = entry["members"]
        if len(members) < 2:
            continue
        ranked = sorted(members, key=lambda i: _quality(rows[i], kind=kind), reverse=True)
        sim = _group_similarity(kind, members, entry["explicit"])
        reason = ("系统连拍序列" if entry["explicit"]
                  else "画面几乎完全相同（重复照片/副本）" if kind == "duplicate"
                  else "同一场景连拍或重复拍摄")
        out.append({
            "kind": kind,
            "paths": [rows[i]["path"] for i in ranked],
            "similarity": sim,
            "reason": reason,
        })
    return out
