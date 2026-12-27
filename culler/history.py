# -*- coding: utf-8 -*-
"""跨会话、跨存储卡的累计账本。

为什么不能从当前条目算：照片一旦归类或删除就离开了卡，下次扫描时它们
已经不在了，`Project.reconcile()` 会把记录清掉 —— 于是"处理了多少张"每次
重开都归零。所以这里单独记一本流水账，只增不减，跟卡上还剩什么无关。

一份全局文件，按卡分组，同时留一份按天的汇总用来画图。

存储布局（4.0-beta.14 起）：
  history.json            每张卡的累计数字、逐日流水、拍摄日进度的聚合结果
  progress/<卡>.json      这张卡逐组的拍摄日与最终状态（明细账）

明细账以前直接塞在 history.json 里。有人误把整块系统盘当来源打开过一次，
二十多万条明细就永远留在了这份全局文件中 —— 而每按一次键都要把它完整读两遍、
再完整写一遍，账本越大越卡。现在明细按卡拆开，只在处理那张卡时才读写；
history.json 只放聚合后的小数字，并在内存里按文件签名缓存。
"""
import copy
import hashlib
import json
import os
import shutil
import tempfile
import threading
import time

from .config import CONFIG_DIR

HISTORY_PATH = os.path.join(CONFIG_DIR, "history.json")
_lock = threading.Lock()

# 内存缓存：同一个进程里账本只有本模块会写，按「路径 + 修改时间 + 大小 + inode」
# 判断磁盘上的文件有没有被别人换过，没变就直接用内存里那份，不再重复解析。
_cache = {"path": None, "sig": None, "data": None}
# 明细账只缓存最近用过的一两张卡；大账本不常驻内存。
_ledger_cache = {}
_LEDGER_CACHE_MAX = 2


def _progress_dir():
    # 跟着 HISTORY_PATH 走：测试会把它改到临时目录，明细账也必须一起过去，
    # 绝不能落到用户真实的 App Support 里。
    return os.path.join(os.path.dirname(HISTORY_PATH) or ".", "progress")


def _ledger_path(key):
    return os.path.join(_progress_dir(), "%s.json" % key)


def _sig(path):
    try:
        st = os.stat(path)
    except OSError:
        return None
    return (st.st_mtime_ns, st.st_size, st.st_ino)


def _quarantine(path):
    """保留损坏文件现场，避免后续保存用空内容把它覆盖掉。"""
    if not os.path.isfile(path):
        return
    stamp = "%s-%06d" % (time.strftime("%Y%m%d-%H%M%S"),
                          time.time_ns() % 1000000)
    stem = path[:-5] if path.endswith(".json") else path
    try:
        os.replace(path, "%s.corrupt-%s.json" % (stem, stamp))
    except OSError:
        pass


def _quarantine_bad_history():
    _quarantine(HISTORY_PATH)


def _write_json(path, payload):
    """原子写入：独立临时文件 → fsync → rename。成功返回 True。"""
    os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
    tmp = None
    try:
        fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path) or ".",
                                   prefix=os.path.basename(path) + ".",
                                   suffix=".tmp")
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            # json.dump 会拆成大量小写入；先编码成一块再写。
            f.write(json.dumps(payload, ensure_ascii=False, separators=(",", ":")))
            f.flush()
            os.fsync(f.fileno())
        os.replace(tmp, path)
        return True
    except OSError:
        if tmp:
            try:
                os.unlink(tmp)
            except OSError:
                pass
        return False


def card_key(root):
    return hashlib.sha1(os.path.abspath(root).encode("utf-8")).hexdigest()[:16]


def _blank_card(root):
    return {"root": os.path.abspath(root), "label": _label_for(root),
            "first": time.time(), "last": time.time(), "sessions": 0,
            "filed": 0, "purged": 0, "kept": 0, "freed": 0, "checked": 0,
            "daily": {}}          # 实际在哪一天操作（归类 / 删除 / 预检）


