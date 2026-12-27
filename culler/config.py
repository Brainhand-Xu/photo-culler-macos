# -*- coding: utf-8 -*-
"""配置持久化。放在 App Support，跟 SD 卡无关。"""
import json
import os
import tempfile
import threading

CONFIG_DIR = os.path.expanduser("~/Library/Application Support/PhotoCullerPublic")
CONFIG_PATH = os.path.join(CONFIG_DIR, "config.json")

# 一条归类预设说明这一组的 JPG 和 RAW 各自该去哪：
#   move  搬到指定文件夹      keep  留在原处不动      trash 排进计划删除
PRESET_ACTIONS = ("move", "keep", "trash")

DEFAULTS = {
    "source": "",
    "source_kind": "folder",    # folder | photos（Photos 导入的受控工作副本）
    "source_name": "",          # Photos 来源在顶栏显示的友好名称
    "photo_batch": {},           # 当前系统相册批次、游标和续接位置
    "photo_batches": {},         # 分相册保存批次游标
    "photo_album_slots": [None, None, None, None],  # Photos 数字键 1–4 的候选相册
    "archive_roots": [None, None],  # 两个跨地区的归档根目录，与四个归类槽分开
    "presets": [
        {"name": "直出可用", "hint": "JPG 已经够好，不用再修",
         "jpg": {"do": "move", "path": ""}, "raw": {"do": "keep", "path": ""}},
        {"name": "要修", "hint": "留 RAW 回去后期",
         "jpg": {"do": "keep", "path": ""}, "raw": {"do": "move", "path": ""}},
    ],
    "scope": "both",            # 加入计划删除时作用于 both | jpg | raw
    "auto_advance": True,
    "view": "cull",             # cull | overview | trash
    "sort": "name",             # name | time | size
    "filter": "all",            # 胶片条：all 全部 | todo 未决定 | decided 已决定
    "move_sidecars": True,
    "overview_group": "day",    # day | place
    "day_range": ["", ""],      # 只看这段拍摄日（含两端），空串表示不限
    "recent_sources": [],
    "recent_destinations": [],  # 最近用过的归类文件夹，管理候选项时快速复用
    "place_radius": 350,        # 按地点聚类的半径（米）
}

_lock = threading.Lock()


def load():
    cfg = dict(DEFAULTS)
    try:
        with open(CONFIG_PATH, "r", encoding="utf-8") as f:
            saved = json.load(f)
        if isinstance(saved, dict):
            cfg.update({k: v for k, v in saved.items() if k in DEFAULTS})
    except Exception:
        pass
    cfg["presets"] = _clean_presets(cfg.get("presets"))
    r = cfg.get("day_range")
    cfg["day_range"] = [str(r[0]), str(r[1])] if isinstance(r, list) and len(r) == 2 \
        else ["", ""]
    rd = cfg.get("recent_destinations")
    cfg["recent_destinations"] = [
        os.path.abspath(os.path.expanduser(str(p))) for p in (rd or [])
        if isinstance(p, str) and p.strip()
    ][:12]
    cfg["photo_album_slots"] = _clean_photo_album_slots(
        cfg.get("photo_album_slots"))
    cfg["archive_roots"] = clean_archive_roots(cfg.get("archive_roots"))
    cfg["photo_batch"] = _clean_single_photo_batch(cfg.get("photo_batch"))
    cfg["photo_batches"] = _clean_photo_batches(cfg.get("photo_batches"))
    return cfg


def _clean_single_photo_batch(batch):
    if not isinstance(batch, dict):
        return {}
    out = {
        k: batch[k] for k in ("album_id", "album_name", "path", "last_asset_id",
                              "head_asset_id", "refresh_anchor_id", "refresh_after_id",
                              "refresh_pending", "batch_start", "batch_count", "batch_size",
                              "next_offset", "total", "has_more", "refill_at")
        if k in batch and isinstance(batch[k], (str, int, bool))
    }
    for key, expected in (("time_scope", str), ("local_only", bool), ("skipped_cloud", int)):
        value = batch.get(key)
        if isinstance(value, expected) and not (key == "skipped_cloud" and isinstance(value, bool)):
            out[key] = value
    return out


