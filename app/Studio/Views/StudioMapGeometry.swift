import CoreGraphics
import CoreLocation
import Foundation

// MARK: - Map Lasso & Polygon Geometry Engine

struct MapScreenTarget: Equatable {
    let id: String
    let point: CGPoint
    let count: Int
}

enum StudioMapGeometry {

    // MARK: - Path Metrics

    static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot(a.x - b.x, a.y - b.y)
    }

    static func polylineLength(_ pts: [CGPoint]) -> CGFloat {
        guard pts.count >= 2 else { return 0 }
        var total: CGFloat = 0
        for i in 1..<pts.count {
            total += distance(pts[i - 1], pts[i])
        }
        return total
    }

    static func polygonArea(_ pts: [CGPoint]) -> CGFloat {
        guard pts.count >= 3 else { return 0 }
        var sum: CGFloat = 0
        var j = pts.count - 1
        for i in 0..<pts.count {
            sum += (pts[j].x + pts[i].x) * (pts[j].y - pts[i].y)
            j = i
        }
        return abs(sum) * 0.5
    }

    // MARK: - Ramer-Douglas-Peucker Simplification

    static func simplifyRDP(_ pts: [CGPoint], epsilon: CGFloat) -> [CGPoint] {
        guard pts.count > 2, epsilon > 0 else { return pts }
        var maxDist: CGFloat = 0
        var splitIndex = 0
        let first = pts[0]
        let last = pts[pts.count - 1]
        for i in 1..<(pts.count - 1) {
            let d = perpendicularDistance(pts[i], lineStart: first, lineEnd: last)
            if d > maxDist {
                maxDist = d
                splitIndex = i
            }
        }
        if maxDist > epsilon {
            let left = simplifyRDP(Array(pts[0...splitIndex]), epsilon: epsilon)
            let right = simplifyRDP(Array(pts[splitIndex..<pts.count]), epsilon: epsilon)
            return Array(left.dropLast()) + right
        } else {
            return [first, last]
        }
    }

    /// Simplifies a closed freehand loop while preserving shape fidelity and bounding vertex count.
    static func simplifyClosedLasso(_ pts: [CGPoint], epsilon: CGFloat = 4.0, maxVertices: Int = 72) -> [CGPoint] {
        guard pts.count >= 3 else { return pts }
        var eps = max(1.0, epsilon)
        var simplified = simplifyClosedOnce(pts, epsilon: eps)
        var guardLoop = 0
        while simplified.count > maxVertices && guardLoop < 6 {
            eps *= 1.45
            simplified = simplifyClosedOnce(pts, epsilon: eps)
            guardLoop += 1
        }
        return simplified
    }

    private static func simplifyClosedOnce(_ pts: [CGPoint], epsilon: CGFloat) -> [CGPoint] {
        guard pts.count >= 4 else { return pts }
        // Split at the point farthest from pts[0] so closed loops simplify symmetrically.
        var farIdx = 1
        var farDist: CGFloat = -1
        for i in 1..<pts.count {
            let d = distance(pts[0], pts[i])
            if d > farDist {
                farDist = d
                farIdx = i
            }
        }
        let firstHalf = simplifyRDP(Array(pts[0...farIdx]), epsilon: epsilon)
        let secondHalf = simplifyRDP(Array(pts[farIdx..<pts.count]) + [pts[0]], epsilon: epsilon)
        let combined = Array(firstHalf.dropLast()) + Array(secondHalf.dropLast())
        if combined.count < 3 { return Array(pts.prefix(3)) }
        return combined
    }

    private static func perpendicularDistance(_ p: CGPoint, lineStart a: CGPoint, lineEnd b: CGPoint) -> CGFloat {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let lenSq = dx * dx + dy * dy
        if lenSq < 1e-6 { return distance(p, a) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lenSq))
        let proj = CGPoint(x: a.x + t * dx, y: a.y + t * dy)
        return distance(p, proj)
    }

    // MARK: - Smooth Catmull-Rom Bezier Curves

    /// Builds a smooth open Catmull-Rom spline CGPath for silky freehand lasso drawing.
    static func smoothOpenPath(points: [CGPoint], tension: CGFloat = 0.5) -> CGPath {
        let path = CGMutablePath()
        guard !points.isEmpty else { return path }
        path.move(to: points[0])
        if points.count == 1 { return path }
        if points.count == 2 {
            path.addLine(to: points[1])
            return path
        }
        let scale = tension / 3.0
        for i in 0..<(points.count - 1) {
            let p0 = i > 0 ? points[i - 1] : points[i]
            let p1 = points[i]
            let p2 = points[i + 1]
            let p3 = (i + 2 < points.count) ? points[i + 2] : p2

            let cp1 = CGPoint(
                x: p1.x + (p2.x - p0.x) * scale,
                y: p1.y + (p2.y - p0.y) * scale
            )
            let cp2 = CGPoint(
                x: p2.x - (p3.x - p1.x) * scale,
                y: p2.y - (p3.y - p1.y) * scale
            )
            path.addCurve(to: p2, control1: cp1, control2: cp2)
        }
        return path
    }

    /// Builds a smooth closed Catmull-Rom loop CGPath for settled freehand loops.
    static func smoothClosedPath(points: [CGPoint], tension: CGFloat = 0.5) -> CGPath {
        let path = CGMutablePath()
        let n = points.count
        guard n >= 3 else { return smoothOpenPath(points: points, tension: tension) }
        path.move(to: points[0])
        let scale = tension / 3.0
        for i in 0..<n {
            let p0 = points[(i - 1 + n) % n]
            let p1 = points[i]
            let p2 = points[(i + 1) % n]
            let p3 = points[(i + 2) % n]

            let cp1 = CGPoint(
                x: p1.x + (p2.x - p0.x) * scale,
                y: p1.y + (p2.y - p0.y) * scale
            )
            let cp2 = CGPoint(
                x: p2.x - (p3.x - p1.x) * scale,
                y: p2.y - (p3.y - p1.y) * scale
            )
            path.addCurve(to: p2, control1: cp1, control2: cp2)
        }
        path.closeSubpath()
        return path
    }

    static func linearPath(points: [CGPoint], closed: Bool) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first else { return path }
        path.move(to: first)
        for p in points.dropFirst() {
            path.addLine(to: p)
        }
        if closed && points.count >= 3 {
            path.closeSubpath()
        }
        return path
    }

    // MARK: - Fast Screen-Space Point-in-Polygon

    static func pointInPolygon(_ pt: CGPoint, polygon: [CGPoint]) -> Bool {
        let n = polygon.count
        guard n >= 3 else { return false }
        var inside = false
        var j = n - 1
        for i in 0..<n {
            let pi = polygon[i]
            let pj = polygon[j]
            if ((pi.y > pt.y) != (pj.y > pt.y)) {
                let denom = (pj.y - pi.y)
                let xIntersect = (pj.x - pi.x) * (pt.y - pi.y) / (denom == 0 ? 1e-9 : denom) + pi.x
                if pt.x < xIntersect {
                    inside.toggle()
                }
            }
            j = i
        }
        return inside
    }

    /// Evaluates which screen targets fall inside a candidate screen polygon using bounding-box rejection.
    static func hitTargets(in polygon: [CGPoint], targets: [MapScreenTarget]) -> (photoCount: Int, hitPoints: [CGPoint]) {
        guard polygon.count >= 3, !targets.isEmpty else { return (0, []) }
        var minX = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude
        var minY = CGFloat.greatestFiniteMagnitude
        var maxY = -CGFloat.greatestFiniteMagnitude
        for p in polygon {
            if p.x < minX { minX = p.x }
            if p.x > maxX { maxX = p.x }
            if p.y < minY { minY = p.y }
            if p.y > maxY { maxY = p.y }
        }
        var total = 0
        var hits: [CGPoint] = []
        for t in targets {
            let p = t.point
            if p.x < minX || p.x > maxX || p.y < minY || p.y > maxY { continue }
            if pointInPolygon(p, polygon: polygon) {
                total += t.count
                hits.append(p)
            }
        }
        return (total, hits)
    }

    static func centroid(of points: [CGPoint]) -> CGPoint {
        guard !points.isEmpty else { return .zero }
        var sx: CGFloat = 0
        var sy: CGFloat = 0
        for p in points {
            sx += p.x
            sy += p.y
        }
        let n = CGFloat(points.count)
        return CGPoint(x: sx / n, y: sy / n)
    }
}
