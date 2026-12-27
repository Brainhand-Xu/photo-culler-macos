# -*- coding: utf-8 -*-
"""RAW / JPEG 元数据与内嵌预览提取。

绝大多数 RAW（NEF / CR2 / ARW / DNG / ORF / RW2 / PEF / SRW …）都是 TIFF 结构，
文件里已经躺着相机生成的整幅 JPEG 预览。直接按 IFD 定位把它抠出来，
比用 sips 重新解 bayer 快 50 倍（实测尼康 NEF：0.07s vs 3.6s）。

相机直出的 JPG 也一样：多数机型按 CIPA DC-007（MPF）在文件末尾附带
VGA / Full HD 两档「大缩略图」。做 260px 缩略图时只读这一小段即可，
不用把整张 12–15MB 的 JPG 从卡里读出来。
"""
import os
import struct
import subprocess

# 读元数据时的文件缓冲。Python 默认按 st_blksize 缓冲，而 exFAT 卡报 1MB ——
# 读 GPS 只要文件开头几十 KB，却会从卡里读满 1MB。实测尼康 JPG 的 EXIF/GPS
# 全在前 57KB 以内，64KB 一次读完；NEF 的 IFD 散在前 300KB，按需多读几次。
META_BUFFER = 64 * 1024


def _open_meta(path):
    return open(path, "rb", buffering=META_BUFFER)

# ---------------------------------------------------------------- 后缀分类

RAW_EXTS = {
    ".nef", ".nrw", ".cr2", ".cr3", ".crw", ".arw", ".srf", ".sr2", ".raf",
    ".orf", ".rw2", ".raw", ".rwl", ".dng", ".pef", ".ptx", ".srw", ".3fr",
    ".fff", ".iiq", ".mos", ".mrw", ".x3f", ".erf", ".kdc", ".dcr", ".mef",
    ".gpr", ".braw",
}
JPG_EXTS = {".jpg", ".jpeg", ".jpe", ".heic", ".heif", ".png", ".webp", ".avif"}
VIDEO_EXTS = {".mov", ".mp4", ".m4v", ".avi", ".mts", ".m2ts", ".mxf", ".braw"}
SIDECAR_EXTS = {".xmp", ".aae", ".dop", ".pp3", ".on1", ".acr", ".thm", ".wav"}


def categorize(ext):
    ext = ext.lower()
    if ext in RAW_EXTS and ext not in ("braw",):
        return "raw"
    if ext in JPG_EXTS:
        return "jpg"
    if ext in VIDEO_EXTS:
        return "video"
    if ext in SIDECAR_EXTS:
        return "sidecar"
    return "other"


# ---------------------------------------------------------------- TIFF 解析

_TYPE_SIZE = {1: 1, 2: 1, 3: 2, 4: 4, 5: 8, 6: 1, 7: 1, 8: 2, 9: 4, 10: 8, 11: 4, 12: 8, 13: 4}


