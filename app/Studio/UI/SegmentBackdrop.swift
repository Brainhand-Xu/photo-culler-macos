import AppKit
import SwiftUI
import Combine

/// The labels and gesture surface belong to SwiftUI. Only the two moving surfaces
/// go to the compositor, so a page layout cannot interrupt an in-flight spring.
struct SegmentBackdrop: NSViewRepresentable {
    let engine: SegmentEngine
    let embedded: Bool
    @Environment(\.colorScheme) private var scheme

    init(engine: SegmentEngine, embedded: Bool) {
        self.engine = engine
        self.embedded = embedded
    }

    func makeNSView(context: Context) -> Surface { Surface(frame: .zero) }

    func updateNSView(_ view: Surface, context: Context) {
        let dark = scheme == .dark
        let base = NSColor(cgColor: StudioColors.surfaceElevated.resolve(in: context.environment).cgColor)!
        let fill = dark ? base.blended(withFraction: 0.25, of: .white) ?? base : base
        view.configure(engine: engine, embedded: embedded, fill: fill.cgColor,
                       stroke: StudioColors.subtleStroke.resolve(in: context.environment).cgColor,
                       railFill: NSColor.white.withAlphaComponent(dark ? 0.10 : 0.52).cgColor)
    }

    final class Surface: NSView {
        private let rail = NSView()
        private let glass = NSGlassEffectView()
        private let pill = CALayer()
        private weak var engine: SegmentEngine?
        private var trajectoryChanges: AnyCancellable?
        private var renderedVersion: Int?
        private var renderedSize = CGSize.zero
        private var lastEmbedded: Bool?
        private var lastFill: CGColor?
        private var lastStroke: CGColor?
        private var lastRailFill: CGColor?

        private static let proMotionRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            clipsToBounds = false
            rail.wantsLayer = true
            addSubview(rail)
            rail.addSubview(glass)
            glass.style = .regular
            pill.zPosition = 1
            pill.borderWidth = 0.5
            pill.shadowColor = NSColor.black.cgColor
            pill.shadowOpacity = 0.12
            pill.shadowRadius = 2
            pill.shadowOffset = CGSize(width: 0, height: -1)
            pill.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
            layer?.addSublayer(pill)
        }

