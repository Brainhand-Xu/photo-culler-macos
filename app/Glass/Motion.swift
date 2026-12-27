import AppKit
import Combine


@inline(__always) func clampD(_ x: Double, _ a: Double, _ b: Double) -> Double { max(a, min(b, x)) }

/// 弹簧积分：每 1/120 秒一帧、每帧 4 个子步。
final class SpringTrack {
    struct Channel { var k: Double; var zeta: Double; var limit: Double = .infinity }
    struct Frame { var p: [Double]; var v: [Double] }
    struct ImpactShape { var x = 0, width = 1, height = 2; var baseWidth: Double }

    let channels: [Channel]
    private(set) var target: [Double]
    private var frames: [Frame] = []
    private var start: Double = 0
    var reduceMotion = false

    init(_ initial: [Double], _ channels: [Channel]) { target = initial; self.channels = channels }

    var endTime: Double { frames.isEmpty ? 0 : start + Double(frames.count - 1) / 120 }
    func animating(at t: Double) -> Bool { !frames.isEmpty && t < endTime }

    func current(at t: Double) -> Frame {
        guard !frames.isEmpty else { return Frame(p: target, v: target.map { _ in 0 }) }
        let n = min(Double(frames.count - 1), max(0, (t - start) * 120))
        let i = Int(n), f = n - Double(i)
        let a = frames[i], b = frames[min(i + 1, frames.count - 1)]
        return Frame(p: zip(a.p, b.p).map { $0 + ($1 - $0) * f },
                     v: zip(a.v, b.v).map { $0 + ($1 - $0) * f })
    }

    @discardableResult
    func to(_ next: [Double], at now: Double, instant: Bool = false, kick: [Double] = [],
            override: [Int: Double] = [:], limits requested: [Int: Double] = [:],
            impact: ImpactShape? = nil) -> Double {
        let state = current(at: now)
        frames = []
        target = next
        if instant || reduceMotion { return 0 }
        let limits = channels.indices.map { requested[$0] ?? channels[$0].limit }
        var p = state.p
        var v = state.v.indices.map { clampD(state.v[$0] + ($0 < kick.count ? kick[$0] : 0), -limits[$0], limits[$0]) }
        for (i, x) in override { p[i] = x; v[i] = 0 }
        var fs = [Frame(p: p, v: v)]
        let travel = p.indices.map { abs(next[$0] - p[$0]) / limits[$0] }.max() ?? 0
        let maxSteps = Int(((1 + travel) * 120).rounded(.up))
        for step in 0..<maxSteps {
            for _ in 0..<4 {
                for i in p.indices {
                    let c = channels[i]
                    v[i] += (-c.k * (p[i] - next[i]) - 2 * c.k.squareRoot() * c.zeta * v[i]) / 480
                    v[i] = clampD(v[i], -limits[i], limits[i])
                    p[i] += v[i] / 480
                }
            }
            fs.append(Frame(p: p, v: v))
            if step > 18 && p.indices.allSatisfy({ abs(p[$0] - next[$0]) < 0.001 && abs(v[$0]) < 0.015 }) { break }
        }
        if let impact { Self.applyImpactShape(&fs, target: next, shape: impact) }
        fs.append(Frame(p: next, v: next.map { _ in 0 }))
        frames = fs
        start = now
        return Double(fs.count - 1) / 120
    }

    func settle() { frames = [] }

    /// 当前这段轨迹每一帧的位置（测试里拿来和 motion.js 逐帧对照）。
    var trace: [[Double]] { frames.map(\.p) }

