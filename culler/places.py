"""只在本机对照片坐标进行聚类。"""
import math

# ------------------------------------------------------------------ 几何

def haversine(a, b):
    """两点间距离，米。"""
    lat1, lon1 = a
    lat2, lon2 = b
    r = 6371000.0
    p1, p2 = math.radians(lat1), math.radians(lat2)
    dp = p2 - p1
    dl = math.radians(lon2 - lon1)
    h = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * r * math.asin(min(1.0, math.sqrt(h)))


def cluster(points, radius=350):
    """points: [(key, lat, lon, t)]，按接近程度归堆。

    旅行照片在时间和空间上天然成串，所以先按时间顺序扫一遍就够了；
    扫完再把中心点靠得很近的堆并掉，这样同一个地方去了两次也能合成一堆。
    """
    if not points:
        return []
    pts = sorted(points, key=lambda p: p[3] or 0)
    groups = []
    for key, lat, lon, t in pts:
        if groups and haversine((lat, lon), groups[-1]["center"]) <= radius:
            g = groups[-1]
        else:
            g = {"keys": [], "lats": [], "lons": [], "center": (lat, lon),
                 "first": t, "last": t}
            groups.append(g)
        g["keys"].append(key)
        g["lats"].append(lat)
        g["lons"].append(lon)
        g["center"] = (sum(g["lats"]) / len(g["lats"]), sum(g["lons"]) / len(g["lons"]))
        g["first"] = min(g["first"] or t, t or 0) or t
        g["last"] = max(g["last"] or t, t or 0) or t

    # 合并中心点靠得很近的堆（同一地点分几次去）
    merged = []
    for g in groups:
        hit = None
        for m in merged:
            if haversine(g["center"], m["center"]) <= radius:
                hit = m
                break
        if hit is None:
            merged.append(g)
            continue
        hit["keys"] += g["keys"]
        hit["lats"] += g["lats"]
        hit["lons"] += g["lons"]
        hit["center"] = (sum(hit["lats"]) / len(hit["lats"]),
                         sum(hit["lons"]) / len(hit["lons"]))
        hit["first"] = min(hit["first"], g["first"])
        hit["last"] = max(hit["last"], g["last"])

    out = []
    for g in merged:
        lat, lon = g["center"]
        span = max((haversine((lat, lon), (la, lo))
                    for la, lo in zip(g["lats"], g["lons"])), default=0)
        out.append({"lat": round(lat, 6), "lon": round(lon, 6),
                    "keys": g["keys"], "count": len(g["keys"]),
                    "first": g["first"], "last": g["last"],
                    "span": int(span)})
    out.sort(key=lambda c: c["first"] or 0)
    return out


