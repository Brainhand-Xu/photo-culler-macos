import AppKit
import CoreLocation
import SwiftUI

// MARK: - Leak-Free AppKit Cursor Rect Helper

private struct StudioCursorRect: NSViewRepresentable {
    let cursor: NSCursor

    final class CursorView: NSView {
        var cursor: NSCursor = .arrow
        override func resetCursorRects() {
            addCursorRect(bounds, cursor: cursor)
        }
    }

    func makeNSView(context: Context) -> CursorView {
        let v = CursorView()
        v.cursor = cursor
        return v
    }

    func updateNSView(_ v: CursorView, context: Context) {
        if v.cursor != cursor {
            v.cursor = cursor
            v.window?.invalidateCursorRects(for: v)
        }
    }
}

// MARK: - Resizable, Apple MapKit Map Workspace

struct StudioMapWorkspace: View {
    @Environment(AppStore.self) private var store
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var bridge = StudioMapBridgeController()
    @State private var screenTargets: [MapScreenTarget] = []
    @State private var lassoStatus = MapLassoLiveStatus()
    @State private var drawSessionId: Int = 0

    // Interactive resize drag state
    @State private var heightDragBase: CGFloat? = nil
    @State private var widthDragBase: CGFloat? = nil
    @State private var hoveringHeightHandle = false
    @State private var hoveringWidthHandle = false

    private let minMapHeight: CGFloat = 260
    private let maxMapHeight: CGFloat = 780
    private let defaultMapHeight: CGFloat = 420
    private let expandedMapHeight: CGFloat = 650

    private let minSidebarWidth: CGFloat = 196
    private let maxSidebarWidth: CGFloat = 380
    private let defaultSidebarWidth: CGFloat = 248

    private var activeHeight: CGFloat {
        store.mapWorkspaceExpanded ? max(store.mapWorkspaceHeight, expandedMapHeight) : store.mapWorkspaceHeight
    }