    /// motion.js applyImpactShape：到站那一刻胶囊被「撞」宽、压扁，再用低频弹簧回弹。
    static func applyImpactShape(_ frames: inout [Frame], target: [Double], shape: ImpactShape) {
        guard frames.count >= 3 else { return }
        let xi = shape.x, wi = shape.width, hi = shape.height, baseWidth = shape.baseWidth
        let startX = frames[0].p[xi], targetX = target[xi]
        let distance = abs(targetX - startX)
        guard distance >= 4, baseWidth > 0 else { return }
        let direction: Double = targetX - startX < 0 ? -1 : 1
        var arrival = -1
        for i in 1..<frames.count where (frames[i].p[xi] - targetX) * direction >= 0 { arrival = i; break }
        if arrival < 0 {
            arrival = 0
            for i in frames.indices where abs(frames[i].p[xi] - targetX) < abs(frames[arrival].p[xi] - targetX) { arrival = i }
        }
        let movementSpeed = frames[0...arrival].map { abs($0.v[xi]) }.max() ?? 0
        let alreadyStretched = max(0, frames[0].p[wi] / baseWidth - 1)
        let impactRatio = clampD(max(0.045 + (movementSpeed - 750) / 1300 * 0.075, alreadyStretched + 0.01), 0.045, 0.15)
        let shapeK = 260.0, shapeC = 2 * shapeK.squareRoot() * 0.28
        var bounce: [Double] = [impactRatio]
        var q = impactRatio, qv = 0.0
        for step in 0..<144 {
            for _ in 0..<4 { qv += (-shapeK * q - shapeC * qv) / 480; q += qv / 480 }
            bounce.append(q)
            if step > 48 && abs(q) < 0.0025 && abs(qv) < 0.04 { break }
        }
        let needed = arrival + bounce.count
        while frames.count < needed { frames.append(Frame(p: target, v: target.map { _ in 0 })) }
        let startWidth = frames[0].p[wi], startHeight = frames[0].p[hi]
        let startWV = frames[0].v[wi], startHV = frames[0].v[hi]
        for i in frames.indices {
            let q: Double, baseline: Double, heightBase: Double
            if i <= arrival {
                let raw = clampD(1 - abs(targetX - frames[i].p[xi]) / distance, 0, 1)
                let progress = raw * raw * (3 - 2 * raw)
                q = impactRatio * progress
                baseline = startWidth + (baseWidth - startWidth) * progress
                heightBase = startHeight + (1 - startHeight) * progress
            } else {
                q = bounce[min(i - arrival, bounce.count - 1)]
                baseline = baseWidth; heightBase = 1
            }
            frames[i].p[wi] = baseline + baseWidth * q
            frames[i].p[hi] = heightBase - q * 0.68
            if i <= arrival && arrival > 0 {
                let r = 1 - Double(i) / Double(arrival)
                let tangent = Double(i) / 120 * r * r
                frames[i].p[wi] += startWV * tangent
                frames[i].p[hi] += startHV * tangent
            }
        }
        for i in 1..<frames.count {
            let before = frames[max(0, i - 1)].p, after = frames[min(frames.count - 1, i + 1)].p
            let seconds = i == frames.count - 1 ? 1.0 / 120 : 2.0 / 120
            frames[i].v[wi] = (after[wi] - before[wi]) / seconds
            frames[i].v[hi] = (after[hi] - before[hi]) / seconds
        }
    }
}

/// The classic shell keeps a three-point inset even when the pill overshoots.
func segmentShellBounds(center: Double, pillWidth: Double, railWidth: Double) -> ClosedRange<Double> {
    let halfWidth = max(1, pillWidth) / 2
    return min(0, center - halfWidth - 3)...max(railWidth, center + halfWidth + 3)
}

@available(macOS 26.0, *)
final class SegmentEngine: ObservableObject {
    @Published private(set) var version = 0
    @Published private(set) var running = false
    @Published private(set) var hot: Int? = nil
    @Published private(set) var lifted = false

    var selected = 0
    private(set) var metrics: [CGRect] = []
    private(set) var trackWidth: CGFloat = 0
    private(set) var visible = false
    private var lastTarget = ""
    private var active: Drag? = nil
    private var ignoring = false
    private var stopToken = 0
    let motion = SpringTrack([0, 0, 1], [
        .init(k: 620, zeta: 0.70, limit: 2050), .init(k: 460, zeta: 0.42), .init(k: 460, zeta: 0.42)])

    private struct Drag {
        var start, last, time, velocity, offset, width: Double
        var moved = false
        var hit: Int
    }

    static var now: Double { Date().timeIntervalSinceReferenceDate }

    init() {
        motion.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private func run(_ duration: Double) {
        version &+= 1
        stopToken &+= 1
        guard duration > 0 else { running = false; return }
        running = true
        let token = stopToken
        DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.03) { [weak self] in
            guard let self, self.stopToken == token else { return }
            self.running = false
            self.version &+= 1
        }
    }

    func state(at t: Double) -> [Double] { motion.current(at: t).p }

    private func closest(_ x: Double) -> Int {
        var best = 0
        for i in metrics.indices where abs(Double(metrics[i].midX) - x) < abs(Double(metrics[best].midX) - x) { best = i }
        return best
    }

    var isDragging: Bool { active != nil }

    /// motion.js sync()：移到当前选中格。距离越远速度上限越高；原地则给一下「果冻」脉冲。
    func sync(instant: Bool = false, velocity: Double = 0, quickTap: Bool = false, emit: Bool = true) {
        guard active == nil, selected < metrics.count, metrics[selected].width > 0 else { return }
        let m = metrics[selected], x = Double(m.midX), w = Double(m.width)
        let key = "\(x):\(w)"
        if key == lastTarget && !instant && visible { return }
        let now = Self.now
        let distance = abs(x - motion.current(at: now).p[0])
        let travelLimit = clampD(800 + distance * 3.4, 1000, 2050)
        let impulse = max(quickTap ? w * 2.5 : 0, min(w * 2.6, travelLimit * 0.105))
        let traveling = distance >= 4
        let d = motion.to([x, w, 1], at: now, instant: instant || !visible,
            kick: [velocity, traveling ? 0 : impulse, traveling ? 0 : -impulse / w * 0.65],
            limits: [0: travelLimit], impact: traveling ? .init(baseWidth: w) : nil)
        visible = true
        lastTarget = key
        if emit { run(d) }
    }

