import Cocoa
import SwiftUI

// MARK: - Floating Studio Chrome Root (Direction C + Original In-Place Morphing Menus)

struct RootStudioView: View {
    @Environment(AppStore.self) private var store
    @Namespace private var chromeNS
    @State private var pop = TopMorphPopoverState()
    @State private var isFullscreen = false
    @State private var keyMonitor: Any? = nil
    @State private var liveSpaceDown = false

    var body: some View {
        @Bindable var bindableStore = store

        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                // 1. Full-bleed Edge-to-Edge Content Canvas
                StudioColors.canvas
                    .ignoresSafeArea()

                if !store.serverReady {
                    bootView
                } else if !store.hasSource {
                    SourcePickerView()
                } else {
                    activeContentView
                }

                if store.renderedViewMode != .cull && store.hasSource && store.floatingInspectorPresented && !store.zoomOpen {
                    StudioInspectorPanel()
                        .frame(width: 276)
                        .modifier(StudioFloatingWing())
                        .padding(.top, 58)
                        .padding([.trailing, .bottom], 14)
                        .frame(width: geo.size.width, height: geo.size.height, alignment: .topTrailing)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }

                // 2. Floating Top Liquid Glass Navigation Bar
                if store.serverReady && !store.zoomOpen {
                    FloatingTopChrome(
                        chromeNS: chromeNS,
                        pop: pop,
                        isFullscreen: isFullscreen,
                        windowWidth: geo.size.width
                    )
                    .padding(.top, 9)
                    .frame(width: geo.size.width, alignment: .top)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }

                // 3. Original In-Place Morphing Liquid Glass Menus (No speech-bubble arrow!)
                if store.serverReady && !store.zoomOpen && pop.open != .none {
                    TopMorphPopoversLayer(pop: pop, windowSize: geo.size)
                }

                // 4. Bottom-Center Floating Toast Stack
                VStack {
                    Spacer()
                    if store.isPhotosMode && store.photosBackgroundLoading && store.photosCloudActive {
                        Text(store.photosCloudStatus)
                            .font(.system(size: 12, weight: .medium).monospacedDigit())
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .glassEffect(.regular, in: Capsule())
                    }
                    StudioToastOverlay()
                        .padding(.bottom, toastBottomPadding)
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .allowsHitTesting(!store.toasts.isEmpty)
            }
            .coordinateSpace(.named("studioRoot"))
        }
        .ignoresSafeArea(.all, edges: .top)
        .sheet(item: $bindableStore.activeSheet) { sheet in
            StudioSheetHost(sheet: sheet)
                .environment(store)
        }
        .environment(\.locale, LanguagePreferences.shared.locale)
        .preferredColorScheme(store.preferredColorScheme)
        .onAppear {
            installKeyboardMonitor()
            observeFullscreen()
        }
        .onChange(of: store.activeSheet) { _, sheet in
            if sheet != nil { store.stopLivePhoto() }
        }
        .onChange(of: pop.open) { _, menu in
            if menu != .none { store.stopLivePhoto() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            liveSpaceDown = false
            store.stopLivePhoto()
        }
        .onDisappear {
            store.stopLivePhoto()
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            keyMonitor = nil
        }
    }

    private var toastBottomPadding: CGFloat {
        if store.zoomOpen { return 76 }
        if store.renderedViewMode == .cull && store.hasSource {
            return store.filmstripVisible ? 92 : 22
        }
        if store.renderedViewMode == .overview && !store.selectedIds.isEmpty {
            return 104
        }
        return 22
    }

    @ViewBuilder
    private var activeContentView: some View {
        switch store.renderedViewMode {
        case .cull:
            CullView()
        case .overview:
            OverviewView()
        case .trash:
            TrashView()
        case .check:
            InspectView()
        case .progress:
            StudioProgressView()
        case .log:
            LogView()
        }
    }

    private var bootView: some View {
        VStack(spacing: 16) {
            if let err = store.bootError {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 36))
                    .foregroundStyle(StudioColors.danger)
                Text(tr("本地服务启动失败", "Local service failed to start"))
                    .font(.system(size: 16, weight: .semibold))
                Text(err)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            } else {
                ProgressView()
                    .controlSize(.large)
                Text(tr("正在启动照片筛查引擎…", "Starting Photo Culler…"))
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func observeFullscreen() {
        NotificationCenter.default.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: nil, queue: .main) { _ in
            withAnimation(.snappy(duration: 0.25)) { isFullscreen = true }
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didExitFullScreenNotification, object: nil, queue: .main) { _ in
            withAnimation(.snappy(duration: 0.25)) { isFullscreen = false }
        }
    }

    // MARK: Global Keyboard Engine

