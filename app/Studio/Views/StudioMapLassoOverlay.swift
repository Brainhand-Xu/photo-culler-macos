import AppKit
import QuartzCore
import SwiftUI

// MARK: - Live Lasso State Summary (Low-Frequency Bridge to HUD)

struct MapLassoLiveStatus: Equatable {
    var mode: Mode = .idle
    var vertexCount: Int = 0
    var livePhotoCount: Int = 0
    var snappingToStart: Bool = false

    enum Mode: Equatable {
        case idle
        case freehand
        case polygon
        case sealing
    }
}

// MARK: - High-Framerate Core Animation Lasso & Polygon Overlay (NSView)

final class StudioMapLassoNSView: NSView {
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    var isDrawingEnabled: Bool = false {
        didSet {
            if oldValue != isDrawingEnabled {
                if !isDrawingEnabled {
                    resetDraft(animated: false)
                } else {
                    window?.invalidateCursorRects(for: self)
                }
            }
        }
    }

    var reduceMotion: Bool = false {
        didSet { updateDashAnimation() }
    }

    var screenTargets: [MapScreenTarget] = [] {
        didSet {
            if isDrawingEnabled, case .none = gesture { return }
            if isDrawingEnabled {
                redrawInteractiveLayers()
            }
        }
    }
    var accentColor: NSColor = NSColor(srgbRed: 0.290, green: 0.576, blue: 0.420, alpha: 1) {
        didSet { applyLayerColors() }
    }

    var onStatusChange: ((MapLassoLiveStatus) -> Void)?
    var onCompleteScreenPolygon: (([CGPoint], Bool) -> Void)?
    var onCancel: (() -> Void)?
    var onForwardScroll: ((NSEvent) -> Void)?
    var onForwardMagnify: ((NSEvent) -> Void)?

    // MARK: Internal Interaction State

    private enum GestureKind {
        case none
        case pendingClickOrDrag(start: CGPoint)
        case freehand
        case polygon
    }

    private var gesture: GestureKind = .none
    private var freehandPoints: [CGPoint] = []
    private var polygonVertices: [CGPoint] = []
    private var hoverPoint: CGPoint? = nil
    private var isSnappingToStart: Bool = false
    private var lastReportedStatus = MapLassoLiveStatus()
    private var trackingAreaRef: NSTrackingArea?
    private var sealResetWorkItem: DispatchWorkItem?

    private let dragThreshold: CGFloat = 8.0
    private let sampleMinStep: CGFloat = 3.2
    private let snapRadius: CGFloat = 22.0

    // MARK: Core Animation Layer Hierarchy