class TiffReader:
    """够用就好的 TIFF/EXIF IFD 读取器，直接在文件句柄上按需 seek。"""

    def __init__(self, fh, base=0):
        self.f = fh
        self.base = base
        fh.seek(base)
        head = fh.read(8)
        if head[:2] == b"II":
            self.bo = "<"
        elif head[:2] == b"MM":
            self.bo = ">"
        else:
            raise ValueError("不是 TIFF 头")
        (magic,) = struct.unpack(self.bo + "H", head[2:4])
        if magic not in (42, 0x4F52, 0x5352, 85):  # 42 = TIFF, 其余是奥林巴斯/松下变体
            raise ValueError("TIFF magic 异常: %s" % magic)
        (self.ifd0,) = struct.unpack(self.bo + "I", head[4:8])

    def read_ifd(self, offset):
        """读一个 IFD，返回 ({tag: (type, count, value_or_offset_bytes)}, next_ifd)。"""
        self.f.seek(self.base + offset)
        raw = self.f.read(2)
        if len(raw) < 2:
            return {}, 0
        (n,) = struct.unpack(self.bo + "H", raw)
        if n == 0 or n > 512:
            return {}, 0
        buf = self.f.read(n * 12)
        nxt_raw = self.f.read(4)
        nxt = struct.unpack(self.bo + "I", nxt_raw)[0] if len(nxt_raw) == 4 else 0
        entries = {}
        for i in range(n):
            chunk = buf[i * 12: i * 12 + 12]
            if len(chunk) < 12:
                break
            tag, typ, cnt = struct.unpack(self.bo + "HHI", chunk[:8])
            entries[tag] = (typ, cnt, chunk[8:12])
        return entries, nxt

    def value(self, entry):
        """把一条 IFD entry 解成 python 值。"""
        typ, cnt, raw = entry
        size = _TYPE_SIZE.get(typ, 0)
        if size == 0 or cnt > 4096:
            return None
        total = size * cnt
        if total <= 4:
            data = raw[:total]
        else:
            (off,) = struct.unpack(self.bo + "I", raw)
            self.f.seek(self.base + off)
            data = self.f.read(total)
        if len(data) < total:
            return None
        if typ == 2:  # ASCII
            return data.split(b"\x00")[0].decode("utf-8", "replace").strip()
        if typ in (1, 6, 7):
            return data[0] if cnt == 1 else data
        fmt = {3: "H", 8: "h", 4: "I", 9: "i", 11: "f", 12: "d"}.get(typ)
        if fmt:
            vals = struct.unpack(self.bo + str(cnt) + fmt, data)
            return vals[0] if cnt == 1 else list(vals)
        if typ in (5, 10):  # RATIONAL / SRATIONAL
            f2 = "II" if typ == 5 else "ii"
            vals = []
            for i in range(cnt):
                num, den = struct.unpack(self.bo + f2, data[i * 8: i * 8 + 8])
                vals.append((num, den))
            return vals[0] if cnt == 1 else vals
        return None

    def uint_list(self, entry):
        """长度不定的 offset 数组（SubIFDs / StripOffsets 常见）。"""
        typ, cnt, raw = entry
        if typ not in (3, 4) or cnt == 0 or cnt > 64:
            return []
        fmt = "H" if typ == 3 else "I"
        size = 2 if typ == 3 else 4
        if size * cnt <= 4:
            return list(struct.unpack(self.bo + str(cnt) + fmt, raw[: size * cnt]))
        (off,) = struct.unpack(self.bo + "I", raw)
        self.f.seek(self.base + off)
        data = self.f.read(size * cnt)
        if len(data) < size * cnt:
            return []
        return list(struct.unpack(self.bo + str(cnt) + fmt, data))


def _tiff_base(fh):
    """定位文件里 TIFF 块的起始位置：裸 TIFF / JPEG-APP1 / CR3(ISO-BMFF)。"""
    fh.seek(0)
    head = fh.read(4)
    if head[:2] in (b"II", b"MM"):
        return 0
    if head[:2] == b"\xff\xd8":  # JPEG，找 APP1/Exif
        fh.seek(2)
        while True:
            marker = fh.read(2)
            if len(marker) < 2 or marker[0] != 0xFF:
                return None
            if marker[1] in (0xD8, 0xD9) or 0xD0 <= marker[1] <= 0xD7:
                continue
            ln_raw = fh.read(2)
            if len(ln_raw) < 2:
                return None
            (ln,) = struct.unpack(">H", ln_raw)
            pos = fh.tell()
            if marker[1] == 0xE1:
                if fh.read(6) == b"Exif\x00\x00":
                    return pos + 6
            if marker[1] == 0xDA:  # 进入压缩数据，没有 EXIF 了
                return None
            fh.seek(pos + ln - 2)
    if head == b"\x00\x00\x00\x18" or True:  # 可能是 ISO-BMFF (CR3/HEIF)
        fh.seek(0)
        blob = fh.read(1 << 19)
        idx = blob.find(b"CMT1")  # 佳能 CR3 把 IFD0 放在 CMT1 box 里
        if idx >= 0:
            return idx + 4
    return None


def _collect_ifds(tr):
    """把 IFD0 链 + SubIFDs + ExifIFD 全收上来。"""
    out = []
    seen = set()
    queue = [(tr.ifd0, 0)]
    while queue:
        off, depth = queue.pop(0)
        if off <= 0 or off in seen or depth > 4:
            continue
        seen.add(off)
        try:
            ifd, nxt = tr.read_ifd(off)
        except Exception:
            continue
        if not ifd:
            continue
        out.append(ifd)
        if nxt:
            queue.append((nxt, depth + 1))
        if 0x014A in ifd:  # SubIFDs
            for s in tr.uint_list(ifd[0x014A]):
                queue.append((s, depth + 1))
        if 0x8769 in ifd:  # ExifIFD
            v = tr.value(ifd[0x8769])
            if isinstance(v, int):
                queue.append((v, depth + 1))
    return out


# ---------------------------------------------------------------- 内嵌预览