    private var cameraLockedForDraft: Bool {
        store.mapDrawingActive && (lassoStatus.mode == .freehand || lassoStatus.mode == .sealing || lassoStatus.vertexCount > 0)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if !store.mapSidebarCollapsed {
                    placeSidebar
                        .frame(width: store.mapSidebarWidth)
                        .transition(.move(edge: .leading).combined(with: .opacity))

                    sidebarResizeHandle
                }

                mapCanvasContainer
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(height: activeHeight)

            bottomHeightResizeHandle
        }
        .onChange(of: store.places) { _, _ in
            if store.mapDrawingActive {
                refreshProjectedTargets()
            }
        }
        .onDisappear {
            if store.mapDrawingActive {
                store.mapDrawingActive = false
            }
        }
    }

    // MARK: - Left Place List Sidebar

    private var placeSidebar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(tr("地点列表", "Places"))
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if store.mapAreaIds != nil {
                    Button(tr("全部", "All")) {
                        withAnimation(.snappy(duration: 0.22)) {
                            store.clearMapAreaFilter()
                        }
                        bridge.fitAll(animated: true)
                    }
                    .buttonStyle(StudioPillButtonStyle(role: .tinted(StudioColors.filed), size: .mini))
                }
                Text(tr("\(store.places.count) 处", "\(store.places.count, noun: "place")"))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if store.places.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "mappin.slash")
                        .font(.system(size: 22))
                        .foregroundStyle(.secondary.opacity(0.7))
                    Text(tr("暂无带 GPS 坐标的照片", "No geotagged photos"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 5) {
                        ForEach(store.places) { place in
                            placeRow(place)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            Divider().opacity(0.6)

            // Quick Bottom Sidebar Summary
            HStack(spacing: 6) {
                if !store.mapDrawingActive {
                    Button {
                        startDrawingMode()
                    } label: {
                        Label(tr("圈选区域", "Select area"), systemImage: "lasso.badge.sparkles")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(StudioPillButtonStyle(role: .tinted(StudioColors.filed), size: .small))

                    if store.mapAreaIds != nil {
                        Button(tr("清除", "Clear")) {
                            withAnimation(.snappy(duration: 0.22)) {
                                store.clearMapAreaFilter()
                            }
                        }
                        .buttonStyle(StudioPillButtonStyle(role: .subtle, size: .small))
                    }
                } else {
                    Button {
                        stopDrawingMode()
                    } label: {
                        Label(tr("退出圈选", "Exit selection"), systemImage: "xmark")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(StudioPillButtonStyle(role: .secondary, size: .small))
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(StudioColors.surface))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(StudioColors.subtleStroke, lineWidth: 1))
    }

    // MARK: - Interactive Horizontal Split Handle (Sidebar Width)

    private func placeRow(_ place: PlaceCluster) -> some View {
        let isFocused = store.mapFocusPlaceId == place.idx
        let inArea: Bool
        if let ids = store.mapAreaIds {
            inArea = place.ids.contains(where: { ids.contains($0) })
        } else {
            inArea = true
        }
        let dotColor: Color = isFocused
            ? StudioColors.filed
            : (inArea ? StudioColors.filed.opacity(0.6) : Color.secondary.opacity(0.35))

        return Button {
            handleSelectPlace(place)
        } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 7, height: 7)

                VStack(alignment: .leading, spacing: 1) {
                    Text(place.displayName)
                        .font(.system(size: 12, weight: isFocused ? .semibold : .medium))
                        .foregroundStyle(inArea ? Color.primary : Color.secondary)
                        .lineLimit(1)
                    if let city = place.city, !city.isEmpty {
                        Text(city)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                StudioBadge(
                    text: "\(place.count)",
                    tint: isFocused ? StudioColors.filed : nil
                )
            }
        }
        .buttonStyle(SubtleRowButtonStyle(
            highlighted: isFocused,
            padding: EdgeInsets(top: 7, leading: 11, bottom: 7, trailing: 10)
        ))
    }

    private var sidebarResizeHandle: some View {
        ZStack {
            Color.clear
            Capsule()
                .fill(hoveringWidthHandle || widthDragBase != nil
                      ? StudioColors.filed.opacity(0.75)
                      : Color.primary.opacity(0.14))
                .frame(width: hoveringWidthHandle || widthDragBase != nil ? 4 : 3,
                       height: hoveringWidthHandle || widthDragBase != nil ? 44 : 28)
                .animation(.snappy(duration: 0.18), value: hoveringWidthHandle)
        }
        .frame(width: 12)
        .contentShape(Rectangle())
        .overlay(StudioCursorRect(cursor: .resizeLeftRight))
        .onHover { hoveringWidthHandle = $0 }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    if widthDragBase == nil { widthDragBase = store.mapSidebarWidth }
                    let proposed = (widthDragBase ?? defaultSidebarWidth) + value.translation.width
                    store.mapSidebarWidth = max(minSidebarWidth, min(maxSidebarWidth, proposed))
                }
                .onEnded { _ in
                    widthDragBase = nil
                }
        )
        .onTapGesture(count: 2) {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
                store.mapSidebarWidth = defaultSidebarWidth
            }
        }
        .help(tr("左右拖动调整地点列表宽度，双击恢复默认", "Drag to resize the list. Double-click to reset."))
    }

    // MARK: - Interactive Vertical Resize Handle (Map Workspace Height)

    private var bottomHeightResizeHandle: some View {
        ZStack {
            Color.clear
            HStack(spacing: 6) {
                Capsule()
                    .fill(hoveringHeightHandle || heightDragBase != nil
                          ? StudioColors.filed.opacity(0.85)
                          : Color.primary.opacity(0.16))
                    .frame(width: hoveringHeightHandle || heightDragBase != nil ? 58 : 38,
                           height: hoveringHeightHandle || heightDragBase != nil ? 4.5 : 3.5)
            }
            .animation(.snappy(duration: 0.18), value: hoveringHeightHandle)
        }
        .frame(height: 14)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .overlay(StudioCursorRect(cursor: .resizeUpDown))
        .onHover { hoveringHeightHandle = $0 }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    if heightDragBase == nil { heightDragBase = activeHeight }
                    let proposed = (heightDragBase ?? defaultMapHeight) + value.translation.height
                    let clamped = max(minMapHeight, min(maxMapHeight, proposed))
                    store.mapWorkspaceExpanded = false
                    store.mapWorkspaceHeight = clamped
                }
                .onEnded { _ in
                    heightDragBase = nil
                    if store.mapDrawingActive {
                        refreshProjectedTargets()
                    }
                }
        )
        .onTapGesture(count: 2) {
            withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                store.mapWorkspaceExpanded = false
                store.mapWorkspaceHeight = defaultMapHeight
            }
        }
        .help(tr("上下拖动调整地图高度，双击恢复默认高度", "Drag to resize the map. Double-click to reset."))
    }

    // MARK: - Map Canvas + 120fps Core Animation Lasso Overlay + Floating Glass HUD

    private var mapCanvasContainer: some View {
        ZStack {
                StudioAppleMapView(
                    places: store.places,
                    polygon: store.mapAreaPolygon,
                    mapStyle: store.mapStyle,
                    focusedPlaceId: store.mapFocusPlaceId,
                    activeAreaIds: store.mapAreaIds,
                    controller: bridge,
                    onSelectPlace: { place in handleSelectPlace(place) },
                    onCameraChanged: {
                        if store.mapDrawingActive { refreshProjectedTargets() }
                    }
                )

            // 2. 120fps Core Animation Freehand Lasso & Precision Polygon Overlay
            StudioMapLassoOverlay(
                isDrawing: store.mapDrawingActive,
                reduceMotion: reduceMotion,
                screenTargets: screenTargets,
                command: store.mapDrawCommand,
                commandToken: store.mapDrawCommandToken,
                onStatusChange: { next in
                    if lassoStatus != next {
                        lassoStatus = next
                    }
                },
                onCompleteScreenPolygon: { screenPts, _ in
                    completeLasso(screenPoints: screenPts)
                },
                onCancel: {
                    stopDrawingMode()
                },
                onForwardScroll: { event in
                    bridge.forwardScroll(event)
                },
                onForwardMagnify: { event in
                    bridge.forwardMagnify(event)
                }
            )
            .allowsHitTesting(store.mapDrawingActive)

            // 4. Floating Liquid Glass Map HUD Overlay
            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 8) {
                    topLeftControls
                    Spacer(minLength: 8)
                    topRightControls
                }

                if store.mapDrawingActive {
                    drawingHUD
                        .padding(.top, 8)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }

                Spacer()

                HStack(alignment: .bottom, spacing: 8) {
                    bottomLeftControls
                    Spacer()
                    bottomRightZoomControls
                }
            }
            .padding(12)
        }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(
                    store.mapDrawingActive ? StudioColors.filed.opacity(0.75) : StudioColors.subtleStroke,
                    lineWidth: store.mapDrawingActive ? 2.0 : 1.0
                )
        )
        .shadow(
            color: store.mapDrawingActive ? StudioColors.filed.opacity(0.18) : .clear,
            radius: store.mapDrawingActive ? 10 : 0
        )
        .animation(.snappy(duration: 0.24), value: store.mapDrawingActive)
    }

    // MARK: - Floating Glass HUD Controls

    private var topLeftControls: some View {
        HStack(spacing: 6) {
            // Collapse / Expand Place Sidebar
            Button {
                withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
                    store.mapSidebarCollapsed.toggle()
                }
            } label: {
                Image(systemName: "sidebar.left")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(store.mapSidebarCollapsed ? Color.secondary : Color.primary)
                    .frame(width: 30, height: 30)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: Circle())
            .help(store.mapSidebarCollapsed ? tr("展开地点列表", "Show places") : tr("收起地点列表", "Hide places"))

        }
    }

    private var topRightControls: some View {
        HStack(spacing: 6) {
            // Map Style Pill (Standard / Satellite / Hybrid)
            HStack(spacing: 2) {
                ForEach(StudioMapStyle.allCases) { style in
                    let on = store.mapStyle == style
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            store.mapStyle = style
                        }
                    } label: {
                        Text(style.title)
                            .font(.system(size: 11, weight: on ? .semibold : .medium))
                            .foregroundStyle(on ? Color.primary : Color.secondary)
                            .padding(.horizontal, 10)
                            .frame(height: 24)
                            .background(
                                Capsule()
                                    .fill(on ? StudioColors.surfaceElevated : Color.clear)
                                    .overlay(Capsule().strokeBorder(on ? StudioColors.subtleStroke : Color.clear, lineWidth: 0.5))
                                    .shadow(color: on ? .black.opacity(0.08) : .clear, radius: 2, y: 1)
                            )
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .glassEffect(.regular, in: Capsule())

            // Fit All Places
            Button {
                bridge.fitAll(animated: true)
            } label: {
                Image(systemName: "location.viewfinder")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(cameraLockedForDraft ? Color.secondary.opacity(0.45) : Color.primary)
                    .frame(width: 30, height: 30)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(cameraLockedForDraft)
            .glassEffect(.regular.interactive(), in: Circle())
            .help(tr("适配显示全部地点", "Fit all places"))

            // Quick Expand / Restore Height
            Button {
                withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                    store.mapWorkspaceExpanded.toggle()
                }
            } label: {
                Image(systemName: store.mapWorkspaceExpanded
                      ? "arrow.down.right.and.arrow.up.left"
                      : "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.primary)
                    .frame(width: 30, height: 30)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: Circle())
            .help(store.mapWorkspaceExpanded ? tr("还原地图高度", "Reset map height") : tr("展开大视野地图", "Expand map"))
        }
    }

    private var drawingHUD: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(StudioColors.filed)
                .frame(width: 8, height: 8)

            Text(drawingHintText)
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(Color.primary)
                .lineLimit(1)

            if lassoStatus.mode == .polygon && lassoStatus.vertexCount > 0 {
                Button(tr("撤销", "Undo")) {
                    store.issueMapDrawCommand(.undoVertex)
                }
                .buttonStyle(StudioPillButtonStyle(role: .secondary, size: .mini))
            }

            if lassoStatus.mode == .polygon && lassoStatus.vertexCount >= 3 {
                Button(tr("完成 (↵)", "Done (↵)")) {
                    store.issueMapDrawCommand(.finish)
                }
                .buttonStyle(StudioPillButtonStyle(role: .prominent(StudioColors.filed), size: .mini))
            }

            Button(tr("取消", "Cancel")) {
                store.issueMapDrawCommand(.cancel)
            }
            .buttonStyle(StudioPillButtonStyle(role: .subtle, size: .mini))
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .frame(height: 34)
        .glassEffect(.regular, in: Capsule())
    }

    private var drawingHintText: String {
        switch lassoStatus.mode {
        case .idle:
            return tr("按住拖动自由套索，或点选顶点闭合 · Esc 取消", "Drag to draw or click to add points · Esc cancels")
        case .freehand:
            if lassoStatus.snappingToStart {
                return tr("松开闭合 · 已框中 \(lassoStatus.livePhotoCount) 组", "Release to close · \(lassoStatus.livePhotoCount, noun: "group")")
            }
            return tr("松开完成套索 · 已框中 \(lassoStatus.livePhotoCount) 组", "Release to finish · \(lassoStatus.livePhotoCount, noun: "group")")
        case .polygon:
            if lassoStatus.snappingToStart {
                return tr("点击起点闭合 · 已框中 \(lassoStatus.livePhotoCount) 组", "Click the first point to close · \(lassoStatus.livePhotoCount, noun: "group")")
            }
            if lassoStatus.vertexCount < 3 {
                return tr("已选 \(lassoStatus.vertexCount) 个顶点（至少 3 个）", "\(lassoStatus.vertexCount, noun: "point") (minimum 3)")
            }
            return tr("\(lassoStatus.vertexCount) 个顶点 · 框中 \(lassoStatus.livePhotoCount) 组 · 双击或回车闭合", "\(lassoStatus.vertexCount, noun: "point") · \(lassoStatus.livePhotoCount, noun: "group") · Double-click or press Return to close")
        case .sealing:
            return tr("已圈选 \(lassoStatus.livePhotoCount) 组照片", "Selected \(lassoStatus.livePhotoCount, noun: "group")")
        }
    }

    private var bottomLeftControls: some View {
        HStack(spacing: 6) {
            if !store.mapDrawingActive {
                Button {
                    startDrawingMode()
                } label: {
                    Label(tr("圈选区域", "Select area"), systemImage: "lasso.badge.sparkles")
                }
                .buttonStyle(StudioPillButtonStyle(role: .glass, size: .small))

                if let ids = store.mapAreaIds {
                    HStack(spacing: 6) {
                        Text(tr("已筛 \(ids.count) 组", "\(ids.count, noun: "group")"))
                            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(StudioColors.filed)
                            .padding(.leading, 6)

                        Button(tr("清除", "Clear")) {
                            withAnimation(.snappy(duration: 0.2)) {
                                store.clearMapAreaFilter()
                            }
                        }
                        .buttonStyle(StudioPillButtonStyle(role: .subtle, size: .mini))
                    }
                    .padding(.horizontal, 6)
                    .frame(height: 30)
                    .glassEffect(.regular, in: Capsule())
                }
            }
        }
    }

    private var bottomRightZoomControls: some View {
        HStack(spacing: 2) {
            Button {
                bridge.zoomOut()
            } label: {
                Image(systemName: "minus")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(cameraLockedForDraft ? Color.secondary.opacity(0.45) : Color.primary)
                    .frame(width: 28, height: 26)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(cameraLockedForDraft)
            .help(tr("缩小", "Zoom out"))

            Divider()
                .frame(height: 13)
                .opacity(0.45)

            Button {
                bridge.zoomIn()
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(cameraLockedForDraft ? Color.secondary.opacity(0.45) : Color.primary)
                    .frame(width: 28, height: 26)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(cameraLockedForDraft)
            .help(tr("放大", "Zoom in"))
        }
        .padding(.horizontal, 4)
        .frame(height: 30)
        .glassEffect(.regular, in: Capsule())
    }

    // MARK: - Actions

    private func handleSelectPlace(_ place: PlaceCluster) {
        if store.mapFocusPlaceId == place.idx && store.mapAreaPolygon.isEmpty {
            withAnimation(.snappy(duration: 0.22)) {
                store.clearMapAreaFilter()
            }
            bridge.fitAll(animated: true)
            return
        }
        store.mapAreaPolygon = []
        store.mapFocusPlaceId = place.idx
        store.mapAreaIds = Set(place.ids)
        bridge.focusPlace(place, animated: true)
        store.showToast(tr("已筛选「\(place.displayName)」\(place.count) 组", "“\(place.displayName)” · \(place.count, noun: "group")"), kind: .info)
    }

    private func startDrawingMode() {
        drawSessionId &+= 1
        lassoStatus = MapLassoLiveStatus()
        withAnimation(.snappy(duration: 0.24)) {
            store.mapDrawingActive = true
        }
        refreshProjectedTargets()
    }

    private func stopDrawingMode() {
        drawSessionId &+= 1
        withAnimation(.snappy(duration: 0.22)) {
            store.mapDrawingActive = false
        }
        lassoStatus = MapLassoLiveStatus()
    }

    private func refreshProjectedTargets() {
        bridge.projectTargets(store.places) { projected in
            self.screenTargets = projected
        }
    }

    private func completeLasso(screenPoints: [CGPoint]) {
        let capturedSession = drawSessionId
        bridge.convertScreenPolygon(screenPoints) { coords in
            guard self.drawSessionId == capturedSession else { return }
            guard coords.count >= 3 else {
                self.stopDrawingMode()
                return
            }
            self.store.applyPolygonArea(coords)
            // Keep overlay alive briefly while the luminous seal ripple plays out, then exit drawing mode cleanly
            let delay: Double = self.reduceMotion ? 0.02 : 0.42
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                guard self.drawSessionId == capturedSession else { return }
                self.stopDrawingMode()
            }
        }
    }
}
