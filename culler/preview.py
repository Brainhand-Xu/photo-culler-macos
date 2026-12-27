# -*- coding: utf-8 -*-
"""预览生成与磁盘缓存。

四档尺寸：
  thumb  260px   胶片条，优先用内嵌小缩略图，几毫秒出图
  peek  960px    日志悬停预览
  view  2560px   主预览
  full  原生     100% 对焦检查

缓存写在本机（~/Library/Caches/PhotoCullerPublic），不碰 SD 卡。
"""
import hashlib
import io
import os
import shutil
import tempfile
import threading
import time
from concurrent.futures import ThreadPoolExecutor

from PIL import Image, ImageOps

from . import rawtools as R

Image.MAX_IMAGE_PIXELS = None

SIZES = {"thumb": 260, "peek": 960, "view": 2560, "full": 0}  # 0 = 原生尺寸
QUALITY = {"thumb": 78, "peek": 84, "view": 85, "full": 92}
PREVIEW_VERSION = "v6-icc"
# 4:2:0。色度减半不动亮度，看清晰度/对焦完全不受影响，但省 15% 体积和一半解码时间。
# 1:1 对焦那档保留 4:2:2，那是用来抠细节的。
SUBSAMPLING = {"thumb": 2, "peek": 2, "view": 2, "full": 1}

# 预览缓存没有「哪张照片还在卡上」的索引，只能按体积上限 + 最久没重新生成
# 做近似 LRU。一小时内的文件不回收，避免误删正在被当前这批照片使用的预览。
CACHE_LIMIT_BYTES = 2 * 1024 * 1024 * 1024
CACHE_MIN_AGE = 3600.0

CACHE_ROOT = os.path.expanduser("~/Library/Caches/PhotoCullerPublic")
PREVIEW_DIR = os.path.join(CACHE_ROOT, "previews")


