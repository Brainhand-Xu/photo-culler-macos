#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""照片筛查器 · 本地服务

只监听 127.0.0.1，并用一次性 token 挡住其它本机进程和网页的越权访问
（这个接口能删文件，值得多这一道锁）。
"""
import copy
import hashlib
import json
import mimetypes
import os
import re
import secrets
import shutil
import subprocess
import sys
import threading
import time
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

BASE_DIR = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, BASE_DIR)

from culler import config as C          # noqa: E402
from culler import dupes as DUPES        # noqa: E402
from culler import archived as ARCHIVED  # noqa: E402
from culler import history as HIST       # noqa: E402
from culler import places as PLACES      # noqa: E402
from culler import inspect as INSPECT    # noqa: E402
from culler import rawtools as R        # noqa: E402
from culler import scanner as S         # noqa: E402
from culler.actions import ActionError, ActionRunner, same_file_contents  # noqa: E402
from culler.preview import PreviewEngine, PREVIEW_VERSION, cache_size_bytes, clear_cache  # noqa: E402
from culler.project import Project, photo_item_state  # noqa: E402

TOKEN = secrets.token_urlsafe(18)

engine = PreviewEngine(workers=4)
runner = ActionRunner()


def _local_http_endpoint(value):
    """严格识别本机 HTTP 地址，避免 localhost.evil 之类的前缀混淆。"""
    try:
        parsed = urllib.parse.urlsplit(value if "://" in value else "//" + value)
        return parsed.hostname in ("127.0.0.1", "localhost", "::1") and \
            (not parsed.scheme or parsed.scheme == "http")
    except (TypeError, ValueError):
        return False


def _expected_file_count_matches(value, actual):
    """确认删除数量必须是整数或纯十进制整数字符串，拒绝 bool/浮点/容器。"""
    if isinstance(value, bool):
        return False
    if isinstance(value, int):
        return value == actual
    if isinstance(value, str) and value.strip().isdigit():
        return int(value.strip()) == actual
    return False


PHOTO_ASSET_MARKER = ".photoculler-asset-id"
PHOTO_META_MARKER = ".photoculler-meta.json"
PHOTOS_CACHE_DIR = os.path.expanduser("~/Library/Caches/PhotoCullerPublic/Photos")


def _photo_asset_identity(path, root):
    """把 Photos 工作副本还原成稳定的 PHAsset 身份，不相信目录外的标记。"""
    try:
        root = os.path.realpath(root)
        parent = os.path.realpath(os.path.dirname(path))
        if os.path.commonpath((root, parent)) != root or os.path.dirname(parent) != root:
            return None
    except (TypeError, ValueError):
        return None
    key = os.path.basename(parent)
    if not re.fullmatch(r"[0-9a-f]{16}", key):
        return None
    asset_id = ""
    try:
        with open(os.path.join(parent, PHOTO_ASSET_MARKER), "r", encoding="utf-8") as f:
            asset_id = f.read(1024).strip()
    except (OSError, UnicodeError):
        pass
    return {"key": key, "id": asset_id}


def _photo_item_identity(item, root):
    identities = []
    for file_info in item.get("files") or []:
        path = file_info.get("path") or ""
        if path and os.path.isfile(path):
            identity = _photo_asset_identity(path, root)
            if identity:
                identities.append(identity)
    keys = {identity["key"] for identity in identities}
    direct_ids = {identity["id"] for identity in identities if identity["id"]}
    if len(keys) == 1 and len(direct_ids) <= 1:
        return {"key": next(iter(keys)), "id": next(iter(direct_ids), "")}
    return None


def _photo_assets_for_trash(plan):
    """列出待删工作文件对应的 Photos 资产，并拒绝只删同一资产的一部分。"""
    root = session.root or ""
    selected, available, identities = {}, {}, {}
    unlinked_groups = 0
    for group in plan:
        linked = False
        for file in group.get("files") or []:
            identity = _photo_asset_identity(file.get("path", ""), root)
            if not identity:
                continue
            linked = True
            key = identity["key"]
            identities[key] = identity
            selected.setdefault(key, set()).add(os.path.realpath(file["path"]))
        if not linked:
            unlinked_groups += 1

    # Photos 中一个 PHAsset 可能同时包含 JPG/RAW 或 Live Photo 影片；系统只允许
    # 按整个资产删除。工作副本还有未选中的资源时不能静默扩大删除范围。
    with session.lock:
        for item in session.items:
            for kind in ("jpg", "raw", "video", "sidecar"):
                for file in item.get(kind) or []:
                    identity = _photo_asset_identity(file.get("path", ""), root)
                    if identity:
                        key = identity["key"]
                        identities[key] = identity
                        available.setdefault(key, set()).add(os.path.realpath(file["path"]))
    partial = [key for key, paths in selected.items()
               if available.get(key, set()).difference(paths)]
    assets = [identities[key] for key in sorted(selected)]
    return {"assets": assets, "partial_assets": len(partial),
            "unlinked_groups": unlinked_groups}


def _photo_assets_for_items(item_ids):
    """把当前 Photos 工作项安全映射回完整 PHAsset，供相册归类使用。"""
    root = session.root or ""
    assets = {}
    unlinked = []
    with session.lock:
        items = {item_id: session.index.get(item_id) for item_id in item_ids}
    for item_id, item in items.items():
        identity = _photo_item_identity(item, root) if item else None
        if identity:
            assets[identity["key"]] = identity
        else:
            unlinked.append(item_id)
    return {"assets": [assets[key] for key in sorted(assets)],
            "unlinked_items": unlinked, "requested_items": len(item_ids)}


def photos_cache_size_bytes():
    return _directory_size_bytes(PHOTOS_CACHE_DIR)


def _directory_size_bytes(path):
    size = 0
    for directory, _, names in os.walk(path):
        for name in names:
            file_path = os.path.join(directory, name)
            try:
                if not os.path.islink(file_path):
                    size += os.stat(file_path, follow_symlinks=False).st_size
            except OSError:
                continue
    return size


def _clear_inactive_photo_cache(active_root):
    cache = os.path.realpath(PHOTOS_CACHE_DIR)
    if not os.path.isdir(cache):
        return 0
    # 同时保护实际目录和访问路径，例如当前工作区经由相册内的软链接打开。
    protected = set()
    if active_root:
        active = os.path.abspath(active_root)
        protected.update((active, os.path.realpath(active)))
        cache_alias = os.path.abspath(PHOTOS_CACHE_DIR)
        if os.path.commonpath((cache_alias, active)) == cache_alias:
            protected.add(os.path.normpath(os.path.join(cache, os.path.relpath(active, cache_alias))))

    def directory_id(path):
        try:
            info = os.stat(path)
        except OSError:
            return None
        return info.st_dev, info.st_ino

    # realpath 可能保留用户输入的大小写。通过 inode 识别大小写不敏感卷上的同一目录。
    active_ids = {directory_id(root) for root in protected} - {None}
    ancestor_ids = set()
    for root in protected:
        while root != os.path.dirname(root):
            ident = directory_id(root)
            if ident is not None:
                ancestor_ids.add(ident)
            root = os.path.dirname(root)

    def clear_siblings(directory, albums):
        if (directory_id(directory) in active_ids
                or any(os.path.commonpath((directory, root)) == root for root in protected)):
            return 0
        freed = 0
        with os.scandir(directory) as entries:
            candidates = [entry.path for entry in entries if entry.is_dir(follow_symlinks=False)]
        for path in candidates:
            real = os.path.realpath(path)
            if real != path or os.path.commonpath((cache, real)) != cache:
                continue
            if (directory_id(real) in ancestor_ids
                    or any(os.path.commonpath((real, root)) == real for root in protected)):
                if albums:
                    freed += clear_siblings(real, albums=False)
                continue
            size = _directory_size_bytes(real)
            shutil.rmtree(real)
            freed += size
        return freed

    return clear_siblings(cache, albums=True)


def _sort_photo_items_newest(items):
    """Photos 工作区不按散列目录名展示，固定让最新拍摄项目在最前。"""
    def shot_time(item):
        shot_at = (item.get("photo_meta") or {}).get("shot_at")
        if shot_at is not None and shot_at > 0:
            return shot_at
        return (item.get("jpg") or item.get("raw") or item.get("video") or
                [{}])[0].get("mtime", 0)

    items.sort(key=shot_time, reverse=True)


def _read_photo_meta(directory):
    path = os.path.join(directory, PHOTO_META_MARKER)
    try:
        if os.path.islink(path) or not os.path.isfile(path):
            return None
        with open(path, encoding="utf-8") as f:
            raw = json.load(f)
    except (OSError, ValueError, RecursionError):
        return None
    if not isinstance(raw, dict):
        return None
    out = {k: raw[k] for k in ("is_live", "is_favorite", "is_screenshot", "is_burst",
                              "is_hdr", "in_cloud") if isinstance(raw.get(k), bool)}
    if isinstance(raw.get("albums"), list):
        out["albums"] = [name for name in raw["albums"] if isinstance(name, str)][:64]
    shot_at = raw.get("shot_at")
    if type(shot_at) in (float, int) and 0 < shot_at < float("inf"):
        out["shot_at"] = shot_at
    if isinstance(raw.get("camera"), str):
        out["camera"] = raw["camera"][:64]
    if isinstance(raw.get("burst_id"), str) and raw["burst_id"].strip():
        out["burst_id"] = raw["burst_id"].strip()[:128]
    return out


def _photos_only_items(items, stats):
    """旧 Photos 工作区可能含普通视频或 Live Photo 的配对影片。

    新导入已经从 Photos.framework 源头排除它们；这里再过滤旧缓存，确保升级后
    不会继续显示、归类或删除影片。只忽略工作副本，不触碰系统图库原件。
    """
    kept = []
    metadata = {}
    for item in items:
        item["files"] = [f for f in item.get("files", []) if f.get("kind") != "video"]
        S.refresh_item(item, trust=True)
        if item.get("jpg") or item.get("raw"):
            directory = item.get("dir") or os.path.dirname((item["jpg"] or item["raw"])[0]["path"])
            if directory not in metadata:
                metadata[directory] = _read_photo_meta(directory)
            item["photo_meta"] = metadata[directory]
            kept.append(item)
    files = [f for item in kept for f in item.get("files", [])]
    clean_stats = dict(stats)
    clean_stats["files"] = len(files)
    clean_stats["bytes"] = sum(int(f.get("size") or 0) for f in files)
    clean_stats["items"] = len(kept)
    return kept, clean_stats


def _item_decided(item):
    """当前仍在来源里的 JPG/RAW 都有去向时，这一组才算筛完。"""
    if item.get("status") == "gone":
        return True
    if item.get("kept"):
        return True
    if not item.get("trash") and (item.get("photo_albums") or item.get("synced_albums")):
        return True
    decided = {"jpg" if k == "video" else k for k in item.get("trash") or []}
    assign = item.get("assign") if isinstance(item.get("assign"), dict) else {}
    for move in assign.get("moves") or []:
        if isinstance(move, list) and move:
            decided.add("jpg" if move[0] == "video" else move[0])
    required = []
    if item.get("jpg") or item.get("video"):
        required.append("jpg")
    if item.get("raw"):
        required.append("raw")
    return bool(required) and all(kind in decided for kind in required)


def _rebuild_trend(root, on_card_now):
    """拿卡账本的逐日流水，倒推出一条累计完成曲线。

    分母统一用「今天算出来的总数」：历史上每一天的总数已经无从考证，
    而用户想看的本来就是「这张卡我啃到哪儿了」，用当前总数当标尺最贴近这个问题，
    曲线也才是单调往上的。每天记在当天 23:59。
    """
    daily = HIST.card_daily(root)
    if not daily:
        return []
    gone = sum(f + p + k for _d, f, p, k in daily)
    total = gone + on_card_now
    if total <= 0:
        return []
    out, acc = [], 0
    for day, filed, purged, kept in daily:
        acc += filed + purged + kept
        try:
            ts = time.mktime(time.strptime(day + " 23:59", "%Y-%m-%d %H:%M"))
        except ValueError:
            continue
        # 今天的点记在「现在」，不能记在今晚 23:59 —— 否则之后每次操作打的点
        # 时间都比它早，曲线会往回画，冲出图表左边。
        out.append([round(min(ts, time.time())), acc, total])
    return out[-300:]


def trash_revision(plan):
    # Bind the confirmation to this exact set, not just the visible count.
    entries = sorted((g["item"], f["path"], f.get("identity")) for g in plan for f in g["files"])
    return hashlib.sha256(json.dumps(entries).encode()).hexdigest()


class Session:
    """当前打开的这批照片。"""

    def __init__(self):
        self.root = ""
        self.recursive = True
        self.items = []
        self.index = {}
        self.stats = {}
        self.project = None
        self.photos_only = False
        # 新批量归档清理在同一来源锁中提交标记、进度与响应；这些方法也会取锁。
        self.lock = threading.RLock()

    def load(self, root, recursive=True, photos_only=False):
        items, stats = S.scan(root, recursive)
        if photos_only:
            items, stats = _photos_only_items(items, stats)
        project = Project(root)
        if not any(project.destinations):
            legacy = legacy_destination_slots(C.load())
            if any(legacy):
                project.set_destinations(legacy)
        live = {i["id"] for i in items}
        project.reconcile(live)          # 卡上已经没有的条目，存档里也清掉
        for it in items:
            previous = project.items.get(it["id"], {}).get("snapshot")
            if previous is not None and previous != S.snapshot(it):
                project.forget(it["id"])
                project.dismiss_check(it["id"], save=False)
                project.check_ok.discard(it["id"])
                project.inspected.discard(it["id"])
                project.drop_from_similar([it["id"]], save=False)
                for event in project.events:
                    undo = event.get("undo") or {}
                    if undo.get("item") == it["id"] or it["id"] in (undo.get("items") or {}):
                        event["undo_broken"] = True
            it["log"] = project.log_of(it["id"])
            it["assign"] = project.assign_of(it["id"])
            it["kept"] = project.kept_of(it["id"])
            it.update(photo_item_state(project.items.get(it["id"], {})))
            it["check"] = project.check_of(it["id"])
            it["trash"] = [k for k in project.trash_kinds(it["id"])
                           if it[k]]      # 标记过但文件已不在，就别再显示
            proof = project.archive_proof_of(it["id"])
            if proof is not None:
                it["archive_proof"] = proof
                _forget_archive_proof(it, set(project.trash_kinds(it["id"])) - set(it["trash"]))
                if "archive_proof" in it:
                    it["archive_proof"] = ARCHIVED.clean_proofs(it["archive_proof"], it["trash"])
            S.refresh_item(it)
        # 曲线是后来才改成累计口径的。旧存档里那串点数的是「卡上现在的完成比」，
        # 照片一处理就离开卡，分子分母一起缩，全贴在 0 上 —— 直接留着会和新点
        # 拼成一条自相矛盾的线。用卡账本里的逐日流水把它重建一遍。
        if project.trend_v < 2:
            project.trend = _rebuild_trend(
                root, sum(1 for it in items if it["status"] != "gone"))
            project.trend_v = 2
            project._touch()
        card0 = HIST.card_stats(root) or {}
        # 新版保留照片仍在工作区；它已计入历史 kept，不能再算一次。
        live_kept = sum(1 for it in items if it.get("kept") and it["status"] != "gone")
        gone0 = (int(card0.get("filed", 0)) + int(card0.get("purged", 0)) +
                 int(card0.get("kept", 0)) - live_kept)
        live0 = [it for it in items if it["status"] != "gone"]
        project.note_progress(
            gone0 + sum(1 for it in live0 if _item_decided(it)),
            gone0 + len(live0))
        project.add_event("open", items=len(items))
        project.begin_session()
        HIST.touch_card(root, items=len(items))
        with self.lock:
            self.root = os.path.abspath(os.path.expanduser(root))
            self.recursive = recursive
            self.photos_only = photos_only
            self.items = items
            self.index = {i["id"]: i for i in items}
            self.stats = stats
            self.project = project
        HIST.sync_progress(self.root, self._history_progress_rows(items))
        stats["days"] = len({i["day"] for i in items if i["day"]})
        return stats

    def refresh_from_disk(self):
        """文件撤销后重扫当前目录，但不新开会话、不额外写一条“打开”日志。"""
        if not self.root or not self.project:
            return
        items, stats = S.scan(self.root, self.recursive)
        if self.photos_only:
            items, stats = _photos_only_items(items, stats)
        project = self.project
        live = {i["id"] for i in items}
        project.reconcile(live)
        for it in items:
            previous = project.items.get(it["id"], {}).get("snapshot")
            if previous is not None and previous != S.snapshot(it):
                project.forget(it["id"])
                project.dismiss_check(it["id"], save=False)
                project.check_ok.discard(it["id"])
                project.inspected.discard(it["id"])
                project.drop_from_similar([it["id"]], save=False)
                for event in project.events:
                    undo = event.get("undo") or {}
                    if undo.get("item") == it["id"] or it["id"] in (undo.get("items") or {}):
                        event["undo_broken"] = True
            it["log"] = project.log_of(it["id"])
            it["assign"] = project.assign_of(it["id"])
            it["kept"] = project.kept_of(it["id"])
            it.update(photo_item_state(project.items.get(it["id"], {})))
            it["check"] = project.check_of(it["id"])
            it["trash"] = [k for k in project.trash_kinds(it["id"]) if it[k]]
            proof = project.archive_proof_of(it["id"])
            if proof is not None:
                it["archive_proof"] = proof
                _forget_archive_proof(it, set(project.trash_kinds(it["id"])) - set(it["trash"]))
                if "archive_proof" in it:
                    it["archive_proof"] = ARCHIVED.clean_proofs(it["archive_proof"], it["trash"])
            S.refresh_item(it)
        stats["days"] = len({i["day"] for i in items if i["day"]})
        with self.lock:
            self.items = items
            self.index = {i["id"]: i for i in items}
            self.stats = stats

    def archive_stats(self, card_stats=None):
        """进度板块要的两类数字合在一起发：
        `project.stats()` 是「卡上现在是什么状态」，
        `HIST.card_stats()` 是「这张卡从头到现在一共处理掉了多少」——
        后者只增不减，照片搬走或删掉之后当前存档里就查不到了。"""
        if not self.project:
            return {}
        out = self.project.stats()
        out["card"] = HIST.card_stats(self.root) if card_stats is None else card_stats
        return out

    def note_progress(self, changed=None):
        """每次动作后给进度曲线打点，并保存这张卡的逐拍摄日进度。

        changed 传入本次真正改动过的条目时，只同步它们的明细账；
        不传（保存、删除、撤销等批量操作）就整卡同步。

        这里的分子分母都必须是**累计**的。原来数的是「卡上现在有多少张已决定
        除以卡上现在共有多少张」—— 可是照片一旦归类搬走或者彻底删掉，就从卡上
        消失了，分子分母一起缩水，曲线永远贴着 0 走，看不出干过活。

        改成：
          分子 = 这张卡累计处理掉的（归类 + 删除 + 系统相册保留）
               + 眼下已经决定、但文件还在卡上的（已排待删 / 已归类没保存）
          分母 = 上面那部分 + 卡上还没决定的
        这样每处理一张曲线就往上走一格，直到把这张卡的账清零为止。
        """
        if not self.project:
            return
        with self.lock:
            # 已经搬走/删掉的条目会一直留在 items 里（status=gone），直到下次重扫。
            # 它们已经记在账本上了，这里必须排掉，否则同一张照片数两遍 ——
            # 实测保存 6 组会变成 12/30，凭空多出一倍。
            on_card = decided_here = live_kept = 0
            for it in self.items:
                if it["status"] != "gone":
                    on_card += 1
                    decided_here += int(_item_decided(it))
                    live_kept += int(bool(it.get("kept")))
            # 单张动作只改了那一组，明细账只需要同步它；批量操作不传，照旧整卡同步。
            rows = self._history_progress_rows(self.items if changed is None else changed)
        card = HIST.card_stats(self.root) or {}
        gone = (int(card.get("filed", 0)) + int(card.get("purged", 0)) +
                int(card.get("kept", 0)) - live_kept)
        done = gone + decided_here
        total = gone + on_card
        self.project.note_progress(done, total)
        HIST.sync_progress(self.root, rows)
        # 进度本身就是用户数据，不能等下一次其它操作顺带落盘。
        self.project.save()
        return card

    @staticmethod
    def _history_progress_rows(items):
        rows = []
        for it in items:
            decided = _item_decided(it)
            state = "pending"
            if decided:
                state = "trash" if it.get("trash") else "filed"
            rows.append({"id": it.get("id"), "day": it.get("day"),
                         "state": state, "status": it.get("status")})
        return rows

    def sync(self, item, save=True):
        """把内存里的条目状态写回存档。"""
        pr = self.project
        if pr is None:
            return
        # 整条重建，但「排进待删的时间」要接着用旧的 ——
        # 否则之后任何一次同步（比如改归类）都会把它刷成当前时间。
        was = pr.items.pop(item["id"], None) or {}
        if item["trash"]:
            pr.mark_trash(item["id"], item["trash"])
            if was.get("trash_at"):
                pr.items[item["id"]]["trash_at"] = was["trash_at"]
        if item.get("assign"):
            pr.set_assign(item["id"], item["assign"])
        for rec in item["log"]:
            pr.add_log(item["id"], rec)
        if item.get("kept"):
            pr._entry(item["id"])["kept"] = True
        photos = photo_item_state(item)
        if photos:
            pr._entry(item["id"]).update(photos)
        proof = _marker_state(item).get("archive_proof")
        if proof is not None and item["trash"]:
            item["archive_proof"] = proof
            pr.set_archive_proof(item["id"], proof)
        else:
            item.pop("archive_proof", None)
        if (item.get("trash") or item.get("assign")) and not self.photos_only:
            pr._entry(item["id"])["snapshot"] = S.snapshot(item)
        pr._touch()
        if save:
            pr.save()

    def get(self, item_id):
        it = self.index.get(item_id)
        if it is None:
            raise ActionError("找不到这张照片，可能需要重新扫描")
        return it

    def brief(self, item):
        return {
            "id": item["id"], "stem": item["stem"], "rel": item["rel"],
            "day": item.get("day", ""), "trash": list(item.get("trash", [])),
            "kept": bool(item.get("kept")),
            "photo_meta": item.get("photo_meta"),
            "photo_albums": item.get("photo_albums") or [],
            "synced_albums": item.get("synced_albums") or [],
            "photo_fav": item.get("photo_fav"),
            "synced_fav": item.get("synced_fav"),
            "gps": item.get("gps"), "place": item.get("place"),
            "assign": item.get("assign"), "check": item.get("check"),
            "jpg": len(item["jpg"]), "raw": len(item["raw"]),
            "video": len(item["video"]), "sidecar": len(item["sidecar"]),
            "jpg_ext": item["jpg"][0]["ext"] if item["jpg"] else "",
            "raw_ext": item["raw"][0]["ext"] if item["raw"] else "",
            "jpg_path": item["jpg"][0]["path"] if item["jpg"] else "",
            "raw_path": item["raw"][0]["path"] if item["raw"] else "",
            "preview_path": S.preview_source(item) or "",
            # 一组可含 JPG + HEIC + RAW；保留每份当前文件的后缀。
            "photo_exts": [f["ext"] for kind in ("jpg", "raw") for f in item[kind]],
            "size": S.item_size(item),
            "jpg_size": sum(f["size"] for f in item["jpg"] + item["video"]),
            "raw_size": sum(f["size"] for f in item["raw"]),
            "mtime": (item["jpg"] or item["raw"] or item["video"])[0]["mtime"]
                     if (item["jpg"] or item["raw"] or item["video"]) else 0,
            "status": item["status"], "log": item["log"],
            # 预览的「版本号」。预览是按 24 小时缓存发的，而 URL 里只有 id 和尺寸，
            # 所以一旦这一组的出图文件换了（JPG 删了改用 RAW、撤销把文件搬回来），
            # 浏览器还会拿旧图。把出图文件的身份掺进 URL，换了就自动重新拉。
            "prev": _preview_rev(item),
        }

    def photo_sync_entries(self):
        """枚举当前仍可定位的 Photos 待同步条目，调用方持有会话锁。"""
        if self.photos_only:
            for item in self.items:
                if item.get("status") == "gone":
                    continue
                if item.get("photo_albums") or item.get("photo_fav") is not None:
                    identity = _photo_item_identity(item, self.root)
                    if identity is not None:
                        yield item, identity

    def photo_sync_plan(self):
        albums, fav_on, fav_off = {}, {}, {}
        groups = 0
        with self.lock:
            for item, identity in self.photo_sync_entries():
                groups += 1
                for album in item.get("photo_albums") or []:
                    _, members = albums.setdefault(album["id"], (dict(album), {}))
                    members[item["id"]] = identity
                favorite = item.get("photo_fav")
                if favorite is not None:
                    (fav_on if favorite else fav_off)[item["id"]] = identity

        def summary(members):
            assets = {ref["key"]: ref for ref in members.values()}
            return {"count": len(members), "item_ids": list(members),
                    "assets": list(assets.values())}

        return {"groups": groups, "albums": [
            {**album, **summary(members)} for album, members in albums.values()
        ], "fav_on": summary(fav_on), "fav_off": summary(fav_off)}

    def save_plan(self, dests=None):
        """把待落地的归类翻译成具体的搬运任务。"""
        plan, total, files = [], 0, 0
        with self.lock:
            for it in self.items:
                asg = it.get("assign")
                if not asg:
                    continue
                labels = asg.get("labels") if isinstance(asg.get("labels"), dict) else {}
                slots = asg.get("slots") if isinstance(asg.get("slots"), dict) else {}
                jobs = []
                for kind, dest in asg.get("moves", []):
                    if dests is not None and dest not in dests:
                        continue
                    picked = list(it[kind]) if kind in ("jpg", "raw", "video", "sidecar") else []
                    if kind == "jpg":
                        picked = list(it["jpg"]) + list(it["video"])
                    if picked and dest:
                        jobs.append({"kind": kind, "dest": dest, "files": picked,
                                     "label": labels.get(kind) or
                                              os.path.basename(dest.rstrip(os.sep)) or dest,
                                     "slot": slots.get(kind)})
                if not jobs:
                    continue
                n = sum(len(j["files"]) for j in jobs)
                b = sum(f["size"] for j in jobs for f in j["files"])
                plan.append({"item": it["id"], "stem": it["stem"], "day": it.get("day", ""),
                             "preset": asg.get("preset", ""), "jobs": jobs, "bytes": b})
                total += b
                files += n
        grouped = {}
        for group in plan:
            seen = set()
            for job in group["jobs"]:
                entry = grouped.setdefault(job["dest"], {
                    "name": job["label"], "path": job["dest"],
                    "groups": 0, "files": 0, "bytes": 0})
                entry["files"] += len(job["files"])
                entry["bytes"] += sum(f["size"] for f in job["files"])
                seen.add(job["dest"])
            for dest in seen:
                grouped[dest]["groups"] += 1
        return plan, {"groups": len(plan), "files": files, "bytes": total,
                      "destinations": list(grouped.values())}

    def archived_report(self, force=False):
        """逐组比一遍：这一张是不是已经躺在某个候选文件夹里了。

        比对本身只是查表，但要先把候选文件夹扫成索引，所以整批算完一次性
        发给前端 —— 筛查时翻到哪张都是查内存，不再等磁盘。"""
        folders = archive_folders(self.project)
        if not any(folders):
            return {"ready": False, "folders": [], "hits": {},
                    "stats": {"items": 0, "filed": 0, "clash": 0, "kin": 0,
                              "bytes": 0, "human": human_bytes(0)},
                    "files": 0, "truncated": False, "at": time.time()}
        # 扫盘一定要在锁外面 —— 大归档夹要一百多毫秒，不能把别的请求堵住；
        # 比对只是查表，很快，放进锁里换一份一致的条目快照。
        index = DUPES.index_for(folders, force=force)
        hits, bytes_back = {}, 0
        filed = clash = kin = 0
        with self.lock:
            for it in self.items:
                if it["status"] == "gone":
                    continue
                got = DUPES.match(it, index)
                if not got:
                    continue
                hits[it["id"]] = got
                if got["state"] == DUPES.SAME:
                    filed += 1
                    # 已经归档过的那几类，卡上这份就是能省下来的空间
                    bytes_back += sum(f["size"] for k in got["filed"]
                                      for f in (it.get(k) or []))
                elif got["state"] == DUPES.CLASH:
                    clash += 1
                else:
                    kin += 1
        return {
            "ready": True, "folders": index.folders, "hits": hits,
            "stats": {"items": len(hits), "filed": filed, "clash": clash,
                      "kin": kin, "bytes": bytes_back,
                      "human": human_bytes(bytes_back)},
            "files": index.files, "truncated": index.truncated, "at": index.at,
        }

    def trash_plan(self):
        """把待删标记翻译成具体文件清单。"""
        plan, total, files = [], 0, 0
        with self.lock:
            for it in self.items:
                kinds = it.get("trash") or []
                if not kinds:
                    continue
                picked = [f for k in kinds for f in it[k]]
                if not picked:
                    continue
                plan.append({"item": it["id"], "stem": it["stem"], "day": it.get("day", ""),
                             "kinds": kinds, "files": picked,
                             "at": self.project.trash_at(it["id"]) if self.project else 0,
                             "bytes": sum(f["size"] for f in picked)})
                total += sum(f["size"] for f in picked)
                files += len(picked)
        return plan, {"groups": len(plan), "files": files, "bytes": total}


session = Session()


class InspectJob:
    """后台跑的预检任务。一次只允许一个，取消靠 stop 标志。"""

    def __init__(self):
        self.running = False
        self.done = 0
        self.total = 0
        self.stop = False
        self.error = ""
        self.counts = {}
        self.groups = 0
        self.failed = 0
        self.engine = ""
        self.finished_at = 0
        self._lock = threading.Lock()

    def snapshot(self):
        return {"running": self.running, "done": self.done, "total": self.total,
                "error": self.error, "counts": dict(self.counts),
                "groups": self.groups, "failed": self.failed, "engine": self.engine,
                "finished_at": self.finished_at}


inspect_job = InspectJob()


def _inspect_source(item, photos_only=False):
    """为预检挑选最佳待分析文件。

    系统照片图库模式优先用 JPG/HEIC（含已编辑成片与完整分辨率），无主图再回落 RAW；
    普通文件夹/SD 卡模式若 RAW 自带大尺寸内嵌预览优先走 RAW（省 USB 读卡 I/O），否则用 JPG。
    """
    if photos_only:
        if item.get("jpg"):
            return item["jpg"][0]["path"]
        if item.get("raw"):
            return item["raw"][0]["path"]
        return S.preview_source(item)
    if item.get("raw"):
        raw_path = item["raw"][0]["path"]
        if not item.get("jpg") or R.embedded_jpegs(raw_path):
            return raw_path
    return S.preview_source(item)


def run_inspect(items, project, only_new, photos_only=False):
    """在后台线程里跑。原生 Vision/ImageIO 引擎与升级版 Pillow 回退统一调度。"""
    job = inspect_job
    try:
        entries = []
        by_path = {}
        for it in items:
            if it["status"] == "gone":
                continue
            if only_new and project.is_inspected(it["id"]):
                continue
            src = _inspect_source(it, photos_only=photos_only)
            if not src or src in by_path:
                continue
            meta = it.get("photo_meta") if isinstance(it.get("photo_meta"), dict) else {}
            shot_ts = meta.get("shot_at")
            if shot_ts is None:
                try:
                    shot_ts = os.path.getmtime(src)
                except OSError:
                    shot_ts = None
            by_path[src] = it["id"]
            entries.append({
                "path": src,
                "mtime": shot_ts,
                "is_screenshot": bool(meta.get("is_screenshot")),
                "burst_id": meta.get("burst_id"),
                "size": S.item_size(it),
            })
        job.total = len(entries)
        job.done = 0
        job.failed = 0
        job.groups = 0
        if not entries:
            return

        def on_progress(done, total):
            job.done = done

        batch = INSPECT.analyze_batch(
            entries, progress=on_progress,
            should_stop=lambda: job.stop)
        job.engine = batch.get("engine") or ""
        if job.stop or batch.get("cancelled"):
            return

        measures = batch.get("measures") or {}
        failed_paths = batch.get("failed") or []
        job.failed = len(failed_paths)

        # 先做多线索重复与连拍聚类，再判定单张废片与连拍偏软。
        rich_groups = INSPECT.group_similar_rich(entries, measures=batch)
        flags = INSPECT.classify(measures, rich_groups)
        now = time.time()
        results = {}
        for entry in entries:
            path = entry["path"]
            if path not in measures:
                continue
            item_id = by_path[path]
            v = flags.get(path)
            results[item_id] = ({"flag": v["flag"], "why": v["why"],
                                 "level": v["level"], "score": v.get("score", 0),
                                 "at": now} if v else None)

        groups = []
        group_meta = {}
        for g in rich_groups:
            ids = [by_path[p] for p in g.get("paths", []) if p in by_path]
            if len(ids) > 1:
                groups.append(ids)
                group_meta[Project._similar_key(ids)] = {
                    "kind": g.get("kind") or "burst",
                    "similarity": int(g.get("similarity") or 0),
                    "reason": g.get("reason") or "",
                }

        # 只增量检测时，没重测的那部分旧分组及其元数据不能凭空消失
        if only_new and project.similar:
            fresh = {i for g in groups for i in g}
            for old_g in project.similar:
                if not (set(old_g) & fresh):
                    groups.append(list(old_g))
                    old_meta = project.similar_meta_of(old_g)
                    if old_meta:
                        group_meta[Project._similar_key(old_g)] = dict(old_meta)

        # 预检结论、连拍/重复分组和日志合并成一次原子写盘，避免一批检测完成时连续写好几遍。
        project.set_checks(results, clear_first=not only_new, save=False)
        project.set_similar(groups, meta=group_meta, save=False)
        with session.lock:
            # 检测期间若切换了来源，旧任务只能写自己的存档，不能污染新卡界面。
            if session.project is project:
                for it in session.items:
                    if it["id"] in results or not only_new:
                        it["check"] = project.check_of(it["id"])
        # 人点过「忽略」的照片 set_checks 不会写进去，计数也以存下来的为准
        job.counts = INSPECT.summarize({i: v for i, v in results.items()
                                        if v and project.check_of(i)})
        job.groups = len(groups)
        # 跨卡账本不仅记最终搬走/删除，也要保留每天实际完成的预检工作。
        # 用 project.root，避免后台检测尚未结束时用户切换来源而记到另一张卡。
        HIST.record(project.root, checked=len(results))
        project.add_event("inspect", items=len(results),
                          flagged=sum(1 for i, v in results.items() if v and project.check_of(i)))
        project.save()
        job.finished_at = time.time()
    except Exception as e:
        job.error = str(e)
    finally:
        job.running = False


def _marker_state(item):
    """归类/待删/保留操作的可逆状态；不把日志记录混进判断。"""
    out = {
        "assign": copy.deepcopy(item.get("assign")),
        "trash": list(item.get("trash") or []),
        "kept": bool(item.get("kept")),
        "photo_albums": copy.deepcopy(item.get("photo_albums") or []),
        "photo_fav": item.get("photo_fav"),
    }
    raw = item.get("archive_proof")
    if "archive_proof" in item and out["trash"]:
        out["archive_proof"] = ARCHIVED.clean_proofs(raw, out["trash"])
    return out


def _release_orphan_sidecar(item):
    """附属文件（.xmp 等）只在这一组主文件全部待删时才跟着待删 —— 和 _mark_trash 的规则一致。
    收进文件夹或移出待删让某一份主文件离开了待删时，附属文件也移出待删、原样留在卡上，
    免得确认删除时它被单独删掉。返回是否移出了。"""
    trash = item.get("trash") or []
    if "sidecar" not in trash:
        return False
    if not any(item.get(k) and k not in trash for k in ("jpg", "raw", "video")):
        return False
    item["trash"] = [k for k in trash if k != "sidecar"]
    return True


def _forget_archive_proof(item, removed_kinds):
    """只有明确撤回/移走对应格式时才移除保护；损坏字段不能自动降级。"""
    raw = item.get("archive_proof")
    if not isinstance(raw, dict):
        return
    removed = False
    for kind in removed_kinds:
        if kind in raw:
            raw.pop(kind)
            removed = True
    if removed and not raw:
        item.pop("archive_proof", None)


def _full_item_state(item):
    state = _marker_state(item)
    state["log"] = copy.deepcopy(item.get("log") or [])
    state.update(photo_item_state(item))
    return state


def _same_marker_state(item, expected):
    if not item or expected is None:
        return False
    # 旧日志使用新增标记的默认值，仍然可以撤销。
    return _marker_state(item) == {"photo_albums": [], "photo_fav": None,
                                   **expected, "kept": bool(expected.get("kept"))}


def _persist_move(rec):
    """日志只存恢复文件所需字段，不把运行器的其它内部状态写进项目。"""
    return {
        "item": rec["item"], "stem": rec["stem"], "at": rec["at"],
        "bytes": rec.get("bytes", 0),
        "files": [{k: f.get(k) for k in
                   ("origin", "now", "name", "kind", "size", "existing", "identity")}
                  for f in rec.get("files", [])],
    }


def _exact_destination(file_info, dest_dir):
    return os.path.join(os.path.abspath(os.path.expanduser(dest_dir)),
                        os.path.basename(file_info.get("path") or file_info.get("name") or ""))


def _conflict_for(file_info, dest_dir, item=None):
    """返回一个同名冲突的实时状态；没冲突则返回 None。"""
    source = file_info.get("path") or ""
    target = _exact_destination(file_info, dest_dir)
    if not target or not os.path.lexists(target):
        return None
    same_path = False
    try:
        same_path = os.path.samefile(source, target)
    except OSError:
        pass
    identity = (DUPES.group_identity(item) if item is not None
                else DUPES.file_identity(source))
    if not same_path and DUPES.reused_number(identity, target):
        return None
    identical = bool(os.path.isfile(target) and same_file_contents(source, target))
    return {"target": target, "identical": identical, "same_path": same_path,
            "reusable": identical and not same_path}


def _save_conflicts(plan):
    """扫描当前保存计划中会落到已有同名路径的文件。"""
    rows = []
    for group in plan:
        item = session.index.get(group.get("item"))
        for job in group.get("jobs") or []:
            for file_info in job.get("files") or []:
                conflict = _conflict_for(file_info, job.get("dest") or "", item)
                if not conflict:
                    continue
                rows.append({
                    "stem": group.get("stem") or "",
                    "name": file_info.get("name") or "",
                    "kind": file_info.get("kind") or "",
                    "destination": job.get("label") or os.path.basename(job["dest"]),
                    "destination_path": job.get("dest") or "",
                    "size": int(file_info.get("size") or 0),
                    "human": human_bytes(int(file_info.get("size") or 0)),
                    "identical": conflict["identical"],
                    "same_path": conflict["same_path"],
                    "reusable": conflict["reusable"],
                })
    reusable = sum(1 for row in rows if row["reusable"])
    identical = sum(1 for row in rows if row["identical"])
    return {
        "count": len(rows), "identical": identical,
        "reusable": reusable, "different": len(rows) - identical,
        "items": rows,
    }


def _prepare_save_jobs(item, jobs, policy):
    """搬运前按组和实际目标目录统一选后缀；跳过、复用的文件不参与。"""
    prepared, by_directory = [], {}
    for job in jobs:
        active = [f for f in job["files"] if os.path.exists(f.get("path", ""))]
        movable, reusable, blocked = [], [], []
        for file in active:
            conflict = _conflict_for(file, job["dest"], item)
            if not conflict or policy == "rename":
                movable.append(file)
            elif policy == "use_existing" and conflict["reusable"]:
                reusable.append(file)
            else:
                blocked.append(file)
        entry = {"active": active, "movable": movable, "reusable": reusable,
                 "blocked": blocked, "names": None}
        prepared.append(entry)
        directory = os.path.realpath(os.path.abspath(os.path.expanduser(job["dest"])))
        by_directory.setdefault(directory, []).append(entry)

    for directory, entries in by_directory.items():
        files = [f for entry in entries for f in entry["movable"]]
        if not any(os.path.lexists(_exact_destination(f, directory)) for f in files):
            continue
        suffix = 1
        while True:
            names = {}
            for file in files:
                stem, ext = os.path.splitext(os.path.basename(file["path"]))
                names[file["path"]] = "%s-%d%s" % (stem, suffix, ext)
            if all(not os.path.lexists(os.path.join(directory, name))
                   for name in names.values()):
                break
            suffix += 1
        for entry in entries:
            entry["names"] = names
    return prepared


def _saved_preview_index(project):
    """从保存事件里整理 item -> 已移动文件；路径即使跨会话也能追踪。"""
    out = {}
    for event in (project.events if project else []):
        undo = event.get("undo") if isinstance(event.get("undo"), dict) else {}
        if undo.get("type") != "save":
            continue
        for move in undo.get("moves") or []:
            item_id = str(move.get("item") or "")
            if item_id:
                out.setdefault(item_id, []).extend(move.get("files") or [])
    return out


def _event_item_id(event, project=None, depth=0):
    """兼容新旧日志：新记录直接带 item，旧记录从 undo/target 中恢复。"""
    if not isinstance(event, dict) or depth > 2:
        return ""
    item_id = str(event.get("item") or "")
    if item_id:
        return item_id
    undo = event.get("undo") if isinstance(event.get("undo"), dict) else {}
    if undo.get("type") == "item_state":
        return str(undo.get("item") or "")
    target_id = str(event.get("target") or "")
    target = project.event(target_id) if project and target_id else None
    return _event_item_id(target, project, depth + 1) if target else ""


def _pick_preview_path(files):
    """优先 JPG/影片，再退到 RAW 内嵌预览；同时兼容源路径和移动后路径。"""
    rows = [f for f in (files or []) if isinstance(f, dict)]
    for kinds in (("jpg", "video"), ("raw",)):
        for f in rows:
            if f.get("kind") not in kinds:
                continue
            for key in ("path", "now", "origin"):
                path = str(f.get(key) or "")
                if path and os.path.isfile(path):
                    return path
    return ""


def _log_preview_source(event, project=None, saved_index=None, stem_index=None):
    """找到一条照片日志现在可读取的最佳源文件。"""
    project = project or session.project
    if not project or not isinstance(event, dict):
        return ""
    item_id = _event_item_id(event, project)
    item = session.index.get(item_id) if item_id else None
    if item:
        path = _pick_preview_path(item.get("files"))
        if path:
            return path

    if stem_index is None:
        stem_index = {}
        for candidate in session.items:
            stem_index.setdefault((candidate.get("stem"), candidate.get("day")), candidate)
            stem_index.setdefault((candidate.get("stem"), ""), candidate)
    if not item and event.get("stem"):
        item = (stem_index.get((event.get("stem"), event.get("day"))) or
                stem_index.get((event.get("stem"), "")))
        if item:
            item_id = item.get("id") or item_id
            path = _pick_preview_path(item.get("files"))
            if path:
                return path

    saved_index = saved_index if saved_index is not None else _saved_preview_index(project)
    return _pick_preview_path(saved_index.get(item_id) or []) if item_id else ""


LOG_MEMBER_CAP = 60


def _log_members(event):
    """一条批量日志涉及哪些照片：返回 ([{id, stem}], 总数)。

    保存事件从撤销载荷里的搬运记录取；清空归类 / 清空待删从批量状态里取；
    彻底删除从 4.0-beta.14 起记下的 stems 取（更早的删除记录没有逐张清单）。
    同一张照片的 JPG 和 RAW 分两次搬运时只算一次。"""
    undo = event.get("undo") if isinstance(event.get("undo"), dict) else {}
    rows = []
    if undo.get("type") == "save":
        rows = [{"id": str(m.get("item") or ""), "stem": str(m.get("stem") or "")}
                for m in undo.get("moves") or [] if isinstance(m, dict)]
    elif undo.get("type") == "bulk_item_state":
        for item_id in (undo.get("items") or {}):
            item = session.index.get(item_id)
            rows.append({"id": str(item_id), "stem": (item or {}).get("stem", "")})
    elif isinstance(event.get("stems"), list):
        rows = [{"id": "", "stem": str(stem)} for stem in event["stems"]]
    seen, out = set(), []
    for row in rows:
        key = row["id"] or row["stem"]
        if not key or key in seen:
            continue
        seen.add(key)
        out.append(row)
    return out[:LOG_MEMBER_CAP], len(out)


def _log_member_source(event, member_id, project=None):
    """批量日志里某一张照片现在可读取的预览源文件。"""
    member_id = str(member_id or "")
    if not member_id:
        return ""
    item = session.index.get(member_id)
    if item:
        path = _pick_preview_path(item.get("files"))
        if path:
            return path
    undo = event.get("undo") if isinstance(event.get("undo"), dict) else {}
    if undo.get("type") == "save":
        files = [f for m in undo.get("moves") or []
                 if isinstance(m, dict) and str(m.get("item") or "") == member_id
                 for f in (m.get("files") or [])]
        path = _pick_preview_path(files)
        if path:
            return path
    return _pick_preview_path(_saved_preview_index(project or session.project)
                              .get(member_id) or [])


def _event_can_undo(event):
    if not event.get("id") or event.get("undone") or event.get("undo_broken"):
        return False
    undo = event.get("undo") or {}
    typ = undo.get("type")
    if typ == "item_state":
        return _same_marker_state(session.index.get(undo.get("item")), undo.get("after"))
    if typ == "bulk_item_state":
        states = undo.get("items") or {}
        return bool(states) and all(
            _same_marker_state(session.index.get(item_id), pair.get("after"))
            for item_id, pair in states.items())
    if typ == "save":
        for item_id, states in (undo.get("items") or {}).items():
            item = session.index.get(item_id)
            if item is not None and not _same_marker_state(item, states.get("after")):
                return False
        ok, _reason = runner.can_undo_records(undo.get("moves") or [])
        return ok
    return False


def _undo_saved_item(item_id):
    """只撤销当前照片最近一次保存；不把同一批的其他照片搬回卡上。"""
    project = session.project
    item = session.get(item_id)
    if project is None:
        raise ActionError("还没有打开照片文件夹")
    event = next((e for e in reversed(project.events)
                  if e.get("op") == "save" and not e.get("undone")
                  and isinstance(e.get("undo"), dict)
                  and item_id in (e["undo"].get("items") or {})), None)
    if event is None:
        raise ActionError("这张照片没有可撤销的保存记录")
    if not event.get("id") or event.get("undo_broken"):
        raise ActionError("这次保存已被后续操作改变，请在日志中核对")
    undo = event["undo"]
    states = undo["items"][item_id]
    moves = [r for r in undo.get("moves") or []
             if r.get("item") == item_id and not r.get("undone")]
    if not moves or not _same_marker_state(item, states.get("after")):
        raise ActionError("这张照片的状态已改变，不能安全撤销归类")
    if (not item.get("log") or not isinstance(item["log"][-1], dict)
            or item["log"][-1].get("at") not in {r.get("at") for r in moves}):
        raise ActionError("这张照片之后还有其他归类记录，请在日志中核对")
    ok, reason = runner.can_undo_records(moves)
    if not ok:
        raise ActionError(reason)
    # 原目标路径可能被别的程序改过；至少避免把不同大小的新文件当原片搬回。
    for rec in moves:
        for f in rec.get("files") or []:
            try:
                unchanged_size = os.path.getsize(f["now"]) == int(f.get("size") or 0)
            except OSError:
                unchanged_size = False
            if not unchanged_size:
                raise ActionError("归类后的文件已变化，不能安全撤销：%s" % f.get("name", "文件"))

    result = runner.undo_records(moves)
    DUPES.invalidate()
    project.freed = max(0, project.freed - result["bytes"])
    before = copy.deepcopy(states.get("before") or {})
    # 胶囊的「撤销归类」：搬回来的这部分回到未安排，而非再次等待保存；
    # 只存了部分文件夹时，当时没选的那部分仍是待保存（即保存后的 assign）。
    before["assign"] = copy.deepcopy((states.get("after") or {}).get("assign"))
    project.restore_item(item_id, before)
    # 保留同一保存事件里其他照片的可撤销性；已退回的记录由 runner 标记 undone。
    del undo["items"][item_id]
    undo_event = project.add_event("undo", target=event["id"], target_op="save",
                                   item=item_id, stem=item["stem"], groups=1,
                                   files=result["files"], bytes=result["bytes"])
    if not any(not r.get("undone") for r in undo.get("moves") or []):
        project.mark_event_undone(event, undo_event)
    HIST.record(session.root, filed=-1, freed=-result["bytes"])
    return result


# ------------------------------------------------------------------ 辅助

def human_bytes(n):
    for unit in ("B", "KB", "MB", "GB", "TB"):
        if n < 1024 or unit == "TB":
            return "%.1f %s" % (n, unit) if unit != "B" else "%d B" % n
        n /= 1024.0


def legacy_destination_slots(cfg):
    """v1.x 的预设路径只用来给新项目预填候选项，不改动旧暂存记录。"""
    found = []
    for preset in cfg.get("presets") or []:
        for kind in ("jpg", "raw"):
            rule = preset.get(kind) if isinstance(preset, dict) else None
            path = str((rule or {}).get("path") or "").strip()
            if (rule or {}).get("do") != "move" or not path:
                continue
            full = os.path.abspath(os.path.expanduser(path))
            hit = next((d for d in found if d["path"] == full), None)
            if hit:
                if hit["scope"] != kind:
                    hit["scope"] = "both"
            else:
                found.append({"name": os.path.basename(full.rstrip(os.sep)) or full,
                              "path": full, "scope": kind})
    slots = []
    for destination in found[:4]:
        slots.append(destination)
    return slots + [None] * (4 - len(slots))


def public_destinations(project=None):
    project = project or session.project
    raw = project.destinations if project else [None, None, None, None]
    out = []
    for i in range(4):
        slot = raw[i] if i < len(raw) else None
        if not slot:
            out.append(None)
            continue
        path = slot["path"]
        exists = os.path.isdir(path)
        out.append({"slot": i + 1, "name": slot["name"], "path": path,
                    "scope": slot.get("scope", "both"),
                    "available": exists, "writable": exists and os.access(path, os.W_OK)})
    return out


def public_archive_roots(cfg=None):
    cfg = C.load() if cfg is None else cfg
    roots = C.clean_archive_roots(cfg.get("archive_roots"))
    return [{"slot": i + 1, "name": root["name"], "path": root["path"],
             "available": os.path.isdir(root["path"]) and os.access(root["path"], os.R_OK)}
            if root else None for i, root in enumerate(roots)]


def archive_folders(project=None):
    roots = [{**root, "archive_root": True} for root in public_archive_roots() if root]
    return roots + [d for d in public_destinations(project) if d]


def validated_archive_roots(raw, cfg):
    """两个写配置入口共用校验，坏的非空槽不能静默变成空槽。"""
    if not isinstance(raw, list) or len(raw) > 2:
        raise ActionError("归档大文件夹固定为两个槽")
    old = {r["path"] for r in C.clean_archive_roots(cfg.get("archive_roots")) if r}
    roots = C.clean_archive_roots(raw)
    for i, value in enumerate(raw):
        if value is not None and roots[i] is None:
            raise ActionError("归档文件夹格式不对，请重新选择")
    for root in roots:
        if not root:
            continue
        if _too_broad_source(root["path"]):
            raise ActionError("请选择具体的照片归档文件夹，不要选择整块系统盘或整个用户目录")
        if root["path"] not in old and not os.path.isdir(root["path"]):
            raise ActionError("归档文件夹不存在：%s" % root["path"])
    return roots


def _queue_archived_cleanup(expected_root=None):
    """只把独立、完整且内容一致的卡中副本排入现有待删流程。"""
    with session.lock:
        root, project = session.root, session.project
        if not root or project is None:
            raise ActionError("请先选择存储卡或照片文件夹")
        if expected_root is not None and expected_root != root:
            raise ActionError("核对来源已变化，请重新打开清理确认")
        if session.photos_only or C.load().get("source_kind") == "photos":
            raise ActionError("系统照片图库不能使用文件归档副本清理")
        if not os.path.isdir(root):
            raise ActionError("来源目录已断开，请重新连接后再核对")
        items = copy.deepcopy(session.items)
        before = {it["id"]: _marker_state(it) for it in items}
    folders = archive_folders(project)
    if not any(os.path.isdir(d["path"]) for d in folders):
        raise ActionError("请先设置可访问的归档大文件夹或候选文件夹")
    # 扫描和逐字节比较在来源锁外进行，不阻塞翻片和状态查询。
    index = DUPES.index_for(folders, force=True)
    rows, stats = ARCHIVED.verified_copies(items, index, root)
    changed, states, files, total = [], {}, 0, 0
    with session.lock:
        if session.project is not project or session.root != root:
            raise ActionError("核对期间来源已切换，未加入待删，请重新核对")
        for row in rows:
            item = session.index.get(row["id"])
            if not item or item.get("status") == "gone" or not _same_marker_state(item, before[row["id"]]):
                stats["skipped"] += 1
                stats["failed"].append({"stem": (item or {}).get("stem", ""),
                                        "error": "核对期间照片的决定已变化，已保留"})
                continue
            proof = copy.deepcopy(item.get("archive_proof") or {})
            proof.update(row["proofs"])
            item["trash"] = list(item.get("trash") or []) + row["kinds"]
            item["archive_proof"] = proof
            S.refresh_item(item)
            states[item["id"]] = {"before": before[item["id"]], "after": _marker_state(item)}
            session.sync(item, save=False)
            changed.append(item)
            files += row["files"]
            total += row["bytes"]
        event = None
        if states:
            event = project.add_event("trash", stem="已归档副本", groups=len(states), files=files,
                                      bytes=total, source="archived",
                                      undo={"type": "bulk_item_state", "items": states})
            session.note_progress(changed=changed)
        _plan, pending = session.save_plan()
        _trash, trash = session.trash_plan()
        return {"ok": True, "root": root, "groups": len(states), "files": files,
                "bytes": total, "human": human_bytes(total), "skipped": stats["skipped"],
                "failed": stats["failed"], "event_id": event["id"] if event else "",
                "items": [session.brief(i) for i in session.items], "pending": pending,
                "trash": trash, "summary": runner.summary(), "archive": session.archive_stats(),
                "disk": volume_free(root)}


def _too_broad_source(root):
    """整块系统盘或整个用户目录不能当筛查来源。

    /Volumes/Macintosh HD 其实就是 /，递归扫下去是几十万个系统文件：
    曾经有一次误点，扫出 31 万组“照片”，逐组进度一直留在历史账本里，
    之后每按一次键都要多读写十几 MB。返回拒绝原因；可以扫描时返回空串。"""
    real = os.path.realpath(root)
    if real == os.sep:
        return "不能把整块系统盘当作来源，请选择具体的照片文件夹（例如「图片」或存储卡里的 DCIM）"
    if real == os.path.realpath(os.path.expanduser("~")):
        return "不能把整个用户文件夹当作来源，请选择其中具体的照片文件夹"
    return ""


def list_volumes():
    out = []
    system_helpers = {"Recovery", "Preboot", "VM", "Update", "com.apple.TimeMachine.localsnapshots"}
    for base in ("/Volumes",):
        try:
            for name in sorted(os.listdir(base)):
                p = os.path.join(base, name)
                if not os.path.isdir(p):
                    continue
                dcim = os.path.join(p, "DCIM")
                # 启动盘在 /Volumes 里只是指向 / 的别名。整盘递归扫描既不是
                # 用户想要的来源，也会把几十万个系统文件当照片读进来，直接不列。
                if not os.path.isdir(dcim) and os.path.realpath(p) == os.sep:
                    continue
                # APFS 会把恢复、启动辅助卷也挂进 /Volumes；它们不是用户的照片来源，
                # 还会和系统盘重复显示同一份容量。真正带 DCIM 的同名介质仍然保留。
                if name in system_helpers and not os.path.isdir(dcim):
                    continue
                try:
                    st = os.statvfs(p)
                    total = st.f_blocks * st.f_frsize
                    free = st.f_bavail * st.f_frsize
                except OSError:
                    total = free = 0
                out.append({
                    "name": name, "path": dcim if os.path.isdir(dcim) else p,
                    "is_card": os.path.isdir(dcim), "total": total, "free": free,
                })
        except OSError:
            pass
    home = os.path.expanduser("~")
    for name, sub in (("图片", "Pictures"), ("下载", "Downloads"), ("桌面", "Desktop")):
        p = os.path.join(home, sub)
        if os.path.isdir(p):
            out.append({"name": name, "path": p, "is_card": False, "total": 0, "free": 0})
    return out


def volume_free(path):
    try:
        st = os.statvfs(path)
        return {"free": st.f_bavail * st.f_frsize, "total": st.f_blocks * st.f_frsize}
    except OSError:
        return {"free": 0, "total": 0}


def scope_kinds(item, scope):
    """这个范围下实际存在的文件类别。"""
    kinds = []
    if scope in ("both", "jpg") and item["jpg"]:
        kinds.append("jpg")
    if scope in ("both", "raw") and item["raw"]:
        kinds.append("raw")
    if scope == "both" and item["video"]:
        kinds.append("video")
    elif not item["jpg"] and not item["raw"] and item["video"]:
        kinds.append("video")
    return kinds


def plan_preset(item, preset, with_sidecars=True):
    """算出这条预设落到这一组身上的具体动作。

    返回 (moves, trash_kinds)。moves 是 [(去向文件夹, 文件列表, 说明)]。
    附属文件（.xmp/.aae）只在主文件全部离开原处时才跟着走。
    """
    rules = {"jpg": preset["jpg"], "raw": preset["raw"]}
    buckets = {"jpg": list(item["jpg"]) + list(item["video"]), "raw": list(item["raw"])}

    stays = [k for k in ("jpg", "raw") if buckets[k] and rules[k]["do"] == "keep"]
    movers = [k for k in ("jpg", "raw") if buckets[k] and rules[k]["do"] == "move"]
    trashers = [k for k in ("jpg", "raw") if buckets[k] and rules[k]["do"] == "trash"]

    sidecars = []
    if with_sidecars and item["sidecar"] and not stays:
        sidecars = list(item["sidecar"])

    moves = []
    for k in movers:
        files = list(buckets[k])
        # 只有一个去向时，附属文件跟着它走
        if sidecars and len(movers) == 1:
            files += sidecars
            sidecars = []
        moves.append((rules[k]["path"], files, "%s · %s" % (preset["name"], k.upper())))

    trash = list(trashers)
    if sidecars and trashers:
        trash.append("sidecar")
    return moves, trash


def _format_kinds(kinds):
    """校验显式格式选择，并按 JPG、RAW 去重排序。"""
    if (not isinstance(kinds, list) or not kinds or
            any(k not in ("jpg", "raw") for k in kinds)):
        raise ActionError("格式不对")
    return [k for k in ("jpg", "raw") if k in kinds]


def _assignment_maps(assign):
    """把持久化的列表结构转成按文件类别索引的三个映射。"""
    assign = assign if isinstance(assign, dict) else {}
    moves = {}
    for pair in assign.get("moves") or []:
        if isinstance(pair, list) and len(pair) == 2 and pair[0] in ("jpg", "raw", "sidecar"):
            moves[pair[0]] = str(pair[1] or "")
    labels = assign.get("labels") if isinstance(assign.get("labels"), dict) else {}
    slots = assign.get("slots") if isinstance(assign.get("slots"), dict) else {}
    return moves, dict(labels), dict(slots)


def _assignment_file_count_and_bytes(item, moves):
    files = []
    for kind in moves:
        if kind == "jpg":
            files += list(item["jpg"]) + list(item["video"])
        else:
            files += list(item.get(kind) or [])
    return len(files), sum(f["size"] for f in files)


def _build_assignment(item, moves, labels, slots, at=None):
    """重建暂存记录；目标路径在按键当下固化，之后换候选槽也不会串改。"""
    order = [k for k in ("jpg", "raw", "sidecar") if moves.get(k)]
    if not order:
        return None
    clean_labels, clean_slots = {}, {}
    names = []
    for kind in order:
        fallback = os.path.basename(moves[kind].rstrip(os.sep)) or moves[kind]
        name = str(labels.get(kind) or fallback)
        clean_labels[kind] = name
        if slots.get(kind) is not None:
            clean_slots[kind] = slots[kind]
        if kind != "sidecar" and name not in names:
            names.append(name)
    _count, nbytes = _assignment_file_count_and_bytes(item, {k: moves[k] for k in order})
    return {"preset": " / ".join(names) or "候选文件夹",
            "at": at or time.time(),
            "moves": [[k, moves[k]] for k in order],
            "labels": clean_labels, "slots": clean_slots, "bytes": nbytes}


# ------------------------------------------------------------------ 路由

class Handler(BaseHTTPRequestHandler):
    server_version = "PhotoCuller"
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        pass  # 别把控制台刷满

    # -------------------------------------------------- 基础

    def _send(self, code, body=b"", ctype="application/json; charset=utf-8", extra=None):
        if isinstance(body, str):
            body = body.encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        for k, v in (extra or {}).items():
            self.send_header(k, v)
        self.end_headers()
        if self.command != "HEAD":
            try:
                self.wfile.write(body)
            except (BrokenPipeError, ConnectionResetError):
                pass

    def _json(self, obj, code=200):
        self._send(code, json.dumps(obj, ensure_ascii=False), "application/json; charset=utf-8")

    def _err(self, msg, code=400):
        self._json({"ok": False, "error": str(msg)}, code)

    def _file(self, path, ctype=None, cache=False):
        try:
            with open(path, "rb") as f:
                data = f.read()
        except OSError:
            return self._err("文件不存在", 404)
        ctype = ctype or mimetypes.guess_type(path)[0] or "application/octet-stream"
        extra = {"Cache-Control": "private, max-age=86400"} if cache else None
        if cache:
            self.send_response(200)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Cache-Control", "private, max-age=86400")
            self.end_headers()
            try:
                self.wfile.write(data)
            except (BrokenPipeError, ConnectionResetError):
                pass
            return
        self._send(200, data, ctype, extra)

    def _body(self):
        try:
            n = int(self.headers.get("Content-Length") or 0)
        except ValueError:
            return {}
        if n <= 0 or n > 4 << 20:
            return {}
        try:
            return json.loads(self.rfile.read(n).decode("utf-8"))
        except Exception:
            return {}

    def _authed(self, q):
        # 只认本机；token 防的是同机上其它网页/进程顺手调这个删文件的接口
        if not _local_http_endpoint(self.headers.get("Host") or ""):
            return False
        origin = self.headers.get("Origin")
        if origin:
            return False
        tok = self.headers.get("X-Token") or ""
        return tok.isascii() and secrets.compare_digest(tok, TOKEN)

    # -------------------------------------------------- GET

    def do_GET(self):
        u = urllib.parse.urlparse(self.path)
        q = urllib.parse.parse_qs(u.query)
        path = u.path

        if not path.startswith("/api/"):
            return self._err("not found", 404)
        if not self._authed(q):
            return self._err("本地会话无效，请重新打开应用", 403)

        try:
            return self._api_get(path, q)
        except ActionError as e:
            return self._err(e)
        except Exception as e:
            return self._err("服务出错：%s" % e, 500)

    def _api_get(self, path, q):
        if path == "/api/state":
            cfg = C.load()
            _plan, tstats = session.trash_plan()
            _sp, pstats = session.save_plan()
            return self._json({
                "ok": True, "config": cfg, "root": session.root, "pending": pstats,
                "stats": session.stats, "summary": runner.summary(),
                "trash": tstats, "cache_bytes": cache_size_bytes(),
                "photos_cache_bytes": photos_cache_size_bytes(),
                "photo_pending": session.photo_sync_plan(),
                "volumes": list_volumes(),
                "destinations": public_destinations(),
                "archive_roots": public_archive_roots(cfg),
                "saved_at": session.project.updated if session.project else 0,
                "archive": session.archive_stats(),
                "disk": volume_free(session.root) if session.root else {},
            })

        if path == "/api/photos/sync-plan":
            return self._json({"ok": True, "photo_pending": session.photo_sync_plan()})

        if path == "/api/items":
            with session.lock:
                items = [session.brief(i) for i in session.items]
            return self._json({"ok": True, "items": items, "root": session.root,
                               "stats": session.stats})

        if path == "/api/archived":
            force = (q.get("force") or [""])[0] in ("1", "true", "yes")
            return self._json(dict({"ok": True}, **session.archived_report(force)))

        if path == "/api/archive-roots":
            return self._json({"ok": True, "archive_roots": public_archive_roots()})

        if path == "/api/save/conflicts":
            plan, pending = session.save_plan()
            return self._json({"ok": True, "pending": pending,
                               "conflicts": _save_conflicts(plan)})

        if path == "/api/preview":
            item_id = (q.get("id") or [""])[0]
            size = (q.get("size") or ["view"])[0]
            which = (q.get("which") or [""])[0]
            if size not in ("thumb", "peek", "view", "full"):
                return self._err("尺寸参数不对")
            item = session.get(item_id)
            src = None
            if which == "raw" and item["raw"]:
                src = item["raw"][0]["path"]
            elif which == "jpg" and item["jpg"]:
                src = item["jpg"][0]["path"]
            else:
                src = S.preview_source(item)
            if not src:
                return self._err("这一组已经没有文件了", 404)
            out = engine.get(src, size)
            if not out:
                return self._err("生成不了预览：%s" % os.path.basename(src), 415)
            return self._file(out, "image/jpeg", cache=True)

        if path == "/api/log/preview":
            size = (q.get("size") or ["peek"])[0]
            if size not in ("thumb", "peek", "full"):
                return self._err("尺寸参数不对")
            project = session.project
            event = project.event((q.get("event_id") or [""])[0]) if project else None
            if not event:
                return self._err("找不到这条日志", 404)
            member = (q.get("member") or [""])[0]
            src = (_log_member_source(event, member, project) if member
                   else _log_preview_source(event, project))
            if not src:
                return self._err("这张照片已经不在可读取的位置", 404)
            out = engine.get(src, size)
            if not out:
                return self._err("生成不了预览：%s" % os.path.basename(src), 415)
            return self._file(out, "image/jpeg", cache=True)

        if path == "/api/exif":
            item = session.get((q.get("id") or [""])[0])
            src = S.preview_source(item)
            data = R.read_exif(src) if src else {}
            files = []
            for k in ("jpg", "raw", "video", "sidecar"):
                for f in item[k]:
                    files.append({"name": f["name"], "kind": f["kind"],
                                  "size": f["size"], "human": human_bytes(f["size"]),
                                  "path": f["path"]})
            return self._json({"ok": True, "exif": data, "files": files,
                               "dir": item["dir"], "stem": item["stem"]})

        if path == "/api/trash":
            plan, tstats = session.trash_plan()
            rows = [{"id": g["item"], "stem": g["stem"], "day": g["day"],
                     "kinds": g["kinds"], "bytes": g["bytes"],
                     "at": g.get("at", 0),
                     "human": human_bytes(g["bytes"]),
                     "files": [f["name"] for f in g["files"]]} for g in plan]
            rows.sort(key=lambda r: (r["day"], r["stem"]))
            return self._json({"ok": True, "items": rows, "stats": tstats, "revision": trash_revision(plan),
                               "human": human_bytes(tstats["bytes"])})

        if path == "/api/days":
            with session.lock:
                days = {}
                for it in session.items:
                    d = it.get("day") or "未知日期"
                    e = days.setdefault(d, {"day": d, "count": 0, "bytes": 0})
                    e["count"] += 1
                    e["bytes"] += S.item_size(it)
            out = sorted(days.values(), key=lambda x: x["day"])
            for e in out:
                e["human"] = human_bytes(e["bytes"])
            return self._json({"ok": True, "days": out})

        if path == "/api/places":
            try:
                radius = max(50, min(5000, int(q.get("radius", ["350"])[0])))
            except ValueError:
                radius = 350
            with session.lock:
                pts = [(it["id"], it["gps"]["lat"], it["gps"]["lon"],
                        (it["jpg"] or it["raw"] or it["video"] or [{}])[0].get("mtime", 0))
                       for it in session.items if it.get("gps")]
                total = len(session.items)
            clusters = PLACES.cluster(pts, radius=radius)
            rows = []
            for i, c in enumerate(clusters):
                rows.append({"idx": i, "lat": c["lat"], "lon": c["lon"],
                             "count": c["count"], "span": c["span"],
                             "first": c["first"], "last": c["last"],
                             "name": c.get("name"), "city": c.get("city"),
                             "ids": c["keys"]})
            return self._json({"ok": True, "places": rows, "radius": radius,
                               "with_gps": len(pts), "total": total})

        if path == "/api/history":
            h = HIST.summary()
            for c in h["cards"]:
                c["human"] = human_bytes(c.get("freed", 0))
                c["current"] = bool(session.root) and \
                    os.path.abspath(c.get("root", "")) == os.path.abspath(session.root)
            h["totals"]["human"] = human_bytes(h["totals"]["freed"])
            return self._json({"ok": True, **h})

        if path == "/api/inspect/list":
            rows = []
            with session.lock:
                for it in session.items:
                    c = it.get("check")
                    if not c or it["status"] == "gone":
                        continue
                    size = S.item_size(it)
                    rows.append({
                        "id": it["id"], "stem": it["stem"], "day": it.get("day", ""),
                        "flag": c["flag"], "level": c.get("level", "medium"),
                        "why": c.get("why", ""), "score": c.get("score", 0),
                        "sure": c["flag"] in INSPECT.SURE_FLAGS,
                        "bytes": size, "human": human_bytes(size),
                        "kinds": [k for k in ("jpg", "raw", "video") if it[k]],
                    })
            # 先列几乎可以确定的，其余按锐度从低到高 —— 最可疑的排前面
            rows.sort(key=lambda r: (not r["sure"], r["score"], r["stem"]))
            # 连拍与重复成组。组内第一个是最清楚的那张，界面上标成「建议留下」。
            groups = []
            live_ids = []
            with session.lock:
                live_ids = [it["id"] for it in session.items if it["status"] != "gone"]
                if session.project:
                    for g in session.project.similar:
                        meta = session.project.similar_meta_of(g)
                        members = []
                        for iid in g:
                            it = session.index.get(iid)
                            if not it or it["status"] == "gone":
                                continue
                            size = S.item_size(it)
                            ck = it.get("check") or {}
                            members.append({
                                "id": it["id"], "stem": it["stem"], "day": it.get("day", ""),
                                "bytes": size, "human": human_bytes(size),
                                "trash": list(it.get("trash") or []),
                                "kinds": [k for k in ("jpg", "raw", "video") if it[k]],
                                "flag": ck.get("flag") or "",
                                "score": ck.get("score", 0),
                            })
                        if len(members) > 1:
                            drop = sum(m["bytes"] for m in members[1:])
                            kind = meta.get("kind") or "burst"
                            groups.append({"ids": [m["id"] for m in members],
                                           "items": members,
                                           "day": members[0]["day"],
                                           "kind": kind,
                                           "similarity": int(meta.get("similarity") or 0),
                                           "reason": meta.get("reason") or (
                                               "画面几乎完全相同（重复照片/副本）" if kind == "duplicate"
                                               else "同一场景连拍或重复拍摄"),
                                           "extra": len(members) - 1,
                                           "extra_bytes": drop,
                                           "extra_human": human_bytes(drop)})
            groups.sort(key=lambda g: (g["kind"] != "duplicate", -g["extra"], g["day"]))
            sim_extra = sum(g["extra"] for g in groups)
            sim_bytes = sum(g["extra_bytes"] for g in groups)
            checked_live = (sum(1 for iid in live_ids if session.project.is_inspected(iid))
                            if session.project else 0)
            uninspected = max(0, len(live_ids) - checked_live)

            return self._json({
                "ok": True, "items": rows, "labels": INSPECT.FLAG_LABEL,
                "groups": groups,
                "stats": {"total": len(rows),
                          "sure": sum(1 for r in rows if r["sure"]),
                          "soft": sum(1 for r in rows if not r["sure"]),
                          "bytes": sum(r["bytes"] for r in rows),
                          "sim_groups": len(groups),
                          "sim_extra": sim_extra,
                          "sim_bytes": sim_bytes,
                          "sim_human": human_bytes(sim_bytes)},
                "checked": checked_live,
                "uninspected": uninspected,
                "total_live": len(live_ids),
                "engine": inspect_job.engine,
                "failed": inspect_job.failed,
                "photos_only": session.photos_only,
                "human": human_bytes(sum(r["bytes"] for r in rows)),
            })

        if path == "/api/inspect/status":
            snap = inspect_job.snapshot()
            with session.lock:
                live = [i for i in session.items if i["status"] != "gone"]
                flagged = [session.brief(i) for i in live if i.get("check")]
                sim_count = 0
                if session.project:
                    for g in session.project.similar:
                        if sum(1 for iid in g
                               if (session.index.get(iid) or {}).get("status") not in (None, "gone")) > 1:
                            sim_count += 1
                uninspected = (sum(1 for i in live if not session.project.is_inspected(i["id"]))
                               if session.project else len(live))
            snap["flagged"] = len(flagged)
            snap["sure"] = sum(1 for i in flagged
                               if i["check"]["flag"] in INSPECT.SURE_FLAGS)
            snap["groups"] = sim_count
            snap["uninspected"] = uninspected
            snap["labels"] = INSPECT.FLAG_LABEL
            return self._json({"ok": True, **snap})

        if path == "/api/log":
            pr = session.project
            evs = []
            saved_index = _saved_preview_index(pr)
            stem_index = {}
            for item in session.items:
                stem_index.setdefault((item.get("stem"), item.get("day")), item)
                stem_index.setdefault((item.get("stem"), ""), item)
            for raw in (pr.events if pr else []):
                e = dict(raw)
                e["can_undo"] = _event_can_undo(raw)
                e["previewable"] = bool(_log_preview_source(
                    raw, pr, saved_index=saved_index, stem_index=stem_index))
                # 照片还在当前来源里时，给出它在页面里本来就有的 id，
                # 日志页才能「回到筛查看这张」。内部关联键 item 本身仍不外露。
                item_id = _event_item_id(raw, pr)
                if item_id and item_id in session.index:
                    e["item_id"] = item_id
                members, member_total = _log_members(raw)
                if members:
                    e["members"] = members
                    e["member_total"] = member_total
                e.pop("stems", None)
                e.pop("undo", None)  # 里面有本地绝对路径，只留在服务端
                e.pop("item", None)  # 内部关联键不需要暴露给页面
                if e.get("bytes"):
                    e["human"] = human_bytes(e["bytes"])
                evs.append(e)
            evs.reverse()
            return self._json({"ok": True, "events": evs[:800],
                               "total": len(pr.events) if pr else 0,
                               "started": pr.created if pr else 0,
                               "sessions": pr.sessions if pr else 0})

        return self._err("not found", 404)

    # -------------------------------------------------- POST

    def do_POST(self):
        u = urllib.parse.urlparse(self.path)
        q = urllib.parse.parse_qs(u.query)
        if not self._authed(q):
            return self._err("未授权", 403)
        try:
            body = self._body()
            if u.path in ("/api/trash/photo-assets", "/api/trash/confirm"):
                with session.lock:
                    plan, _ = session.trash_plan()
                    if body.get("expect_root") != session.root or body.get("revision") != trash_revision(plan):
                        return self._err("待删内容已变化，请重新核对")
                    return self._api_post(u.path, body)
            return self._api_post(u.path, body)
        except ActionError as e:
            return self._err(e)
        except OSError as e:
            return self._err("文件操作失败：%s" % e)
        except Exception as e:
            return self._err("服务出错：%s" % e, 500)

    def _api_post(self, path, body, _source_locked=False):
        # 所有决定变更与最终删除共用来源锁。只在落地动作时串行，
        # 归档扫描/字节核对仍在锁外，正常翻片和读取预览不受影响。
        mutations = {"/api/inspect/queue", "/api/action", "/api/log/undo", "/api/undo",
                     "/api/save", "/api/save/undo_item", "/api/assign/clear",
                     "/api/trash/clear", "/api/trash/confirm", "/api/trash/photo-assets",
                     "/api/scan", "/api/photos/rescan", "/api/photos/commit-sync", "/api/cache/clear"}
        if path in mutations and not _source_locked:
            with session.lock:
                return self._api_post(path, body, _source_locked=True)
        if path == "/api/scan":
            root = (body.get("dir") or "").strip()
            if not root:
                return self._err("没给目录")
            root = os.path.abspath(os.path.expanduser(root))
            if not os.path.isdir(root):
                return self._json({"ok": False, "error": "目录不存在：%s" % root,
                                   "missing": True}, 400)
            too_broad = _too_broad_source(root)
            if too_broad:
                return self._err(too_broad)
            source_kind = "photos" if body.get("source_kind") == "photos" else "folder"
            stats = session.load(root, bool(body.get("recursive", True)),
                                 photos_only=source_kind == "photos")
            runner.mark()
            cfg = C.load()
            cfg["source"] = root
            source_name = str(body.get("source_name") or "").strip()[:96] \
                if source_kind == "photos" else ""
            if source_kind == "photos":
                # Photos 原生桥按最新到最早导入；扫描器原本按散列目录名排序，
                # 会把 9 月 15 日和 8 月照片随机交错。系统相册固定按拍摄时间倒序。
                with session.lock:
                    _sort_photo_items_newest(session.items)
            cfg["source_kind"] = source_kind
            cfg["source_name"] = source_name
            C.save(C.remember_source(cfg, root))
            with session.lock:
                items = [session.brief(i) for i in session.items]
            # 预热开头几张；原生 macOS 客户端可对 HEIC/JPG/PNG 等格式直走 ImageIO
            # 硬件解码，跳过这些格式的后端 sips/Pillow 预热，避免与前端抢占媒体解码引擎。
            native_preview = bool(body.get("native_preview"))
            native_direct_exts = {".heic", ".heif", ".hif", ".jpg", ".jpeg", ".jpe",
                                  ".png", ".avif", ".webp", ".tif", ".tiff", ".jxl"}

            def _needs_server_prefetch(src):
                if not src:
                    return False
                if not native_preview:
                    return True
                return os.path.splitext(src)[1].lower() not in native_direct_exts

            view_pref = [p for p in (S.preview_source(i) for i in session.items[:6])
                         if _needs_server_prefetch(p)]
            thumb_pref = [p for p in (S.preview_source(i) for i in session.items[:40])
                          if _needs_server_prefetch(p)]
            if view_pref:
                engine.prefetch(view_pref, "view")
            if thumb_pref:
                engine.prefetch(thumb_pref, "thumb")
            _plan, tstats = session.trash_plan()
            _sp, pstats = session.save_plan()
            return self._json({"ok": True, "items": items, "stats": stats, "pending": pstats,
                               "photo_pending": session.photo_sync_plan(),
                               "root": root, "source_kind": source_kind,
                               "source_name": source_name, "disk": volume_free(root),
                               "summary": runner.summary(), "trash": tstats,
                               "destinations": public_destinations(session.project),
                               "archive_roots": public_archive_roots(cfg),
                               "saved_at": session.project.updated if session.project else 0,
                               "archive": session.archive_stats()})

        if path == "/api/photos/rescan":
            if not session.photos_only or not session.project or not os.path.isdir(session.root):
                raise ActionError("当前照片图库工作区不存在")
            session.refresh_from_disk()
            _sort_photo_items_newest(session.items)
            session.note_progress()
            _sp, pending = session.save_plan()
            _tp, trash = session.trash_plan()
            return self._json({"ok": True, "items": [session.brief(i) for i in session.items],
                               "stats": session.stats, "photo_pending": session.photo_sync_plan(),
                               "trash": trash, "pending": pending, "summary": runner.summary(),
                               "archive": session.archive_stats(), "disk": volume_free(session.root)})

        if path == "/api/photos/commit-sync":
            return self._commit_photo_sync(body)

        if path == "/api/config":
            cfg = C.load()
            incoming = body.get("config") or {}
            if not isinstance(incoming, dict):
                return self._err("配置格式不对")
            if "archive_roots" in incoming:
                incoming["archive_roots"] = validated_archive_roots(incoming["archive_roots"], cfg)
            for k, v in incoming.items():
                if k in C.DEFAULTS:
                    cfg[k] = v
            saved = C.save(cfg)
            if "archive_roots" in incoming:
                DUPES.invalidate()
            return self._json({"ok": True, "config": saved})

        if path == "/api/destinations":
            if not session.project:
                return self._err("请先选择要筛查的照片文件夹")
            slots = body.get("slots")
            if not isinstance(slots, list):
                return self._err("候选文件夹格式不对")
            clean = session.project.set_destinations(slots)
            cfg = C.load()
            C.save(C.remember_destinations(cfg, [d["path"] for d in clean if d]))
            return self._json({"ok": True,
                               "destinations": public_destinations(session.project),
                               "recent_destinations": C.load().get("recent_destinations", [])})

        if path == "/api/archive-roots":
            cfg = C.load()
            cfg["archive_roots"] = validated_archive_roots(body.get("roots"), cfg)
            saved = C.save(cfg)
            DUPES.invalidate()
            return self._json({"ok": True, "archive_roots": public_archive_roots(saved)})

        if path == "/api/archived/cleanup":
            if body.get("confirm") != "queue":
                return self._err("请先确认核对并加入待删")
            expected_root = body.get("expect_root")
            if not isinstance(expected_root, str) or not expected_root:
                return self._err("请确认要清理的来源")
            return self._json(_queue_archived_cleanup(expected_root))

        if path == "/api/action":
            return self._do_action(body)

        if path == "/api/log/undo":
            return self._undo_log_event(body)

        if path == "/api/save/undo_item":
            item_id = str(body.get("id") or "")
            result = _undo_saved_item(item_id)
            # 不做整卡重扫：那会把同一批仍已搬走的照片从当前会话剔除，
            # 使它们的胶囊无法再逐张撤销。原始 files 清单可就地恢复本组状态。
            item = session.get(item_id)
            item["log"] = session.project.log_of(item_id)
            item["assign"] = session.project.assign_of(item_id)
            item["trash"] = session.project.trash_kinds(item_id)
            item["kept"] = session.project.kept_of(item_id)
            for key in ("photo_albums", "photo_fav", "synced_albums", "synced_fav"):
                item.pop(key, None)
            item.update(photo_item_state(session.project.items.get(item_id, {})))
            proof = session.project.archive_proof_of(item_id)
            if proof is not None:
                item["archive_proof"] = proof
            else:
                item.pop("archive_proof", None)
            S.refresh_item(item)
            session.note_progress()
            _sp, pending = session.save_plan()
            _tp, trash = session.trash_plan()
            with session.lock:
                items = [session.brief(i) for i in session.items]
            return self._json({"ok": True, "message": "已撤销这张照片的归类 · %d 个文件回到原位置" % result["files"],
                               "items": items, "stats": session.stats,
                               "pending": pending, "trash": trash,
                               "summary": runner.summary(),
                               "archive": session.archive_stats(),
                               "disk": volume_free(session.root)})

        if path == "/api/undo":
            rec = runner.undo()
            DUPES.invalidate()      # 撤销把文件搬回卡上，候选文件夹也变了
            if session.project:
                session.project.freed = max(0, session.project.freed - rec.get("bytes", 0))
                session.project._touch()
                session.project.invalidate_save_undo(rec.get("at"))
                session.project.add_event("undo", item=rec.get("item"), stem=rec.get("stem"),
                                          target_op="save", bytes=rec.get("bytes", 0))
            item = session.index.get(rec["item"])
            if item:
                item["log"] = [l for l in item["log"] if l.get("at") != rec["at"]]
                S.refresh_item(item)
                session.sync(item, save=False)
            session.note_progress()
            _plan, tstats = session.trash_plan()
            _sp, pending = session.save_plan()
            return self._json({"ok": True, "record": _pub(rec),
                               "item": session.brief(item) if item else None,
                               "summary": runner.summary(), "trash": tstats,
                               "pending": pending,
                               "archive": session.archive_stats(),
                               "disk": volume_free(session.root) if session.root else {}})

        if path == "/api/history/reset":
            if body.get("all"):
                HIST.reset_all()
            elif body.get("forget"):
                HIST.forget_card(str(body["forget"]))
            elif body.get("card"):
                HIST.reset_card(str(body["card"]))
            else:
                return self._err("没说要重置哪张卡")
            # 账本清零了，进度曲线也得跟着从头来 —— 它画的就是这本账，
            # 留着旧点会出现「累计归零、曲线还在半空」的自相矛盾。
            if session.project and session.root:
                if body.get("all") or HIST.card_key(session.root) in (
                        str(body.get("card") or ""), str(body.get("forget") or "")):
                    session.project.trend = []
                    session.project.trend_v = 2
                    session.note_progress()
            h = HIST.summary()
            for c in h["cards"]:
                c["human"] = human_bytes(c.get("freed", 0))
            h["totals"]["human"] = human_bytes(h["totals"]["freed"])
            return self._json({"ok": True, **h})

        if path == "/api/inspect/start":
            if inspect_job.running:
                return self._err("已经在检测了")
            if not session.items or not session.project:
                return self._err("请先选择要筛查的相册或文件夹")
            inspect_job.running = True
            inspect_job.stop = False
            inspect_job.error = ""
            inspect_job.counts = {}
            inspect_job.groups = 0
            inspect_job.failed = 0
            inspect_job.done = 0
            inspect_job.total = 0
            with session.lock:
                items = list(session.items)
                photos_only = session.photos_only
            threading.Thread(
                target=run_inspect,
                args=(items, session.project, bool(body.get("only_new")), photos_only),
                daemon=True).start()
            return self._json({"ok": True, **inspect_job.snapshot()})

        if path == "/api/inspect/cancel":
            inspect_job.stop = True
            return self._json({"ok": True, **inspect_job.snapshot()})

        if path == "/api/inspect/queue":
            return self._queue_inspection(body)

        if path == "/api/inspect/dismiss":
            if not session.project:
                return self._err("没有打开的文件夹")
            ids = body.get("ids") or ([body["id"]] if body.get("id") else [])
            n = 0
            for item_id in ids:
                if session.project.dismiss_check(item_id, save=False):
                    n += 1
                it = session.index.get(item_id)
                if it:
                    it["check"] = None
            # 「这组连拍不用再提醒了」：把整组从分组里摘掉，照片本身一根汗毛都不动
            if body.get("group"):
                session.project.drop_from_similar(ids, save=False)
                n = max(n, len(ids))
            if n:
                session.project.save()
            with session.lock:
                items = [session.brief(i) for i in session.items]
            return self._json({"ok": True, "dismissed": n, "items": items})

        if path == "/api/save":
            if body.get("expect_root", session.root) != session.root:
                raise ActionError("来源已切换，请重新确认")
            selected = "dests" in body
            if selected and not isinstance(body["dests"], list):
                raise ActionError("要保存的文件夹必须是列表")
            plan, pstats = session.save_plan(body["dests"] if selected else None)
            if not plan:
                if selected:
                    raise ActionError("请至少选择一个文件夹")
                return self._json({"ok": True, "saved": 0, "groups": 0, "bytes": 0,
                                   "human": "0 B", "failed": [], "skipped": 0,
                                   "deduplicated": 0, "renamed": 0,
                                   "pending": pstats, "summary": runner.summary(),
                                   "archive": session.archive_stats()})
            policy = str(body.get("conflict") or "")
            conflicts = _save_conflicts(plan)
            if conflicts["count"] and policy not in ("skip", "rename", "use_existing"):
                raise ActionError("发现同名文件，请先选择处理方式")

            moved_files, moved_bytes, failed, groups = 0, 0, [], 0
            skipped_files, deduplicated, renamed = 0, 0, 0
            undo_moves, undo_items = [], {}
            for g in plan:
                it = session.index.get(g["item"])
                if it is None:
                    continue
                before = _full_item_state(it)
                ok_any, completed = False, []
                try:
                    for job in g["jobs"]:
                        for file in job["files"]:
                            S.verify_file(file)
                except OSError as exc:
                    failed.append({"stem": g["stem"], "error": str(exc)})
                    continue
                prepared = _prepare_save_jobs(it, g["jobs"], policy)
                for job, ready in zip(g["jobs"], prepared):
                    if not os.path.isdir(job["dest"]):
                        failed.append({"stem": g["stem"],
                                       "error": "目标文件夹已不存在：%s" % job["label"]})
                        continue
                    if not os.access(job["dest"], os.W_OK):
                        failed.append({"stem": g["stem"],
                                       "error": "目标文件夹不可写：%s" % job["label"]})
                        continue
                    active, movable = ready["active"], ready["movable"]
                    reusable, blocked = ready["reusable"], ready["blocked"]
                    skipped_files += len(blocked)

                    records = []
                    if movable:
                        try:
                            records.append(runner.move(
                                it, movable, job["dest"], job["label"],
                                allow_rename=False, dest_names=ready["names"]))
                        except (ActionError, OSError) as e:
                            failed.append({"stem": g["stem"], "error": str(e)})
                    if reusable:
                        try:
                            records.append(runner.use_existing(
                                it, reusable, job["dest"], job["label"]))
                        except (ActionError, OSError) as e:
                            failed.append({"stem": g["stem"], "error": str(e)})

                    processed = 0
                    for rec in records:
                        it["log"].append({
                            "op": "move", "at": rec["at"], "preset": job["label"],
                            "dest": job["dest"], "slot": job["label"],
                            "kinds": sorted({f["kind"] for f in rec["files"]}),
                            "deduplicated": bool(rec.get("deduplicated")),
                        })
                        count = len(rec["files"])
                        processed += count
                        moved_files += count
                        moved_bytes += rec["bytes"]
                        renamed += sum(os.path.basename(f["origin"]) != os.path.basename(f["now"])
                                       for f in rec["files"])
                        if rec.get("deduplicated"):
                            deduplicated += count
                        ok_any = True
                        undo_moves.append(_persist_move(rec))
                        if session.project:
                            session.project.add_freed(rec["bytes"])
                    if processed == len(active) and not blocked:
                        completed.append((job["kind"], job["dest"]))
                if ok_any:
                    groups += 1
                    undo_items[it["id"]] = {"before": before}
                S.refresh_item(it)
                if selected:
                    state_changed = ok_any or bool(completed)
                    if state_changed:
                        assign = dict(it["assign"])
                        remaining = [move for move in assign["moves"]
                                     if tuple(move) not in completed]
                        if remaining:
                            assign["moves"] = remaining
                            kinds = {kind for kind, _dest in remaining}
                            for field in ("labels", "slots"):
                                if isinstance(assign.get(field), dict):
                                    assign[field] = {k: v for k, v in assign[field].items()
                                                     if k in kinds}
                            _count, assign["bytes"] = _assignment_file_count_and_bytes(
                                it, [kind for kind, _dest in remaining])
                            it["assign"] = assign
                        else:
                            it["assign"] = None
                else:
                    # 未选择文件夹时保留原行为：任一目标失败就整组保留供重试。
                    if len(completed) == len(g["jobs"]):
                        it["assign"] = None
                    state_changed = ok_any or len(completed) == len(g["jobs"])
                if state_changed and it["assign"] is None and session.project:
                    session.project.clear_assign(it["id"])
                if ok_any:
                    undo_items[it["id"]]["after"] = _marker_state(it)
                if state_changed:
                    # 落盘统一放到循环外那一次 project.save()：这里原来每处理
                    # 一组就把整份项目存档（含完整日志，实测可到 1.5 MB + fsync）
                    # 重写一遍，保存几百组时光这一项就要卡好几秒。
                    session.sync(it, save=False)
            if groups or moved_bytes:
                HIST.record(session.root, filed=groups, freed=moved_bytes)
            if session.project:
                undo = ({"type": "save", "moves": undo_moves, "items": undo_items}
                        if undo_moves else None)
                session.project.add_event("save", groups=groups, files=moved_files,
                                          bytes=moved_bytes,
                                          failed=len(failed) or None,
                                          skipped=skipped_files or None,
                                          deduplicated=deduplicated or None, undo=undo)
                session.project.save()
            DUPES.invalidate()      # 文件刚搬进候选文件夹，已归档索引作废
            session.note_progress()
            _p, pending = session.save_plan()
            _t, tstats = session.trash_plan()
            with session.lock:
                items = [session.brief(i) for i in session.items]
            return self._json({"ok": True, "saved": moved_files, "groups": groups,
                               "bytes": moved_bytes, "human": human_bytes(moved_bytes),
                               "failed": failed, "skipped": skipped_files,
                               "deduplicated": deduplicated, "renamed": renamed,
                               "items": items, "pending": pending,
                               "trash": tstats, "summary": runner.summary(),
                               "archive": session.archive_stats(),
                               "disk": volume_free(session.root) if session.root else {}})

        if path == "/api/assign/clear":
            plan, _p = session.save_plan()
            states = {}
            for g in plan:
                it = session.index.get(g["item"])
                if it:
                    before = _marker_state(it)
                    it["assign"] = None
                    S.refresh_item(it)
                    states[it["id"]] = {"before": before, "after": _marker_state(it)}
                    session.sync(it, save=False)
            if session.project:
                undo = ({"type": "bulk_item_state", "items": states} if states else None)
                session.project.add_event("assign_clear", groups=len(states), undo=undo)
            session.note_progress()
            _q, pending = session.save_plan()
            with session.lock:
                items = [session.brief(i) for i in session.items]
            return self._json({"ok": True, "items": items, "pending": pending,
                               "summary": runner.summary()})

        if path == "/api/trash/photo-assets":
            if body.get("expect_root") is not None and body["expect_root"] != session.root:
                return self._err("待删来源已变化，请重新确认")
            if C.load().get("source_kind") != "photos":
                return self._err("当前来源不是系统照片图库")
            plan, tstats = session.trash_plan()
            expect = body.get("expect_files")
            if not _expected_file_count_matches(expect, tstats["files"]):
                return self._err("待删清单已经变化，请重新确认")
            linked = _photo_assets_for_trash(plan)
            return self._json({"ok": True, "files": tstats["files"], **linked})

        if path == "/api/photos/asset-identities":
            if C.load().get("source_kind") != "photos" or not session.photos_only:
                return self._err("当前来源不是系统照片图库")
            raw_ids = body.get("ids")
            if not isinstance(raw_ids, list) or not raw_ids or len(raw_ids) > 500:
                return self._err("请选择 1–500 张系统照片")
            item_ids = []
            for value in raw_ids:
                if not isinstance(value, str) or not value or value in item_ids:
                    return self._err("照片选择已经变化，请重新选择")
                item_ids.append(value)
            linked = _photo_assets_for_items(item_ids)
            if linked["unlinked_items"] or not linked["assets"]:
                return self._err("无法确认系统相册原片身份，未执行相册归类")
            return self._json({"ok": True, **linked})

        if path == "/api/trash/confirm":
            # 复核副本至更新进度期间，来源不得切到另一张卡。
            with session.lock:
                return self._confirm_trash(body)

        if path == "/api/trash/clear":
            plan, _t = session.trash_plan()
            states = {}
            for g in plan:
                it = session.index.get(g["item"])
                if it:
                    before = _marker_state(it)
                    it["trash"] = []
                    states[it["id"]] = {"before": before, "after": _marker_state(it)}
                    session.sync(it, save=False)
            if session.project:
                undo = ({"type": "bulk_item_state", "items": states} if states else None)
                session.project.add_event("trash_clear", groups=len(states), undo=undo)
            session.note_progress()
            _p, after = session.trash_plan()
            with session.lock:
                items = [session.brief(i) for i in session.items]
            return self._json({"ok": True, "items": items, "trash": after,
                               "summary": runner.summary()})

        if path == "/api/cache/clear":
            scope = body.get("scope") or "previews"
            if scope not in ("previews", "photos_inactive", "all"):
                raise ActionError("缓存清理范围不对")
            if scope in ("previews", "all"):
                clear_cache()
            freed = _clear_inactive_photo_cache(session.root) if scope != "previews" else 0
            return self._json({"ok": True, "cache_bytes": cache_size_bytes(),
                               "photos_cache_bytes": photos_cache_size_bytes(),
                               "freed_photos_bytes": freed})

        if path == "/api/prefetch":
            ids = body.get("ids") or []
            size = body.get("size") or "view"
            if size in ("thumb", "view", "full"):
                paths = []
                for i in ids[:60]:
                    it = session.index.get(i)
                    if it:
                        paths.append(S.preview_source(it))
                engine.prefetch(paths, size)
            return self._json({"ok": True})

        if path == "/api/quit":
            threading.Timer(0.4, lambda: os._exit(0)).start()
            return self._json({"ok": True})

        return self._err("not found", 404)

    def _confirm_trash(self, body):
        expected_root = body.get("expect_root")
        if expected_root is not None and expected_root != session.root:
            return self._err("待删来源已变化，请重新确认")
        plan, tstats = session.trash_plan()
        if not plan:
            return self._err("待删清单是空的")
        # 两道闸均由服务端把关，不能只靠界面输入框。
        if (body.get("confirm") or "").strip() != "删除":
            return self._err("要彻底删除，请带上确认字样")
        expect = body.get("expect_files")
        if expect is None:
            return self._err("要彻底删除，请一并报上预期的文件数")
        if not _expected_file_count_matches(expect, tstats["files"]):
            return self._err("清单在这期间变过了（现在 %d 个文件），请重新确认"
                             % tstats["files"])
        plan, blocked = ARCHIVED.validate_trash_plan(plan, session.index, session.root)
        if not plan:
            return self._err(blocked[0]["error"] if blocked else "没有可安全删除的文件")
        mode = body.get("mode", "trash")
        if mode not in ("trash", "permanent", "photos") or (mode == "photos") != session.photos_only:
            return self._err("清理方式与来源不符")
        try:
            for group in plan:
                for file in group["files"]:
                    S.verify_file(file)
        except OSError as exc:
            return self._err("文件已变化，请重新扫描：" + str(exc))
        rec = runner.purge(plan, before_remove=ARCHIVED.check_before_remove, recycle=mode == "trash")
        rec["failed"].extend(blocked)
        if mode == "trash":
            rec["bytes"] = 0  # 在清空废纸篓之前不能计入已腾出的空间
        HIST.record(session.root, purged=rec["groups"], freed=rec["bytes"])
        if session.project:
            session.project.add_freed(rec["bytes"])
            session.project.add_event("purge", source=mode, groups=rec["groups"],
                                      files=rec["count"], bytes=rec["bytes"],
                                      failed=len(rec["failed"]) or None,
                                      stems=[g["stem"] for g in plan][:300])
        purged_ids = []
        for g in plan:
            it = session.index.get(g["item"])
            if it:
                # 只清掉真正已经消失的格式。删除失败继续留红色标记，可重试。
                previous_trash = set(it.get("trash") or [])
                S.refresh_item(it)
                _forget_archive_proof(it, previous_trash - set(it.get("trash") or []))
                session.sync(it, save=False)
                if it["status"] == "gone":
                    purged_ids.append(it["id"])
        if purged_ids and session.project:
            session.project.drop_from_similar(purged_ids, save=False)
        session.note_progress()
        _p, after = session.trash_plan()
        return self._json({"ok": True, "removed": rec["count"],
                           "groups": rec["groups"], "bytes": rec["bytes"],
                           "human": human_bytes(rec["bytes"]),
                           "failed": rec["failed"],
                           "items": [session.brief(i) for i in session.items],
                           "trash": after, "summary": runner.summary(),
                           "archive": session.archive_stats(),
                           "disk": volume_free(session.root) if session.root else {}})

    def _undo_log_event(self, body):
        """按日志事件撤销；状态不再匹配时拒绝，避免旧记录覆盖后来的决定。"""
        project = session.project
        if project is None:
            raise ActionError("还没有打开照片文件夹")
        event = project.event(str(body.get("event_id") or ""))
        if event is None:
            raise ActionError("找不到这条日志，可能是旧版本留下的记录")
        if not _event_can_undo(event):
            raise ActionError("这条操作已被后续操作改变，不能再安全撤销")

        undo = event.get("undo") or {}
        typ = undo.get("type")
        result = {"groups": 1, "files": 0, "bytes": 0}

        def restore_markers(item_id, before):
            item = session.get(item_id)
            was_kept = bool(item.get("kept"))
            item["assign"] = copy.deepcopy(before.get("assign"))
            item["trash"] = list(before.get("trash") or [])
            item["kept"] = bool(before.get("kept"))
            item["photo_albums"] = copy.deepcopy(before.get("photo_albums") or [])
            item["photo_fav"] = before.get("photo_fav")
            if "archive_proof" in before:
                item["archive_proof"] = copy.deepcopy(before["archive_proof"])
            else:
                item.pop("archive_proof", None)
            if was_kept != item["kept"]:
                HIST.record(session.root, kept=1 if item["kept"] else -1)
            S.refresh_item(item)
            session.sync(item, save=False)
            return item["stem"]

        if typ == "item_state":
            stem = restore_markers(undo.get("item") or "", undo.get("before") or {})
        elif typ == "bulk_item_state":
            states = undo.get("items") or {}
            for item_id, pair in states.items():
                restore_markers(item_id, pair.get("before") or {})
            result["groups"] = len(states)
            stem = "%d 组" % len(states)
        elif typ == "save":
            result = runner.undo_records(undo.get("moves") or [])
            DUPES.invalidate()      # 文件被搬回卡上，已归档索引作废
            project.freed = max(0, project.freed - result["bytes"])
            project._touch()
            for item_id, states in (undo.get("items") or {}).items():
                project.restore_item(item_id, states.get("before") or {})
            stem = "%d 组" % result["groups"]
        else:
            raise ActionError("这条日志没有可用的撤销信息")

        undo_event = project.add_event(
            "undo", target=event.get("id"), target_op=event.get("op"),
            stem=stem, groups=result.get("groups"), files=result.get("files"),
            bytes=result.get("bytes") or None)
        project.mark_event_undone(event, undo_event)
        if typ == "save":
            session.refresh_from_disk()
        session.note_progress()

        _sp, pending = session.save_plan()
        _tp, trash = session.trash_plan()
        with session.lock:
            items = [session.brief(i) for i in session.items]
        op_name = {"assign": "归类", "trash": "加入待删", "untrash": "移出待删",
                   "unassign": "取消归类", "assign_clear": "清空归类",
                   "trash_clear": "清空待删", "save": "保存",
                   "photo_album": "相册归类", "photo_fav": "收藏标记", "photo_reset": "重置照片标记",
                   "keep": "保留", "unkeep": "取消保留"}.get(event.get("op"), "操作")
        message = ("已撤销保存 · %d 组 / %d 个文件回到原位置" %
                   (result["groups"], result["files"])) if typ == "save" \
                  else "已撤销%s · %s" % (op_name, stem)
        # 把新产生的「撤销」事件和被撤销那条的新状态一并回给页面，
        # 页面就能只改这两行，不用把整本日志重新拉一遍、重画一次。
        def _log_row(raw):
            e = dict(raw)
            e["can_undo"] = _event_can_undo(raw)
            e["previewable"] = bool(_log_preview_source(raw, project))
            e.pop("undo", None)
            e.pop("item", None)
            if e.get("bytes"):
                e["human"] = human_bytes(e["bytes"])
            return e

        return self._json({
            "ok": True, "message": message, "items": items,
            "pending": pending, "trash": trash, "summary": runner.summary(),
            "photo_pending": session.photo_sync_plan(),
            "archive": session.archive_stats(), "disk": volume_free(session.root),
            "log_added": _log_row(undo_event),
            "log_updated": _log_row(event),
            "log_total": len(project.events),
        })

    def _commit_photo_sync(self, body):
        """原生端成功写入图库后，提交已同步标记。"""
        if not session.photos_only or not session.project:
            raise ActionError("请先打开系统照片图库")
        selected = body.get("selected_albums")
        if selected is not None:
            if not isinstance(selected, list) or any(not isinstance(key, str) for key in selected):
                raise ActionError("要同步的相册必须是相册 ID 列表")
            selected = set(selected)
        include_fav = body.get("include_fav", True)
        if not isinstance(include_fav, bool):
            raise ActionError("收藏同步选项必须是布尔值")

        changed = []
        for item, _ in session.photo_sync_entries():
            albums = item.get("photo_albums") or []
            added = {a["id"]: {"id": a["id"], "name": a["name"]} for a in albums
                     if selected is None or a["id"] in selected}
            favorite = item.get("photo_fav") if include_fav else None
            if not added and favorite is None:
                continue
            if added:
                recorded = {a["id"]: a for a in item.get("synced_albums") or []}
                recorded.update(added)
                item["synced_albums"] = list(recorded.values())
                item["photo_albums"] = [a for a in albums if a["id"] not in added]
            if favorite is not None:
                item["synced_fav"] = favorite
                item["photo_fav"] = None
            if (added or favorite is True) and not item.get("kept"):
                item["kept"] = True
                HIST.record(session.root, kept=1)
            session.sync(item, save=False)
            changed.append(item)

        if changed:
            session.project.add_event("photo_sync", groups=len(changed))
            session.note_progress(changed)
        _tp, trash = session.trash_plan()
        return self._json({"ok": True, "groups": len(changed),
                           "items": [session.brief(i) for i in session.items],
                           "photo_pending": session.photo_sync_plan(), "trash": trash,
                           "summary": runner.summary(), "archive": session.archive_stats()})

    def _do_action(self, body):
        cfg = C.load()
        item = session.get(body.get("id") or "")
        op = body.get("op")

        if op in ("keep", "unkeep"):
            rec = self._keep_photo(item, keep=op == "keep")
        elif op in ("photo_album", "photo_fav", "photo_reset"):
            rec = self._stage_photo(item, op, body, cfg)
        elif op == "route":
            if item.get("kept"):
                raise ActionError("请先取消保留，再归类这张照片")
            rec = self._route_to_destination(item, body, cfg)
        elif op == "preset":
            if item.get("kept"):
                raise ActionError("请先取消保留，再归类这张照片")
            rec = self._apply_preset(item, body, cfg)
        elif op == "trash":
            if item.get("kept") and not session.photos_only:
                raise ActionError("请先取消保留，再排进待删")
            rec = self._mark_trash(item, body.get("scope") or cfg["scope"])
        elif op == "untrash":
            rec = self._unmark_trash(item, body.get("kinds"))
        elif op == "unassign":
            rec = self._unassign(item, body.get("kinds"))
        else:
            return self._err("未知操作")

        # note_progress 会把条目状态和进度一起落盘，避免一次按键连续写两遍
        # 完整项目 JSON；在大卡上能明显减少界面停顿。
        session.sync(item, save=False)
        card_stats = session.note_progress([item])
        _plan, tstats = session.trash_plan()
        _sp, pstats = session.save_plan()
        return self._json({"ok": True, "record": rec, "pending": pstats,
                           "photo_pending": session.photo_sync_plan(),
                           "item": session.brief(item), "stats": session.stats,
                           "summary": runner.summary(), "trash": tstats,
                           "archive": session.archive_stats(card_stats),
                           "disk": volume_free(session.root) if session.root else {}})

    # -------------------------------------------------- 筛查动作

    def _stage_photo(self, item, op, body, cfg):
        if not session.photos_only:
            raise ActionError("此操作只用于系统照片图库")
        if item.get("status") == "gone":
            raise ActionError("这张照片已经离开当前工作区")
        before = _marker_state(item)
        details = {}
        if op == "photo_album":
            slot = body.get("slot")
            if type(slot) is not int or not 0 <= slot < 4:
                raise ActionError("相册槽位不对")
            slots = cfg.get("photo_album_slots") or []
            album = slots[slot] if slot < len(slots) else None
            if album:
                ident, name = album["id"], album["name"]
            else:
                ident, name = body.get("album_id"), body.get("album_name")
                if not all(isinstance(value, str) and value.strip() for value in (ident, name)):
                    raise ActionError("这个槽位还未配置相册")
            albums = item.get("photo_albums") or []
            remaining = [a for a in albums if a["id"] != ident]
            if len(remaining) == len(albums):
                remaining.append({"slot": slot + 1, "id": ident, "name": name})
                item["trash"] = []
            item["photo_albums"] = remaining
            details = {"preset": name, "slot": slot + 1}
        elif op == "photo_fav":
            base = item.get("synced_fav")
            if base is None:
                base = bool((item.get("photo_meta") or {}).get("is_favorite"))
            current = item.get("photo_fav")
            if current is None:
                current = base
            target = body.get("favorite")
            if not isinstance(target, bool):
                target = not current
            item["photo_fav"] = None if target == base else target
            if target:
                item["trash"] = []
                item["kept"] = True
        else:
            item.update(kept=False, trash=[], photo_albums=[], photo_fav=None)
        if before["kept"] != bool(item.get("kept")):
            HIST.record(session.root, kept=1 if item["kept"] else -1)
        event = session.project.add_event(op, item=item["id"], stem=item["stem"],
            day=item.get("day") or "", **details,
            undo={"type": "item_state", "item": item["id"],
                  "before": before, "after": _marker_state(item)})
        return {"op": op, "stem": item["stem"], "at": time.time(), **details,
                "event_id": event["id"], "undoable": True}

    def _keep_photo(self, item, keep=True):
        """系统相册的可撤销保留标记；原片和工作副本都不移动。"""
        if not session.photos_only or C.load().get("source_kind") != "photos":
            raise ActionError("“保留照片”只用于系统照片图库")
        if item.get("status") == "gone":
            raise ActionError("这张照片已经离开当前工作区")
        if bool(item.get("kept")) == keep:
            return {"op": "keep" if keep else "unkeep", "stem": item["stem"],
                    "at": time.time(), "undoable": False}
        before = _marker_state(item)
        was_kept = bool(item.get("kept"))
        item["kept"] = keep
        if item["kept"]:
            item["assign"] = None
            item["trash"] = []
        else:
            # K/绿色撤回也要恢复保留前的待删/归类选择，不只移除绿色标记。
            previous = next((event for event in reversed(session.project.events)
                             if event.get("item") == item["id"] and
                             event.get("op") == "keep" and not event.get("undone")), None)
            restore = ((previous or {}).get("undo") or {}).get("before") or {}
            item["assign"] = copy.deepcopy(restore.get("assign"))
            item["trash"] = list(restore.get("trash") or [])
        HIST.record(session.root, kept=-1 if was_kept else 1)
        project = session.project
        event = project.add_event("unkeep" if was_kept else "keep",
            item=item["id"], stem=item["stem"], day=item.get("day") or "",
            undo={"type": "item_state", "item": item["id"],
                  "before": before, "after": _marker_state(item)})
        return {"op": "unkeep" if was_kept else "keep", "stem": item["stem"],
                "at": time.time(), "event_id": event["id"], "undoable": True}

    def _route_to_destination(self, item, body, cfg):
        """按 1/2/3/4 槽自身的格式规则暂存归类，不立即动磁盘。"""
        kinds = body.get("kinds")
        if kinds is not None:
            kinds = _format_kinds(kinds)
        if not session.project:
            raise ActionError("请先打开要筛查的照片文件夹")
        slot_index = -1
        try:
            slot_index = int(body.get("slot", -1))
            destination = (session.project.destinations[slot_index]
                           if 0 <= slot_index < 4 else None)
        except (ValueError, TypeError, IndexError):
            destination = None
        if not destination:
            raise ActionError("候选文件夹 %s 还没有设置" % (slot_index + 1))
        dest = destination["path"]
        if not os.path.isdir(dest):
            raise ActionError("目标文件夹已不存在，请重新指定：%s" % destination["name"])
        if not os.access(dest, os.W_OK):
            raise ActionError("目标文件夹不可写：%s" % destination["name"])

        # 2.1 起归类范围属于候选槽本身；全局 B/J/R 只控制待删范围。
        scope = destination.get("scope") or "both"
        if scope not in ("both", "jpg", "raw"):
            raise ActionError("处理范围不对")
        if kinds is None:
            selected = []
            if scope in ("both", "jpg") and (item["jpg"] or item["video"]):
                selected.append("jpg")
            if scope in ("both", "raw") and item["raw"]:
                selected.append("raw")
            if not selected:
                word = "文件" if scope == "both" else scope.upper()
                raise ActionError("这一组没有 %s 可以归类" % word)
        else:
            if scope != "both" and any(k != scope for k in kinds):
                raise ActionError("「%s」只收 %s" % (destination["name"], scope.upper()))
            for kind in kinds:
                files = (item["jpg"] or item["video"]) if kind == "jpg" else item["raw"]
                if not files:
                    raise ActionError("这一组没有 %s 可以归类" % kind.upper())
            selected = kinds

        source_dirs = {
            os.path.abspath(os.path.dirname(f["path"]))
            for kind in selected
            for f in ((item["jpg"] + item["video"]) if kind == "jpg" else item[kind])
        }
        if source_dirs and source_dirs == {os.path.abspath(dest)}:
            raise ActionError("目标文件夹就是照片当前所在的位置")

        before = _marker_state(item)
        moves, labels, slots = _assignment_maps(item.get("assign"))
        for kind in selected:
            moves[kind] = dest
            labels[kind] = destination["name"]
            slots[kind] = slot_index + 1

        # 附属文件只在所有主文件最终进入同一个目录时跟随；去向不同就安全地留在原处。
        moves.pop("sidecar", None)
        labels.pop("sidecar", None)
        slots.pop("sidecar", None)
        needed = []
        if item["jpg"] or item["video"]:
            needed.append("jpg")
        if item["raw"]:
            needed.append("raw")
        if (cfg.get("move_sidecars", True) and item["sidecar"] and needed and
                all(k in moves for k in needed) and
                len({moves[k] for k in needed}) == 1):
            leader = needed[0]
            moves["sidecar"] = moves[leader]
            labels["sidecar"] = labels.get(leader, destination["name"])
            slots["sidecar"] = slots.get(leader, slot_index + 1)

        # 同一文件不能既待保存又待删：本次路由的范围以最新决定为准。
        clear_trash = set()
        if "jpg" in selected:
            clear_trash.update(("jpg", "video"))
        if "raw" in selected:
            clear_trash.add("raw")
        if "sidecar" in moves:
            clear_trash.add("sidecar")
        item["trash"] = [k for k in item["trash"] if k not in clear_trash]
        if _release_orphan_sidecar(item):
            clear_trash.add("sidecar")
        _forget_archive_proof(item, clear_trash)

        now = time.time()
        item["assign"] = _build_assignment(item, moves, labels, slots, now)
        S.refresh_item(item)
        after = _marker_state(item)
        event = None
        if session.project:
            _count, nbytes = _assignment_file_count_and_bytes(
                item, {k: moves[k] for k in selected})
            event = session.project.add_event(
                "assign", item=item["id"], stem=item["stem"], day=item.get("day"),
                preset=destination["name"], kinds=selected,
                dests=[destination["name"]], bytes=nbytes,
                slot=slot_index + 1,
                undo={"type": "item_state", "item": item["id"],
                      "before": before, "after": after})
        _count, selected_bytes = _assignment_file_count_and_bytes(
            item, {k: dest for k in selected})
        return {"op": "assign", "preset": destination["name"],
                "stem": item["stem"], "at": now, "moved": [],
                "bytes": selected_bytes, "human": human_bytes(selected_bytes),
                "kinds": selected, "slot": slot_index + 1,
                "event_id": event.get("id") if event else "",
                "undoable": bool(event), "dest": dest}

    def _apply_preset(self, item, body, cfg):
        """归类只是记一笔「这一组该去哪」，文件原地不动。
        真正搬走要等你按保存 —— 退出时也会问一次。"""
        presets = cfg["presets"]
        try:
            preset = presets[int(body.get("preset", -1))]
        except (ValueError, TypeError, IndexError):
            raise ActionError("这个归类不存在")

        before = _marker_state(item)
        moves, trash_kinds = plan_preset(item, preset,
                                         bool(cfg.get("move_sidecars", True)))
        if not moves and not trash_kinds:
            raise ActionError("「%s」对这一组没有可做的事" % preset["name"])
        for dest, files, label in moves:
            if not dest:
                raise ActionError("「%s」还没设置文件夹" % preset["name"])

        now = time.time()
        plan_moves, nbytes, kinds = [], 0, []
        for dest, files, label in moves:
            kind = files[0]["kind"] if files else "jpg"
            kind = "jpg" if kind in ("jpg", "video") else kind
            plan_moves.append([kind, dest])
            nbytes += sum(f["size"] for f in files)
            kinds.append(kind)
        item["assign"] = ({"preset": preset["name"], "at": now,
                           "moves": plan_moves, "bytes": nbytes}
                          if plan_moves else None)

        marked = []
        if trash_kinds:
            marked = [k for k in trash_kinds if k != "sidecar"]
            for k in trash_kinds:
                if k not in item["trash"]:
                    item["trash"].append(k)

        S.refresh_item(item)
        after = _marker_state(item)
        if session.project:
            session.project.add_event(
                "assign", item=item["id"], stem=item["stem"], day=item.get("day"),
                preset=preset["name"], kinds=kinds,
                dests=[os.path.basename(d.rstrip("/")) for _k, d in plan_moves],
                bytes=nbytes, trashed=marked or None,
                undo={"type": "item_state", "item": item["id"],
                      "before": before, "after": after})
        return {"op": "assign", "preset": preset["name"], "stem": item["stem"],
                "at": now, "moved": [], "bytes": nbytes, "human": human_bytes(nbytes),
                "trashed": marked, "undoable": False,
                "dest": plan_moves[0][1] if plan_moves else ""}

    def _queue_inspection(self, body):
        """Revalidate the reviewed set under the source lock; one event, one undo."""
        project = session.project
        if not project or body.get("expect_root") != session.root:
            raise ActionError("来源已切换，请重新预览")
        ids, scope, best = body.get("ids"), body.get("scope"), body.get("best")
        if (not isinstance(ids, list) or not ids or not all(isinstance(i, str) for i in ids)
                or len(set(ids)) != len(ids) or scope not in ("both", "jpg", "raw")
                or (session.photos_only and scope != "both")):
            raise ActionError("待复核范围无效")
        if best:
            keep = session.get(best)
            if keep.get("trash") or keep["status"] == "gone" or not any(
                    g and g[0] == best and set(ids).issubset(g[1:]) and best not in ids
                    for g in project.similar):
                raise ActionError("推荐照片或分组已变化，请先复核")
        targets = [session.get(i) for i in ids]
        for it in targets:
            meta = it.get("photo_meta") or {}
            if (it["status"] == "gone" or it.get("kept") or it.get("assign")
                    or it.get("trash") or it.get("log") or it.get("photo_albums")
                    or it.get("synced_albums") or it.get("photo_fav") is not None
                    or it.get("synced_fav") or meta.get("is_favorite") or meta.get("albums")
                    or not scope_kinds(it, scope) or (not best and not it.get("check"))):
                raise ActionError("照片标记或检测结果已变化，本批未排入待删")
        for it in targets + ([keep] if best else []):
            for key in ("jpg", "raw", "video", "sidecar"):
                for f in it[key]:
                    try:
                        S.verify_file(f)
                    except OSError as exc:
                        raise ActionError("文件已变化，请重新扫描") from exc
        states = {}
        for it in targets:
            before = _marker_state(it)
            self._mark_trash(it, scope, record=False)
            states[it["id"]] = {"before": before, "after": _marker_state(it)}
            session.sync(it, save=False)
        event = project.add_event("trash", source="inspect", groups=len(states),
                                  undo={"type": "bulk_item_state", "items": states})
        session.note_progress(changed=targets)
        return self._json({"ok": True, "event_id": event["id"], "groups": len(states),
                           "items": [session.brief(i) for i in session.items],
                           "trash": session.trash_plan()[1], "archive": session.archive_stats()})

    def _mark_trash(self, item, scope, record=True):
        before = _marker_state(item)
        if scope not in ("both", "jpg", "raw"):
            raise ActionError("范围不对")
        kinds = scope_kinds(item, scope)
        if not kinds:
            raise ActionError("这一组没有 %s 可以排队" %
                              ("文件" if scope == "both" else scope.upper()))
        cfg = C.load()
        if cfg.get("move_sidecars", True) and item["sidecar"]:
            remaining = [k for k in ("jpg", "raw", "video")
                         if item[k] and k not in kinds]
            if not remaining and "sidecar" not in kinds:
                kinds.append("sidecar")
        added = [k for k in kinds if k not in item["trash"]]
        if not added:
            raise ActionError("这一组已经在待删清单里")

        # 最新的待删决定覆盖同类别的暂存归类，避免保存后又删除同一文件。
        moves, labels, slots = _assignment_maps(item.get("assign"))
        drop = set(kinds)
        if "video" in drop:
            drop.add("jpg")
        if drop & {"jpg", "raw", "video"}:
            drop.add("sidecar")
        for kind in drop:
            moves.pop(kind, None)
            labels.pop(kind, None)
            slots.pop(kind, None)
        item["assign"] = _build_assignment(item, moves, labels, slots)
        if session.photos_only:
            item.update(kept=False, photo_albums=[], photo_fav=None)
            if before["kept"]:
                HIST.record(session.root, kept=-1)
        item["trash"] += added
        size = sum(f["size"] for k in item["trash"] for f in item[k])
        after = _marker_state(item)
        event = None
        if record and session.project:
            event = session.project.add_event(
                "trash", item=item["id"], stem=item["stem"], day=item.get("day"),
                kinds=[k for k in added if k != "sidecar"], bytes=size,
                undo={"type": "item_state", "item": item["id"],
                      "before": before, "after": after})
        return {"op": "trash", "stem": item["stem"], "at": time.time(),
                "kinds": [k for k in item["trash"] if k != "sidecar"],
                "bytes": size, "human": human_bytes(size), "undoable": True,
                "event_id": event.get("id") if event else ""}

    def _unassign(self, item, kinds=None):
        if kinds is not None:
            kinds = _format_kinds(kinds)
            moves, labels, slots = _assignment_maps(item.get("assign"))
            for kind in kinds:
                if kind not in moves:
                    raise ActionError("%s 还没有归类" % kind.upper())
        before = _marker_state(item)
        asg = item.get("assign")
        if not asg:
            raise ActionError("这一组还没有归类")
        if kinds is None:
            item["assign"] = None
        else:
            for kind in kinds + ["sidecar"]:
                moves.pop(kind, None)
                labels.pop(kind, None)
                slots.pop(kind, None)
            # 和归类时一样，所有主文件都去同一目录，附属文件才跟随。
            needed = []
            if item["jpg"] or item["video"]:
                needed.append("jpg")
            if item["raw"]:
                needed.append("raw")
            if (C.load().get("move_sidecars", True) and item["sidecar"] and needed and
                    all(k in moves for k in needed) and
                    len({moves[k] for k in needed}) == 1):
                leader = needed[0]
                moves["sidecar"] = moves[leader]
                labels["sidecar"] = labels.get(leader)
                slots["sidecar"] = slots.get(leader)
            item["assign"] = _build_assignment(item, moves, labels, slots)
        after = _marker_state(item)
        event = None
        if session.project:
            if item["assign"] is None:
                session.project.clear_assign(item["id"])
            event = session.project.add_event(
                "unassign", item=item["id"], stem=item["stem"],
                day=item.get("day"), preset=asg.get("preset"), kinds=kinds,
                undo={"type": "item_state", "item": item["id"],
                      "before": before, "after": after})
        S.refresh_item(item)
        rec = {"op": "unassign", "stem": item["stem"], "at": time.time(),
               "preset": asg.get("preset", ""), "bytes": 0, "human": "",
               "undoable": False}
        if kinds is not None:
            rec.update(kinds=kinds, event_id=event.get("id") if event else "", undoable=True)
        return rec

    def _unmark_trash(self, item, kinds):
        before = _marker_state(item)
        if not item["trash"]:
            raise ActionError("这一组本来就不在待删清单里")
        if kinds:
            item["trash"] = [k for k in item["trash"] if k not in kinds]
            _release_orphan_sidecar(item)
        else:
            item["trash"] = []
        _forget_archive_proof(item, set(before["trash"]) - set(item["trash"]))
        after = _marker_state(item)
        if session.project:
            session.project.add_event(
                "untrash", item=item["id"], stem=item["stem"], day=item.get("day"),
                undo={"type": "item_state", "item": item["id"],
                      "before": before, "after": after})
        return {"op": "untrash", "stem": item["stem"], "at": time.time(),
                "kinds": list(item["trash"]), "bytes": 0, "human": "",
                "undoable": False}


def _preview_rev(item):
    """这一组当前用来出预览的那个文件的身份指纹（路径 + 修改时间 + 大小）。"""
    src = S.preview_source(item)
    if not src:
        return "0"
    try:
        st = os.stat(src)
    except OSError:
        return "0"
    raw = "%s|%s|%s|%s" % (src, st.st_mtime_ns, st.st_size, PREVIEW_VERSION)
    return hashlib.sha1(raw.encode("utf-8")).hexdigest()[:10]


def _pub(rec):
    return {"op": rec["op"], "stem": rec["stem"], "at": rec["at"],
            "dest": rec.get("dest", ""), "slot": rec.get("slot", ""),
            "bytes": rec.get("bytes", 0), "human": human_bytes(rec.get("bytes", 0)),
            "files": [f["name"] for f in rec["files"]],
            "undoable": rec.get("undoable", False)}



def main():
    # The private stdout pipe is inherited from the native host.
    httpd = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    httpd.daemon_threads = True
    parent = os.getppid()
    def watch_host():
        while os.getppid() == parent and parent != 1:
            time.sleep(1)
        httpd.shutdown()
    threading.Thread(target=watch_host, daemon=True).start()
    print("http://127.0.0.1:%d/?t=%s" % (httpd.server_port, TOKEN), flush=True)
    with httpd:
        httpd.serve_forever()


if __name__ == "__main__":
    main()