    /// 格子宽度变了（角标位数变化、窗口缩放）：重新瞄准，不瞬移。
    func layout(_ frames: [CGRect], width: CGFloat) {
        // 引擎只沿水平方向运动；抽屉开合/滚动带来的纵向几何变化不是一次选择。
        let horizontal = frames.map { CGRect(x: $0.minX, y: 0, width: $0.width, height: 0) }
        guard horizontal != metrics || width != trackWidth else { return }
        metrics = horizontal
        trackWidth = width
        if var d = active {
            d.offset = motion.current(at: Self.now).p[0] - d.last
            if selected < metrics.count { d.width = Double(metrics[selected].width) }
            active = d
            return
        }
        // 保留目标去重：其他格子变化时，不给未改变的选中格注入原地回弹。
        sync(instant: !visible)
    }

    func select(_ index: Int) {
        guard index != selected || !visible else { return }
        selected = index
        lastTarget = ""
        sync()
    }

    // MARK: 指针（DragGesture 的 onChanged / onEnded）

    func pointer(_ x: Double, time: Double, disabled: (Int) -> Bool) {
        if ignoring { return }
        let now = Self.now
        guard var d = active else {
            guard !metrics.isEmpty, selected < metrics.count else { ignoring = true; return }
            let hit = metrics.firstIndex { Double($0.minX) <= x && x <= Double($0.maxX) } ?? closest(x)
            if disabled(hit) { ignoring = true; return }
            let state = motion.current(at: now).p
            let w = Double(metrics[selected].width)
            active = Drag(start: x, last: x, time: time, velocity: 0, offset: state[0] - x, width: w, hit: hit)
            let bias = clampD((x - state[0]) * 0.12, -5, 5)
            run(motion.to([state[0] + bias, w * 1.14, 0.91], at: now))
            lastTarget = ""
            lifted = true
            return
        }
        if !d.moved && abs(x - d.start) < 4 { return }
        if !d.moved {
            // 接住当前的视觉位置：按压弹簧在按下后可能已经挪了几个点
            d.offset = motion.current(at: now).p[0] - d.start
            d.moved = true
        }
        let dt = (time - d.time) * 1000
        if dt > 0 { d.velocity = d.velocity * 0.55 + (x - d.last) / dt * 450 }
        d.last = x
        d.time = time
        active = d
        guard let first = metrics.first, let last = metrics.last else { return }
        let px = clampD(d.last + d.offset, Double(first.midX), Double(last.midX))
        run(motion.to([px, d.width * 1.14, 0.91], at: now, override: [0: px]))
        let h = closest(px)
        if hot != h { hot = h }
    }

    func release(_ x: Double, time: Double, cancelled: Bool = false,
                 disabled: (Int) -> Bool, commit: (Int) -> Void) {
        defer { ignoring = false }
        guard var d = active else { return }
        if d.moved && !cancelled && x != d.last {
            pointer(x, time: time, disabled: disabled)
            d = active ?? d
        }
        active = nil
        hot = nil
        lifted = false
        let now = Self.now
        if d.moved && !cancelled {
            let velocity = (time - d.time) * 1000 > 90 ? 0 : clampD(d.velocity, -1200, 1200)
            let hit = closest(motion.current(at: now).p[0] + clampD(velocity * 0.045, -30, 30))
            let changed = !disabled(hit) && hit != selected
            if changed { selected = hit }
            lastTarget = ""
            sync(velocity: velocity)
            if changed { commit(hit) }
        } else {
            // 很短的一下点按也给一个弹性脉冲；点的是别的格子，再出发去那一格。
            let quickTap = !cancelled && motion.current(at: now).p[1] < d.width * 1.035
            lastTarget = ""
            if !cancelled && d.hit != selected && !disabled(d.hit) {
                sync(quickTap: quickTap, emit: false)
                selected = d.hit
                lastTarget = ""
                sync()
                commit(d.hit)
            } else {
                sync(quickTap: quickTap)
            }
        }
    }

    func setReduceMotion(_ reduced: Bool) {
        guard motion.reduceMotion != reduced else { return }
        motion.reduceMotion = reduced
        if reduced {
            motion.settle()
            run(0)
        }
    }

    func cancel() {
        guard active != nil else { return }
        release(0, time: Self.now, cancelled: true, disabled: { _ in true }, commit: { _ in })
    }
}