def _label_for(root):
    """给卡起个人能认的名字：/Volumes/Untitled/DCIM → Untitled/DCIM"""
    parts = [p for p in os.path.abspath(root).split(os.sep) if p]
    if len(parts) >= 2 and parts[0] == "Volumes":
        return "/".join(parts[1:3])
    return "/".join(parts[-2:]) if len(parts) >= 2 else (parts[-1] if parts else root)


def _today():
    return time.strftime("%Y-%m-%d")


def _day_entry(card, day):
    """取得一张卡某一天的记录，并兼容 3.0 以前缺少的字段。"""
    daily = card.setdefault("daily", {})
    if not isinstance(daily, dict):
        daily = card["daily"] = {}
    row = daily.setdefault(day, {})
    if not isinstance(row, dict):
        row = daily[day] = {}
    for key in ("filed", "purged", "kept", "freed", "checked", "sessions"):
        try:
            row[key] = int(row.get(key, 0))
        except (TypeError, ValueError):
            row[key] = 0
    return row


# ------------------------------------------------------------ 明细账

def _clean_ledger(raw):
    if not isinstance(raw, dict):
        return {}
    return {str(k): v for k, v in raw.items() if isinstance(v, dict)}


def _remember_ledger(path, sig, items):
    _ledger_cache.pop(path, None)
    _ledger_cache[path] = (sig, items)
    while len(_ledger_cache) > _LEDGER_CACHE_MAX:
        _ledger_cache.pop(next(iter(_ledger_cache)))


def _load_ledger(key):
    path = _ledger_path(key)
    sig = _sig(path)
    hit = _ledger_cache.get(path)
    if hit is not None and hit[0] == sig:
        return hit[1]
    items = {}
    if sig is not None:
        try:
            with open(path, "r", encoding="utf-8") as f:
                raw = json.load(f)
            if not isinstance(raw, dict):
                raise ValueError("明细账顶层不是对象")
            items = _clean_ledger(raw.get("items"))
        except FileNotFoundError:
            sig = None
        except Exception:
            _quarantine(path)
            sig = None
    _remember_ledger(path, sig, items)
    return items


def _save_ledger(key, root, items):
    path = _ledger_path(key)
    ok = _write_json(path, {"root": os.path.abspath(root) if root else "",
                            "items": items})
    if ok:
        _remember_ledger(path, _sig(path), items)
    else:
        _ledger_cache.pop(path, None)
    return ok


def _drop_ledger(key):
    path = _ledger_path(key)
    _ledger_cache.pop(path, None)
    try:
        os.remove(path)
    except OSError:
        pass


def _summarize_ledger(ledger):
    """把逐组明细聚合成「卡内进度 + 每个拍摄日的进度」。"""
    days = {}
    counts = {"total": 0, "filed": 0, "trash": 0, "done": 0, "left": 0}
    for item in (ledger or {}).values():
        if not isinstance(item, dict):
            continue
        state = item.get("state") if item.get("state") in (
            "pending", "filed", "trash", "done") else "pending"
        day = str(item.get("day") or "未知日期")
        row = days.setdefault(day, {"day": day, "total": 0, "filed": 0,
                                    "trash": 0, "done": 0, "left": 0})
        row["total"] += 1
        counts["total"] += 1
        if state == "pending":
            row["left"] += 1
            counts["left"] += 1
        else:
            row["done"] += 1
            counts["done"] += 1
            if state in ("filed", "trash"):
                row[state] += 1
                counts[state] += 1
    for row in days.values():
        row["pct"] = round(row["done"] * 100 / row["total"]) if row["total"] else 0
    counts["pct"] = round(counts["done"] * 100 / counts["total"]) \
        if counts["total"] else 0
    counts["days"] = sorted(days.values(), key=lambda row: row["day"])
    return counts


def _backup_before_split():
    """迁移前把旧账本原样留一份。只做一次；已有备份就不覆盖。"""
    backup = os.path.join(os.path.dirname(HISTORY_PATH) or ".",
                          "history.backup-before-split.json")
    if os.path.exists(backup) or not os.path.isfile(HISTORY_PATH):
        return True
    try:
        shutil.copy2(HISTORY_PATH, backup)
        return True
    except OSError:
        return False