    private let fillLayer = CAShapeLayer()
    private let glowLayer = CAShapeLayer()
    private let strokeLayer = CAShapeLayer()
    private let guideLayer = CAShapeLayer()
    private let hitHaloLayer = CAShapeLayer()
    private let verticesLayer = CALayer()
    private let startPulseLayer = CAShapeLayer()
    private let startDotLayer = CAShapeLayer()
    private let cursorDotLayer = CAShapeLayer()
    private let rippleLayer = CAShapeLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupLayers()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupLayers()
    }

    private func setupLayers() {
        wantsLayer = true
        guard let root = layer else { return }
        root.masksToBounds = true

        fillLayer.fillRule = .evenOdd
        fillLayer.lineWidth = 0

        glowLayer.fillColor = nil
        glowLayer.lineWidth = 7.5
        glowLayer.lineCap = .round
        glowLayer.lineJoin = .round
        glowLayer.opacity = 0.28

        strokeLayer.fillColor = nil
        strokeLayer.lineWidth = 2.6
        strokeLayer.lineCap = .round
        strokeLayer.lineJoin = .round

        guideLayer.fillColor = nil
        guideLayer.lineWidth = 1.9
        guideLayer.lineCap = .round
        guideLayer.lineJoin = .round
        guideLayer.lineDashPattern = [6, 5]

        hitHaloLayer.fillColor = nil
        hitHaloLayer.lineWidth = 2.4

        startPulseLayer.fillColor = nil
        startPulseLayer.lineWidth = 2.0
        startPulseLayer.isHidden = true

        startDotLayer.lineWidth = 2.2
        startDotLayer.isHidden = true

        cursorDotLayer.lineWidth = 1.8
        cursorDotLayer.isHidden = true

        rippleLayer.fillColor = nil
        rippleLayer.lineWidth = 2.5
        rippleLayer.opacity = 0

        root.addSublayer(fillLayer)
        root.addSublayer(hitHaloLayer)
        root.addSublayer(glowLayer)
        root.addSublayer(guideLayer)
        root.addSublayer(strokeLayer)
        root.addSublayer(verticesLayer)
        root.addSublayer(startPulseLayer)
        root.addSublayer(startDotLayer)
        root.addSublayer(cursorDotLayer)
        root.addSublayer(rippleLayer)

        applyLayerColors()
        updateDashAnimation()
    }

    private func applyLayerColors() {
        let accent = accentColor.cgColor
        fillLayer.fillColor = accentColor.withAlphaComponent(0.16).cgColor
        glowLayer.strokeColor = accent
        strokeLayer.strokeColor = accent
        guideLayer.strokeColor = accentColor.withAlphaComponent(0.78).cgColor
        hitHaloLayer.strokeColor = accentColor.withAlphaComponent(0.92).cgColor
        hitHaloLayer.fillColor = accentColor.withAlphaComponent(0.18).cgColor
        startPulseLayer.strokeColor = accentColor.withAlphaComponent(0.65).cgColor
        startDotLayer.fillColor = accent
        startDotLayer.strokeColor = NSColor.white.cgColor
        cursorDotLayer.fillColor = NSColor.white.cgColor
        cursorDotLayer.strokeColor = accent
        rippleLayer.strokeColor = accent
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            self.applyLayerColors()
        }
    }

    private func updateDashAnimation() {
        guideLayer.removeAnimation(forKey: "marchingAnts")
        guard !reduceMotion else { return }
        let anim = CABasicAnimation(keyPath: "lineDashPhase")
        anim.fromValue = 0
        anim.toValue = -22
        anim.duration = 0.65
        anim.repeatCount = .infinity
        anim.isRemovedOnCompletion = false
        guideLayer.add(anim, forKey: "marchingAnts")
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let b = bounds
        fillLayer.frame = b
        glowLayer.frame = b
        strokeLayer.frame = b
        guideLayer.frame = b
        hitHaloLayer.frame = b
        verticesLayer.frame = b
        rippleLayer.frame = b
        CATransaction.commit()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let old = trackingAreaRef {
            removeTrackingArea(old)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if isDrawingEnabled {
            addCursorRect(bounds, cursor: .crosshair)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isDrawingEnabled else { return nil }
        return bounds.contains(convert(point, from: superview)) ? self : nil
    }

    // MARK: - Public Commands

    func resetDraft(animated: Bool) {
        sealResetWorkItem?.cancel()
        sealResetWorkItem = nil
        gesture = .none
        freehandPoints.removeAll()
        polygonVertices.removeAll()
        hoverPoint = nil
        isSnappingToStart = false
        clearAllShapes(animated: animated)
        reportStatus(mode: .idle, vertexCount: 0, livePhotoCount: 0, snapping: false)
    }

    func undoLastVertex() {
        guard isDrawingEnabled else { return }
        if case .polygon = gesture, !polygonVertices.isEmpty {
            polygonVertices.removeLast()
            if polygonVertices.isEmpty {
                gesture = .none
            }
            rebuildVertexNodes(animateLatest: false)
            redrawInteractiveLayers()
        } else if case .freehand = gesture {
            resetDraft(animated: true)
        }
    }

    func finishCurrentPolygon() {
        guard isDrawingEnabled else { return }
        if case .polygon = gesture, polygonVertices.count >= 3 {
            completeSelection(points: polygonVertices, isFreehand: false)
        }
    }

    // MARK: - Scroll / Magnify Pass-through Before Active Stroke Starts

    override func scrollWheel(with event: NSEvent) {
        guard case .none = gesture else { return }
        onForwardScroll?(event)
    }

    override func magnify(with event: NSEvent) {
        guard case .none = gesture else { return }
        onForwardMagnify?(event)
    }

    // MARK: - Mouse & Trackpad Event Engine (Zero SwiftUI Overhead)

    override func mouseEntered(with event: NSEvent) {
        guard isDrawingEnabled else { return }
        hoverPoint = convert(event.locationInWindow, from: nil)
        NSCursor.crosshair.set()
        redrawInteractiveLayers()
    }

    override func mouseExited(with event: NSEvent) {
        guard isDrawingEnabled else { return }
        hoverPoint = nil
        cursorDotLayer.isHidden = true
        redrawInteractiveLayers()
    }

    override func mouseMoved(with event: NSEvent) {
        guard isDrawingEnabled else { return }
        hoverPoint = convert(event.locationInWindow, from: nil)
        updateCursorDot(at: hoverPoint!)
        if case .polygon = gesture {
            redrawInteractiveLayers()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        guard isDrawingEnabled else { return }
        if case .polygon = gesture, !polygonVertices.isEmpty {
            undoLastVertex()
        } else {
            onCancel?()
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isDrawingEnabled else { return }
        sealResetWorkItem?.cancel()
        let pt = convert(event.locationInWindow, from: nil)
        hoverPoint = pt

        // Double-click finishes precision polygon cleanly
        if event.clickCount >= 2, case .polygon = gesture, polygonVertices.count >= 3 {
            completeSelection(points: polygonVertices, isFreehand: false)
            return
        }

        // Clicking near start vertex closes precision polygon
        if case .polygon = gesture, polygonVertices.count >= 3,
           let first = polygonVertices.first,
           StudioMapGeometry.distance(pt, first) <= snapRadius {
            completeSelection(points: polygonVertices, isFreehand: false)
            return
        }

        switch gesture {
        case .none:
            gesture = .pendingClickOrDrag(start: pt)
            freehandPoints = [pt]
            updateCursorDot(at: pt)
        case .polygon:
            polygonVertices.append(pt)
            rebuildVertexNodes(animateLatest: true)
            redrawInteractiveLayers()
        case .pendingClickOrDrag, .freehand:
            break
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDrawingEnabled else { return }
        let pt = convert(event.locationInWindow, from: nil)
        hoverPoint = pt
        updateCursorDot(at: pt)

        switch gesture {
        case .pendingClickOrDrag(let start):
            if StudioMapGeometry.distance(start, pt) >= dragThreshold {
                gesture = .freehand
                freehandPoints = [start, pt]
                showStartBeacon(at: start, animated: true)
                redrawInteractiveLayers()
            }
        case .freehand:
            let step: CGFloat = freehandPoints.count > 450 ? 6.5 : sampleMinStep
            if freehandPoints.count < 900,
               let last = freehandPoints.last,
               StudioMapGeometry.distance(last, pt) >= step {
                freehandPoints.append(pt)
                redrawInteractiveLayers()
            }
        case .polygon:
            // Smoothly move only the latest vertex layer without rebuilding all vertex sublayers
            if !polygonVertices.isEmpty {
                polygonVertices[polygonVertices.count - 1] = pt
                moveLatestVertexNode(to: pt)
                redrawInteractiveLayers()
            }
        case .none:
            break
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard isDrawingEnabled else { return }
        let pt = convert(event.locationInWindow, from: nil)
        hoverPoint = pt

        switch gesture {
        case .pendingClickOrDrag(let start):
            // User performed a crisp click -> switch to precision polygon vertex mode
            gesture = .polygon
            freehandPoints.removeAll()
            polygonVertices = [start]
            showStartBeacon(at: start, animated: true)
            rebuildVertexNodes(animateLatest: true)
            redrawInteractiveLayers()

        case .freehand:
            if let last = freehandPoints.last, StudioMapGeometry.distance(last, pt) >= 1.5 {
                freehandPoints.append(pt)
            }
            let len = StudioMapGeometry.polylineLength(freehandPoints)
            let area = StudioMapGeometry.polygonArea(freehandPoints)
            let bboxArea = boundingBoxArea(freehandPoints)
            if freehandPoints.count >= 5 && len >= 36 && (area >= 180 || bboxArea >= 320) {
                let simplified = StudioMapGeometry.simplifyClosedLasso(freehandPoints, epsilon: 4.0, maxVertices: 68)
                completeSelection(points: simplified, isFreehand: true)
            } else {
                // Too small to be an intentional loop -> clean graceful fade reset
                resetDraft(animated: true)
            }

        case .polygon, .none:
            break
        }
    }

    // MARK: - Core Animation Drawing & Visual Feedback

    private func updateCursorDot(at pt: CGPoint) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let r: CGFloat = 4.5
        cursorDotLayer.isHidden = false
        cursorDotLayer.frame = CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)
        cursorDotLayer.path = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: r * 2, height: r * 2), transform: nil)
        CATransaction.commit()
    }

    private func showStartBeacon(at pt: CGPoint, animated: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let dotR: CGFloat = 5.5
        startDotLayer.isHidden = false
        startDotLayer.frame = CGRect(x: pt.x - dotR, y: pt.y - dotR, width: dotR * 2, height: dotR * 2)
        startDotLayer.path = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: dotR * 2, height: dotR * 2), transform: nil)

        let pulseR: CGFloat = 13.0
        startPulseLayer.isHidden = false
        startPulseLayer.frame = CGRect(x: pt.x - pulseR, y: pt.y - pulseR, width: pulseR * 2, height: pulseR * 2)
        startPulseLayer.path = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: pulseR * 2, height: pulseR * 2), transform: nil)
        CATransaction.commit()

        if animated && !reduceMotion {
            let scale = CASpringAnimation(keyPath: "transform.scale")
            scale.fromValue = 0.25
            scale.toValue = 1.0
            scale.damping = 14
            scale.stiffness = 280
            scale.duration = scale.settlingDuration
            startDotLayer.add(scale, forKey: "popIn")

            let pulse = CAAnimationGroup()
            let s = CABasicAnimation(keyPath: "transform.scale")
            s.fromValue = 0.65
            s.toValue = 1.45
            let o = CABasicAnimation(keyPath: "opacity")
            o.fromValue = 0.85
            o.toValue = 0.0
            pulse.animations = [s, o]
            pulse.duration = 1.35
            pulse.repeatCount = .infinity
            pulse.timingFunction = CAMediaTimingFunction(name: .easeOut)
            startPulseLayer.add(pulse, forKey: "beaconPulse")
        }
    }

    private func updateSnapVisual(snapping: Bool, anchor: CGPoint?) {
        guard snapping != isSnappingToStart else { return }
        isSnappingToStart = snapping
        if snapping {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        guard anchor != nil else { return }
        if !reduceMotion {
            let anim = CASpringAnimation(keyPath: "transform.scale")
            anim.fromValue = snapping ? 1.0 : 1.42
            anim.toValue = snapping ? 1.42 : 1.0
            anim.damping = 13
            anim.stiffness = 320
            anim.duration = anim.settlingDuration
            startDotLayer.transform = snapping
                ? CATransform3DMakeScale(1.42, 1.42, 1)
                : CATransform3DIdentity
            startDotLayer.add(anim, forKey: "snapScale")
        } else {
            startDotLayer.transform = snapping
                ? CATransform3DMakeScale(1.35, 1.35, 1)
                : CATransform3DIdentity
        }
    }

    private func moveLatestVertexNode(to pt: CGPoint) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if polygonVertices.count == 1 {
            let dotR: CGFloat = 5.5
            startDotLayer.frame = CGRect(x: pt.x - dotR, y: pt.y - dotR, width: dotR * 2, height: dotR * 2)
            let pulseR: CGFloat = 13.0
            startPulseLayer.frame = CGRect(x: pt.x - pulseR, y: pt.y - pulseR, width: pulseR * 2, height: pulseR * 2)
        } else if let lastLayer = verticesLayer.sublayers?.last {
            let r: CGFloat = 4.5
            lastLayer.frame = CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)
        }
        CATransaction.commit()
    }

    private func boundingBoxArea(_ pts: [CGPoint]) -> CGFloat {
        guard pts.count >= 3 else { return 0 }
        var minX = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude
        var minY = CGFloat.greatestFiniteMagnitude
        var maxY = -CGFloat.greatestFiniteMagnitude
        for p in pts {
            if p.x < minX { minX = p.x }
            if p.x > maxX { maxX = p.x }
            if p.y < minY { minY = p.y }
            if p.y > maxY { maxY = p.y }
        }
        return max(0, maxX - minX) * max(0, maxY - minY)
    }

    private func rebuildVertexNodes(animateLatest: Bool) {
        verticesLayer.sublayers?.forEach { $0.removeFromSuperlayer() }
        guard !polygonVertices.isEmpty else {
            startDotLayer.isHidden = true
            startPulseLayer.isHidden = true
            return
        }
        if let first = polygonVertices.first {
            showStartBeacon(at: first, animated: polygonVertices.count == 1 && animateLatest)
        }
        for i in 1..<polygonVertices.count {
            let pt = polygonVertices[i]
            let node = CAShapeLayer()
            let r: CGFloat = 4.5
            node.frame = CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)
            node.path = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: r * 2, height: r * 2), transform: nil)
            node.fillColor = NSColor.white.cgColor
            node.strokeColor = accentColor.cgColor
            node.lineWidth = 2.2
            verticesLayer.addSublayer(node)

            if animateLatest && i == polygonVertices.count - 1 && !reduceMotion {
                let pop = CASpringAnimation(keyPath: "transform.scale")
                pop.fromValue = 0.2
                pop.toValue = 1.0
                pop.damping = 14
                pop.stiffness = 320
                pop.duration = pop.settlingDuration
                node.add(pop, forKey: "vertexPop")
            }
        }
    }

    private func redrawInteractiveLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        switch gesture {
        case .freehand:
            let pts = freehandPoints
            let openSmooth = StudioMapGeometry.smoothOpenPath(points: pts, tension: 0.48)
            strokeLayer.path = openSmooth
            glowLayer.path = openSmooth

            if pts.count >= 3 {
                let closedFill = StudioMapGeometry.smoothClosedPath(points: pts, tension: 0.45)
                fillLayer.path = closedFill

                // Dashed closing preview line from cursor back to start
                let guide = CGMutablePath()
                if let last = pts.last, let first = pts.first {
                    guide.move(to: last)
                    guide.addLine(to: first)
                }
                guideLayer.path = guide

                let snap = pts.count >= 10 && StudioMapGeometry.distance(pts.last!, pts.first!) <= snapRadius
                updateSnapVisual(snapping: snap, anchor: pts.first)

                let (count, hits) = StudioMapGeometry.hitTargets(in: pts, targets: screenTargets)
                updateHitHalos(points: hits)
                reportStatus(mode: .freehand, vertexCount: pts.count, livePhotoCount: count, snapping: snap)
            } else {
                fillLayer.path = nil
                guideLayer.path = nil
                hitHaloLayer.path = nil
                reportStatus(mode: .freehand, vertexCount: pts.count, livePhotoCount: 0, snapping: false)
            }

        case .polygon:
            let verts = polygonVertices
            let solid = StudioMapGeometry.linearPath(points: verts, closed: false)
            strokeLayer.path = solid
            glowLayer.path = solid

            var snap = false
            var previewPoly = verts
            let guide = CGMutablePath()

            if let last = verts.last, let hover = hoverPoint {
                if verts.count >= 3, let first = verts.first,
                   StudioMapGeometry.distance(hover, first) <= snapRadius {
                    snap = true
                    guide.move(to: last)
                    guide.addLine(to: first)
                } else {
                    guide.move(to: last)
                    guide.addLine(to: hover)
                    if verts.count >= 2, let first = verts.first {
                        guide.move(to: hover)
                        guide.addLine(to: first)
                    }
                    previewPoly.append(hover)
                }
            } else if verts.count >= 3, let last = verts.last, let first = verts.first {
                guide.move(to: last)
                guide.addLine(to: first)
            }

            guideLayer.path = guide
            updateSnapVisual(snapping: snap, anchor: verts.first)

            if previewPoly.count >= 3 {
                fillLayer.path = StudioMapGeometry.linearPath(points: previewPoly, closed: true)
                let (count, hits) = StudioMapGeometry.hitTargets(in: previewPoly, targets: screenTargets)
                updateHitHalos(points: hits)
                reportStatus(mode: .polygon, vertexCount: verts.count, livePhotoCount: count, snapping: snap)
            } else {
                fillLayer.path = nil
                hitHaloLayer.path = nil
                reportStatus(mode: .polygon, vertexCount: verts.count, livePhotoCount: 0, snapping: false)
            }

        case .none, .pendingClickOrDrag:
            strokeLayer.path = nil
            glowLayer.path = nil
            fillLayer.path = nil
            guideLayer.path = nil
            hitHaloLayer.path = nil
            updateSnapVisual(snapping: false, anchor: nil)
            reportStatus(mode: .idle, vertexCount: 0, livePhotoCount: 0, snapping: false)
        }

        CATransaction.commit()
    }

    private func updateHitHalos(points: [CGPoint]) {
        guard !points.isEmpty else {
            hitHaloLayer.path = nil
            return
        }
        let path = CGMutablePath()
        let r: CGFloat = 17.0
        for p in points {
            path.addEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
        }
        hitHaloLayer.path = path
    }

    // MARK: - Completion Seal Animation

    private func completeSelection(points: [CGPoint], isFreehand: Bool) {
        let closedPath = isFreehand
            ? StudioMapGeometry.smoothClosedPath(points: points, tension: 0.45)
            : StudioMapGeometry.linearPath(points: points, closed: true)

        let (count, hits) = StudioMapGeometry.hitTargets(in: points, targets: screenTargets)
        reportStatus(mode: .sealing, vertexCount: points.count, livePhotoCount: count, snapping: false)
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        strokeLayer.path = closedPath
        glowLayer.path = closedPath
        fillLayer.path = closedPath
        guideLayer.path = nil
        updateHitHalos(points: hits)
        startPulseLayer.removeAllAnimations()
        startPulseLayer.isHidden = true
        startDotLayer.isHidden = true
        cursorDotLayer.isHidden = true
        verticesLayer.sublayers?.forEach { $0.removeFromSuperlayer() }
        CATransaction.commit()

        gesture = .none
        freehandPoints.removeAll()
        polygonVertices.removeAll()
        isSnappingToStart = false

        // Immediately notify parent so the map filters & draws its geo-anchored polygon
        onCompleteScreenPolygon?(points, isFreehand)

        if reduceMotion {
            clearAllShapes(animated: false)
            return
        }

        // Play graceful luminous seal pulse + outward ripple from polygon centroid
        let center = StudioMapGeometry.centroid(of: points)
        let r0: CGFloat = 18
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rippleLayer.frame = CGRect(x: center.x - r0, y: center.y - r0, width: r0 * 2, height: r0 * 2)
        rippleLayer.path = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: r0 * 2, height: r0 * 2), transform: nil)
        rippleLayer.opacity = 0.0
        CATransaction.commit()

        let rippleGroup = CAAnimationGroup()
        let rScale = CABasicAnimation(keyPath: "transform.scale")
        rScale.fromValue = 0.6
        rScale.toValue = 3.2
        let rOpacity = CABasicAnimation(keyPath: "opacity")
        rOpacity.fromValue = 0.72
        rOpacity.toValue = 0.0
        rippleGroup.animations = [rScale, rOpacity]
        rippleGroup.duration = 0.42
        rippleGroup.timingFunction = CAMediaTimingFunction(name: .easeOut)
        rippleLayer.add(rippleGroup, forKey: "sealRipple")

        let strokeFlash = CAKeyframeAnimation(keyPath: "lineWidth")
        strokeFlash.values = [2.6, 4.2, 2.2]
        strokeFlash.keyTimes = [0, 0.35, 1]
        strokeFlash.duration = 0.34
        strokeLayer.add(strokeFlash, forKey: "sealFlash")

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1.0
        fade.toValue = 0.0
        fade.beginTime = CACurrentMediaTime() + 0.14
        fade.duration = 0.28
        fade.fillMode = .forwards
        fade.isRemovedOnCompletion = false
        strokeLayer.add(fade, forKey: "sealFade")
        glowLayer.add(fade, forKey: "sealFade")
        fillLayer.add(fade, forKey: "sealFade")
        hitHaloLayer.add(fade, forKey: "sealFade")

        let item = DispatchWorkItem { [weak self] in
            self?.clearAllShapes(animated: false)
        }
        sealResetWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.44, execute: item)
    }

    private func clearAllShapes(animated: Bool) {
        let cleanup = {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.strokeLayer.removeAllAnimations()
            self.glowLayer.removeAllAnimations()
            self.fillLayer.removeAllAnimations()
            self.hitHaloLayer.removeAllAnimations()
            self.startPulseLayer.removeAllAnimations()
            self.rippleLayer.removeAllAnimations()

            self.strokeLayer.opacity = 1
            self.glowLayer.opacity = 0.28
            self.fillLayer.opacity = 1
            self.hitHaloLayer.opacity = 1

            self.strokeLayer.path = nil
            self.glowLayer.path = nil
            self.fillLayer.path = nil
            self.guideLayer.path = nil
            self.hitHaloLayer.path = nil
            self.rippleLayer.path = nil
            self.startDotLayer.isHidden = true
            self.startPulseLayer.isHidden = true
            self.cursorDotLayer.isHidden = true
            self.startDotLayer.transform = CATransform3DIdentity
            self.verticesLayer.sublayers?.forEach { $0.removeFromSuperlayer() }
            CATransaction.commit()
        }

        if animated && !reduceMotion && strokeLayer.path != nil {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1.0
            fade.toValue = 0.0
            fade.duration = 0.18
            fade.fillMode = .forwards
            fade.isRemovedOnCompletion = false
            strokeLayer.add(fade, forKey: "quickFade")
            fillLayer.add(fade, forKey: "quickFade")
            guideLayer.add(fade, forKey: "quickFade")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.19, execute: cleanup)
        } else {
            cleanup()
        }
    }

    private func reportStatus(mode: MapLassoLiveStatus.Mode, vertexCount: Int, livePhotoCount: Int, snapping: Bool) {
        let next = MapLassoLiveStatus(
            mode: mode,
            vertexCount: vertexCount,
            livePhotoCount: livePhotoCount,
            snappingToStart: snapping
        )
        guard next != lastReportedStatus else { return }
        lastReportedStatus = next
        onStatusChange?(next)
    }
}