def embedded_jpegs(path):
    """返回文件里所有内嵌 JPEG 的 (字节数, 偏移量)，从大到小。"""
    try:
        with _open_meta(path) as fh:
            base = _tiff_base(fh)
            if base is None:
                return []
            tr = TiffReader(fh, base)
            hits = []
            for ifd in _collect_ifds(tr):
                off = ifd.get(0x0201) or ifd.get(0x0111)  # JPEGInterchangeFormat / StripOffsets
                ln = ifd.get(0x0202) or ifd.get(0x0117)   # …Length / StripByteCounts
                comp = tr.value(ifd[0x0103]) if 0x0103 in ifd else None
                if off and ln:
                    if ifd.get(0x0111) is off and comp not in (6, 7, 34892, None):
                        continue  # 未压缩条带，不是 JPEG
                    o = tr.value(off)
                    n = tr.value(ln)
                    if isinstance(o, int) and isinstance(n, int) and n > 1024:
                        hits.append((n, base + o))
            hits.sort(reverse=True)
            return hits
    except Exception:
        return []


def read_embedded(path, want="largest", hits=None):
    """抠出内嵌 JPEG 的原始字节。want='largest' 取大预览，'smallest' 取小缩略图。"""
    hits = embedded_jpegs(path) if hits is None else sorted(hits, reverse=True)
    if not hits:
        return None
    n, off = hits[0] if want == "largest" else hits[-1]
    try:
        with _open_meta(path) as fh:
            fh.seek(off)
            data = fh.read(n)
        if data[:2] == b"\xff\xd8":
            return data
        # 有些机型 offset 有几字节偏差，就近找一下 SOI
        i = data.find(b"\xff\xd8\xff")
        if 0 <= i < 64:
            return data[i:]
    except Exception:
        pass
    return None


# JPEG 的帧头（SOF）标记：里面写着图像宽高。C4 / C8 / CC 不是帧头。
_SOF = {0xC0, 0xC1, 0xC2, 0xC3, 0xC5, 0xC6, 0xC7, 0xC9, 0xCA, 0xCB, 0xCD, 0xCE, 0xCF}


def _walk_jpeg(fh, start, end):
    """从 SOI 之后逐段走 JPEG 标记，逐个产出 (标记, 段起点, 段长度)，到 SOF 为止。

    只读每段开头 4 字节，EXIF 之类的大段直接跳过，不会把图像数据读出来。
    """
    pos = start + 2
    while pos + 4 <= end:
        fh.seek(pos)
        m = fh.read(4)
        if len(m) < 4 or m[0] != 0xFF:
            return
        code = m[1]
        if code == 0xFF:                       # 填充字节
            pos += 1
            continue
        if code == 0x01 or 0xD0 <= code <= 0xD7:
            pos += 2
            continue
        if code in (0xD8, 0xD9, 0xDA):         # 到了图像数据，后面没有标记段了
            return
        (ln,) = struct.unpack(">H", m[2:4])
        if ln < 2:
            return
        yield code, pos, ln
        if code in _SOF:
            return
        pos += 2 + ln


def _sof_size(fh, pos):
    """读 SOF 段里的宽高。"""
    fh.seek(pos + 4)
    b = fh.read(5)
    if len(b) < 5:
        return None
    h, w = struct.unpack(">HH", b[1:5])
    return (w, h) if w and h else None


def _jpeg_size_at(fh, off, n):
    """off 处那段内嵌 JPEG 的 (SOI 实际位置, 宽, 高)；只看标记头，不读图像数据。"""
    fh.seek(off)
    head = fh.read(64)
    i = head.find(b"\xff\xd8\xff")       # 有些机型 offset 有几字节偏差
    if i < 0 or i >= 60:
        return None
    start = off + i
    for code, pos, _ln in _walk_jpeg(fh, start, off + n):
        if code in _SOF:
            size = _sof_size(fh, pos)
            return (start,) + size if size else None
    return None