def _migrate_inline_ledgers(data):
    """旧版把逐组明细放在 history.json 里；搬到 progress/ 下各自的文件。

    先原样备份旧账本，再写明细文件，写成功了才从全局账本里摘掉 —— 任何一步
    失败都保持原样，下次启动再试，不丢数据。返回是否改动了 data。"""
    if not any("progress_items" in card for card in data["cards"].values()):
        return False
    if not _backup_before_split():
        return False
    changed = False
    for key, card in data["cards"].items():
        if "progress_items" not in card:
            continue
        inline = _clean_ledger(card.get("progress_items"))
        merged = dict(inline)
        # 理论上迁移前不会已有明细文件；万一有，以文件里（更新的）状态为准。
        merged.update(_load_ledger(key))
        if not _save_ledger(key, card.get("root") or "", merged):
            continue
        # 迁移只是搬家，不代表马上要用；大明细（例如误扫整盘留下的几十万条）
        # 不要借着迁移常驻内存，等真正打开那张卡时再读。
        _ledger_cache.pop(_ledger_path(key), None)
        card.pop("progress_items", None)
        card["progress_summary"] = _summarize_ledger(merged)
        changed = True
    return changed


# ------------------------------------------------------------ 总账读写

def _read_disk():
    try:
        with open(HISTORY_PATH, "r", encoding="utf-8") as f:
            data = json.load(f)
    except FileNotFoundError:
        data = {}
    except Exception:
        _quarantine_bad_history()
        data = {}
    if not isinstance(data, dict):
        _quarantine_bad_history()
        data = {}
    data.setdefault("started", time.time())
    if not isinstance(data.get("cards"), dict):
        data["cards"] = {}
    else:
        # 单张卡的记录也必须是对象，否则 summary() 里的 c.get() 会崩。
        data["cards"] = {key: value for key, value in data["cards"].items()
                         if isinstance(value, dict)}
    if not isinstance(data.get("daily"), dict):
        data["daily"] = {}
    if _migrate_inline_ledgers(data):
        _save_locked(data)
    return data


def _data():
    """调用方必须已持有 _lock。返回缓存的账本（可就地修改后 _save_locked）。"""
    sig = _sig(HISTORY_PATH)
    if (_cache["data"] is not None and _cache["path"] == HISTORY_PATH
            and _cache["sig"] == sig):
        return _cache["data"]
    data = _read_disk()
    _cache.update(path=HISTORY_PATH, sig=_sig(HISTORY_PATH), data=data)
    return data


def _save_locked(data):
    ok = _write_json(HISTORY_PATH, data)
    if ok:
        _cache.update(path=HISTORY_PATH, sig=_sig(HISTORY_PATH), data=data)
    else:
        # 写失败时内存里那份可能已经被改过，作废缓存，下次按磁盘为准。
        _cache.update(path=None, sig=None, data=None)
    return ok


def load():
    """读出整本账（副本）。模块内部走缓存，不经过这里。"""
    with _lock:
        return copy.deepcopy(_data())


def save(data):
    with _lock:
        return _save_locked(data)


def touch_card(root, items=0):
    """打开一张卡时叫一下：记住它、次数 +1，并保留当天的使用记录。"""
    with _lock:
        data = _data()
        key = card_key(root)
        card = data["cards"].setdefault(key, _blank_card(root))
        card["root"] = os.path.abspath(root)
        card["label"] = _label_for(root)
        card["last"] = time.time()
        card["sessions"] = int(card.get("sessions", 0)) + 1
        card["items_seen"] = max(int(card.get("items_seen", 0)), int(items))
        _day_entry(card, _today())["sessions"] += 1
        _save_locked(data)
        return key


