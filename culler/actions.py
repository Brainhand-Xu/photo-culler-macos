# -*- coding: utf-8 -*-
"""文件移动和经确认的清理，废纸篓失败时不得回退到永久删除。"""
from .scanner import current_identity, verify_file
import subprocess
import os
import shutil
import stat
import threading
import time


class ActionError(Exception):
    pass


# ------------------------------------------------------------------ 搬运

def _unique_dest(dest_dir, name):
    """目标重名时加 -1 -2 后缀，绝不覆盖已有文件。"""
    target = os.path.join(dest_dir, name)
    if not os.path.exists(target):
        return target
    stem, ext = os.path.splitext(name)
    i = 1
    while True:
        cand = os.path.join(dest_dir, "%s-%d%s" % (stem, i, ext))
        if not os.path.exists(cand):
            return cand
        i += 1


def _same_volume(a, b):
    try:
        return os.stat(a).st_dev == os.stat(b).st_dev
    except OSError:
        return False


def same_file_contents(a, b, chunk_size=1024 * 1024):
    """用文件大小 + 逐块字节比较确认两个文件完全相同。

    这里不只看文件名、时间或大小，因为「使用已有副本」会移除来源
    文件，必须先有可信的内容校验。
    """
    try:
        if os.path.getsize(a) != os.path.getsize(b):
            return False
        if os.path.samefile(a, b):
            return True
        with open(a, "rb") as left, open(b, "rb") as right:
            while True:
                one = left.read(chunk_size)
                two = right.read(chunk_size)
                if one != two:
                    return False
                if not one:
                    return True
    except OSError:
        return False


def transfer(src, dest_dir, allow_rename=True, dest_name=None):
    """安全搬运文件；指定目标文件名时严格使用该名字，绝不覆盖。"""
    os.makedirs(dest_dir, exist_ok=True)
    name = os.path.basename(src) if dest_name is None else dest_name
    if not name or os.path.basename(name) != name or name in (".", ".."):
        raise ActionError("目标文件名无效")
    exact = os.path.join(dest_dir, name)
    if dest_name is not None:
        allow_rename = False
    if not allow_rename and os.path.lexists(exact):
        raise ActionError("目标中出现了同名文件，请重新确认：%s" % os.path.basename(src))
    dest = _unique_dest(dest_dir, name) if allow_rename else exact
    # transfer_exact 的同卷路径使用硬链接 + 删除旧名字，几乎和 rename 一样快，
    # 同时以 O_EXCL 防住竞争写入；跨卷则逐字节确认后才删源。只核对文件大小
    # 不够安全 —— 损坏后的文件完全可能仍然保持相同字节数。
    return transfer_exact(src, dest)


def transfer_exact(src, dest):
    """把文件恢复到指定的精确路径，目标已存在时绝不换名、绝不覆盖。"""
    if not os.path.exists(src):
        raise ActionError("要恢复的文件已经不在归类文件夹：%s" % os.path.basename(src))
    if os.path.exists(dest):
        raise ActionError("原位置已有同名文件，不能安全撤销：%s" % os.path.basename(dest))
    parent = os.path.dirname(dest)
    if not os.path.isdir(parent):
        raise ActionError("原文件夹不存在或存储卡未连接：%s" % parent)

    start = current_identity(src)
    # 同卷先用硬链接 + 删除旧名字，既快又能用 EEXIST 原子地防覆盖。
    if _same_volume(os.path.dirname(src), parent):
        try:
            os.link(src, dest)
        except FileExistsError:
            raise ActionError("原位置已有同名文件，不能安全撤销：%s" % os.path.basename(dest))
        except OSError:
            pass
        else:
            try:
                # 创建硬链接会修改 ctime。
                if current_identity(src)[:4] != start[:4] or not os.path.samefile(src, dest):
                    raise OSError("搬运期间文件被替换")
                os.remove(src)
            except OSError:
                os.remove(dest)
                raise
            return dest

    # 不支持硬链接或跨卷时，用 O_EXCL 创建目标，仍然不会覆盖竞争写入的文件。
    src_stat = os.stat(src)
    fd = None
    try:
        fd = os.open(dest, os.O_WRONLY | os.O_CREAT | os.O_EXCL,
                     stat.S_IMODE(src_stat.st_mode) or 0o600)
        with os.fdopen(fd, "wb") as out, open(src, "rb") as inp:
            fd = None
            shutil.copyfileobj(inp, out, length=1024 * 1024)
            # 这一步之后要 os.remove(src)：先 fsync 把目标文件真正写回磁盘，
            # 再删来源。否则极端断电时目标可能还停在系统缓存里，照片就没了。
            out.flush()
            os.fsync(out.fileno())
        shutil.copystat(src, dest)
        if not same_file_contents(src, dest):
            raise ActionError("恢复后内容不一致，已中止：%s" % os.path.basename(src))
        if current_identity(src) != start:
            raise ActionError("复制期间来源已变化，已中止")
        os.remove(src)
        return dest
    except FileExistsError:
        raise ActionError("原位置已有同名文件，不能安全撤销：%s" % os.path.basename(dest))
    except Exception:
        if fd is not None:
            os.close(fd)
        if os.path.exists(dest):
            try:
                os.remove(dest)
            except OSError:
                pass
        raise