    private func installKeyboardMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { event in
            if handleKeyEvent(event) { return nil }
            return event
        }
    }

    private func isEditingText() -> Bool {
        guard let responder = NSApp.keyWindow?.firstResponder else { return false }
        return responder is NSTextView || responder is NSTextField
    }

    private func handleKeyEvent(_ event: NSEvent) -> Bool {
        if event.type == .keyUp {
            guard event.keyCode == 49, liveSpaceDown else { return false }
            liveSpaceDown = false
            store.stopLivePhoto()
            return true
        }
        let chars = (event.charactersIgnoringModifiers ?? "").lowercased()
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let keyCode = event.keyCode

        if keyCode == 53 { // Escape
            if store.zoomOpen { store.zoomOpen = false; return true }
            if store.activeSheet != nil {
                if !store.isBusy { store.activeSheet = nil }
                return true
            }
            if pop.open != .none { pop.hide(); return true }
            if isEditingText() {
                NSApp.keyWindow?.makeFirstResponder(nil)
                return true
            }
            if store.viewMode == .overview && store.mapDrawingActive {
                store.issueMapDrawCommand(.cancel)
                return true
            }
            if store.viewMode == .overview && !store.selectedIds.isEmpty {
                store.selectedIds.removeAll()
                return true
            }
            if store.checkIds != nil {
                store.checkIds = nil
                return true
            }
            return false
        }

        if isEditingText() || store.activeSheet != nil || pop.open != .none { return false }
        guard store.serverReady else { return false }

        if store.viewMode == .overview && store.mapDrawingActive {
            if keyCode == 36 || keyCode == 76 { // Return / Enter
                store.issueMapDrawCommand(.finish)
                return true
            }
            if keyCode == 51 || keyCode == 117 || (mods.contains(.command) && chars == "z") { // Delete / Backspace / Cmd+Z
                store.issueMapDrawCommand(.undoVertex)
                return true
            }
        }

        if keyCode == 49 && mods.isEmpty && store.viewMode == .cull && store.renderedViewMode == .cull,
           store.isPhotosMode && store.currentIsLivePhoto {
            if !event.isARepeat {
                liveSpaceDown = true
                store.startLivePhotoPlayback()
            }
            return true
        }

        if chars == "f" && mods.isEmpty && store.viewMode == .cull && store.isPhotosMode {
            if !event.isARepeat { store.triggerDebounced(key: "f") { store.toggleFavoritePhotos() } }
            return true
        }

        if store.zoomOpen {
            if chars == "z" { store.zoomOpen = false; return true }
            return false
        }

        if mods.contains(.command) && !mods.contains(.option) {
            if chars == "s" && store.hasSource { store.prepareSave(); return true }
            if chars == "z" && store.hasSource { store.performUndo(); return true }
            if chars == "a" && store.viewMode == .overview && store.hasSource {
                store.selectedIds = Set(store.overviewItems.map(\.id))
                return true
            }
            if let num = Int(chars), (1...6).contains(num), store.hasSource {
                store.switchView(StudioView.allCases[num - 1])
                return true
            }
            return false
        }

        if mods.contains(.option) || mods.contains(.control) { return false }
        guard store.hasSource else { return false }

        if chars == "?" { store.activeSheet = .shortcuts; return true }
        if chars == "i" {
            withAnimation(.snappy(duration: 0.26)) { store.toggleCurrentInspector() }
            return true
        }
        if chars == "u" {
            if !event.isARepeat { store.triggerDebounced(key: "u") { store.performUndo() } }
            return true
        }
        if chars == "[" { store.stepDay(delta: -1); return true }
        if chars == "]" { store.stepDay(delta: 1); return true }
        if chars == "z" && store.viewMode == .cull && store.currentItem != nil {
            withAnimation(.snappy(duration: 0.24)) { store.zoomOpen.toggle() }
            return true
        }
        if chars == "g" && store.viewMode == .cull {
            if !store.filmstripVisible { store.filmstripVisible = true }
            store.jumpFieldTrigger &+= 1
            return true
        }

        if store.viewMode == .overview {
            return handleOverviewKey(event: event, chars: chars, mods: mods, keyCode: keyCode)
        }

        if store.viewMode == .cull {
            let shift = mods.contains(.shift)
            if keyCode == 124 { store.go(delta: shift ? 10 : 1); return true }
            if keyCode == 123 { store.go(delta: shift ? -10 : -1); return true }
            if keyCode == 115 { store.goToIndex(0); return true }
            if keyCode == 119 { store.goToIndex(max(0, store.cullItems.count - 1)); return true }
            if keyCode == 48  { store.cycleFilmFilter(); return true }

            if let num = Int(chars), (1...4).contains(num) {
                if !event.isARepeat { store.triggerDebounced(key: chars) { store.runDestinationSlot(num - 1) } }
                return true
            }
            if chars == "d" && !shift {
                if !event.isARepeat { store.triggerDebounced(key: "d") { store.toggleTrash() } }
                return true
            }
            if keyCode == 51 || keyCode == 117 {
                if !event.isARepeat { store.triggerDebounced(key: "del") { store.markTrash() } }
                return true
            }
            if chars == "k" && store.isPhotosMode {
                if !event.isARepeat { store.triggerDebounced(key: "k") { store.toggleKeepPhotos() } }
                return true
            }
            if !store.isPhotosMode {
                if chars == "b" { store.setTrashScope(.both); return true }
                if chars == "j" { store.setTrashScope(.jpg); return true }
                if chars == "r" { store.setTrashScope(.raw); return true }
            }
        }
        return false
    }

    private func handleOverviewKey(event: NSEvent, chars: String, mods: NSEvent.ModifierFlags, keyCode: UInt16) -> Bool {
        let flat = store.overviewItems
        guard !flat.isEmpty else { return false }
        let shift = mods.contains(.shift)

        if keyCode == 123 || keyCode == 124 || keyCode == 125 || keyCode == 126 {
            let curIdx = flat.firstIndex(where: { $0.id == store.ovCursorId }) ?? 0
            let step = (keyCode == 123) ? -1 : (keyCode == 124 ? 1 : (keyCode == 126 ? -5 : 5))
            let nextIdx = max(0, min(flat.count - 1, curIdx + step))
            let nextId = flat[nextIdx].id
            store.ovCursorId = nextId
            if shift {
                let anchorIdx = flat.firstIndex(where: { $0.id == store.ovAnchorId }) ?? curIdx
                let lo = min(anchorIdx, nextIdx), hi = max(anchorIdx, nextIdx)
                store.selectedIds = Set(flat[lo...hi].map(\.id))
            } else {
                store.ovAnchorId = nextId
                store.selectedIds = [nextId]
            }
            return true
        }

        if keyCode == 36 || keyCode == 76 {
            if let id = store.selectedIds.first ?? (store.ovCursorId.isEmpty ? nil : store.ovCursorId) {
                store.focusItem(id: id)
                return true
            }
        }

        if !store.isPhotosMode {
            if chars == "b" { store.ovKeyScope = .auto; return true }
            if chars == "j" { store.ovKeyScope = .jpg; return true }
            if chars == "r" { store.ovKeyScope = .raw; return true }
        }

        let targetIds = store.selectedIds.isEmpty
            ? (store.ovCursorId.isEmpty ? [] : [store.ovCursorId])
            : flat.map(\.id).filter { store.selectedIds.contains($0) }
        guard !targetIds.isEmpty else { return false }

        if let num = Int(chars), (1...4).contains(num) {
            if !event.isARepeat { store.triggerDebounced(key: chars) { applyOverviewLaneKey(ids: targetIds, target: "\(num - 1)") } }
            return true
        }
        if chars == "d" && !shift {
            if !event.isARepeat { store.triggerDebounced(key: "d") { applyOverviewLaneKey(ids: targetIds, target: "trash") } }
            return true
        }
        if chars == "0" {
            if !event.isARepeat { store.triggerDebounced(key: "0") { applyOverviewLaneKey(ids: targetIds, target: "todo") } }
            return true
        }
        if store.isPhotosMode && (chars == "k" || chars == "f") {
            if !event.isARepeat {
                store.triggerDebounced(key: chars) {
                    applyOverviewLaneKey(ids: targetIds, target: chars == "f" ? "favorite" : "keep")
                }
            }
            return true
        }
        return false
    }

    private func applyOverviewLaneKey(ids: [String], target: String) {
        if store.isPhotosMode {
            if let slot = Int(target) {
                store.runDestinationSlot(slot, ids: ids)
                guard store.photoAlbumSlots.indices.contains(slot), store.photoAlbumSlots[slot] != nil else { return }
            } else if target == "trash" { store.markTrash(ids: ids) }
            else if target == "todo" { store.resetPhotosDecision(ids: ids) }
            else if target == "favorite" { store.toggleFavoritePhotos(ids: ids) }
            else if target == "keep" { store.toggleKeepPhotos(ids: ids) }
        } else if store.ovKeyScope == .jpg {
            store.setLane(ids: ids, kind: "jpg", to: target)
        } else if store.ovKeyScope == .raw {
            store.setLane(ids: ids, kind: "raw", to: target)
        } else {
            if ids.count == 1, let item = store.itemsById[ids[0]] {
                let jTodo = item.laneState(for: "jpg") == .todo
                let rTodo = item.laneState(for: "raw") == .todo
                if jTodo && !rTodo { store.setLane(ids: ids, kind: "jpg", to: target) }
                else if rTodo && !jTodo { store.setLane(ids: ids, kind: "raw", to: target) }
                else if let slot = Int(target) { store.runDestinationSlot(slot) }
                else if target == "trash" { store.markTrash(forceScope: .both) }
                else if target == "todo" {
                    if item.hasJpgLane { store.setLane(ids: ids, kind: "jpg", to: "todo") }
                    if item.hasRawLane { store.setLane(ids: ids, kind: "raw", to: "todo") }
                }
            } else if let slot = Int(target) { store.runDestinationSlot(slot) }
            else if target == "trash" { store.markTrash(forceScope: .both) }
            else if target == "todo" {
                store.setLane(ids: ids, kind: "jpg", to: "todo")
                store.setLane(ids: ids, kind: "raw", to: "todo")
            }
        }
        if ids.count == 1 {
            let flat = store.overviewItems
            if let idx = flat.firstIndex(where: { $0.id == ids[0] }), idx + 1 < flat.count {
                let nextId = flat[idx + 1].id
                store.ovCursorId = nextId
                store.ovAnchorId = nextId
                store.selectedIds = [nextId]
            }
        }
    }
}