def record(root, filed=0, purged=0, kept=0, freed=0, checked=0):
    """记一笔动作；Photos 的可撤销保留允许 kept 为负数。"""
    if not (filed or purged or kept or freed or checked):
        return
    with _lock:
        data = _data()
        key = card_key(root)
        card = data["cards"].setdefault(key, _blank_card(root))
        card["filed"] = int(card.get("filed", 0)) + int(filed)
        card["purged"] = int(card.get("purged", 0)) + int(purged)
        card["kept"] = int(card.get("kept", 0)) + int(kept)
        card["freed"] = int(card.get("freed", 0)) + int(freed)
        card["checked"] = int(card.get("checked", 0)) + int(checked)
        card["last"] = time.time()
        day = _day_entry(card, _today())
        day["filed"] += int(filed)
        day["purged"] += int(purged)
        day["kept"] += int(kept)
        day["freed"] += int(freed)
        day["checked"] += int(checked)
        _save_locked(data)


def sync_progress(root, rows):
    """保存一张卡当前能看到的逐组进度。

    rows 由 Session 提供，只含 id / day / state / status；可以只传发生变化的那几组。
    已经离开卡的组不会在下次扫描里出现，所以这里绝不按本次扫描做删除；否则一拔卡
    或照片搬走，历史进度就会倒退。刚完成磁盘操作、状态为 gone 的条目沿用之前的决定，
    这样删除后清掉临时待删标记也不会把红色进度误改成绿色。
    """
    if not root or not isinstance(rows, list):
        return
    with _lock:
        key = card_key(root)
        ledger = _load_ledger(key)
        changed = False
        for raw in rows:
            if not isinstance(raw, dict):
                continue
            item_id = str(raw.get("id") or "")
            if not item_id:
                continue
            # gone 表示文件刚刚搬走或删掉。此前已经记下的 filed/trash 才是
            # 用户作出的决定，不能被清理后的空临时状态覆盖。
            if raw.get("status") == "gone" and item_id in ledger:
                continue
            state = raw.get("state")
            if state not in ("pending", "filed", "trash", "done"):
                state = "pending"
            row = {"day": str(raw.get("day") or "未知日期"), "state": state}
            if ledger.get(item_id) != row:
                ledger[item_id] = row
                changed = True
        if not changed:
            return
        _save_ledger(key, root, ledger)
        data = _data()
        card = data["cards"].setdefault(key, _blank_card(root))
        card["last"] = time.time()
        card["items_seen"] = max(int(card.get("items_seen", 0)), len(ledger))
        card["progress_summary"] = _summarize_ledger(ledger)
        _save_locked(data)


def _card_progress(card):
    summary = card.get("progress_summary")
    if isinstance(summary, dict) and isinstance(summary.get("days"), list):
        return summary
    # 迁移失败时明细还留在总账里，照样能算。
    return _summarize_ledger(_clean_ledger(card.get("progress_items")))


def reset_card(key):
    """清掉某张卡的累计，连它贡献的每日数据和逐组明细一起。
    否则总计归零了、图表还留着柱子，两个数字对不上。"""
    with _lock:
        data = _data()
        card = data["cards"].get(key)
        if not card:
            return False
        data["cards"][key] = _blank_card(card.get("root", ""))
        data["cards"][key]["label"] = card.get("label", "")
        _drop_ledger(key)
        _save_locked(data)
        return True


def forget_card(key):
    """彻底从列表里移除这张卡。"""
    with _lock:
        data = _data()
        if data["cards"].pop(key, None) is None:
            return False
        _drop_ledger(key)
        _save_locked(data)
        return True


def reset_all():
    with _lock:
        folder = _progress_dir()
        try:
            names = os.listdir(folder)
        except OSError:
            names = []
        for name in names:
            if name.endswith(".json") and ".corrupt-" not in name:
                _drop_ledger(name[:-5])
        _save_locked({"started": time.time(), "cards": {}, "daily": {}})
        return True


def card_stats(root):
    """这一张卡到目前为止的累计流水。卡上现在还剩什么跟它无关 ——
    照片一旦搬走或删掉就不在卡上了，只能靠这本账记着。"""
    if not root:
        return {}
    with _lock:
        c = _data()["cards"].get(card_key(root))
        if not c:
            return {"filed": 0, "purged": 0, "kept": 0, "freed": 0,
                    "checked": 0, "sessions": 0}
        return {"filed": int(c.get("filed", 0)), "purged": int(c.get("purged", 0)),
                "kept": int(c.get("kept", 0)),
                "freed": int(c.get("freed", 0)), "checked": int(c.get("checked", 0)),
                "sessions": int(c.get("sessions", 0)), "first": c.get("first", 0)}