def copy_exact(src, dest):
    """复制回指定精确路径，保留 src，且绝不覆盖现有文件。"""
    if not os.path.exists(src):
        raise ActionError("归类文件夹中的已有副本不见了：%s" % os.path.basename(src))
    if os.path.exists(dest):
        raise ActionError("原位置已有同名文件，不能安全撤销：%s" % os.path.basename(dest))
    parent = os.path.dirname(dest)
    if not os.path.isdir(parent):
        raise ActionError("原文件夹不存在或存储卡未连接：%s" % parent)

    src_stat = os.stat(src)
    fd = None
    try:
        fd = os.open(dest, os.O_WRONLY | os.O_CREAT | os.O_EXCL,
                     stat.S_IMODE(src_stat.st_mode) or 0o600)
        with os.fdopen(fd, "wb") as out, open(src, "rb") as inp:
            fd = None
            shutil.copyfileobj(inp, out, length=1024 * 1024)
            out.flush()
            os.fsync(out.fileno())
        shutil.copystat(src, dest)
        if not same_file_contents(src, dest):
            raise ActionError("恢复后内容不一致，已中止：%s" % os.path.basename(src))
        return dest
    except FileExistsError:
        raise ActionError("原位置已有同名文件，不能安全撤销：%s" % os.path.basename(dest))
    except Exception:
        if fd is not None:
            os.close(fd)
        if os.path.exists(dest):
            try:
                os.remove(dest)
            except OSError:
                pass
        raise


# ------------------------------------------------------------------ 执行器

