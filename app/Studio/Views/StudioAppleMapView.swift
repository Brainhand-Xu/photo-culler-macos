import AppKit
import CoreLocation
import MapKit
import SwiftUI

// MARK: - Unified Map Bridge Controller (Apple MapKit)

@MainActor
final class StudioMapBridgeController {
    var onFitAll: ((Bool) -> Void)?
    var onFocusPlace: ((PlaceCluster, Bool) -> Void)?
    var onZoomBy: ((Double) -> Void)?
    var onForwardScroll: ((NSEvent) -> Void)?
    var onForwardMagnify: ((NSEvent) -> Void)?
    var onProjectTargets: (([PlaceCluster], @escaping ([MapScreenTarget]) -> Void) -> Void)?
    var onConvertScreenPolygon: (([CGPoint], @escaping ([CLLocationCoordinate2D]) -> Void) -> Void)?

    func fitAll(animated: Bool = true) { onFitAll?(animated) }
    func focusPlace(_ place: PlaceCluster, animated: Bool = true) { onFocusPlace?(place, animated) }
    func zoomIn() { onZoomBy?(0.55) }
    func zoomOut() { onZoomBy?(1.82) }
    func forwardScroll(_ event: NSEvent) { onForwardScroll?(event) }
    func forwardMagnify(_ event: NSEvent) { onForwardMagnify?(event) }

    func projectTargets(_ places: [PlaceCluster], completion: @escaping ([MapScreenTarget]) -> Void) {
        if let fn = onProjectTargets {
            fn(places, completion)
        } else {
            completion([])
        }
    }

    func convertScreenPolygon(_ points: [CGPoint], completion: @escaping ([CLLocationCoordinate2D]) -> Void) {
        if let fn = onConvertScreenPolygon {
            fn(points, completion)
        } else {
            completion([])
        }
    }
}

// MARK: - Native Scroll-Isolated MKMapView

final class StudioSmoothMKMapView: MKMapView {
    override func scrollWheel(with event: NSEvent) {
        super.scrollWheel(with: event)
    }
}

// MARK: - Custom Place Cluster Annotation & Capsule Badge View

final class StudioPlaceAnnotation: NSObject, MKAnnotation {
    let place: PlaceCluster
    var coordinate: CLLocationCoordinate2D
    var title: String?
    var subtitle: String?
    var isEmphasized: Bool
    var isDimmed: Bool

    init(place: PlaceCluster, isEmphasized: Bool, isDimmed: Bool) {
        self.place = place
        self.coordinate = place.coordinate
        self.title = place.displayName
        self.subtitle = tr("\(place.count) 组照片", "\(place.count, noun: "group")")
        self.isEmphasized = isEmphasized
        self.isDimmed = isDimmed
        super.init()
    }
}

final class StudioPlaceAnnotationView: MKAnnotationView {
    static let reuseId = "StudioPlaceCapsulePin"

    private let pillLayer = CALayer()
    private let textField = NSTextField(labelWithString: "")
    private var trackingAreaRef: NSTrackingArea?
    private var hovered = false

    override init(annotation: (any MKAnnotation)?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        setupView()
    }

    required init?(coder aDecoder: NSCoder) {
        super.init(coder: aDecoder)
        setupView()
    }