def _clean_photo_batches(raw):
    out = {}
    if isinstance(raw, dict):
        for key, value in raw.items():
            if isinstance(key, str) and key.strip() and len(key) <= 160:
                batch = _clean_single_photo_batch(value)
                if batch:
                    out[key] = batch
                    if len(out) == 24:
                        break
    return out


def clean_archive_roots(raw):
    """清洗固定两个归档根槽；空槽保留，防止第二个根变成第一个。"""
    out = []
    values = raw if isinstance(raw, list) else []
    for value in values[:2]:
        path = value.get("path") if isinstance(value, dict) else None
        if not isinstance(path, str) or not path.strip() or "\x00" in path:
            out.append(None)
            continue
        try:
            path = os.path.abspath(os.path.expanduser(path.strip()))
        except (OSError, ValueError):
            out.append(None)
            continue
        name = value.get("name")
        name = name.strip() if isinstance(name, str) else ""
        name = (name or os.path.basename(path.rstrip(os.sep)) or path)[:32]
        out.append({"name": name, "path": path})
    return (out + [None] * 2)[:2]


def _clean_photo_album_slots(raw):
    """只保留四个可持久化的 Photos 相册引用，不相信前端附带的其它字段。"""
    out = []
    values = raw if isinstance(raw, list) else []
    for value in values[:4]:
        if not isinstance(value, dict):
            out.append(None)
            continue
        identifier = str(value.get("id") or "").strip()
        name = str(value.get("name") or "").strip()[:80]
        out.append({"id": identifier, "name": name or "未命名相册"}
                   if identifier else None)
    return (out + [None] * 4)[:4]


def _clean_presets(raw):
    """补全 / 校正归类预设，最多 8 条。"""
    out = []
    for i, p in enumerate((raw or [])[:8]):
        if not isinstance(p, dict):
            continue
        rule = {}
        for kind in ("jpg", "raw"):
            r = p.get(kind) if isinstance(p.get(kind), dict) else {}
            do = r.get("do") if r.get("do") in PRESET_ACTIONS else "keep"
            rule[kind] = {"do": do, "path": str(r.get("path") or "")}
        out.append({
            "name": str(p.get("name") or "归类 %d" % (i + 1))[:16],
            "hint": str(p.get("hint") or "")[:40],
            "jpg": rule["jpg"], "raw": rule["raw"],
        })
    return out or [dict(p) for p in DEFAULTS["presets"]]


def save(cfg):
    with _lock:
        os.makedirs(CONFIG_DIR, exist_ok=True)
        clean = {k: v for k, v in cfg.items() if k in DEFAULTS}
        clean["photo_album_slots"] = _clean_photo_album_slots(
            clean.get("photo_album_slots"))
        clean["archive_roots"] = clean_archive_roots(clean.get("archive_roots"))
        if "photo_batch" in clean:
            clean["photo_batch"] = _clean_single_photo_batch(clean["photo_batch"])
        clean["photo_batches"] = _clean_photo_batches(clean.get("photo_batches"))
        fd, tmp = tempfile.mkstemp(dir=os.path.dirname(CONFIG_PATH) or ".",
                                   prefix=os.path.basename(CONFIG_PATH) + ".",
                                   suffix=".tmp")
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                json.dump(clean, f, ensure_ascii=False, indent=2)
                f.flush()
                os.fsync(f.fileno())
            os.replace(tmp, CONFIG_PATH)
        except Exception:
            try:
                os.unlink(tmp)
            except OSError:
                pass
            raise
    return clean


def remember_source(cfg, path):
    recent = [p for p in cfg.get("recent_sources", []) if p != path]
    recent.insert(0, path)
    cfg["recent_sources"] = recent[:8]
    return cfg


def remember_destinations(cfg, paths):
    recent = list(cfg.get("recent_destinations") or [])
    for path in reversed([p for p in paths if p]):
        path = os.path.abspath(os.path.expanduser(path))
        recent = [p for p in recent if p != path]
        recent.insert(0, path)
    cfg["recent_destinations"] = recent[:12]
    return cfg
