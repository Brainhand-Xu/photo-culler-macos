# -*- coding: utf-8 -*-
"""每个来源文件夹一份进度存档。

关掉软件再打开，待删清单和已归类的记录都还在，接着上次继续。
存在 App Support 里，不往存储卡上写任何东西。
"""
import hashlib
import json
import os
import tempfile
import secrets
import threading
import time

from .config import CONFIG_DIR
from . import archived as ARCHIVED

PROJECT_DIR = os.path.join(CONFIG_DIR, "projects")


def _key(root):
    return hashlib.sha1(os.path.abspath(root).encode("utf-8")).hexdigest()[:16]


def _clean_destinations(raw):
    """候选文件夹固定为四个槽位；空槽保留，快捷键编号才不会漂移。"""
    out = [None, None, None, None]
    if not isinstance(raw, list):
        return out
    for i, value in enumerate(raw[:4]):
        if not isinstance(value, dict):
            continue
        path = str(value.get("path") or "").strip()
        if not path:
            continue
        path = os.path.abspath(os.path.expanduser(path))
        fallback = os.path.basename(path.rstrip(os.sep)) or path
        name = str(value.get("name") or fallback).strip()[:32] or fallback[:32]
        scope = value.get("scope") if value.get("scope") in ("both", "jpg", "raw") else "both"
        out[i] = {"name": name, "path": path, "scope": scope}
    return out


def photo_item_state(item):
    """重建 Photos 字段，未设置的标记由调用方按空列表或 None 读取。"""
    out = {}
    for key in ("photo_albums", "synced_albums"):
        raw = item.get(key)
        albums = []
        if isinstance(raw, list):
            for entry in raw:
                if not isinstance(entry, dict):
                    continue
                ident, name = entry.get("id"), entry.get("name")
                if not isinstance(ident, str) or not ident.strip() or not isinstance(name, str):
                    continue
                album = {"id": ident, "name": name}
                if key == "photo_albums":
                    slot = entry.get("slot")
                    if type(slot) is not int or not 1 <= slot <= 4:
                        continue
                    album["slot"] = slot
                albums.append(album)
        if albums:
            out[key] = albums
    for key in ("photo_fav", "synced_fav"):
        if isinstance(item.get(key), bool):
            out[key] = item[key]
    return out