// MARK: - SwiftUI Bridge for Lasso Overlay

struct StudioMapLassoOverlay: NSViewRepresentable {
    var isDrawing: Bool
    var reduceMotion: Bool
    var screenTargets: [MapScreenTarget]
    var command: MapDrawCommand?
    var commandToken: Int
    var onStatusChange: (MapLassoLiveStatus) -> Void
    var onCompleteScreenPolygon: ([CGPoint], Bool) -> Void
    var onCancel: () -> Void
    var onForwardScroll: (NSEvent) -> Void
    var onForwardMagnify: (NSEvent) -> Void

    final class Coordinator {
        var lastCommandToken: Int = 0
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> StudioMapLassoNSView {
        let v = StudioMapLassoNSView()
        v.isDrawingEnabled = isDrawing
        v.reduceMotion = reduceMotion
        v.screenTargets = screenTargets
        v.onStatusChange = onStatusChange
        v.onCompleteScreenPolygon = onCompleteScreenPolygon
        v.onCancel = onCancel
        v.onForwardScroll = onForwardScroll
        v.onForwardMagnify = onForwardMagnify
        return v
    }

    func updateNSView(_ v: StudioMapLassoNSView, context: Context) {
        v.isDrawingEnabled = isDrawing
        v.reduceMotion = reduceMotion
        v.screenTargets = screenTargets
        v.onStatusChange = onStatusChange
        v.onCompleteScreenPolygon = onCompleteScreenPolygon
        v.onCancel = onCancel
        v.onForwardScroll = onForwardScroll
        v.onForwardMagnify = onForwardMagnify

        if commandToken != context.coordinator.lastCommandToken {
            context.coordinator.lastCommandToken = commandToken
            if let cmd = command {
                switch cmd {
                case .cancel:
                    v.resetDraft(animated: true)
                    onCancel()
                case .finish:
                    v.finishCurrentPolygon()
                case .undoVertex:
                    v.undoLastVertex()
                }
            }
        }
    }
}