    private func setupView() {
        wantsLayer = true
        canShowCallout = false
        layer?.masksToBounds = false

        pillLayer.borderColor = NSColor.white.cgColor
        pillLayer.borderWidth = 1.6
        pillLayer.shadowColor = NSColor.black.cgColor
        pillLayer.shadowOpacity = 0.24
        pillLayer.shadowRadius = 4.5
        pillLayer.shadowOffset = CGSize(width: 0, height: -2)
        layer?.addSublayer(pillLayer)

        textField.alignment = .center
        textField.textColor = .white
        textField.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .bold)
        textField.isBordered = false
        textField.drawsBackground = false
        textField.isEditable = false
        textField.isSelectable = false
        addSubview(textField)
    }

    func configure(with ann: StudioPlaceAnnotation) {
        let countStr = "\(ann.place.count)"
        textField.stringValue = countStr
        textField.sizeToFit()

        let h: CGFloat = ann.isEmphasized ? 30 : 26
        let w: CGFloat = max(h, ceil(textField.frame.width) + 16)
        frame = CGRect(x: 0, y: 0, width: w, height: h)
        centerOffset = .zero

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pillLayer.frame = bounds
        pillLayer.cornerRadius = h * 0.5
        if ann.isEmphasized {
            pillLayer.backgroundColor = NSColor(srgbRed: 0.20, green: 0.49, blue: 0.35, alpha: 1).cgColor
            pillLayer.borderWidth = 2.2
            pillLayer.shadowOpacity = 0.32
        } else if ann.isDimmed {
            pillLayer.backgroundColor = NSColor(srgbRed: 0.45, green: 0.56, blue: 0.50, alpha: 0.72).cgColor
            pillLayer.borderWidth = 1.4
            pillLayer.shadowOpacity = 0.14
        } else {
            pillLayer.backgroundColor = NSColor(srgbRed: 0.290, green: 0.576, blue: 0.420, alpha: 0.96).cgColor
            pillLayer.borderWidth = 1.6
            pillLayer.shadowOpacity = 0.24
        }
        CATransaction.commit()

        let tfSize = textField.frame.size
        textField.frame = CGRect(
            x: round((w - tfSize.width) * 0.5),
            y: round((h - tfSize.height) * 0.5) - 0.5,
            width: tfSize.width,
            height: tfSize.height
        )
        toolTip = tr("\(ann.place.displayName) · \(ann.place.count) 组照片", "\(ann.place.displayName) · \(ann.place.count, noun: "group")")
        displayPriority = ann.isEmphasized ? .required : .defaultHigh
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let old = trackingAreaRef { removeTrackingArea(old) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        animateScale(1.12)
        NSCursor.pointingHand.push()
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        animateScale(1.0)
        NSCursor.pop()
    }

    private func animateScale(_ scale: CGFloat) {
        let anim = CASpringAnimation(keyPath: "transform.scale")
        anim.toValue = scale
        anim.damping = 14
        anim.stiffness = 320
        anim.duration = anim.settlingDuration
        pillLayer.transform = CATransform3DMakeScale(scale, scale, 1)
        pillLayer.add(anim, forKey: "hoverScale")
    }
}

// MARK: - Native Apple MapKit NSViewRepresentable

struct StudioAppleMapView: NSViewRepresentable {
    var places: [PlaceCluster]
    var polygon: [CLLocationCoordinate2D]
    var mapStyle: StudioMapStyle
    var focusedPlaceId: Int?
    var activeAreaIds: Set<String>?
    var controller: StudioMapBridgeController
    var onSelectPlace: (PlaceCluster) -> Void
    var onCameraChanged: () -> Void

    final class Coordinator: NSObject, MKMapViewDelegate {
        weak var mapView: StudioSmoothMKMapView?
        var parent: StudioAppleMapView
        var lastPlaceSignature: String = ""
        var lastPolygonSignature: String = ""
        var hasFittedInitialPlaces = false

        init(_ parent: StudioAppleMapView) {
            self.parent = parent
        }