// MARK: - Shared Source / Disk Trigger Labels

struct SourceButtonLabel: View {
    @Environment(AppStore.self) private var store
    var chevronUp: Bool = false
    var cap: CGFloat = 236

    private static func textWidth(_ text: String, _ size: CGFloat, _ weight: NSFont.Weight) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        return ceil((text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: weight)]).width)
    }

    var body: some View {
        let name = store.sourceDisplayName
        let sub = store.sourceSubtitle
        let naturalText = max(Self.textWidth(name, 12.5, .semibold), Self.textWidth(sub, 10.5, .regular)) + 2
        let textCap = min(naturalText, max(44, cap - 44))

        HStack(spacing: 8) {
            Image(systemName: store.isPhotosMode ? "photo.on.rectangle.angled"
                  : (store.hasSource ? (store.root.hasPrefix("/Volumes/") ? "sdcard.fill" : "folder.fill") : "folder.badge.plus"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(store.hasSource ? StudioColors.filed : Color.primary.opacity(0.62))
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 0) {
                Text(name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !sub.isEmpty {
                    Text(sub)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .frame(width: textCap, alignment: .leading)

            Image(systemName: chevronUp ? "chevron.up" : "chevron.down")
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 10)
        }
        .fixedSize()
    }
}

struct DiskButtonLabel: View {
    @Environment(AppStore.self) private var store
    var overview: DiskOverviewSnapshot
    var compact: Bool = false
    var expanded: Bool = false

    var body: some View {
        HStack(spacing: 7) {
            if store.isPhotosMode {
                Image(systemName: "photo.stack")
                Text(compact ? "\(store.photoBatch.batch_count ?? store.liveItems.count) / \(store.photoBatch.total ?? store.liveItems.count)"
                     : store.photoBatchProgressText)
                    .fontWeight(.medium)
                    .monospacedDigit()
            } else if compact {
                ZStack {
                    Circle().stroke(Color.primary.opacity(0.13), lineWidth: 2.2)
                    Circle()
                        .trim(from: 0, to: overview.freeRatio)
                        .stroke(overview.isTight ? StudioColors.danger : StudioColors.filed,
                                style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 15, height: 15)
                Text(overview.freeText)
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
            } else {
                Text(tr("余", "Free"))
                    .foregroundStyle(.secondary)
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.10))
                    Capsule()
                        .fill(overview.isTight ? StudioColors.danger : StudioColors.filed)
                        .frame(width: max(2, 42 * overview.freeRatio))
                }
                .frame(width: 42, height: 4.5)
                Text(overview.freeText)
                    .fontWeight(.medium)
                    .monospacedDigit()
            }

            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.secondary)
        }
        .font(.system(size: 11.5))
        .fixedSize()
    }
}

struct TopStatsCapsule: View {
    @Environment(AppStore.self) private var store
    var compact: Bool

    private var filedCount: Int {
        store.scopedItems.filter { item in
            if store.isPhotosMode { return item.isDecided && item.trash.isEmpty }
            return !(item.assign?.moves ?? []).isEmpty || !item.log.isEmpty
        }.count
    }

    var body: some View {
        let pending = store.pendingCountInScope
        let total = store.scopedItems.count
        let filed = filedCount
        let filedLabel = store.isPhotosMode ? tr("已保留", "Kept") : tr("已归类", "Filed")
        let freed = StudioFormat.bytes(store.actionSummary.freed)

        HStack(spacing: 11) {
            HStack(spacing: 4) {
                Text(tr("未决定", "Undecided")).foregroundStyle(.secondary)
                Text("\(pending)").fontWeight(.semibold)
                if !compact {
                    Text("/ \(total)").foregroundStyle(.tertiary)
                }
            }
            HStack(spacing: 4) {
                Text(compact ? String(filedLabel.suffix(2)) : filedLabel).foregroundStyle(.secondary)
                Text("\(filed)").fontWeight(.semibold)
            }
            if !compact {
                HStack(spacing: 4) {
                    Text(tr("腾出", "Freed")).foregroundStyle(.secondary)
                    Text(freed).fontWeight(.semibold)
                }
            }
        }
        .font(.system(size: 11.5).monospacedDigit())
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, 13)
        .frame(height: 36)
        .glassEffect(.regular, in: Capsule())
        .help(tr("未决定 \(pending) / 共 \(total) · \(filedLabel) \(filed) · 本次腾出 \(freed)", "\(pending) / \(total) undecided · \(filedLabel) \(filed) · \(freed) freed"))
    }
}

// MARK: - Top Floating Liquid Glass Chrome

private struct TopControlBounds: PreferenceKey {
    static let defaultValue: [Anchor<CGRect>] = []
    static func reduce(value: inout [Anchor<CGRect>], nextValue: () -> [Anchor<CGRect>]) {
        value.append(contentsOf: nextValue())
    }
}

private struct TitlebarDragArea: NSViewRepresentable {
    final class DragView: NSView {
        private var grabPoint: NSPoint?
        override var mouseDownCanMoveWindow: Bool { false }