        required init?(coder: NSCoder) { nil }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
            pill.contentsScale = scale
            rail.layer?.contentsScale = scale
        }

        func configure(engine: SegmentEngine, embedded: Bool, fill: CGColor, stroke: CGColor, railFill: CGColor) {
            if self.engine !== engine {
                self.engine = engine
                renderedVersion = nil
                trajectoryChanges = engine.$version.dropFirst().sink { [weak self] version in
                    guard let self else { return }
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    let startedAnimation = self.renderIfNeeded(version: version)
                    CATransaction.commit()
                    // Flush autonomous travel animations immediately to WindowServer before
                    // any subsequent page switch or SwiftUI layout can occupy the main thread.
                    if startedAnimation && !engine.isDragging && self.window != nil {
                        CATransaction.flush()
                    }
                }
            }
            let appearanceChanged = lastEmbedded != embedded || lastFill != fill
                || lastStroke != stroke || lastRailFill != railFill
            let needsRender = renderedVersion != engine.version || renderedSize != bounds.size
            guard appearanceChanged || needsRender else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if appearanceChanged {
                lastEmbedded = embedded
                lastFill = fill
                lastStroke = stroke
                lastRailFill = railFill
                glass.isHidden = embedded
                rail.layer?.backgroundColor = embedded ? railFill : nil
                rail.layer?.borderColor = stroke
                rail.layer?.borderWidth = embedded ? 0.5 : 0
                pill.backgroundColor = fill
                pill.borderColor = stroke
            }
            if needsRender {
                _ = renderIfNeeded()
            }
            CATransaction.commit()
        }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if rail.frame != bounds { rail.frame = bounds }
            if glass.frame != rail.bounds { glass.frame = rail.bounds }
            let radius = bounds.height / 2
            if glass.cornerRadius != radius { glass.cornerRadius = radius }
            if rail.layer?.cornerRadius != radius { rail.layer?.cornerRadius = radius }
            _ = renderIfNeeded()
            CATransaction.commit()
        }

        @discardableResult
        private func renderIfNeeded(version: Int? = nil) -> Bool {
            guard let engine, let shell = rail.layer, bounds.width > 0, bounds.height > 6,
                  renderedVersion != (version ?? engine.version) || renderedSize != bounds.size else { return false }
            renderedSize = bounds.size
            renderedVersion = version ?? engine.version
            pill.isHidden = !engine.visible
            guard engine.visible else { return false }

            let width = bounds.width, height = bounds.height - 6
            func railTransform(_ sample: [Double]) -> CATransform3D {
                let edges = segmentShellBounds(center: sample[0], pillWidth: sample[1], railWidth: width)
                let scale = (edges.upperBound - edges.lowerBound) / width
                if abs(scale - 1) < 1e-6 && abs(edges.lowerBound) < 1e-6 {
                    return CATransform3DIdentity
                }
                var transform = CATransform3DMakeScale(scale, 1, 1)
                transform.m41 = edges.lowerBound + (scale - 1) * shell.anchorPoint.x * width
                return transform
            }

            let track = engine.motion
            let target = track.target
            let targetSize = CGSize(width: max(1, target[1]), height: max(1, height * target[2]))
            pill.bounds.size = targetSize
            pill.cornerRadius = targetSize.height / 2
            pill.position = CGPoint(x: target[0], y: bounds.midY)
            let targetShellTransform = railTransform(target)
            shell.transform = targetShellTransform
            pill.removeAnimation(forKey: "travel")
            shell.removeAnimation(forKey: "travel")
            let now = SegmentEngine.now
            guard track.animating(at: now) else { return false }

            let samples = track.trace
            guard samples.count >= 2 else { return false }
            let duration = Double(samples.count - 1) / 120
            let start = CACurrentMediaTime() + (track.endTime - now) - duration
            func keyframes(_ path: String, _ values: [Any]) -> CAKeyframeAnimation {
                let animation = CAKeyframeAnimation(keyPath: path)
                animation.values = values
                animation.duration = duration
                animation.calculationMode = .linear
                animation.preferredFrameRateRange = Self.proMotionRange
                return animation
            }

            let xVaries = samples.contains { abs($0[0] - target[0]) > 1e-3 }
            let shapeVaries = samples.contains {
                abs($0[1] - target[1]) > 1e-3 || abs($0[2] - target[2]) > 1e-4
            }

            var pillAnimations: [CAAnimation] = []
            if xVaries {
                pillAnimations.append(keyframes("position.x", samples.map { $0[0] }))
            }
            if shapeVaries {
                let sizes = samples.map { CGSize(width: max(1, $0[1]), height: max(1, height * $0[2])) }
                pillAnimations.append(keyframes("bounds.size", sizes.map { NSValue(size: $0) }))
                pillAnimations.append(keyframes("cornerRadius", sizes.map { $0.height / 2 }))
            }

            var attachedAny = false
            if !pillAnimations.isEmpty {
                let travel = CAAnimationGroup()
                travel.animations = pillAnimations
                travel.duration = duration
                travel.beginTime = pill.convertTime(start, from: nil)
                travel.fillMode = .backwards
                travel.preferredFrameRateRange = Self.proMotionRange
                pill.add(travel, forKey: "travel")
                attachedAny = true
            }

            let railTransforms = samples.map { railTransform($0) }
            let shellVaries = railTransforms.contains {
                !CATransform3DEqualToTransform($0, targetShellTransform)
            }
            if shellVaries {
                let border = keyframes("transform", railTransforms.map { NSValue(caTransform3D: $0) })
                border.beginTime = shell.convertTime(start, from: nil)
                border.fillMode = .backwards
                shell.add(border, forKey: "travel")
                attachedAny = true
            }
            return attachedAny
        }
    }
}