        func bind(controller: StudioMapBridgeController) {
            controller.onFitAll = { [weak self] animated in
                self?.fitAllPlaces(animated: animated)
            }
            controller.onFocusPlace = { [weak self] place, animated in
                self?.focusPlace(place, animated: animated)
            }
            controller.onZoomBy = { [weak self] factor in
                self?.zoom(by: factor)
            }
            controller.onForwardScroll = { [weak self] event in
                self?.mapView?.scrollWheel(with: event)
            }
            controller.onForwardMagnify = { [weak self] event in
                self?.mapView?.magnify(with: event)
            }
            controller.onProjectTargets = { [weak self] places, completion in
                guard let mapView = self?.mapView else { completion([]); return }
                let flipped = mapView.isFlipped
                let h = mapView.bounds.height
                let targets = places.map { p -> MapScreenTarget in
                    var pt = mapView.convert(p.coordinate, toPointTo: mapView)
                    if !flipped { pt.y = h - pt.y }
                    return MapScreenTarget(id: "\(p.idx)", point: pt, count: p.count)
                }
                completion(targets)
            }
            controller.onConvertScreenPolygon = { [weak self] points, completion in
                guard let mapView = self?.mapView else { completion([]); return }
                let flipped = mapView.isFlipped
                let h = mapView.bounds.height
                let coords = points.map { pt -> CLLocationCoordinate2D in
                    var localPt = pt
                    if !flipped { localPt.y = h - localPt.y }
                    return mapView.convert(localPt, toCoordinateFrom: mapView)
                }
                completion(coords)
            }
        }

        func fitAllPlaces(animated: Bool) {
            guard let mapView else { return }
            let list = parent.places
            guard !list.isEmpty else { return }
            if list.count == 1, let only = list.first {
                focusPlace(only, animated: animated)
                return
            }
            var rect = MKMapRect.null
            for p in list {
                let mp = MKMapPoint(p.coordinate)
                rect = rect.union(MKMapRect(origin: mp, size: MKMapSize(width: 200, height: 200)))
            }
            let pad = NSEdgeInsets(top: 56, left: 56, bottom: 56, right: 56)
            mapView.setVisibleMapRect(rect, edgePadding: pad, animated: animated)
        }

        func focusPlace(_ place: PlaceCluster, animated: Bool) {
            guard let mapView else { return }
            let spanMeters = max(1400, Double(place.span) * 3.6)
            let region = MKCoordinateRegion(
                center: place.coordinate,
                latitudinalMeters: spanMeters,
                longitudinalMeters: spanMeters
            )
            mapView.setRegion(region, animated: animated)
        }

        func zoom(by factor: Double) {
            guard let mapView else { return }
            var region = mapView.region
            let nextLat = max(0.0012, min(140.0, region.span.latitudeDelta * factor))
            let nextLon = max(0.0012, min(300.0, region.span.longitudeDelta * factor))
            region.span = MKCoordinateSpan(latitudeDelta: nextLat, longitudeDelta: nextLon)
            mapView.setRegion(region, animated: true)
        }

        // MARK: MKMapViewDelegate

        func mapView(_ mapView: MKMapView, viewFor annotation: any MKAnnotation) -> MKAnnotationView? {
            guard let placeAnn = annotation as? StudioPlaceAnnotation else { return nil }
            let view = (mapView.dequeueReusableAnnotationView(withIdentifier: StudioPlaceAnnotationView.reuseId) as? StudioPlaceAnnotationView)
                ?? StudioPlaceAnnotationView(annotation: placeAnn, reuseIdentifier: StudioPlaceAnnotationView.reuseId)
            view.annotation = placeAnn
            view.configure(with: placeAnn)
            return view
        }