        override func mouseDown(with event: NSEvent) {
            guard let window, !window.styleMask.contains(.fullScreen) else { return }
            if event.clickCount == 2 {
                grabPoint = nil
                window.performZoom(nil)
            } else {
                grabPoint = event.locationInWindow
            }
        }

        override func mouseDragged(with event: NSEvent) {
            guard let window, let grabPoint else { return }
            let pointer = window.convertPoint(toScreen: event.locationInWindow)
            var frame = window.frame
            frame.origin = NSPoint(x: pointer.x - grabPoint.x, y: pointer.y - grabPoint.y)
            let screen = NSScreen.screens.first { $0.frame.contains(pointer) } ?? window.screen
            window.setFrameOrigin(window.constrainFrameRect(frame, to: screen).origin)
        }

        override func mouseUp(with event: NSEvent) { grabPoint = nil }
    }

    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ view: DragView, context: Context) {}
}

struct FloatingTopChrome: View {
    @Environment(AppStore.self) private var store
    var chromeNS: Namespace.ID
    var pop: TopMorphPopoverState
    var isFullscreen: Bool
    var windowWidth: CGFloat

    private var viewTabItems: [StudioSegmentItem] {
        StudioView.allCases.map { tab in
            let badge: String
            let alert: Bool
            switch tab {
            case .trash:
                badge = store.trashSummary.groups > 0 ? "\(store.trashSummary.groups)" : ""
                alert = store.trashSummary.groups > 0
            case .check:
                let flagged = store.inspectStatus.flagged ?? store.inspectList?.stats.total ?? 0
                let groups = store.inspectStatus.groups ?? store.inspectList?.stats.sim_groups ?? 0
                let c = flagged + groups
                badge = c > 0 ? "\(c)" : ""
                alert = (store.inspectStatus.sure ?? store.inspectList?.stats.sure ?? 0) > 0
            default:
                badge = ""
                alert = false
            }
            return StudioSegmentItem(id: tab.rawValue, title: tab.title, badge: badge, alert: alert,
                                     tip: "\(tab.title) (⌘\(tab.shortcutNumber))")
        }
    }

    private var saveCount: Int { store.isPhotosMode ? store.photoPending.groups : store.pending.groups }

    var body: some View {
        let extraRight: CGFloat = (saveCount > 0 ? 86 : 0) + (store.activeScopeChip != nil ? 120 : 0)
        let effectiveWidth = windowWidth - extraRight
        let statsMode: Int = !store.hasSource ? 0 : (effectiveWidth >= 1310 ? 2 : (effectiveWidth >= 1150 ? 1 : 0))
        let diskCompact = effectiveWidth < 1200

        HStack(spacing: 8) {
            // Left: Traffic Lights + Source Morph + Scope Chip + 6-View Navigation (original left-packed rhythm!)
            HStack(spacing: 8) {
                if !isFullscreen {
                    Color.clear.frame(width: 72, height: 1)
                }

                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        Group {
                            if pop.open == .source {
                                SourceButtonLabel(cap: effectiveWidth < 1100 ? 176 : 226)
                                    .padding(.horizontal, 12)
                                    .frame(minHeight: 36)
                                    .hidden()
                            } else {
                                Button {
                                    Task { await store.refreshState() }
                                    pop.toggle(.source)
                                } label: {
                                    SourceButtonLabel(cap: effectiveWidth < 1100 ? 176 : 226)
                                }
                                .buttonStyle(StudioGlassButtonStyle(height: 36, horizontalPadding: 12))
                                .glassEffectID("sourcePill", in: chromeNS)
                            }
                        }
                        .onGeometryChange(for: CGRect.self) {
                            $0.frame(in: .named("studioRoot"))
                        } action: { pop.sourceFrame = $0 }

                        if let scope = store.activeScopeChip {
                            Button { store.clearActiveScope() } label: {
                                HStack(spacing: 5) {
                                    Text(scope.label).font(.system(size: 11.5, weight: .semibold))
                                    Text(scope.count).font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(StudioGlassButtonStyle(tint: StudioColors.filed.opacity(0.28), height: 34, horizontalPadding: 12))
                            .glassEffectID("scopeChip", in: chromeNS)
                            .help(tr("点击清除范围筛选", "Clear range filter"))
                            .transition(.scale(scale: 0.85).combined(with: .opacity))
                        }
                    }
                }

                if store.hasSource {
                    StudioSegmentedPicker(
                        title: tr("视图", "View"),
                        items: viewTabItems,
                        selection: store.viewMode.rawValue,
                        size: .large
                    ) { raw in
                        if let next = StudioView(rawValue: raw) {
                            store.switchView(next)
                        }
                    }
                    .padding(.leading, 4)
                    .transition(.scale(scale: 0.9, anchor: .leading).combined(with: .opacity))
                }
            }
            .anchorPreference(key: TopControlBounds.self, value: .bounds) { [$0] }

            Spacer(minLength: 8)

            // Right: Live Stats Capsule + Disk Capacity Bar + Save Pill + Utility Capsule Group
            HStack(spacing: 8) {
                if statsMode > 0 {
                    TopStatsCapsule(compact: statsMode == 1)
                        .transition(.opacity)
                }

                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        if store.hasSource, let ov = store.diskOverview {
                            Group {
                                if pop.open == .disk {
                                    DiskButtonLabel(overview: ov, compact: diskCompact)
                                        .padding(.horizontal, 12)
                                        .frame(minHeight: 36)
                                        .hidden()
                                } else {
                                    Button {
                                        pop.toggle(.disk)
                                    } label: {
                                        DiskButtonLabel(overview: ov, compact: diskCompact)
                                    }
                                    .buttonStyle(StudioGlassButtonStyle(height: 36, horizontalPadding: 12))
                                    .glassEffectID("diskPill", in: chromeNS)
                                    .help(store.isPhotosMode ? tr("查看图库批次与缓存", "Batch and cache details") : tr("查看存储概况", "Storage details"))
                                }
                            }
                            .onGeometryChange(for: CGRect.self) {
                                $0.frame(in: .named("studioRoot"))
                            } action: { pop.diskFrame = $0 }
                        }

                        if saveCount > 0 {
                            Button { store.prepareSave() } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: store.isPhotosMode ? "arrow.triangle.2.circlepath" : "tray.and.arrow.down.fill")
                                        .font(.system(size: 12, weight: .semibold))
                                    Text(store.isPhotosMode ? tr("同步", "Sync") : tr("保存", "Save"))
                                        .font(.system(size: 12.5, weight: .semibold))
                                    Text("\(saveCount)")
                                        .font(.system(size: 12.5, weight: .bold).monospacedDigit())
                                }
                                .foregroundStyle(.white)
                            }
                            .buttonStyle(StudioGlassButtonStyle(tint: StudioColors.filed, height: 36, horizontalPadding: 14))
                            .glassEffectID("savePill", in: chromeNS)
                            .help(store.isPhotosMode ? tr("同步相册与收藏到系统照片 (⌘S)", "Sync albums and favorites to Photos (⌘S)") : tr("保存归类到磁盘 (⌘S)", "Save assignments to disk (⌘S)"))
                            .transition(.scale(scale: 0.75).combined(with: .opacity))
                        }