class PreviewEngine:
    def __init__(self, workers=4):
        os.makedirs(PREVIEW_DIR, exist_ok=True)
        self.pool = ThreadPoolExecutor(max_workers=workers, thread_name_prefix="prev")
        self._inflight = {}
        self._lock = threading.Lock()

    # ------------------------------------------------------------ 缓存路径

    def _key(self, path, size, stat):
        raw = "%s|%s|%s|%s|%s" % (path, stat.st_mtime_ns, stat.st_size, size, PREVIEW_VERSION)
        h = hashlib.sha1(raw.encode("utf-8")).hexdigest()
        return os.path.join(PREVIEW_DIR, h[:2], h[2:] + ".jpg")

    def cached_path(self, path, size):
        try:
            st = os.stat(path)
        except OSError:
            return None
        p = self._key(path, size, st)
        return p if os.path.exists(p) else None

    # ------------------------------------------------------------ 对外接口

    def get(self, path, size="view"):
        """返回预览 jpeg 的本地路径；必要时同步生成。"""
        try:
            st = os.stat(path)
        except OSError:
            return None
        out = self._key(path, size, st)
        if os.path.exists(out):
            return out
        # 同一张图并发请求时只生成一次
        with self._lock:
            ev = self._inflight.get(out)
            if ev is None:
                ev = threading.Event()
                self._inflight[out] = ev
                owner = True
            else:
                owner = False
        if not owner:
            ev.wait(timeout=90)
            return out if os.path.exists(out) else None
        try:
            os.makedirs(os.path.dirname(out), exist_ok=True)
            ok = self._render(path, size, out)
            if ok:
                maybe_evict_previews()
            return out if ok else None
        finally:
            with self._lock:
                self._inflight.pop(out, None)
            ev.set()

    def prefetch(self, paths, size="view"):
        for p in paths:
            if p and not self.cached_path(p, size):
                self.pool.submit(self._safe_get, p, size)

    def _safe_get(self, path, size):
        try:
            self.get(path, size)
        except Exception:
            pass

    # ------------------------------------------------------------ 生成

    def _render(self, path, size, out):
        ext = os.path.splitext(path)[1].lower()
        cat = R.categorize(ext)
        max_side = SIZES[size]
        im = None

        if cat == "jpg":
            if max_side:
                im = self._open_jpeg_preview(path, max_side)
            if im is None:
                im = self._open_display(path, max_side)
        elif cat == "raw":
            im = self._open_raw(path, max_side, size)
        elif cat == "video":
            im = self._open_via_ql(path, max_side)

        if im is None:
            im = self._open_via_sips(path, max_side) or self._open_via_ql(path, max_side)
        if im is None:
            return False

        tmp = None
        try:
            icc = im.info.get("icc_profile")
            if max_side and (im.width > max_side or im.height > max_side):
                im.thumbnail((max_side, max_side), Image.LANCZOS)
            if im.mode not in ("RGB", "L"):
                im = im.convert("RGB")
            fd, tmp = tempfile.mkstemp(dir=os.path.dirname(out), suffix=".tmp")
            os.close(fd)
            # 不要 progressive。它是给窄带网络省流量的，本地看图只剩坏处：
            # 实测同一张 2560px 预览，progressive 编码 42ms / 解码 18ms，
            # baseline 只要 6ms / 7ms，体积反而只差 5%。
            save_kwargs = {
                "quality": QUALITY[size],
                "optimize": False,
                "progressive": False,
                "subsampling": SUBSAMPLING[size],
            }
            if icc:
                save_kwargs["icc_profile"] = icc
            im.save(tmp, "JPEG", **save_kwargs)
            os.replace(tmp, out)
            return True
        except Exception:
            return False
        finally:
            try:
                im.close()
            except Exception:
                pass
            if tmp and os.path.exists(tmp):
                try:
                    os.remove(tmp)
                except OSError:
                    pass

    def _open_display(self, path, max_side):
        """普通图片：用 draft 让 libjpeg 直接按 1/2 1/4 1/8 解码，省一大截时间。"""
        try:
            with Image.open(path) as source:
                icc = source.info.get("icc_profile")
                if max_side and source.format == "JPEG":
                    source.draft("RGB", (max_side, max_side))
                im = ImageOps.exif_transpose(source)
            im.load()
            if icc and not im.info.get("icc_profile"):
                im.info["icc_profile"] = icc
            return im
        except Exception:
            return None

    def _open_jpeg_preview(self, path, max_side):
        """相机直出 JPG：文件末尾附带的 MPF 大缩略图够大，就只读这一小段。

        尼康 Z6III 的 JPG 有 12–15MB，附带的 640px 预览只有 0.2MB、1620px 的约 1MB。
        做 260px 缩略图时整张读出来，SD 卡上光读文件就要一百多毫秒，解码还要再花几十毫秒；
        改读附带预览后读卡量少六十倍，解码 3ms。2560px 主预览没有够大的附带图，仍解原图。
        """
        info = R.jpeg_previews(path)
        if not info:
            return None
        data = R.pick_embedded(path, info["previews"], max_side, info["size"])
        im = _decode_jpeg_bytes(data, max_side)
        return _orient_embedded(im, path) if im is not None else None

    def _open_raw(self, path, max_side, size):
        """RAW：优先抠内嵌 JPEG。挑长边够用的最小一张；都不够大（或要原尺寸）就取最大的。"""
        hits = R.embedded_jpegs(path)
        im = None
        if max_side:
            im = _decode_jpeg_bytes(R.pick_embedded(path, hits, max_side), max_side)
        if im is None:
            im = _decode_jpeg_bytes(R.read_embedded(path, "largest", hits=hits), max_side)
        return _orient_embedded(im, path) if im is not None else None

    def _open_via_sips(self, path, max_side):
        fd, tmp = tempfile.mkstemp(prefix="pc_sips_", suffix=".jpg")
        os.close(fd)
        try:
            if R.sips_preview(path, tmp, max_side or 4096):
                # sips 可能只保留方向标签，没有旋转像素。重新编码前应用转换
                # 结果自身的 EXIF；不能套用原图方向，否则会重复旋转。
                with Image.open(tmp) as source:
                    icc = source.info.get("icc_profile")
                    im = ImageOps.exif_transpose(source)
                    im.load()
                    if icc and not im.info.get("icc_profile"):
                        im.info["icc_profile"] = icc
                return im
        except Exception:
            pass
        finally:
            if os.path.exists(tmp):
                try:
                    os.remove(tmp)
                except OSError:
                    pass
        return None

    def _open_via_ql(self, path, max_side):
        d = tempfile.mkdtemp(prefix="pc_ql_")
        try:
            png = R.qlmanage_preview(path, d, max_side or 1600)
            if png:
                im = Image.open(png)
                icc = im.info.get("icc_profile")
                im.load()
                im = im.convert("RGB")
                if icc and not im.info.get("icc_profile"):
                    im.info["icc_profile"] = icc
                return im
        except Exception:
            pass
        finally:
            shutil.rmtree(d, ignore_errors=True)
        return None