        func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
            guard let ann = view.annotation as? StudioPlaceAnnotation else { return }
            mapView.deselectAnnotation(ann, animated: false)
            parent.onSelectPlace(ann.place)
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: any MKOverlay) -> MKOverlayRenderer {
            if let poly = overlay as? MKPolygon {
                let r = MKPolygonRenderer(polygon: poly)
                let green = NSColor(srgbRed: 0.290, green: 0.576, blue: 0.420, alpha: 1)
                r.fillColor = green.withAlphaComponent(0.18)
                r.strokeColor = green.withAlphaComponent(0.95)
                r.lineWidth = 2.4
                r.lineJoin = .round
                r.lineCap = .round
                return r
            }
            return MKOverlayRenderer(overlay: overlay)
        }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            parent.onCameraChanged()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> StudioSmoothMKMapView {
        let mv = StudioSmoothMKMapView()
        mv.delegate = context.coordinator
        mv.showsCompass = false
        mv.showsScale = false
        mv.showsZoomControls = false
        mv.isZoomEnabled = true
        mv.isScrollEnabled = true
        mv.isRotateEnabled = true
        mv.isPitchEnabled = true
        mv.pointOfInterestFilter = .includingAll

        context.coordinator.mapView = mv
        context.coordinator.bind(controller: controller)
        applyMapStyle(to: mv)
        syncAnnotations(on: mv, coordinator: context.coordinator)
        syncPolygon(on: mv, coordinator: context.coordinator)
        if !places.isEmpty {
            context.coordinator.hasFittedInitialPlaces = true
            DispatchQueue.main.async {
                context.coordinator.fitAllPlaces(animated: false)
            }
        }
        return mv
    }

    func updateNSView(_ mv: StudioSmoothMKMapView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.bind(controller: controller)
        applyMapStyle(to: mv)
        syncAnnotations(on: mv, coordinator: context.coordinator)
        syncPolygon(on: mv, coordinator: context.coordinator)

        if !context.coordinator.hasFittedInitialPlaces && !places.isEmpty {
            context.coordinator.hasFittedInitialPlaces = true
            context.coordinator.fitAllPlaces(animated: true)
        }
    }

    private func applyMapStyle(to mv: MKMapView) {
        switch mapStyle {
        case .standard:
            if !(mv.preferredConfiguration is MKStandardMapConfiguration) {
                let cfg = MKStandardMapConfiguration(elevationStyle: .realistic)
                mv.preferredConfiguration = cfg
            }
        case .satellite:
            if !(mv.preferredConfiguration is MKImageryMapConfiguration) {
                mv.preferredConfiguration = MKImageryMapConfiguration(elevationStyle: .realistic)
            }
        case .hybrid:
            if !(mv.preferredConfiguration is MKHybridMapConfiguration) {
                mv.preferredConfiguration = MKHybridMapConfiguration(elevationStyle: .realistic)
            }
        }
    }

    private func syncAnnotations(on mv: MKMapView, coordinator: Coordinator) {
        let areaCount = activeAreaIds?.count ?? -1
        let sig = "\(places.map { "\($0.idx):\($0.count):\($0.displayName)" }.joined(separator: "|"))#\(focusedPlaceId ?? -1)#\(areaCount)"
        guard sig != coordinator.lastPlaceSignature else { return }
        coordinator.lastPlaceSignature = sig

        let existing = mv.annotations.compactMap { $0 as? StudioPlaceAnnotation }
        if !existing.isEmpty { mv.removeAnnotations(existing) }

        let next = places.map { p -> StudioPlaceAnnotation in
            let emphasized = (focusedPlaceId == p.idx)
            let dimmed: Bool
            if let area = activeAreaIds {
                dimmed = !p.ids.contains(where: { area.contains($0) })
            } else {
                dimmed = false
            }
            return StudioPlaceAnnotation(place: p, isEmphasized: emphasized, isDimmed: dimmed)
        }
        mv.addAnnotations(next)
    }

    private func syncPolygon(on mv: MKMapView, coordinator: Coordinator) {
        let sig = polygon.map { String(format: "%.5f,%.5f", $0.latitude, $0.longitude) }.joined(separator: ";")
        guard sig != coordinator.lastPolygonSignature else { return }
        coordinator.lastPolygonSignature = sig

        let oldPolys = mv.overlays.compactMap { $0 as? MKPolygon }
        if !oldPolys.isEmpty { mv.removeOverlays(oldPolys) }

        if polygon.count >= 3 {
            var coords = polygon
            let poly = MKPolygon(coordinates: &coords, count: coords.count)
            mv.addOverlay(poly, level: .aboveLabels)
        }
    }
}