                        HStack(spacing: 2) {
                            toolbarIconButton("arrow.uturn.backward", help: tr("撤销 (U)", "Undo (U)"), disabled: !store.canUndo) {
                                store.performUndo()
                            }

                            if store.hasSource {
                                toolbarIconButton(
                                    "sidebar.right",
                                    help: store.viewMode == .cull ? tr("侧边操作栏 (I)", "Sidebar (I)") : tr("照片详情 (I)", "Photo details (I)"),
                                    active: store.currentInspectorPresented
                                ) {
                                    withAnimation(.snappy(duration: 0.25)) { store.toggleCurrentInspector() }
                                }
                            }

                            toolbarIconButton(store.appearance.symbol, help: tr("切换外观：\(store.appearance.title)", "Appearance: \(store.appearance.title)")) {
                                let all = StudioAppearance.allCases
                                let idx = all.firstIndex(of: store.appearance) ?? 0
                                withAnimation(.smooth(duration: 0.25)) {
                                    store.appearance = all[(idx + 1) % all.count]
                                }
                            }


                            toolbarIconButton("questionmark", help: tr("快捷键 (?)", "Shortcuts (?)")) {
                                store.activeSheet = .shortcuts
                            }

                            toolbarIconButton("gearshape", help: tr("设置", "Settings")) {
                                store.activeSheet = .settings
                            }
                        }
                        .padding(.horizontal, 4)
                        .frame(height: 36)
                        .glassEffect(.regular, in: Capsule())
                        .glassEffectID("utilityGroup", in: chromeNS)
                    }
                }
            }
            .anchorPreference(key: TopControlBounds.self, value: .bounds) { [$0] }
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
        .overlayPreferenceValue(TopControlBounds.self) { controls in
            GeometryReader { geo in
                let occupied = controls.map { geo[$0] }.sorted { $0.minX < $1.minX }
                ForEach(Array(dragGaps(between: occupied, width: geo.size.width).enumerated()), id: \.offset) { _, gap in
                    TitlebarDragArea()
                        .frame(width: gap.upperBound - gap.lowerBound)
                        .offset(x: gap.lowerBound)
                }
            }
        }
        .animation(.spring(response: 0.34, dampingFraction: 0.84), value: saveCount > 0)
        .animation(.spring(response: 0.34, dampingFraction: 0.84), value: store.hasSource)
        .animation(.spring(response: 0.34, dampingFraction: 0.84), value: store.activeScopeChip?.label)
    }

    private func dragGaps(between controls: [CGRect], width: CGFloat) -> [Range<CGFloat>] {
        var gaps: [Range<CGFloat>] = []
        var edge: CGFloat = 0
        for control in controls {
            let start = min(width, control.minX)
            if edge < start { gaps.append(edge..<start) }
            edge = max(edge, control.maxX)
        }
        if edge < width { gaps.append(edge..<width) }
        return gaps
    }

    private func toolbarIconButton(_ symbol: String, help: String, disabled: Bool = false, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(active ? StudioColors.filed : Color.primary.opacity(0.84))
        }
        .buttonStyle(StudioCircleIconButtonStyle(diameter: 30, active: active, showRestSurface: false))
        .disabled(disabled)
        .help(help)
    }
}

// MARK: - Original In-Place Morphing Menus Layer (Source / Disk)

struct TopMorphPopoversLayer: View {
    @Environment(AppStore.self) private var store
    var pop: TopMorphPopoverState
    var windowSize: CGSize

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Invisible outside tap dismiss layer
            Color.black.opacity(0.0001)
                .contentShape(Rectangle())
                .frame(width: windowSize.width, height: windowSize.height)
                .onTapGesture { pop.hide() }

            if pop.open == .source {
                let from = pop.sourceFrame
                let width = min(430, windowSize.width - 24)
                let minX = max(12, min(from.minX, windowSize.width - width - 12))
                StudioMorphPanel(
                    from: from,
                    to: CGRect(x: minX, y: from.minY, width: width, height: windowSize.height - from.minY - 18),
                    windowSize: windowSize,
                    expanded: pop.expanded
                ) {
                    Button { pop.hide() } label: {
                        SourceButtonLabel(chevronUp: true, cap: max(120, from.width - 24))
                            .padding(.horizontal, 12)
                            .frame(width: from.width, height: from.height, alignment: .leading)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                } content: {
                    OriginalSourceMorphMenu(close: { pop.hide() })
                }
            }

            if pop.open == .disk, let ov = store.diskOverview {
                let from = pop.diskFrame
                let width = min(344, windowSize.width - 24)
                let minX = max(12, min(from.maxX - width, windowSize.width - width - 12))
                StudioMorphPanel(
                    from: from,
                    to: CGRect(x: minX, y: from.minY, width: width, height: windowSize.height - from.minY - 18),
                    windowSize: windowSize,
                    expanded: pop.expanded
                ) {
                    EmptyView()
                } content: {
                    DiskOverviewMorphMenu(overview: ov)
                }
                Button { pop.hide() } label: {
                    DiskButtonLabel(overview: ov, compact: from.width < 118, expanded: true)
                        .padding(.horizontal, 12)
                        .frame(width: from.width, height: from.height)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .position(x: from.midX, y: from.midY)
            }

        }
    }
}