def _decode_jpeg_bytes(data, max_side):
    """解一段内存里的 JPEG；按 max_side 走 libjpeg 的缩小解码。坏数据返回 None。"""
    if not data:
        return None
    try:
        im = Image.open(io.BytesIO(data))
        if max_side and im.format == "JPEG":
            im.draft("RGB", (max_side, max_side))
        im.load()
        return im
    except Exception:
        return None


def _orient_embedded(im, path):
    """内嵌预览转正：自带方向标签就按它的，否则用原文件主 EXIF 的。

    相机附带的预览大多不带方向标签，像素也没转过 —— 竖拍照片的预览仍是横的。
    """
    icc = im.info.get("icc_profile")
    orient = (im.getexif() or {}).get(274, None)
    if orient in (2, 3, 4, 5, 6, 7, 8):
        out = ImageOps.exif_transpose(im)
    else:
        out = _apply_orientation(im, R.read_exif(path).get("orientation", 1))
    if icc and not out.info.get("icc_profile"):
        out.info["icc_profile"] = icc
    return out


def _apply_orientation(im, o):
    icc = im.info.get("icc_profile")
    ops = {
        2: [Image.FLIP_LEFT_RIGHT], 3: [Image.ROTATE_180], 4: [Image.FLIP_TOP_BOTTOM],
        5: [Image.FLIP_LEFT_RIGHT, Image.ROTATE_90], 6: [Image.ROTATE_270],
        7: [Image.FLIP_LEFT_RIGHT, Image.ROTATE_270], 8: [Image.ROTATE_90],
    }
    for op in ops.get(o, []):
        im = im.transpose(op)
    if icc and not im.info.get("icc_profile"):
        im.info["icc_profile"] = icc
    return im


_size_cache = {"at": 0.0, "bytes": 0}
_size_lock = threading.Lock()


def cache_size_bytes(max_age=60.0):
    """缓存目录的总体积。

    这是个 os.walk 全盘统计：几万个预览文件时要 140ms，而 /api/state 每次都调它，
    于是每次保存、退出、开设置面板前都白等这一下。它只是给设置面板显示个数字，
    没必要实时，缓存 60 秒足够。max_age=0 可以强制现算（清空缓存后用）。
    """
    now = time.time()
    with _size_lock:
        if max_age and now - _size_cache["at"] < max_age:
            return _size_cache["bytes"]
    total = 0
    for root, _dirs, files in os.walk(PREVIEW_DIR):
        for fn in files:
            try:
                total += os.path.getsize(os.path.join(root, fn))
            except OSError:
                pass
    with _size_lock:
        _size_cache["at"] = time.time()
        _size_cache["bytes"] = total
    return total


def clear_cache():
    shutil.rmtree(PREVIEW_DIR, ignore_errors=True)
    os.makedirs(PREVIEW_DIR, exist_ok=True)
    with _size_lock:
        _size_cache["at"] = 0.0
        _size_cache["bytes"] = 0


_evict_lock = threading.Lock()
_evict_at = [0.0]


def evict_previews(limit=CACHE_LIMIT_BYTES, min_age=CACHE_MIN_AGE, now=None):
    """回收最久没动过的预览，直到缓存体积回到上限内。

    只在「生成新预览」之后被节流调用，不会拖慢缓存命中路径。返回释放的字节数。
    """
    now = time.time() if now is None else now
    total = 0
    rows = []
    for root, _dirs, files in os.walk(PREVIEW_DIR):
        for fn in files:
            path = os.path.join(root, fn)
            try:
                st = os.stat(path)
            except OSError:
                continue
            total += st.st_size
            rows.append((st.st_mtime, st.st_size, path))
    if total <= limit:
        return 0
    rows.sort(key=lambda r: r[0])
    freed = 0
    for mtime, size, path in rows:
        if total - freed <= limit:
            break
        if now - mtime < min_age:
            continue
        try:
            os.remove(path)
            freed += size
        except OSError:
            pass
    return freed


def maybe_evict_previews(interval=300.0):
    """节流触发一次回收；扫描目录也要一百多毫秒，别在每次生成时都做。"""
    now = time.time()
    with _evict_lock:
        if now - _evict_at[0] < interval:
            return 0
        _evict_at[0] = now
    freed = evict_previews(now=now)
    if freed:
        with _size_lock:
            _size_cache["at"] = 0.0
            _size_cache["bytes"] = 0
    return freed