class ActionRunner:
    """负责真正动文件，并维护「移动」的撤销栈。

    彻底删除不进撤销栈 —— 那一步是你在待删清单里审过、明确确认过的。
    """

    MAX_UNDO = 200

    def __init__(self):
        self.undo_stack = []
        self.history = []
        self.epoch = 0
        self._lock = threading.Lock()

    def mark(self):
        """开始筛查新一批时调用：计数归零，撤销栈保留。"""
        with self._lock:
            self.epoch = len(self.history)

    def _push(self, record):
        with self._lock:
            if record.get("undoable"):
                self.undo_stack.append(record)
                del self.undo_stack[:-self.MAX_UNDO]
            self.history.append(record)
            del self.history[:-800]

    # -------------------------------------------------------------- 移动

    def move(self, item, files, dest_dir, label="", allow_rename=True, dest_names=None):
        if not dest_dir:
            raise ActionError("「%s」还没设置文件夹" % (label or "这个归类"))
        dest_dir = os.path.abspath(os.path.expanduser(dest_dir))
        if not os.path.isdir(dest_dir):
            try:
                os.makedirs(dest_dir, exist_ok=True)
            except OSError as e:
                raise ActionError("目标文件夹无法创建：%s" % e)
        moved = []
        try:
            for f in files:
                verify_file(f)
                names = ({"dest_name": dest_names[f["path"]]}
                         if dest_names is not None else {})
                landed = transfer(f["path"], dest_dir, allow_rename=allow_rename, **names)
                moved.append({"origin": f["path"], "now": landed, "identity": current_identity(landed), "name": f["name"],
                              "kind": f["kind"], "size": f["size"]})
        except Exception as exc:
            rollback_failed = []
            for finished in reversed(moved):
                try:
                    transfer_exact(finished["now"], finished["origin"])
                except Exception:
                    rollback_failed.append(finished["name"])
            if rollback_failed:
                raise ActionError("搬运中断，且有文件没能自动放回原位，请检查来源和目标文件夹：%s"
                                  % "、".join(rollback_failed))
            if isinstance(exc, ActionError):
                raise
            raise ActionError("搬运失败，已把完成的文件放回原位：%s" % exc)
        if not moved:
            raise ActionError("文件已不在原位置")
        rec = {"op": "move", "item": item["id"], "stem": item["stem"], "dest": dest_dir,
               "slot": label, "files": moved, "at": time.time(), "undoable": True,
               "bytes": sum(m["size"] for m in moved)}
        self._push(rec)
        return rec

    def use_existing(self, item, files, dest_dir, label=""):
        """已有同名文件与来源完全一致时，保留已有副本并移除来源重复项。

        记录为 existing 移动：撤销时是把已有副本「复制」回卡中，不会动用户
        原本就放在目标文件夹里的那份文件。
        """
        if not dest_dir:
            raise ActionError("「%s」还没设置文件夹" % (label or "这个归类"))
        dest_dir = os.path.abspath(os.path.expanduser(dest_dir))
        removed = []
        try:
            for f in files:
                source = f["path"]
                if not os.path.exists(source):
                    continue
                target = os.path.join(dest_dir, os.path.basename(source))
                if not os.path.isfile(target):
                    raise ActionError("目标中没有可用的同名副本：%s" % f["name"])
                try:
                    if os.path.samefile(source, target):
                        raise ActionError("来源与目标是同一个文件，已跳过：%s" % f["name"])
                except OSError:
                    pass
                if not same_file_contents(source, target):
                    raise ActionError("同名文件内容不同，已跳过：%s" % f["name"])
                verify_file(f)
                os.remove(source)
                removed.append({"origin": source, "now": target, "identity": current_identity(target), "name": f["name"],
                                "kind": f["kind"], "size": f["size"],
                                "existing": True})
        except Exception:
            rollback_failed = False
            for f in reversed(removed):
                try:
                    copy_exact(f["now"], f["origin"])
                except Exception:
                    rollback_failed = True
            if rollback_failed:
                raise ActionError("处理重复文件时中断，请检查卡和目标文件夹")
            raise
        if not removed:
            raise ActionError("文件已不在原位置")
        rec = {"op": "move", "item": item["id"], "stem": item["stem"],
               "dest": dest_dir, "slot": label, "files": removed,
               "at": time.time(), "undoable": True,
               "bytes": sum(m["size"] for m in removed), "deduplicated": True}
        self._push(rec)
        return rec

    def undo(self):
        with self._lock:
            while self.undo_stack:
                rec = self.undo_stack.pop()
                if rec.get("op") == "move" and not rec.get("undone"):
                    break
            else:
                raise ActionError("没有可撤销的移动了")
        try:
            self.undo_records([rec])
        except Exception:
            with self._lock:
                self.undo_stack.append(rec)
            raise
        self.history.append({"op": "undo", "of": rec["op"], "stem": rec["stem"],
                             "at": time.time(), "undoable": False, "item": rec["item"],
                             "files": rec["files"], "bytes": rec.get("bytes", 0)})
        return rec

    def can_undo_records(self, records):
        """整批恢复前先校验，避免只退回一半才发现冲突。"""
        active = [r for r in records if not r.get("undone")]
        if not active:
            return False, "这次保存已经撤销过了"
        for rec in active:
            for f in rec.get("files", []):
                if not os.path.exists(f.get("now", "")):
                    return False, "归类后的文件已被移动或改名：%s" % f.get("name", "文件")
                try:
                    if f.get("identity") and current_identity(f["now"]) != f["identity"]:
                        return False, "归类后的文件已变化，不能撤销"
                except OSError:
                    return False, "无法核对归类后的文件"
                if os.path.exists(f.get("origin", "")):
                    return False, "原位置已有同名文件：%s" % f.get("name", "文件")
                if not os.path.isdir(os.path.dirname(f.get("origin", ""))):
                    return False, "原文件夹不存在或存储卡未连接"
        return True, ""

    def undo_records(self, records):
        """撤销指定的一批移动记录；失败时尽力把已恢复部分滚回归类目录。"""
        active = [r for r in records if not r.get("undone")]
        ok, reason = self.can_undo_records(active)
        if not ok:
            raise ActionError(reason)
        restored = []
        try:
            for rec in reversed(active):
                for f in reversed(rec.get("files", [])):
                    if f.get("existing"):
                        copy_exact(f["now"], f["origin"])
                    else:
                        transfer_exact(f["now"], f["origin"])
                    restored.append(f)
        except Exception as exc:
            rollback_failed = False
            for f in reversed(restored):
                try:
                    if f.get("existing"):
                        os.remove(f["origin"])
                    else:
                        transfer_exact(f["origin"], f["now"])
                except Exception:
                    rollback_failed = True
            if rollback_failed:
                raise ActionError("撤销中断，且有文件没能回滚，请检查两个文件夹：%s" % exc)
            if isinstance(exc, ActionError):
                raise
            raise ActionError("撤销失败，文件已保持原状：%s" % exc)

        ats = {r.get("at") for r in active}
        with self._lock:
            for rec in self.history + self.undo_stack:
                if rec.get("at") in ats:
                    rec["undone"] = True
        for rec in active:
            rec["undone"] = True
        return {
            "groups": len({r.get("item") for r in active}),
            "files": len(restored),
            "bytes": sum(int(f.get("size") or 0) for f in restored),
        }

    # -------------------------------------------------------------- 彻底删除

    def purge(self, plan, before_remove=None, recycle=False):
        """把审定过的清单一次性抹掉。

        plan: [{"item":id, "stem":..., "files":[{path,name,kind,size}]}]
        逐个删，单个失败不影响其余，最后把失败清单一起报上去。
        """
        removed, failed, freed, complete_groups = [], [], 0, 0
        for group in plan:
            done = []
            for f in group["files"]:
                p = f["path"]
                try:
                    if before_remove is not None:
                        before_remove(group, f)
                    verify_file(f)
                    if f.get("kind") == "sidecar" and len(done) < sum(
                            1 for x in group["files"] if x.get("kind") != "sidecar"):
                        raise OSError("主文件未全部处理，已保留附属文件")
                    if recycle:
                        helper = os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(
                            os.path.abspath(__file__)))), "MacOS", "TrashFile")
                        result = subprocess.run([helper, p, *map(str, f["identity"])], capture_output=True)
                        if result.returncode:
                            raise OSError("无法移入废纸篓，文件已保留")
                    else:
                        os.remove(p)
                    freed += f["size"]
                    done.append(f["name"])
                except OSError as e:
                    failed.append({"stem": group["stem"], "item": group["item"], "kind": f.get("kind"),
                                   "name": f["name"], "error": str(e)})
            if done:
                removed.append({"item": group["item"], "stem": group["stem"], "files": done})
            if len(done) == len(group["files"]):
                complete_groups += 1
        rec = {"op": "purge", "at": time.time(), "undoable": False,
               "count": sum(len(g["files"]) for g in removed),
               "groups": complete_groups, "bytes": freed, "failed": failed,
               "stem": "%d 组" % complete_groups, "files": []}
        self._push(rec)
        return rec

    # -------------------------------------------------------------- 统计

    def summary(self):
        recent = self.history[self.epoch:]
        moved = sum(1 for r in recent if r["op"] == "move" and not r.get("undone"))
        purged = sum(r.get("groups", 0) for r in recent if r["op"] == "purge")
        freed = sum(r.get("bytes", 0) for r in recent
                    if r["op"] in ("move", "purge") and not r.get("undone"))
        return {"moved": moved, "deleted": purged, "freed": freed,
                "can_undo": any(r.get("undoable") and not r.get("undone")
                                for r in self.undo_stack)}