/// Exact original Source Menu structure & visual style from Chrome.swift (inside MorphPanel).
struct OriginalSourceMorphMenu: View {
    @Environment(AppStore.self) private var store
    var close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text(tr("选择要筛查的位置", "Choose a source")).font(.system(size: 14, weight: .semibold))
                Text(tr("每次启动都由你决定本次工作区", "Choose a workspace each time you open the app")).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 10)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 7) {
                    sourceRow(
                        icon: "photo.on.rectangle.angled",
                        tint: StudioColors.amber,
                        name: tr("系统照片图库", "Apple Photos"),
                        sub: tr("选择一个相册，只读取照片", "Choose an album to review"),
                        tag: tr("受控删除", "Confirm deletions"),
                        cap: "",
                        ratio: -1,
                        selected: store.isPhotosMode
                    ) {
                        close()
                        store.openPhotosLibrarySheet()
                    }

                    ForEach(store.volumes) { vol in
                        let isExternal = vol.path.hasPrefix("/Volumes/")
                        sourceRow(
                            icon: vol.is_card ? "sdcard.fill" : (isExternal ? "externaldrive.fill" : "folder.fill"),
                            tint: vol.is_card ? StudioColors.filed : StudioColors.jpgTint,
                            name: vol.name,
                            sub: StudioFormat.shortPath(vol.path, keep: 2),
                            tag: vol.is_card ? tr("存储卡", "Memory card") : "",
                            cap: vol.total > 0 ? tr("余 \(StudioFormat.bytes(vol.free))", "\(StudioFormat.bytes(vol.free)) free") : "",
                            ratio: vol.total > 0 ? vol.freeRatio : -1,
                            selected: store.root == vol.path
                        ) {
                            close()
                            Task { await store.scan(dir: vol.path) }
                        }
                    }

                    sourceRow(
                        icon: "folder.badge.plus",
                        tint: StudioColors.jpgTint,
                        name: tr("选择其它文件夹", "Choose folder"),
                        sub: tr("浏览 Mac 上的任意位置", "Browse your Mac"),
                        tag: "",
                        cap: "",
                        ratio: -1,
                        selected: false
                    ) {
                        close()
                        store.scanPickedFolder()
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 12)
            }
            .frame(maxHeight: 390)
        }
    }

    private func sourceRow(icon: String, tint: Color, name: String, sub: String,
                           tag: String, cap: String, ratio: Double, selected: Bool,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(tint.opacity(0.14)))

                VStack(alignment: .leading, spacing: 1) {
                    Text(name).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                    Text(sub).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }

                Spacer(minLength: 6)

                VStack(alignment: .trailing, spacing: 4) {
                    if !tag.isEmpty {
                        Text(tag)
                            .font(.system(size: 9.5, weight: .semibold))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Capsule().fill(tint.opacity(0.15)))
                            .foregroundStyle(tint)
                    }
                    if ratio >= 0 {
                        HStack(spacing: 6) {
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.primary.opacity(0.1))
                                Capsule().fill(StudioColors.filed).frame(width: max(2, 40 * ratio))
                            }
                            .frame(width: 40, height: 4)
                            Text(cap).font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                }

                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .buttonStyle(MorphMenuRowStyle(selected: selected, padding: EdgeInsets(top: 8, leading: 9, bottom: 8, trailing: 16)))
    }
}

struct DiskOverviewMorphMenu: View {
    @Environment(AppStore.self) private var store
    var overview: DiskOverviewSnapshot

    var body: some View {
        Group {
            if store.isPhotosMode { photoBatchOverview }
            else { diskOverview }
        }
        .padding(.horizontal, 18)
        .padding(.top, 4)
        .padding(.bottom, 18)
    }

    private var photoBatchOverview: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(overview.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
            LabeledContent(tr("图库批次", "Photos batch"), value: store.photoBatchProgressText)
            if let skipped = store.photoBatch.skipped_cloud, skipped > 0 {
                LabeledContent(tr("跳过 iCloud", "Skip iCloud"), value: tr("\(skipped) 张", "\(skipped, noun: "photo")"))
            }
            LabeledContent(tr("待删可释放", "Reclaimable"), value: StudioFormat.bytes(store.trashSummary.bytes))
            LabeledContent(tr("工作副本缓存", "Working copies"), value: StudioFormat.bytes(store.photosCacheBytes))
            HStack(spacing: 8) {
                Button(tr("清理旧批次副本", "Clear old batches")) {
                    Task { await store.clearInactivePhotosCache() }
                }
                .buttonStyle(StudioPillButtonStyle(role: .secondary, size: .small))
                .disabled(store.photosCacheBytes == 0 || store.photoCacheClearUnavailable)
                if store.photoBatch.has_more == true || store.photosBackgroundLoading {
                    PhotoBatchLoadButton()
                }
            }
        }
        .font(.system(size: 12))
        .monospacedDigit()
    }

    private var diskOverview: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                ZStack {
                    Circle().stroke(Color.primary.opacity(0.1), lineWidth: 6)
                    Circle()
                        .trim(from: 0, to: overview.freeRatio)
                        .stroke(overview.isTight ? StudioColors.danger : StudioColors.filed,
                                style: StrokeStyle(lineWidth: 6, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    VStack(spacing: 0) {
                        Text("\(Int((overview.freeRatio * 100).rounded()))%")
                            .font(.system(size: 16, weight: .bold).monospacedDigit())
                        Text(tr("可用", "Available")).font(.system(size: 9.5)).foregroundStyle(.secondary)
                    }
                }
                .frame(width: 66, height: 66)

                VStack(alignment: .leading, spacing: 3) {
                    Text(overview.title).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
                    Text(overview.freeText).font(.system(size: 19, weight: .bold).monospacedDigit())
                    Text(tr("总容量 \(overview.totalCapacity)", "Capacity \(overview.totalCapacity)")).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
            }

            HStack(spacing: 0) {
                statBox(overview.photos, tr("照片文件", "Photo files"))
                statBox(overview.groups, tr("拍摄组", "Groups"))
                statBox(overview.videos, tr("视频", "Videos"))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Capsule().fill(Color.primary.opacity(0.055)))

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text(tr("照片格式分布", "Formats")).font(.system(size: 12, weight: .semibold))
                if overview.formats.isEmpty {
                    Text(tr("当前来源没有照片文件", "No photos in this source")).font(.system(size: 12)).foregroundStyle(.secondary)
                } else {
                    ForEach(overview.formats) { row in
                        let share = Double(row.count) / Double(max(1, overview.photos))
                        HStack(spacing: 10) {
                            Text(row.name)
                                .font(.system(size: 11.5, weight: .semibold))
                                .frame(width: 44, alignment: .leading)
                            GeometryReader { g in
                                Capsule().fill(Color.primary.opacity(0.09))
                                    .overlay(alignment: .leading) {
                                        Capsule().fill(StudioColors.filed.opacity(0.85))
                                            .frame(width: max(4, g.size.width * share))
                                    }
                            }
                            .frame(height: 6)
                            Text(tr("\(row.count) 张", "\(row.count, noun: "photo")"))
                                .font(.system(size: 11.5).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 58, alignment: .trailing)
                        }
                    }
                }
            }
        }
    }

    private func statBox(_ value: Int, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text("\(value)").font(.system(size: 18, weight: .bold).monospacedDigit())
            Text(label).font(.system(size: 10.5)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

struct PhotoBatchLoadButton: View {
    @Environment(AppStore.self) private var store
    var compact = false

    var body: some View {
        Button {
            Task { await store.loadMorePhotoBatch() }
        } label: {
            HStack(spacing: 6) {
                if store.photosBackgroundLoading {
                    ProgressView().controlSize(.small)
                }
                Text(store.photosBackgroundLoading ? tr("载入中…", "Loading…") : (compact ? tr("+50 张", "+50") : tr("继续载入 50 张", "Load 50 more")))
                    .monospacedDigit()
            }
        }
        .buttonStyle(StudioPillButtonStyle(role: .secondary, size: .small))
        .disabled(store.photoImportUnavailable)
        .accessibilityLabel(store.photosBackgroundLoading ? tr("正在载入系统照片", "Loading Photos") : tr("继续载入 50 张", "Load 50 more"))
    }
}

// MARK: - Collapsible Native Inspector (Press I)

struct StudioFloatingWing: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        let isDark = colorScheme == .dark
        return content
            .clipShape(shape)
            .glassEffect(.regular, in: shape)
            .overlay {
                shape.strokeBorder(
                    isDark ? Color.white.opacity(0.13) : Color.black.opacity(0.075),
                    lineWidth: 0.5
                )
                .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(isDark ? 0.28 : 0.065), radius: 16, y: 6)
    }
}

