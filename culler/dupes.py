# -*- coding: utf-8 -*-
"""已归档提醒：这一组是不是已经躺在某个候选文件夹里了。

筛查是一张张翻的，不能每翻一张就去磁盘里找一遍。所以先把候选文件夹整个
扫成一张「主名 → 文件」的索引，之后每一组只是几次查表。文件夹本身很少
变，索引带一个很短的 TTL；真正会改动它的操作（保存、撤销、换文件夹）
再显式作废一次。

先按主名查表，只对命中的文件读取并缓存 EXIF 拍摄时间和相机型号。两边
都读得到且身份不同时，是相机编号重用，不提示已归档。身份相同或读不到
时沿用文件名和大小的判断。真要一个字节一个字节地核对，保存前那道冲突
检查（actions.same_file_contents）会做。
"""
import os
import threading
import time

from . import rawtools as R

SKIP_DIRS = {".Trashes", ".Spotlight-V100", ".fseventsd", ".TemporaryItems",
             "__pycache__", ".git"}
MAX_DEPTH = 8           # 归档夹再怎么分年份分事件也不会比这更深
MAX_FILES = 400000      # 兜底：万一选中一个巨大的根目录，别把内存吃光
TTL = 15.0              # 秒。会改动文件夹的操作都会显式作废，这只是保险

# 这一组「已经在文件夹里」的三种程度，越靠前越确定
SAME = "same"     # 同名同大小 —— 就是这一张
CLASH = "clash"   # 同名但大小不同 —— 那边是另一个文件，保存会改名
KIN = "kin"       # 同主名不同后缀 —— 这一张的另一个格式已经归档了
RANK = {SAME: 3, CLASH: 2, KIN: 1}

KINDS = ("jpg", "raw", "video")


class Index(object):
    """候选文件夹的一张快照。构建完就只读，可以跨线程共享。"""

    __slots__ = ("folders", "by_stem", "files", "truncated", "at")

    def __init__(self):
        self.folders = []      # [{slot, name, path, files, missing}]
        self.by_stem = {}      # 小写主名 -> [row]
        self.files = 0
        self.truncated = False
        self.at = time.time()

    @property
    def usable(self):
        return bool(self.folders)


def _walk(root, budget):
    """扫一个文件夹，返回 [(name, path, size)]。budget 是还能收多少个文件。"""
    out = []
    stack = [(root, 0)]
    while stack:
        directory, depth = stack.pop()
        try:
            entries = list(os.scandir(directory))
        except OSError:
            continue
        for e in entries:
            if len(out) >= budget:
                return out, True
            name = e.name
            if name.startswith(".") or name.startswith("._"):
                continue
            try:
                if e.is_symlink():
                    continue
                if e.is_dir(follow_symlinks=False):
                    if depth < MAX_DEPTH and name not in SKIP_DIRS:
                        stack.append((e.path, depth + 1))
                    continue
                size = e.stat(follow_symlinks=False).st_size
            except OSError:
                continue
            out.append((name, e.path, size))
    return out, False


def _effective_folders(folders):
    """先合并目录覆盖范围，避免小目录和其归档根重复扫盘、重复命中。"""
    by_realpath = {}
    for order, slot in enumerate(folders or []):
        if not isinstance(slot, dict):
            continue
        raw_path = slot.get("path")
        if not isinstance(raw_path, str) or not raw_path.strip() or "\x00" in raw_path:
            continue
        path = os.path.abspath(os.path.expanduser(raw_path))
        real = os.path.realpath(path)
        entry = {"slot": slot.get("slot"),
                 "name": slot.get("name") or os.path.basename(path.rstrip(os.sep)) or path,
                 "path": path, "archive_root": bool(slot.get("archive_root")),
                 "_real": real, "_order": order, "missing": not os.path.isdir(path)}
        previous = by_realpath.get(real)
        # 同一个目录既是归类槽又是归档根时，根的相对路径标签更有用。
        if previous is None or (entry["archive_root"] and not previous["archive_root"]):
            by_realpath[real] = entry

    entries = list(by_realpath.values())
    out = []
    for entry in entries:
        if not entry["missing"]:
            covered = False
            for parent in entries:
                if parent is entry or parent["missing"]:
                    continue
                try:
                    if os.path.commonpath((entry["_real"], parent["_real"])) == parent["_real"]:
                        covered = True
                        break
                except ValueError:
                    continue
            if covered:
                continue
        # 缺失目录仍须报告，不能因为它恰好位于一个有效根下就静默忽略。
        out.append(entry)
    return sorted(out, key=lambda entry: entry["_order"])


def build(folders):
    """folders 是 public_destinations() 那样的槽位列表（可含 None）。"""
    index = Index()
    budget = MAX_FILES
    for slot in _effective_folders(folders):
        path, label = slot["path"], slot["name"]
        entry = {"slot": slot.get("slot"), "name": label, "path": path,
                 "files": 0, "missing": slot["missing"]}
        index.folders.append(entry)
        if entry["missing"]:
            continue
        rows, cut = _walk(path, budget)
        index.truncated = index.truncated or cut
        budget -= len(rows)
        entry["files"] = len(rows)
        index.files += len(rows)
        for name, full, size in rows:
            stem, ext = os.path.splitext(name)
            ext = ext.lower()
            kind = R.categorize(ext)
            # 只认照片本身。归档夹里的 .xmp 之类跟着搬过去的附属文件不算数 ——
            # 拿它去报「这一张已经归档了」是误导，照片可能根本没搬
            if kind in ("other", "sidecar"):
                continue
            folder_label = label
            if slot["archive_root"]:
                relative = os.path.relpath(os.path.dirname(full), path)
                if relative != os.curdir:
                    folder_label += " / " + relative.replace(os.sep, " / ")
            index.by_stem.setdefault(stem.lower(), []).append({
                "name": name, "path": full, "size": size,
                "ext": ext, "kind": kind,
                "folder": folder_label, "slot": entry["slot"], "root": path,
            })
        if budget <= 0:
            break
    return index