class Project:
    """一个来源目录的筛查进度。

    items[item_id] = {
        "assign": {preset, at, moves:[[kind, dest]]},  # 已归类但还没落地
        "trash":  ["jpg", "raw"],                      # 计划删除哪几类
        "log":    [ {op, at, ...} ],                   # 已经真正搬走的记录
    }

    归类和删除都是「先记账」：文件原地不动，直到你保存（归类）或
    到待删页确认（删除）才真正动磁盘。
    """

    def __init__(self, root):
        self.root = os.path.abspath(root)
        self.path = os.path.join(PROJECT_DIR, _key(self.root) + ".json")
        self.items = {}
        self.destinations = [None, None, None, None]  # 1/2/3/4 四个格式化快捷槽
        self.freed = 0          # 这个来源累计腾出的字节数，跨会话累加
        self.sessions = 0       # 打开过几次
        self.trend = []         # [时间戳, 已处理组数, 总组数]，用来画进度曲线
        self.events = []        # 操作流水，跨会话保留
        self.checks = {}        # 预检结果 {item_id: {flag,why,level,score,at}}
        self.similar = []       # 连拍/重复成组 [[item_id, ...], ...]，组内按清晰度排
        self.similar_meta = {}  # {"id1|id2": {kind, similarity, reason}}
        self.inspected = set()  # 已经完成过预检分析的条目 id（含未标废片的正常照片）
        self.check_ok = set()   # 人看过、点了「忽略」的照片：以后重新检测也不再提示
        self.trend_v = 0        # 进度曲线的口径版本：2 起是累计口径
        self.created = time.time()
        self.updated = self.created
        self._lock = threading.Lock()
        self._dirty = False
        self.load()

    # ------------------------------------------------------------ 读写

    def load(self):
        try:
            with open(self.path, "r", encoding="utf-8") as f:
                data = json.load(f)
            # 合法 JSON 不等于合法存档。数组、null 或标量会让下面的 data.get()
            # 直接崩溃，也绕过既有的损坏存档留档逻辑。
            if not isinstance(data, dict):
                raise ValueError("存档顶层不是对象")
        except FileNotFoundError:
            return
        except Exception:
            # 存档读不出来时绝对不能就这么当空的用下去 —— 下一次 save 会把这个
            # 文件覆盖掉，待删标记、归类计划、累计腾出就全没了。先挪到一边留个
            # 现场，人工还能救回来。
            try:
                keep = "%s.corrupt-%s.json" % (self.path[:-5], time.strftime("%Y%m%d-%H%M%S"))
                os.replace(self.path, keep)
            except OSError:
                pass
            return
        if data.get("root") != self.root:
            return
        self.destinations = _clean_destinations(data.get("destinations"))
        raw = data.get("items")
        if not isinstance(raw, dict):
            return
        clean = {}
        for k, v in raw.items():
            if not isinstance(v, dict):
                continue
            trash = [t for t in (v.get("trash") or []) if t in ("jpg", "raw", "video", "sidecar")]
            log = v.get("log") if isinstance(v.get("log"), list) else []
            asg = v.get("assign") if isinstance(v.get("assign"), dict) else None
            if asg and not (isinstance(asg.get("moves"), list) and asg["moves"]):
                asg = None
            photos = photo_item_state(v)
            if trash or log or asg or v.get("kept") or photos:
                clean[k] = {"trash": trash, "log": log, "assign": asg,
                            "kept": bool(v.get("kept")), **photos}
                # 这里是照字段重建的，新增的字段不写进来就会在下一次读档时丢掉
                if isinstance(v.get("snapshot"), dict):
                    clean[k]["snapshot"] = v["snapshot"]
                if v.get("trash_at"):
                    clean[k]["trash_at"] = v["trash_at"]
                if "archive_proof" in v and trash:
                    clean[k]["archive_proof"] = ARCHIVED.clean_proofs(v["archive_proof"], trash)
        self.items = clean
        self.freed = int(data.get("freed") or 0)
        self.sessions = int(data.get("sessions") or 0)
        ck = data.get("checks")
        self.checks = {k: v for k, v in ck.items() if isinstance(v, dict)} \
            if isinstance(ck, dict) else {}
        ok = data.get("check_ok")
        self.check_ok = {str(i) for i in ok} if isinstance(ok, list) else set()
        sim = data.get("similar")
        self.similar = [[str(i) for i in g] for g in sim
                        if isinstance(g, list) and len(g) > 1] if isinstance(sim, list) else []
        sm = data.get("similar_meta")
        self.similar_meta = {str(k): v for k, v in sm.items() if isinstance(v, dict)} \
            if isinstance(sm, dict) else {}
        insp = data.get("inspected")
        if isinstance(insp, list):
            self.inspected = {str(i) for i in insp}
        else:
            # 兼容旧存档：用已有标记/忽略/分组推回至少检过的集合
            self.inspected = set(self.checks) | set(self.check_ok) | {
                i for g in self.similar for i in g
            }
        ev = data.get("events")
        self.events = [e for e in ev if isinstance(e, dict)][-2000:] if isinstance(ev, list) else []
        self.trend_v = int(data.get("trend_v") or 0)
        tr = data.get("trend")
        self.trend = [t for t in tr if isinstance(t, list) and len(t) == 3] if isinstance(tr, list) else []
        self.created = data.get("created", self.created)
        self.updated = data.get("updated", self.updated)

    def save(self):
        with self._lock:
            if not self._dirty:
                return
            os.makedirs(PROJECT_DIR, exist_ok=True)
            self.updated = time.time()
            payload = {"root": self.root, "created": self.created,
                       "updated": self.updated, "items": self.items,
                       "destinations": self.destinations,
                       "freed": self.freed, "sessions": self.sessions,
                       "trend": self.trend[-300:], "trend_v": self.trend_v,
                       "events": self.events[-2000:],
                       "checks": self.checks, "similar": self.similar,
                       "similar_meta": self.similar_meta,
                       "inspected": sorted(self.inspected),
                       "check_ok": sorted(self.check_ok)}
            # 每次写都用一个独一无二的临时文件。
            # 固定名字（哪怕带上 pid）都不够：重新扫描会新建一个 Project 对象，
            # 旧对象还被在途的请求线程握着，两个对象各有各的锁、写同一个路径，
            # 于是两股字节流交错进同一个 tmp —— 落地就是解析不了的 JSON，
            # 用户的待删标记和整本操作日志一起没。mkstemp 保证名字不撞，
            # os.replace 再原子换名，最坏情况也只是后写的那次覆盖先写的那次。
            fd, tmp = tempfile.mkstemp(dir=os.path.dirname(self.path) or ".",
                                       prefix=os.path.basename(self.path) + ".",
                                       suffix=".tmp")
            try:
                with os.fdopen(fd, "w", encoding="utf-8") as f:
                    # 紧凑分隔符：默认的分隔符里带空格，一份 1.5 MB 的存档能白
                    # 多出约 8% 的字节；它每次按键都要重写一遍，省下来是实打实的。
                    f.write(json.dumps(payload, ensure_ascii=False, separators=(",", ":")))
                    f.flush()
                    os.fsync(f.fileno())
                os.replace(tmp, self.path)
                self._dirty = False
            except OSError:
                try:
                    os.unlink(tmp)
                except OSError:
                    pass

    def _entry(self, item_id):
        e = self.items.get(item_id)
        if e is None:
            e = self.items[item_id] = {"trash": [], "log": [], "assign": None}
        e.setdefault("assign", None)
        return e

    def _prune(self, item_id):
        e = self.items.get(item_id)
        if (e and not e["trash"] and not e["log"] and not e.get("assign") and not e.get("kept")
                and not photo_item_state(e)):
            self.items.pop(item_id, None)

    def kept_of(self, item_id):
        return bool((self.items.get(item_id) or {}).get("kept"))

    def _touch(self):
        self._dirty = True

    # ------------------------------------------------------------ 待删清单

    def mark_trash(self, item_id, kinds):
        e = self._entry(item_id)
        added = False
        for k in kinds:
            if k not in e["trash"]:
                e["trash"].append(k)
                added = True
        # 「加入时间」在待删清单里要显示出来：第一次排进清单时记一次，
        # 后面再补别的格式不刷新，免得列表顺序莫名其妙地跳。
        if added and not e.get("trash_at"):
            e["trash_at"] = time.time()
        self._touch()
        return e["trash"]

    def trash_at(self, item_id):
        e = self.items.get(item_id)
        return (e or {}).get("trash_at") or 0

    def trash_kinds(self, item_id):
        e = self.items.get(item_id)
        return list(e["trash"]) if e else []

    def archive_proof_of(self, item_id):
        e = self.items.get(item_id) or {}
        return ARCHIVED.clean_proofs(e["archive_proof"], e.get("trash") or []) \
            if "archive_proof" in e else None

    def set_archive_proof(self, item_id, proof):
        e = self._entry(item_id)
        if proof is None:
            e.pop("archive_proof", None)
        else:
            e["archive_proof"] = ARCHIVED.clean_proofs(proof, e["trash"])
        self._touch()

    # ------------------------------------------------------------ 归类计划

    def set_assign(self, item_id, assign):
        """记下这一组要去哪，但先不动文件。"""
        e = self._entry(item_id)
        e["assign"] = assign
        self._touch()

    def clear_assign(self, item_id):
        e = self.items.get(item_id)
        if e and e.get("assign"):
            e["assign"] = None
            self._prune(item_id)
            self._touch()

    def assign_of(self, item_id):
        e = self.items.get(item_id)
        return (e or {}).get("assign")

    # ------------------------------------------------------------ 候选文件夹

    def set_destinations(self, slots):
        """设置四个快捷槽及格式；只影响之后的归类，已有 assign 已保存具体路径。"""
        clean = _clean_destinations(slots)
        if clean != self.destinations:
            self.destinations = clean
            self._touch()
            self.save()
        return list(self.destinations)

    # ------------------------------------------------------------ 操作流水

    # ------------------------------------------------------------ 预检结果

    @staticmethod
    def _similar_key(ids):
        return "|".join(sorted(str(i) for i in ids))

    def set_checks(self, results, clear_first=False, save=True):
        """写入一批预检结论。没被标记的条目要显式清掉，
        否则改了照片再重检时，旧结论会留在那儿误导人。"""
        if clear_first:
            self.checks = {}
            self.inspected = set()
        for item_id, verdict in results.items():
            self.inspected.add(item_id)
            if verdict and item_id not in self.check_ok:
                self.checks[item_id] = verdict
            else:
                self.checks.pop(item_id, None)
        self._touch()
        if save:
            self.save()

    def is_inspected(self, item_id):
        return item_id in self.inspected or item_id in self.checks

    def set_similar(self, groups, meta=None, save=True):
        """整批替换连拍/重复分组。重新检测一次就重算一次，不做增量合并 ——
        照片删掉几张之后，旧的分组结构本来就不成立了。"""
        clean = [list(g) for g in groups if len(g) > 1]
        self.similar = clean
        if isinstance(meta, dict):
            valid_keys = {self._similar_key(g) for g in clean}
            self.similar_meta = {k: dict(v) for k, v in meta.items()
                                 if k in valid_keys and isinstance(v, dict)}
        else:
            valid_keys = {self._similar_key(g) for g in clean}
            self.similar_meta = {k: v for k, v in self.similar_meta.items() if k in valid_keys}
        self._touch()
        if save:
            self.save()

    def similar_meta_of(self, group_ids):
        return self.similar_meta.get(self._similar_key(group_ids)) or {}

    def drop_from_similar(self, item_ids, save=True):
        """把某些照片从连拍组里摘掉（删了、或者人说这组不用看了）。
        摘完只剩一张的组直接解散 —— 一张照片谈不上「连拍」。"""
        gone = set(item_ids)
        kept = []
        new_meta = {}
        for g in self.similar:
            old_meta = self.similar_meta.get(self._similar_key(g))
            left = [i for i in g if i not in gone]
            if len(left) > 1:
                kept.append(left)
                if old_meta:
                    new_meta[self._similar_key(left)] = old_meta
        if kept != self.similar or new_meta != self.similar_meta:
            self.similar = kept
            self.similar_meta = new_meta
            self._touch()
            if save:
                self.save()

    def check_of(self, item_id):
        return self.checks.get(item_id)

    def dismiss_check(self, item_id, save=True):
        """人看过了、觉得没问题 —— 记下来别再提示，重新检测也不会再标出来。"""
        popped = self.checks.pop(item_id, None) is not None
        fresh = item_id not in self.check_ok
        self.check_ok.add(item_id)
        if popped or fresh:
            self._touch()
            if save:
                self.save()
            return True
        return False

    def add_event(self, op, **kw):
        """记一笔操作。日志页要能看到过去做过什么。"""
        ev = {"id": secrets.token_hex(8), "t": round(time.time(), 3), "op": op}
        ev.update({k: v for k, v in kw.items() if v is not None})
        self.events.append(ev)
        del self.events[:-2000]
        self._touch()
        return ev

    def event(self, event_id):
        """按稳定 id 找一条流水；旧版本没有 id 的日志只读、不提供撤销。"""
        if not event_id:
            return None
        return next((e for e in self.events if e.get("id") == event_id), None)

    def mark_event_undone(self, event, by_event=None):
        event["undone"] = True
        event["undone_at"] = round(time.time(), 3)
        if by_event:
            event["undone_by"] = by_event.get("id")
        self._touch()

    def invalidate_save_undo(self, move_at):
        """顶栏的单步撤销只退一个移动，整批保存日志便不能再整体撤销。"""
        changed = False
        for event in reversed(self.events):
            undo = event.get("undo") or {}
            if undo.get("type") != "save":
                continue
            if any(r.get("at") == move_at for r in undo.get("moves", [])):
                event["undo_broken"] = True
                changed = True
                break
        if changed:
            self._touch()
        return changed

    # ------------------------------------------------------------ 归类记录

    def add_log(self, item_id, record):
        e = self._entry(item_id)
        e["log"].append(record)
        self._touch()

    def log_of(self, item_id):
        e = self.items.get(item_id)
        return list(e["log"]) if e else []

    def restore_item(self, item_id, state):
        """把日志撤销保存的完整条目状态放回项目存档。"""
        e = self._entry(item_id)
        e["trash"] = [k for k in (state.get("trash") or [])
                      if k in ("jpg", "raw", "video", "sidecar")]
        e.pop("snapshot", None)  # 撤销搬运后会重新扫描
        e["assign"] = state.get("assign") if isinstance(state.get("assign"), dict) else None
        e["log"] = list(state.get("log") or [])
        if "kept" in state:
            e["kept"] = bool(state["kept"])
        for key in ("photo_albums", "photo_fav", "synced_albums", "synced_fav"):
            if key in ("photo_albums", "photo_fav") or key in state:
                e.pop(key, None)
        e.update(photo_item_state(state))
        if "archive_proof" in state and e["trash"]:
            e["archive_proof"] = ARCHIVED.clean_proofs(state["archive_proof"], e["trash"])
        else:
            e.pop("archive_proof", None)
        self._prune(item_id)
        self._touch()

    # ------------------------------------------------------------ 去向走向

    # 「待删」在图上永远是最后一条，颜色也固定用红的
    TRASH_LANE = "排进待删"

    def routes(self, max_points=160, max_lanes=4):
        """回放操作流水，算出每个去向随时间累计了多少组。

        为什么不数当前存档：照片一搬走或删掉，下次扫描 reconcile 就把它清出去了，
        只看现状的话干得越多这张图越空。events 是只增不减的流水，
        才撑得起「完整历史走向」。

        撤销掉的那些直接跳过（事件上有 undone 标记），图上只留真正作数的决定；
        「取消归类」「移出待删」是用户后来改的主意，不是撤销，要如实反映成回落。
        """
        where, trashed = {}, set()      # item -> 去向名 / 排进待删的 item
        counts, order = {}, []          # 去向名 -> 当前组数；出场顺序
        slot_of = {}                    # 去向名 -> 槽位号（配色按它走）
        raw = []                        # [t, {去向名: 组数}, 待删数]

        # 每条事件只动一格计数，别整表重数 —— 这个方法挂在 archive_stats 上，
        # 每次按键都会跑一遍，两千条流水各重数一遍上千个条目会明显卡手
        def put(item, name):
            old_name = where.get(item)
            if old_name == name:
                return
            if old_name is not None:
                counts[old_name] -= 1
            if name is None:
                where.pop(item, None)
                return
            if name not in counts:
                counts[name] = 0
                order.append(name)
            counts[name] += 1
            where[item] = name

        for ev in self.events:
            if ev.get("undone"):
                continue
            op, item = ev.get("op"), ev.get("item")
            if op == "assign" and item:
                name = str(ev.get("preset") or ev.get("slot") or "其它")
                # 记住这个去向最后一次用的是几号槽。图上按槽位配色，
                # 名次变了颜色也不会跟着换 —— 一条线的颜色得咬定它是谁
                if ev.get("slot"):
                    slot_of[name] = int(ev["slot"])
                put(item, name)
            elif op == "unassign" and item:
                put(item, None)
            elif op == "trash" and item:
                trashed.add(item)
            elif op == "untrash" and item:
                trashed.discard(item)
            elif op == "keep" and item:
                put(item, None)
                trashed.discard(item)
            elif op == "unkeep" and item:
                restored = ((ev.get("undo") or {}).get("after") or {})
                assign = restored.get("assign") or {}
                put(item, str(assign.get("preset") or "其它") if assign else None)
                if restored.get("trash"):
                    trashed.add(item)
                else:
                    trashed.discard(item)
            elif op in ("assign_clear", "trash_clear"):
                bulk = ((ev.get("undo") or {}).get("items") or {})
                for iid in bulk:
                    if op == "assign_clear":
                        put(iid, None)
                    else:
                        trashed.discard(iid)
            else:
                continue        # open / inspect / save / purge / undo 不改变去向
            raw.append([round(ev.get("t") or 0), dict(counts), len(trashed)])

        if len(raw) < 2:
            return {"lanes": [], "points": []}

        # 车道太多图就读不动了。按最终组数留前几名，其余并进「其它」
        final = raw[-1][1]
        keep = sorted(order, key=lambda n: (-final.get(n, 0), order.index(n)))
        merged = set(keep[max_lanes:])
        lanes = keep[:max_lanes] + (["其它"] if merged else []) + [self.TRASH_LANE]

        points = []
        for t, tally, n_trash in self._thin(raw, max_points):
            row = [t]
            for name in lanes:
                if name == self.TRASH_LANE:
                    row.append(n_trash)
                elif name == "其它":
                    row.append(sum(tally.get(n, 0) for n in merged))
                else:
                    row.append(tally.get(name, 0))
            points.append(row)
        return {
            "lanes": [{"name": n, "slot": slot_of.get(n, 0),
                       "kind": ("trash" if n == self.TRASH_LANE
                                else "other" if n == "其它" else "dest")}
                      for n in lanes],
            "points": points,
        }

    @staticmethod
    def _thin(rows, cap):
        """点太密就抽稀，但首尾两个点一定留住 —— 尾点是「现在」，不能被抽掉。"""
        if len(rows) <= cap:
            return rows
        step = (len(rows) - 1) / float(cap - 1)
        picked = [rows[int(round(i * step))] for i in range(cap - 1)]
        picked.append(rows[-1])
        return picked

    # ------------------------------------------------------------ 维护

    def forget(self, item_id):
        if self.items.pop(item_id, None) is not None:
            self._touch()

    def reconcile(self, live_ids):
        """扫描结果里已经不存在的条目，存档里也清掉。"""
        gone = [k for k in self.items if k not in live_ids]
        for k in gone:
            self.items.pop(k, None)
        if gone:
            self._touch()
        return len(gone)

    def add_freed(self, n):
        """累计腾出的空间。搬走和彻底删除都算 —— 对满卡的人这是最实在的数字。"""
        if n > 0:
            self.freed += int(n)
            self._touch()

    def note_progress(self, done, total):
        """给进度曲线采样。太密没意义，两分钟一个点就够；
        但完成度变了就一定记一笔，否则曲线会漏掉关键跳变。"""
        now = time.time()
        last = self.trend[-1] if self.trend else None
        if last and now - last[0] < 120 and last[1] == done:
            return
        if last and last[1] == done and last[2] == total:
            if now - last[0] < 600:
                return
        self.trend.append([round(now), int(done), int(total)])
        del self.trend[:-300]
        self._touch()

    def begin_session(self):
        self.sessions += 1
        self._touch()
        self.save()

    def stats(self):
        return {
            "trash_items": sum(1 for v in self.items.values() if v["trash"]),
            "filed_items": sum(1 for v in self.items.values() if v["log"]),
            "assigned_items": sum(1 for v in self.items.values() if v.get("assign")),
            "destinations": sum(1 for d in self.destinations if d),
            "events": len(self.events),
            "checked": max(len(self.inspected), len(self.checks)),
            "freed": self.freed,
            "sessions": self.sessions,
            "trend": self.trend[-300:],
            "routes": self.routes(),
            "started": self.created,
            "updated": self.updated,
        }