struct StudioInspectorPanel: View {
    @Environment(AppStore.self) private var store
    @Environment(\.colorScheme) private var colorScheme
    @State private var archiveExpanded = false
    @State private var lanePopoverKind: String? = nil

    var body: some View {
        ViewThatFits(in: .vertical) {
            panelBody(scrollable: false)
                .fixedSize(horizontal: false, vertical: true)
            panelBody(scrollable: true)
        }
    }

    private var hairline: some View {
        Rectangle()
            .fill(StudioColors.hairline)
            .frame(height: 0.5)
    }

    @ViewBuilder
    private func panelBody(scrollable: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            editorialHeader
                .padding(.horizontal, 14)
                .padding(.top, 14)
                .padding(.bottom, 11)

            hairline.padding(.horizontal, 14)

            if scrollable {
                ScrollView(.vertical, showsIndicators: false) {
                    inspectorContent
                }
            } else {
                inspectorContent
            }
        }
    }

    // Editorial Photo Title + Counter + Interactive Format Lanes (replaces orphan top sub-header!)
    private var editorialHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let item = store.currentItem {
                    Text(store.isPhotosMode ? item.friendlyPhotoTitle : item.stem)
                        .font(.system(size: 15, weight: .semibold).monospacedDigit())
                        .tracking(-0.2)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else {
                    Text(tr("检查器", "Inspector"))
                        .font(.system(size: 14, weight: .semibold))
                }
                Spacer(minLength: 4)
                Button {
                    withAnimation(.snappy(duration: 0.24)) { store.floatingInspectorPresented = false }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(StudioCircleIconButtonStyle(diameter: 24))
                .accessibilityLabel(tr("关闭检查器", "Close inspector"))
                .help(tr("关闭检查器 (I)", "Close inspector (I)"))
            }

            if let item = store.currentItem {
                if store.isPhotosMode {
                    HStack(spacing: 6) {
                        Text(item.stem).lineLimit(1).truncationMode(.middle)
                        if item.effectiveFavorite {
                            Label(tr("收藏", "Favorite"), systemImage: "heart.fill").foregroundStyle(StudioColors.danger)
                        }
                        if item.isLiveMedia || store.currentIsLivePhoto {
                            Label(tr("实况", "Live"), systemImage: "livephoto")
                        }
                        if item.isScreenshotMedia { Text(tr("截屏", "Screenshots")) }
                    }
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
                }
                HStack(spacing: 6) {
                    Text("\(store.currentIndex + 1) / \(store.cullItems.count)")
                        .monospacedDigit()
                    if !item.day.isEmpty {
                        Text("·").foregroundStyle(.quaternary)
                        Text(StudioFormat.shortDay(item.day))
                            .monospacedDigit()
                    }
                    if !store.isPhotosMode && store.currentIsLivePhoto {
                        Text("·").foregroundStyle(.quaternary)
                        Label(store.isLoadingLivePhoto ? tr("载入中", "Loading") : tr("实况", "Live"), systemImage: "livephoto")
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)

                if item.hasJpgLane || item.laneState(for: "jpg") != .absent ||
                   item.hasRawLane || item.laneState(for: "raw") != .absent {
                    HStack(spacing: 6) {
                        if item.hasJpgLane || item.laneState(for: "jpg") != .absent {
                            formatLaneChip(item: item, kind: "jpg",
                                           label: item.jpg_ext.isEmpty ? "JPG" : item.jpg_ext.dropFirst().uppercased())
                        }
                        if item.hasRawLane || item.laneState(for: "raw") != .absent {
                            formatLaneChip(item: item, kind: "raw",
                                           label: item.raw_ext.isEmpty ? "RAW" : item.raw_ext.dropFirst().uppercased())
                        }
                    }
                    .padding(.top, 2)
                }
            }
        }
    }

    private func formatLaneChip(item: PhotoItem, kind: String, label: String) -> some View {
        let state = item.laneState(for: kind)
        let isDark = colorScheme == .dark
        let accent: Color? = {
            switch state {
            case .assigned, .moved, .kept: return StudioColors.filed
            case .trashed: return StudioColors.danger
            default: return nil
            }
        }()
        let suffix: String = {
            switch state {
            case .assigned(let l, _): return " → \(l)"
            case .moved(let l): return " ✓ \(l)"
            case .trashed: return tr(" · 待删", " · Queued")
            case .kept: return tr(" · 保留", " · Keep")
            default: return ""
            }
        }()
        let dotColor = kind == "raw" ? StudioColors.rawTint : StudioColors.jpgTint

        return Button {
            guard !store.isPhotosMode else { return }
            lanePopoverKind = (lanePopoverKind == kind) ? nil : kind
        } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(accent ?? dotColor)
                    .frame(width: 5.5, height: 5.5)
                Text(label + suffix)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(accent ?? Color.primary.opacity(0.86))
                    .lineLimit(1)
            }
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background {
                Capsule().fill((accent ?? Color.primary).opacity(accent == nil ? (isDark ? 0.08 : 0.05) : (isDark ? 0.18 : 0.12)))
            }
            .overlay {
                Capsule().strokeBorder((accent ?? Color.primary).opacity(accent == nil ? 0.08 : 0.28), lineWidth: 0.5)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(store.isPhotosMode ? label : tr("点击单独安排 \(label) 去向", "Assign \(label) separately"))
        .popover(isPresented: Binding(
            get: { lanePopoverKind == kind },
            set: { if !$0 { lanePopoverKind = nil } }
        ), arrowEdge: .leading) {
            SingleLanePopover(item: item, kind: kind) { lanePopoverKind = nil }
                .environment(store)
        }
    }

    private var inspectorContent: some View {
        VStack(alignment: .leading, spacing: 11) {
            if let item = store.currentItem, let hit = store.dupesHits[item.id] {
                inspectorDupeCard(item: item, hit: hit)
            }

            if let item = store.currentItem, let check = item.check {
                inspectorCheckCard(item: item, check: check)
            }

            inspectorExifSection

            if !store.isPhotosMode {
                hairline
                inspectorArchiveSection
            }

            if !store.recentDecisions.isEmpty {
                hairline
                inspectorRecentSection
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private func inspectorDupeCard(item: PhotoItem, hit: DupeItemHit) -> some View {
        let color = hit.state == "clash" ? StudioColors.danger : (hit.state == "same" ? StudioColors.filed : StudioColors.jpgTint)
        return VStack(alignment: .leading, spacing: 6) {
            Label(hit.state == "same" ? tr("已在归档文件夹中", "Already archived") : (hit.state == "clash" ? tr("目标存在同名不同大小", "Same name, different size") : tr("同组另一格式已归档", "Other format archived")),
                  systemImage: "doc.on.doc.fill")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(color)
            ForEach(hit.hits.prefix(3)) { row in
                HStack {
                    Text(row.folder).font(.system(size: 11, weight: .medium)).lineLimit(1)
                    Spacer()
                    Text(row.name).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            if hit.state == "same" && !hit.filed.isEmpty {
                Button(tr("排入待删", "Queue")) {
                    let scope: TrashScope = hit.all_filed ? .both : (hit.filed.contains("raw") ? .raw : .jpg)
                    store.markTrash(forceScope: scope)
                }
                .buttonStyle(StudioPillButtonStyle(role: .tinted(StudioColors.danger), size: .mini))
                .padding(.top, 2)
            }
        }
        .padding(11)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(color.opacity(0.09)))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(color.opacity(0.22), lineWidth: 0.5))
    }

    private func inspectorCheckCard(item: PhotoItem, check: PhotoCheck) -> some View {
        let color = check.isSure ? StudioColors.danger : StudioColors.amber
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label(check.label, systemImage: "sparkles")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(color)
                Spacer()
                Button(tr("忽略", "Dismiss")) { store.dismissChecks(ids: [item.id]) }
                    .buttonStyle(StudioPillButtonStyle(role: .secondary, size: .mini))
            }
            if let why = check.why, !why.isEmpty {
                Text(ServiceText.display(why)).font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .padding(11)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(color.opacity(0.09)))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(color.opacity(0.22), lineWidth: 0.5))
    }

    private var inspectorArchiveSection: some View {
        let usableCount = store.archiveRoots.compactMap { $0 }.filter { $0.available }.count

        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text(tr("归档库", "Archives"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(tr("\(usableCount) 可用", "\(usableCount) free"))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.tertiary)
                Spacer(minLength: 0)
                Button(tr("管理", "Manage")) { store.activeSheet = .manageArchiveRoots }
                    .buttonStyle(StudioPillButtonStyle(role: .subtle, size: .mini))
                Button {
                    withAnimation(.snappy(duration: 0.22)) { archiveExpanded.toggle() }
                } label: {
                    Image(systemName: archiveExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(StudioCircleIconButtonStyle(diameter: 22, showRestSurface: false))
                .accessibilityLabel(archiveExpanded ? tr("折叠归档槽", "Hide archives") : tr("展开归档槽", "Show archives"))
            }

            if archiveExpanded {
                VStack(spacing: 0) {
                    ForEach(0..<2, id: \.self) { idx in
                        if idx > 0 { hairline }
                        HStack(spacing: 6) {
                            if let root = store.archiveRoots[idx] {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(root.name).fontWeight(.medium).lineLimit(1)
                                    Text(StudioFormat.shortPath(root.path, keep: 2))
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 4)
                                FormatTag(scope: "both", word: root.available ? tr("可用", "Available") : tr("离线", "Offline"), ok: root.available, minimal: true)
                            } else {
                                Text(tr("归档槽 \(idx + 1) · 未设置", "Archive \(idx + 1) · Unset")).foregroundStyle(.tertiary)
                                Spacer(minLength: 0)
                            }
                        }
                        .font(.system(size: 11.5))
                        .padding(.vertical, 6)
                    }
                }
            }

            if let stats = store.dupesStats, stats.filed > 0 {
                Button {
                    store.activeSheet = .cleanupArchivedConfirm
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "archivebox")
                            .font(.system(size: 11, weight: .semibold))
                        Text(tr("清理 \(stats.filed) 组已归档", "Check \(stats.filed) archived groups"))
                            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                        Spacer()
                        Text(stats.human)
                            .font(.system(size: 10.5).monospacedDigit())
                            .opacity(0.8)
                    }
                    .foregroundStyle(StudioColors.danger)
                }
                .buttonStyle(EditorialRowButtonStyle(active: true, tint: StudioColors.danger,
                                                     padding: EdgeInsets(top: 7, leading: 12, bottom: 7, trailing: 12)))
                .disabled(!store.dupesReady || store.archiveCleanupBusy)
            }
        }
    }

    private var inspectorExifSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(tr("拍摄信息", "Photo details"))
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.secondary)

            if let exif = store.currentExif {
                if !exif.exif.rows.isEmpty {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4.5) {
                        ForEach(exif.exif.rows, id: \.0) { row in
                            GridRow {
                                Text(row.0 == tr("感光度", "ISO") ? "ISO" : row.0)
                                    .foregroundStyle(.secondary)
                                    .fixedSize()
                                Text(row.1)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                    .font(.system(size: 11.5).monospacedDigit())
                }

                if !exif.files.isEmpty {
                    VStack(spacing: 4) {
                        ForEach(exif.files) { f in
                            HStack(spacing: 6) {
                                Text(f.name)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer(minLength: 4)
                                Text(f.human)
                                    .font(.system(size: 11).monospacedDigit())
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                    .padding(.top, exif.exif.rows.isEmpty ? 0 : 4)
                }
            } else {
                Text(tr("暂无拍摄参数", "No camera data"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private var inspectorRecentSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(tr("最近操作", "Recent actions"))
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.bottom, 2)

            ForEach(store.recentDecisions.prefix(3)) { rec in
                Button {
                    store.focusItem(id: rec.itemId)
                } label: {
                    HStack(spacing: 7) {
                        Circle()
                            .fill(rec.kind == "trash" ? StudioColors.danger : (rec.kind == "filed" ? StudioColors.filed : .secondary))
                            .frame(width: 5.5, height: 5.5)
                        Text(rec.stem).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
                        Text(rec.text).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(rec.time).font(.system(size: 10.5).monospacedDigit()).foregroundStyle(.tertiary)
                    }
                }
                .buttonStyle(EditorialRowButtonStyle(showRestSurface: false,
                                                     padding: EdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10)))
            }
        }
    }
}