# ---------------------------------------------------------------- 缓存

_lock = threading.Lock()
_cache = {"key": None, "at": 0.0, "index": None}
_exif_lock = threading.Lock()
_exif_cache = {}


def file_identity(path):
    """按路径、大小、修改时间缓存拍摄身份；读不到时间时返回 None。"""
    try:
        path = os.path.abspath(os.fspath(path))
        st = os.stat(path)
        key = (path, st.st_size, st.st_mtime_ns)
    except (OSError, TypeError, ValueError):
        return None
    with _exif_lock:
        if key not in _exif_cache:
            try:
                exif = R.read_exif(path)
                identity = ((exif.get("shot_at"), exif.get("camera"))
                            if exif.get("shot_at") else None)
            except Exception:
                identity = None
            _exif_cache[key] = identity
        return _exif_cache[key]


def group_identity(item):
    """按 JPG、RAW、视频的顺序，取同组第一个读得到时间的拍摄身份。"""
    for kind in KINDS:
        for file in item.get(kind) or []:
            identity = file_identity(file.get("path"))
            if identity is not None:
                return identity
    return None


def reused_number(identity, archive_path):
    """只有两边时间均可读且拍摄身份不同，才确定是编号重用。"""
    if identity is None:
        return False
    archived = file_identity(archive_path)
    return archived is not None and identity != archived


def _key(folders):
    return tuple((s["path"], s["name"], s["slot"], s["archive_root"], s["missing"])
                 for s in _effective_folders(folders))


def index_for(folders, force=False):
    key = _key(folders)
    now = time.time()
    with _lock:
        hit = _cache["index"]
        if (not force and hit is not None and _cache["key"] == key
                and now - _cache["at"] < TTL):
            return hit
    built = build(folders)          # 扫盘放在锁外，别把其它请求堵住
    with _lock:
        _cache["key"], _cache["at"], _cache["index"] = key, time.time(), built
    return built


def invalidate():
    """保存、撤销、改候选文件夹之后调一次 —— 下次问的时候重扫。"""
    with _lock:
        _cache["key"], _cache["at"], _cache["index"] = None, 0.0, None


# ---------------------------------------------------------------- 比对

def match(item, index):
    """这一组在候选文件夹里的踪迹；一点都没有就返回 None。"""
    mine = [f for k in KINDS for f in (item.get(k) or [])]
    if not mine:
        return None
    rows = index.by_stem.get((item.get("stem") or "").lower())
    if not rows:
        return None

    here = {f["path"] for f in mine}
    real_here = {os.path.realpath(path) for path in here}
    by_name = {}
    for f in mine:
        by_name.setdefault(f["name"].lower(), f)

    identity = group_identity(item)
    hits, filed, clash, kin = [], {}, {}, {}
    for row in rows:
        if row["path"] in here or os.path.realpath(row["path"]) in real_here:
            continue            # 候选文件夹就在卡里：别把文件跟它自己比
        if reused_number(identity, row["path"]):
            continue
        mate = by_name.get(row["name"].lower())
        if mate is None:
            verdict, kind = KIN, row["kind"]
            kin[row["ext"]] = row["folder"]
        elif mate["size"] == row["size"]:
            verdict, kind = SAME, mate["kind"]
            filed[kind] = row["folder"]
        else:
            verdict, kind = CLASH, mate["kind"]
            clash[kind] = row["folder"]
        hits.append({"folder": row["folder"], "slot": row["slot"],
                     "name": row["name"], "path": row["path"],
                     "kind": kind, "ext": row["ext"],
                     "size": row["size"], "match": verdict})
    if not hits:
        return None

    # 先按确定程度，再按槽位顺序 —— 界面上读出来跟侧栏里的槽位排得一样
    hits.sort(key=lambda h: (-RANK[h["match"]], h["slot"] or 99, h["name"]))
    state = hits[0]["match"]
    live = [k for k in KINDS if item.get(k)]
    folders = []
    for h in hits:
        if h["folder"] not in folders:
            folders.append(h["folder"])
    return {
        "state": state,
        "hits": hits,
        "folders": folders,
        "filed": [k for k in live if k in filed],
        "clash": [k for k in live if k in clash],
        "kin": sorted(kin),
        # 卡上还在的每一类都能在文件夹里找到自己 —— 整组都归档过了
        "all_filed": bool(live) and all(k in filed for k in live),
    }


def scan_items(items, folders, force=False, alive=lambda it: True):
    """整批比一遍。返回 (index, {item_id: 结论})。"""
    index = index_for(folders, force=force)
    hits = {}
    if not index.usable or not index.by_stem:
        return index, hits
    for it in items:
        if not alive(it):
            continue
        got = match(it, index)
        if got:
            hits[it["id"]] = got
    return index, hits
