# -*- coding: utf-8 -*-
"""只读核对归档副本；排队和最终删除均由现有服务流程负责。"""
import os
import stat

from . import dupes
from .actions import same_file_contents

KINDS = ("jpg", "raw")


def clean_proofs(raw, kinds):
    """坏的证明不能退化成普通待删。保留空列表，让最终核对拒绝删除。"""
    if not isinstance(raw, dict) or not any(k in raw for k in kinds if k in KINDS):
        return {k: [] for k in kinds if k in KINDS}
    out = {}
    for k in kinds:
        if k not in KINDS or k not in raw:
            continue
        rows = raw[k] if isinstance(raw[k], list) else []
        out[k] = [{"source": r["source"], "archive": r["archive"]}
                  for r in rows if isinstance(r, dict)
                  and isinstance(r.get("source"), str) and r["source"]
                  and isinstance(r.get("archive"), str) and r["archive"]]
    return out


def _inside(path, root):
    try:
        return os.path.commonpath((os.path.realpath(path), os.path.realpath(root))) == os.path.realpath(root)
    except (ValueError, TypeError, OSError):
        return False


def _identity(path):
    try:
        st = os.lstat(path)
        if not stat.S_ISREG(st.st_mode):
            return None
        return (st.st_dev, st.st_ino, st.st_size, st.st_mtime_ns, st.st_ctime_ns)
    except (OSError, TypeError, ValueError):
        return None


def _copy_evidence(source, archive, root):
    """副本须在来源之外，且不是同 inode、符号链接或核对时发生变化的文件。"""
    if not _inside(source, root) or _inside(archive, root):
        return None
    left, right = _identity(source), _identity(archive)
    if not left or not right or left[:2] == right[:2] or left[2] != right[2]:
        return None
    if (same_file_contents(source, archive)
            and _identity(source) == left and _identity(archive) == right):
        return {"archive": archive, "root": root,
                "source_identity": left, "archive_identity": right}
    return None


def same_copy(source, archive, root):
    return bool(_copy_evidence(source, archive, root))


def check_before_remove(group, file):
    """逐文件删除前再检查身份，防止早先核对的副本在整批核对中途变化。"""
    if file.get("kind") == "sidecar" and group.get("archive_failed"):
        raise OSError("对应照片的归档核对失效，附属文件也已保留")
    check = (group.get("archive_checks") or {}).get(file["path"])
    if check and (not _inside(file["path"], check["root"])
                  or _inside(check["archive"], check["root"])
                  or _identity(file["path"]) != check["source_identity"]
                  or _identity(check["archive"]) != check["archive_identity"]):
        group["archive_failed"] = True
        raise OSError("归档副本或卡中照片在核对后已变化，未删除")


def verified_copies(items, index, source_root):
    """整种格式的所有文件都核对一致才纳入；不覆盖已有归类或待删决定。"""
    rows, failed, skipped = [], [], 0
    for item in items:
        if item.get("status") == "gone":
            continue
        assigned = {m[0] for m in (item.get("assign") or {}).get("moves", [])
                    if isinstance(m, (list, tuple)) and m}
        trashed = set(item.get("trash") or [])
        candidates = index.by_stem.get(str(item.get("stem") or "").lower(), [])
        proofs, count, size = {}, 0, 0
        for kind in KINDS:
            mine = item.get(kind) or []
            if not mine or kind in assigned or kind in trashed:
                continue
            evidence = []
            suspicious = False
            for file in mine:
                source = file.get("path") or ""
                name = str(file.get("name") or os.path.basename(source)).lower()
                matches = [r for r in candidates if r.get("kind") == kind
                           and str(r.get("name") or "").lower() == name
                           and r.get("size") == file.get("size")]
                if matches:
                    identity = dupes.group_identity(item)
                    matches = [r for r in matches
                               if not dupes.reused_number(identity, r.get("path"))]
                match = next((r for r in matches
                              if same_copy(source, r.get("path") or "", source_root)), None)
                if match is None:
                    suspicious = suspicious or bool(matches)
                    break
                evidence.append({"source": source, "archive": match["path"]})
            if len(evidence) == len(mine):
                proofs[kind] = evidence
                count += len(mine)
                size += sum(int(f.get("size") or 0) for f in mine)
            elif suspicious:
                failed.append({"stem": item.get("stem", ""),
                               "error": "%s 未找到独立且内容一致的归档副本，已保留" % kind.upper()})
        if proofs:
            rows.append({"id": item["id"], "kinds": list(proofs), "proofs": proofs,
                         "files": count, "bytes": size})
        else:
            skipped += 1
    return rows, {"groups": len(rows), "files": sum(r["files"] for r in rows),
                  "bytes": sum(r["bytes"] for r in rows), "skipped": skipped, "failed": failed}


def validate_trash_plan(plan, items_by_id, source_root):
    """删除之前重新核对证明。副本失效时保留对应格式及其附属文件。"""
    allowed, failed = [], []
    for group in plan:
        item = items_by_id.get(group["item"]) or {}
        if "archive_proof" not in item:
            allowed.append(group)
            continue
        proof = clean_proofs(item.get("archive_proof"), item.get("trash") or [])
        protected = set(proof)
        blocked, checks = set(), {}
        for kind in protected:
            files = [f for f in group.get("files", []) if f.get("kind") == kind]
            by_source = {r["source"]: r["archive"] for r in proof[kind]}
            verified = {}
            for file in files:
                evidence = _copy_evidence(file["path"], by_source.get(file["path"], ""), source_root)
                if evidence:
                    verified[file["path"]] = evidence
            if not files or len(verified) != len(files):
                blocked.add(kind)
                failed.append({"stem": group.get("stem", ""),
                               "error": "%s 归档副本已缺失、变化或无法核对，未删除卡中原片" % kind.upper()})
            else:
                checks.update(verified)
        files = [f for f in group.get("files", []) if f.get("kind") not in blocked
                 and not (blocked and f.get("kind") == "sidecar")]
        if files:
            # 先检查主片，主片失效时附属文件不能在此前已经被删除。
            files.sort(key=lambda f: f.get("kind") == "sidecar")
            allowed.append({**group, "files": files,
                            "kinds": list(dict.fromkeys(f.get("kind") for f in files)),
                            "bytes": sum(int(f.get("size") or 0) for f in files),
                            "archive_checks": checks})
    return allowed, failed
