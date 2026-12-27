# -*- coding: utf-8 -*-
"""扫描目录，把同名的 JPG / RAW / 视频 / 附属文件归成一组。"""
import hashlib
import os
import time
import stat

from . import rawtools as R

SKIP_DIRS = {".Trashes", ".Spotlight-V100", ".fseventsd", ".TemporaryItems",
             "MISC", ".DS_Store", "__pycache__", ".git"}


def _fid(directory, stem):
    return hashlib.sha1(("%s|%s" % (directory, stem)).encode("utf-8")).hexdigest()[:16]


def fingerprint(st):
    return [st.st_dev, st.st_ino, st.st_size, st.st_mtime_ns, st.st_ctime_ns]


def current_identity(path):
    st = os.lstat(path)
    if not stat.S_ISREG(st.st_mode):
        raise OSError("不是普通文件，已跳过")
    return fingerprint(st)


def verify_file(file):
    if "identity" in file and current_identity(file["path"]) != file["identity"]:
        raise OSError("来源文件已变化，请重新扫描：" + file["name"])


def snapshot(item):
    return {f["name"]: f.get("identity") for k in ("jpg", "raw", "video", "sidecar")
            for f in item.get(k, [])}


def _finfo(entry):
    try:
        st = entry.stat(follow_symlinks=False)
        if not stat.S_ISREG(st.st_mode):
            return None
    except OSError:
        return None
    ext = os.path.splitext(entry.name)[1].lower()
    return {
        "name": entry.name,
        "path": entry.path,
        "ext": ext,
        "kind": R.categorize(ext),
        "size": st.st_size,
        "mtime": st.st_mtime, "identity": fingerprint(st),
    }


def scan(root, recursive=True):
    """返回 (items, stats)。items 已按文件名排序。"""
    root = os.path.abspath(os.path.expanduser(root))
    groups = {}
    stats = {"files": 0, "bytes": 0, "dirs": 0, "skipped": 0}

    def walk(d):
        stats["dirs"] += 1
        try:
            entries = list(os.scandir(d))
        except OSError:
            return
        for e in entries:
            name = e.name
            if name.startswith("._"):  # AppleDouble 资源分叉
                continue
            try:
                is_dir = e.is_dir(follow_symlinks=False)
            except OSError:
                continue
            if is_dir:
                if recursive and name not in SKIP_DIRS and not name.startswith("."):
                    walk(e.path)
                continue
            if name.startswith("."):
                continue
            info = _finfo(e)
            if info is None:
                continue
            if info["kind"] == "other":
                stats["skipped"] += 1
                continue
            stats["files"] += 1
            stats["bytes"] += info["size"]
            stem = os.path.splitext(name)[0]
            gid = _fid(d, stem)
            g = groups.get(gid)
            if g is None:
                g = groups[gid] = {
                    "id": gid, "stem": stem, "dir": d,
                    "rel": os.path.relpath(d, root) if d != root else "",
                    "files": [],   # 这一组曾经出现过的全部文件，只增不减
                    "jpg": [], "raw": [], "video": [], "sidecar": [],
                }
            g["files"].append(info)

    walk(root)

    items = []
    for g in groups.values():
        g["files"].sort(key=lambda x: x["name"])
        g["log"] = []
        refresh_item(g, trust=True)   # 刚 scandir 出来的，不用再挨个 stat
        if not (g["jpg"] or g["raw"] or g["video"]):
            continue  # 只有 xmp 之类的孤儿，不单独成条
        items.append(g)

    for g in items:
        g["day"] = item_day(g)
        g["gps"] = item_gps(g)
    items.sort(key=lambda g: (g["rel"], g["stem"]))
    stats["items"] = len(items)
    return items, stats


def item_size(item):
    return sum(f["size"] for k in ("jpg", "raw", "video", "sidecar") for f in item[k])


def _derive(item, trust=False):
    """从全量清单里挑出此刻真实存在于磁盘上的文件。

    只做减法会导致撤销之后认不回来（文件回到原位了，条目却已被永久剔除），
    所以每次都从不变的 files 清单重算。

    trust=True 用在刚扫完的时候：那批文件是 scandir 现列出来的，本来就都在，
    再 stat 一遍纯属浪费 —— 一张卡两千多个文件，走 USB 读卡器时这一遍很肉疼。
    """
    for k in ("jpg", "raw", "video", "sidecar"):
        item[k] = []
    for f in item["files"]:
        if trust or os.path.exists(f["path"]):
            item[f["kind"]].append(f)
    return item


def refresh_item(item, trust=False):
    """按磁盘现状更新一组文件的存在情况和状态。"""
    _derive(item, trust)
    main = item["jpg"] + item["raw"] + item["video"]
    item["status"] = "gone" if not main else "live"
    item.setdefault("trash", [])
    # 标记过待删、但文件已经不在了的类别，标记也一并去掉
    item["trash"] = [k for k in item["trash"] if k == "sidecar" or item.get(k)]
    return item


def item_day(item):
    """拍摄日。用文件 mtime —— 相机写卡时它就等于拍摄时间，
    实测和 EXIF DateTimeOriginal 完全吻合，省掉逐张解 EXIF 的开销。"""
    main = item["jpg"] or item["raw"] or item["video"]
    if not main:
        return ""
    return time.strftime("%Y-%m-%d", time.localtime(main[0]["mtime"]))


def item_gps(item):
    """这一组的坐标。只读 GPS IFD，实测 0.2ms 一张，扫描时顺手做掉就行。
    相机自身多半没 GPS，坐标是手机同步进来的，所以有的有有的没有。"""
    for k in ("jpg", "raw", "video"):
        for f in item[k]:
            g = R.read_gps(f["path"])
            if g:
                return {"lat": g[0], "lon": g[1], "alt": g[2]}
    return None


def preview_source(item):
    """挑一个最适合出预览的文件：优先 JPG，其次 RAW，再次视频。"""
    for k in ("jpg", "raw", "video"):
        if item[k]:
            return item[k][0]["path"]
    return None