def card_daily(root):
    """这张卡的逐日流水，按日期升序：[(日期, 归类, 删除, 保留), ...]。
    用来把「以前干了多少」补回进度曲线上 —— 曲线是后来才改成累计口径的，
    在那之前的点全是贴着 0 的废点，只能靠这本账重建。"""
    if not root:
        return []
    with _lock:
        c = _data()["cards"].get(card_key(root)) or {}
        out = []
        for day, v in sorted((c.get("daily") or {}).items()):
            out.append((day, int(v.get("filed", 0)), int(v.get("purged", 0)),
                        int(v.get("kept", 0))))
        return out


def summary(days=45):
    with _lock:
        data = copy.deepcopy(_data())
    cards, merged = [], {}
    for key, c in data["cards"].items():
        daily = []
        raw_daily = c.get("daily") if isinstance(c.get("daily"), dict) else {}
        for d, v in raw_daily.items():
            if not isinstance(v, dict):
                continue
            row = {"day": d}
            for field in ("filed", "purged", "kept", "freed", "checked", "sessions"):
                try:
                    row[field] = int(v.get(field, 0))
                except (TypeError, ValueError):
                    row[field] = 0
            row["total"] = row["filed"] + row["purged"] + row["kept"]
            daily.append(row)
            m = merged.setdefault(d, {"filed": 0, "purged": 0, "kept": 0,
                                      "freed": 0, "checked": 0})
            for field in ("filed", "purged", "kept", "freed", "checked"):
                m[field] += row[field]
        # 一张卡的逐日记录不截断：用户明确清除之前，任意一天都能展开查看。
        daily.sort(key=lambda row: row["day"], reverse=True)
        progress = _card_progress(c)
        entry = {"key": key, **c,
                 "total": (int(c.get("filed", 0)) + int(c.get("purged", 0)) +
                           int(c.get("kept", 0))),
                 "daily": daily, "active_days": len(daily), "progress": progress}
        # 逐组明细只留在后端；前端拿聚合后的总进度和拍摄日进度，避免几千组
        # 原始 id 把接口和 DOM 拖重。
        entry.pop("progress_items", None)
        entry.pop("progress_summary", None)
        cards.append(entry)
    cards.sort(key=lambda c: c.get("last", 0), reverse=True)

    totals = {"filed": sum(c["filed"] for c in cards),
              "purged": sum(c["purged"] for c in cards),
              "kept": sum(int(c.get("kept", 0)) for c in cards),
              "freed": sum(c["freed"] for c in cards),
              "checked": sum(int(c.get("checked", 0)) for c in cards),
              "cards": len(cards),
              "sessions": sum(int(c.get("sessions", 0)) for c in cards)}
    totals["total"] = totals["filed"] + totals["purged"] + totals["kept"]

    # 连续的日期序列，中间没干活的那天补 0，柱状图才不会挤在一起
    series = []
    if merged:
        today = time.strftime("%Y-%m-%d")
        end = time.mktime(time.strptime(today, "%Y-%m-%d"))
        for i in range(days - 1, -1, -1):
            d = time.strftime("%Y-%m-%d", time.localtime(end - i * 86400))
            v = merged.get(d) or {}
            series.append({"day": d, "filed": int(v.get("filed", 0)),
                           "purged": int(v.get("purged", 0)),
                           "kept": int(v.get("kept", 0)),
                           "freed": int(v.get("freed", 0)),
                           "checked": int(v.get("checked", 0))})
    active_days = sum(1 for v in merged.values()
                      if v.get("filed") or v.get("purged") or v.get("kept") or v.get("checked"))
    return {"started": data.get("started", 0), "totals": totals,
            "cards": cards, "series": series, "active_days": active_days}