def jpeg_previews(path):
    """相机直出 JPG 里按 MPF（CIPA DC-007）附带的大缩略图。

    返回 {"size": (主图宽, 主图高), "previews": [(字节数, 偏移量), …]}，没有就返回 None。
    只收「大缩略图」这一类（VGA / Full HD / 4K…）：iPhone 等用 MPF 附带的 HDR 增益图、
    深度图、立体像对都不是给人看的缩略图，一概不用。主图宽高是像素方向（未按 EXIF 旋转）。
    """
    try:
        with _open_meta(path) as fh:
            if fh.read(2) != b"\xff\xd8":
                return None
            fsize = os.fstat(fh.fileno()).st_size
            primary = mpf = None
            for code, pos, ln in _walk_jpeg(fh, 0, fsize):
                if code in _SOF:
                    primary = _sof_size(fh, pos)
                elif code == 0xE2 and mpf is None and ln >= 14:
                    fh.seek(pos + 4)
                    if fh.read(4) == b"MPF\x00":
                        mpf = pos + 8          # MP 头（TIFF 结构）紧跟在 "MPF\0" 之后
            if not primary or mpf is None:
                return None
            tr = TiffReader(fh, mpf)
            ifd, _nxt = tr.read_ifd(tr.ifd0)
            raw = tr.value(ifd[0xB002]) if 0xB002 in ifd else None   # MP Entry
            if not isinstance(raw, bytes) or len(raw) % 16:
                return None
            out = []
            for k in range(1, len(raw) // 16):         # 第 0 条是主图自己
                attr, n, rel = struct.unpack(tr.bo + "III", raw[k * 16: k * 16 + 12])
                if (attr >> 24) & 0x7:                   # 数据格式不是 JPEG
                    continue
                if (attr & 0xFFFFFF) >> 16 != 0x01:      # 0x01xxxx = 大缩略图类
                    continue
                at = mpf + rel
                if n > 1024 and rel > 0 and at + n <= fsize:
                    out.append((n, at))
            if not out:
                return None
            out.sort()
            return {"size": primary, "previews": out}
    except Exception:
        return None


def _same_shape(size, ref):
    """宽高比一致、横竖一致。带黑边、被裁过或已经转过方向的预览都不算。"""
    w, h = size
    rw, rh = ref
    if (w >= h) != (rw >= rh):
        return False
    return abs(w / h - rw / rh) <= 0.03 * (rw / rh)


def pick_embedded(path, candidates, min_side, ref_size=None):
    """从内嵌 JPEG 里挑长边至少 min_side 的最小一张，返回它的字节；都不够大返回 None。

    candidates 是 [(字节数, 偏移量)]。先只读标记头比尺寸，选中的那张才整段读出来。
    ref_size 是主图像素尺寸，用来排除形状不对的预览；不给就以最大的那张为准。
    """
    if not candidates or not min_side:
        return None
    ordered = sorted(candidates)
    try:
        with _open_meta(path) as fh:
            if ref_size is None:
                n, off = ordered[-1]
                hit = _jpeg_size_at(fh, off, n)
                if not hit:
                    return None
                ref_size = hit[1:]
            # 从小到大逐张看，够用就停：多探一张就要多从卡里读一次。
            for n, off in ordered:
                hit = _jpeg_size_at(fh, off, n)
                if not hit:
                    continue
                start, w, h = hit
                if max(w, h) < min_side or not _same_shape((w, h), ref_size):
                    continue
                fh.seek(start)
                data = fh.read(n - (start - off))
                if data[:2] == b"\xff\xd8":
                    return data
    except Exception:
        pass
    return None


def sips_preview(path, out_path, max_side=1600):
    """兜底：交给 macOS ImageIO 解 RAW。慢，但机型覆盖最全。"""
    try:
        r = subprocess.run(
            ["sips", "-Z", str(max_side), "-s", "format", "jpeg", path, "--out", out_path],
            capture_output=True, timeout=60,
        )
        return r.returncode == 0 and os.path.exists(out_path) and os.path.getsize(out_path) > 0
    except Exception:
        return False


def qlmanage_preview(path, out_dir, max_side=1600):
    """再兜底：QuickLook 缩略图（视频也能出海报帧）。"""
    try:
        r = subprocess.run(
            ["qlmanage", "-t", "-s", str(max_side), "-o", out_dir, path],
            capture_output=True, timeout=60,
        )
        if r.returncode != 0:
            return None
        cand = os.path.join(out_dir, os.path.basename(path) + ".png")
        return cand if os.path.exists(cand) else None
    except Exception:
        return None


# ---------------------------------------------------------------- EXIF

_EXIF_TAGS = {
    0x010F: "make", 0x0110: "model", 0x0112: "orientation", 0x0132: "datetime",
    0x829A: "exposure_time", 0x829D: "fnumber", 0x8827: "iso", 0x9003: "datetime_original",
    0x920A: "focal_length", 0xA434: "lens", 0x0095: "lens", 0x9204: "exposure_bias",
    0xA002: "width", 0xA003: "height", 0x0100: "width", 0x0101: "height",
    0x8822: "exposure_program", 0x9207: "metering", 0xA405: "focal_35",
    0x8830: "iso_sensitivity_type", 0x8832: "recommended_iso",
}


def _rat(v):
    if isinstance(v, tuple) and len(v) == 2 and v[1]:
        return v[0] / v[1]
    if isinstance(v, (int, float)):
        return float(v)
    return None


def _gps_rational(tr, entry):
    """GPS 的度分秒是三个 RATIONAL，合成十进制度。"""
    v = tr.value(entry)
    if v is None:
        return None
    if isinstance(v, tuple):
        v = [v]
    if not isinstance(v, list):
        return None
    total = 0.0
    for i, pair in enumerate(v[:3]):
        if not (isinstance(pair, tuple) and len(pair) == 2 and pair[1]):
            return None
        total += (pair[0] / pair[1]) / (60 ** i)
    return total


def read_gps(path):
    """只读 GPS IFD，不解整张图。返回 (纬度, 经度, 海拔) 或 None。

    相机本身多半没有 GPS，这些坐标是手机通过 SnapBridge 之类同步进来的，
    所以同一批里有的有、有的没有，属正常。
    """
    try:
        with _open_meta(path) as fh:
            base = _tiff_base(fh)
            if base is None:
                return None
            tr = TiffReader(fh, base)
            for ifd in _collect_ifds(tr):
                if 0x8825 not in ifd:
                    continue
                off = tr.value(ifd[0x8825])
                if not isinstance(off, int):
                    continue
                g, _nxt = tr.read_ifd(off)
                lat = _gps_rational(tr, g[2]) if 2 in g else None
                lon = _gps_rational(tr, g[4]) if 4 in g else None
                if lat is None or lon is None:
                    return None

                def ref(tag, default):
                    v = tr.value(g[tag]) if tag in g else None
                    if isinstance(v, bytes):
                        v = v.decode("ascii", "ignore")
                    return (str(v) or default)[:1].upper()

                if ref(1, "N") == "S":
                    lat = -lat
                if ref(3, "E") == "W":
                    lon = -lon
                if not (-90 <= lat <= 90 and -180 <= lon <= 180):
                    return None
                if abs(lat) < 1e-7 and abs(lon) < 1e-7:
                    return None          # 0,0 是没定到位时的占位，不是真坐标
                alt = None
                if 6 in g:
                    a = _gps_rational(tr, g[6])
                    if a is not None:
                        alt = round(-a if (tr.value(g[5]) if 5 in g else 0) == 1 else a, 1)
                return (round(lat, 6), round(lon, 6), alt)
    except Exception:
        return None
    return None


def read_exif(path):
    """读常用拍摄参数；JPEG 和 TIFF 系 RAW 通吃。"""
    info = {}
    try:
        with _open_meta(path) as fh:
            base = _tiff_base(fh)
            if base is None:
                return info
            tr = TiffReader(fh, base)
            for ifd in _collect_ifds(tr):
                for tag, name in _EXIF_TAGS.items():
                    if tag in ifd and name not in info:
                        v = tr.value(ifd[tag])
                        if v is not None and v != "":
                            info[name] = v
    except Exception:
        return info

    out = {}
    if info.get("make") or info.get("model"):
        make = str(info.get("make", "")).strip()
        model = str(info.get("model", "")).strip()
        if model.lower().startswith(make.lower()[:4].lower()) and make:
            out["camera"] = model
        else:
            out["camera"] = (make + " " + model).strip()
    if info.get("lens"):
        lens = info["lens"]
        out["lens"] = lens if isinstance(lens, str) else str(lens)
    et = _rat(info.get("exposure_time"))
    if et:
        out["shutter"] = ("1/%d" % round(1 / et)) if et < 1 else ("%gs" % round(et, 1))
    fn = _rat(info.get("fnumber"))
    if fn:
        out["aperture"] = "f/%g" % round(fn, 1)
    iso = info.get("iso") or info.get("recommended_iso")
    if isinstance(iso, list):
        iso = iso[0]
    if iso:
        out["iso"] = "ISO %s" % iso
    fl = _rat(info.get("focal_length"))
    if fl:
        out["focal"] = "%gmm" % round(fl, 1)
    eb = _rat(info.get("exposure_bias"))
    if eb is not None and abs(eb) > 0.01:
        out["ev"] = "%+.1f EV" % eb
    dt = info.get("datetime_original") or info.get("datetime")
    if isinstance(dt, str) and len(dt) >= 19:
        out["shot_at"] = dt.replace(":", "-", 2)
    o = info.get("orientation")
    out["orientation"] = o if isinstance(o, int) and 1 <= o <= 8 else 1
    w, h = info.get("width"), info.get("height")
    if isinstance(w, int) and isinstance(h, int) and w > 0 and h > 0:
        out["dimensions"] = "%d × %d" % (w, h)
        out["px_w"], out["px_h"] = w, h
    return out
