import SwiftUI

// MARK: - Cull Stage (Original Layout Rhythm: Big Framed Photo + Aligned Filmstrip + Unified Right Floating Glass Sidebar)

struct CullView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var jumpText = ""
    @FocusState private var jumpFocused: Bool
    @State private var zoomScale: CGFloat = 1.0
    @State private var zoomOffset: CGSize = .zero
    @State private var lastDragOffset: CGSize = .zero
    @State private var hoverStage = false
    @State private var lanePopoverKind: String? = nil
    @State private var destExpanded = true
    @State private var archiveExpanded = false
    @State private var filmFilterSelection: FilmFilter = .all
    @State private var filmFilterToken = 0
    @State private var batchSlideOffset: CGFloat = 0
    @State private var batchSlideOpacity: Double = 1.0
    @State private var currentPhotoIsHDR = false

    var body: some View {
        GeometryReader { geo in
            let sidebarOverlays = geo.size.width < 1080
            let sidebarWidth: CGFloat = geo.size.width < 1220 ? 276 : 296

            ZStack {
                StudioColors.stage.ignoresSafeArea()

                if store.filmFilter == .todo && store.photoBatchWaitingForNext {
                    VStack(spacing: 10) {
                        batchLoadingStage
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        if store.filmstripVisible {
                            filmstripTray(availableWidth: max(480, geo.size.width - 24))
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                        }
                    }
                    .padding(.top, 56)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
                    .transition(.opacity)
                } else if let item = store.currentItem {
                    if store.zoomOpen {
                        framedPhotoStage(item: item, isZoomed: true)
                        zoomControlsOverlay(item: item)
                    } else {
                        HStack(spacing: 12) {
                            // Left Main Column: Commanding Photo + Aligned Single-Row Filmstrip
                            VStack(spacing: 10) {
                                framedPhotoStage(item: item, isZoomed: false)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                                if store.filmstripVisible {
                                    filmstripTray(availableWidth: max(480, geo.size.width - (sidebarOverlays || !store.inspectorPresented ? 24 : sidebarWidth + 36)))
                                        .transition(.move(edge: .bottom).combined(with: .opacity))
                                }
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)

                            // Right Unified Full-Height Floating Liquid Glass Sidebar (wide windows)
                            if !sidebarOverlays && store.inspectorPresented {
                                unifiedGlassSidebar(item: item)
                                    .frame(width: sidebarWidth)
                                    .frame(maxHeight: .infinity)
                                    .transition(.move(edge: .trailing).combined(with: .opacity))
                            }
                        }
                        .overlay(alignment: .trailing) {
                            // Narrow window overlay drawer so the photo never gets crushed
                            if sidebarOverlays && store.inspectorPresented {
                                unifiedGlassSidebar(item: item)
                                    .frame(width: sidebarWidth)
                                    .frame(maxHeight: .infinity)
                                    .transition(.move(edge: .trailing).combined(with: .opacity))
                            }
                        }
                        .padding(.top, 56)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 12)
                    }
                } else {
                    emptyCullPlaceholder
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .animation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.86),
                       value: store.inspectorPresented)
            .animation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.86),
                       value: store.filmstripVisible)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: store.currentItem?.id) {
            zoomScale = 1.0
            zoomOffset = .zero
            lastDragOffset = .zero
            lanePopoverKind = nil
            syncCurrentHDRFlag()
        }
        .onChange(of: store.photoPreviewWhich) {
            syncCurrentHDRFlag()
        }
        .onChange(of: store.zoomOpen) {
            withAnimation(.snappy(duration: 0.28)) {
                if store.zoomOpen {
                    zoomScale = 2.0
                    zoomOffset = .zero
                    lastDragOffset = .zero
                } else {
                    zoomScale = 1.0
                    zoomOffset = .zero
                    lastDragOffset = .zero
                }
            }
        }
        .onChange(of: store.jumpFieldTrigger) {
            jumpFocused = true
        }
        .onChange(of: store.filmFilter, initial: true) {
            filmFilterSelection = store.filmFilter
        }
        .onChange(of: store.photoBatchTransitionToken) {
            guard !reduceMotion else { return }
            batchSlideOffset = 28
            batchSlideOpacity = 0.68
            withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                batchSlideOffset = 0
                batchSlideOpacity = 1.0
            }
        }
    }

    // MARK: - Framed Photo Stage + Original Corner Liquid Glass Chips

    private func framedPhotoStage(item: PhotoItem, isZoomed: Bool) -> some View {
        GeometryReader { geo in
            let isDark = colorScheme == .dark
            let stageShape = RoundedRectangle(cornerRadius: isZoomed ? 0 : 20, style: .continuous)
            let photoShape = RoundedRectangle(cornerRadius: isZoomed ? 0 : 12, style: .continuous)
            let padH: CGFloat = isZoomed ? 0 : 10
            let padV: CGFloat = isZoomed ? 0 : 10
            let photoSize = CGSize(width: max(0, geo.size.width - 2 * padH),
                                   height: max(0, geo.size.height - 2 * padV))

            ZStack {
                if !isZoomed {
                    stageShape
                        .fill(isDark ? Color(white: 0.10) : Color(white: 0.968))
                        .overlay {
                            stageShape.strokeBorder(StudioColors.hairline, lineWidth: 0.5)
                        }
                }

                StudioAsyncPhoto(
                    itemId: item.id,
                    rev: item.prev,
                    size: (isZoomed || zoomScale > 1.2) ? "full" : "view",
                    which: store.isPhotosMode ? store.photoPreviewWhich : "",
                    contentMode: .fit,
                    onLoaded: { decoded in
                        if store.currentItem?.id == item.id {
                            currentPhotoIsHDR = decoded.isHDR
                        }
                    }
                )
                .clipShape(photoShape)
                .background {
                    if !isZoomed {
                        photoShape
                            .fill(isDark ? Color(white: 0.10) : Color(white: 0.968))
                            .shadow(color: .black.opacity(isDark ? 0.34 : 0.08),
                                    radius: isDark ? 18 : 14, y: isDark ? 7 : 5)
                    }
                }
                .overlay {
                    if !isZoomed {
                        photoShape.strokeBorder(isDark ? .white.opacity(0.08) : .black.opacity(0.06), lineWidth: 0.5)
                    }
                }
                .frame(width: photoSize.width, height: photoSize.height)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .offset(x: isZoomed ? 0 : batchSlideOffset)
                .opacity(isZoomed ? 1 : batchSlideOpacity)
                .contentShape(Rectangle())
                .scaleEffect(isZoomed ? zoomScale : 1)
                .offset(isZoomed ? zoomOffset : .zero)
                .gesture(
                    MagnifyGesture()
                        .onChanged { val in
                            zoomScale = max(1.0, min(6.0, val.magnification))
                            if zoomScale > 1.05 && !store.zoomOpen { store.zoomOpen = true }
                        }
                        .onEnded { _ in
                            if zoomScale <= 1.05 {
                                withAnimation(.snappy(duration: 0.25)) {
                                    zoomScale = 1.0
                                    zoomOffset = .zero
                                    store.zoomOpen = false
                                }
                            }
                        }
                )
                .simultaneousGesture(
                    DragGesture()
                        .onChanged { val in
                            guard zoomScale > 1.05 else { return }
                            zoomOffset = CGSize(
                                width: lastDragOffset.width + val.translation.width,
                                height: lastDragOffset.height + val.translation.height
                            )
                        }
                        .onEnded { _ in
                            lastDragOffset = zoomOffset
                        }
                )
                .onTapGesture(count: 2) {
                    withAnimation(.snappy(duration: 0.26)) {
                        if store.zoomOpen || zoomScale > 1.1 {
                            store.zoomOpen = false
                            zoomScale = 1.0
                            zoomOffset = .zero
                        } else {
                            store.zoomOpen = true
                            zoomScale = 2.5
                        }
                    }
                }
                .onLongPressGesture(minimumDuration: 0.22, maximumDistance: 24, pressing: { pressing in
                    guard store.isPhotosMode && store.currentIsLivePhoto else { return }
                    if pressing {
                        store.startLivePhotoPlayback(targetSize: photoSize)
                    } else {
                        store.stopLivePhoto()
                    }
                }, perform: {})

                if let live = store.activeLivePhoto {
                    LivePhotoPlayerRepresentable(livePhoto: live)
                        .frame(width: isZoomed ? max(0, photoSize.width - 20) : photoSize.width,
                               height: photoSize.height)
                        .allowsHitTesting(false)
                }

                // Original Photo Corner Liquid Glass Chips (non-zoomed)
                if !isZoomed {
                    photoCornerOverlay(item: item, wide: geo.size.width >= 990)
                }

                // Hover Left/Right Navigation Circles
                if !isZoomed && hoverStage {
                    HStack {
                        if store.currentIndex > 0 {
                            Button { store.go(delta: -1) } label: {
                                Image(systemName: "chevron.left")
                                    .font(.system(size: 14, weight: .semibold))
                            }
                            .buttonStyle(StudioGlassButtonStyle(height: 36, circle: true))
                        }
                        Spacer()
                        if store.currentIndex + 1 < store.cullItems.count || store.canLoadMorePhotos {
                            let atBatchTail = store.currentIndex + 1 >= store.cullItems.count
                            Button { store.go(delta: 1) } label: {
                                if atBatchTail && store.photosBackgroundLoading {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 14, weight: .semibold))
                                }
                            }
                            .buttonStyle(StudioGlassButtonStyle(height: 36, circle: true))
                            .help(atBatchTail ? tr("加载下一批照片", "Load next batch") : tr("下一张", "Next"))
                        }
                    }
                    .padding(.horizontal, 14)
                    .transition(.opacity)
                }

                // Subtle tail-continuation status pill when waiting for next batch at the last photo
                if !isZoomed && store.photoBatchWaitingForNext {
                    VStack {
                        Spacer()
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(tr("正在载入下一批照片，完成后自动接续…", "Loading next batch. Review will resume automatically…"))
                                .font(.system(size: 12, weight: .medium))
                        }
                        .padding(.horizontal, 14)
                        .frame(height: 32)
                        .glassEffect(.regular, in: Capsule())
                        .padding(.bottom, 52)
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .allowsHitTesting(false)
                }
            }
            .clipShape(stageShape)
            .animation(.snappy(duration: 0.24), value: item.assign)
            .animation(.snappy(duration: 0.24), value: item.trash)
            .animation(.snappy(duration: 0.24), value: item.kept)
            .animation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.84), value: store.photoBatchWaitingForNext)
            .onHover { h in withAnimation(.easeOut(duration: 0.16)) { hoverStage = h } }
        }
    }

    private func photoCornerOverlay(item: PhotoItem, wide: Bool) -> some View {
        ZStack(alignment: .topLeading) {
            // Top-Left: Filename + Index + Day + Check Flag
            HStack(spacing: 6) {
                photoChip(store.isPhotosMode ? item.friendlyPhotoTitle : item.stem, bold: true)
                if store.isPhotosMode {
                    photoChip(item.stem).frame(maxWidth: 120)
                    if item.effectiveFavorite {
                        Image(systemName: "heart.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(StudioColors.danger)
                            .frame(width: 28, height: 28)
                            .glassEffect(.regular, in: Circle())
                    }
                    if item.isScreenshotMedia { photoChip(tr("截屏", "Screenshots")) }
                }
                photoChip("\(store.currentIndex + 1) / \(store.cullItems.count)")
                if !store.isPhotosMode && !item.day.isEmpty {
                    photoChip(StudioFormat.shortDay(item.day))
                }
                if let ck = item.check {
                    photoChip(ck.label, bold: true, tint: (ck.isSure ? StudioColors.danger : StudioColors.amber).opacity(0.32))
                }
            }
            .padding(12)
            .allowsHitTesting(false)

            // Top-Right: Interactive JPG / RAW Format Chips (click to override single lane!)
            HStack(spacing: 6) {
                if currentPhotoIsHDR {
                    photoChip("HDR", bold: true)
                }
                if store.isPhotosMode {
                    photoLibraryFormatChips(for: item)
                } else {
                    if item.hasJpgLane || item.laneState(for: "jpg") != .absent {
                        formatLaneChip(item: item, kind: "jpg",
                                       label: item.jpg_ext.isEmpty ? "JPG" : item.jpg_ext.dropFirst().uppercased())
                    }
                    if item.hasRawLane || item.laneState(for: "raw") != .absent {
                        formatLaneChip(item: item, kind: "raw",
                                       label: item.raw_ext.isEmpty ? "RAW" : item.raw_ext.dropFirst().uppercased())
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .topTrailing)

            // Top-Center: Decision Banner (ONLY when decided)
            if let status = decisionStatus(for: item) {
                HStack(spacing: 7) {
                    Circle().fill(status.tint).frame(width: 6.5, height: 6.5)
                    Text(status.text)
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .lineLimit(1)
                    if let actionTitle = status.undoTitle {
                        Button(actionTitle, action: status.undoAction)
                            .buttonStyle(StudioPillButtonStyle(role: .secondary, size: .mini))
                            .fixedSize()
                    }
                }
                .padding(.leading, 12)
                .padding(.trailing, status.undoTitle == nil ? 12 : 4)
                .frame(height: 30)
                .glassEffect(.regular.tint(status.tint.opacity(0.18)), in: Capsule())
                .padding(.top, wide ? 11 : 48)
                .frame(maxWidth: .infinity, alignment: .top)
                .transition(.scale(scale: 0.9).combined(with: .opacity))
            }

            // Bottom-Left & Bottom-Right: EXIF Summary + Live Photo + 1:1 Focus + Filmstrip Toggle
            VStack {
                Spacer()
                HStack(alignment: .bottom, spacing: 6) {
                    if let chips = store.currentExif?.exif.chips, !chips.isEmpty {
                        HStack(spacing: 9) {
                            ForEach(Array(chips.prefix(4).enumerated()), id: \.offset) { _, text in
                                Text(text)
                            }
                        }
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(Color.primary.opacity(0.86))
                        .padding(.horizontal, 11)
                        .frame(height: 28)
                        .glassEffect(.regular, in: Capsule())
                        .allowsHitTesting(false)
                    }

                    Spacer(minLength: 8)

                    if store.currentIsLivePhoto {
                        Label(store.isLoadingLivePhoto ? tr("载入中…", "Loading…") : tr("按住空格或画面播实况", "Hold Space or the photo to play"), systemImage: "livephoto")
                            .font(.system(size: 11, weight: .semibold))
                            .padding(.horizontal, 11)
                            .frame(height: 28)
                            .glassEffect(.regular, in: Capsule())
                            .allowsHitTesting(false)
                    }

                    if !store.filmstripVisible {
                        Button {
                            withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                                store.filmstripVisible = true
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "rectangle.bottomhalf.inset.filled")
                                    .font(.system(size: 11, weight: .medium))
                                Text(tr("胶片条", "Filmstrip"))
                                    .font(.system(size: 11.5, weight: .medium))
                            }
                        }
                        .buttonStyle(StudioGlassButtonStyle(height: 30, horizontalPadding: 11))
                        .help(tr("展开底部胶片条", "Show filmstrip"))
                    }

                    Button {
                        withAnimation(.snappy(duration: 0.25)) { store.zoomOpen = true }
                    } label: {
                        Text(tr("1:1 对焦", "1:1 Focus"))
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .buttonStyle(StudioGlassButtonStyle(height: 30, horizontalPadding: 12))
                    .help(tr("100% 检查对焦 (Z)", "Check focus at 100% (Z)"))
                }
                .padding(12)
            }
        }
    }

    private func syncCurrentHDRFlag() {
        guard let item = store.currentItem else {
            currentPhotoIsHDR = false
            return
        }
        let which = store.isPhotosMode ? store.photoPreviewWhich : ""
        let key = "\(item.id):\(item.prev):view:\(which)"
        currentPhotoIsHDR = StudioImageCache.shared.cached(forKey: key, tier: "view")?.isHDR ?? false
    }

    private func photoChip(_ text: String, bold: Bool = false, tint: Color? = nil) -> some View {
        Text(text)
            .font(.system(size: bold ? 12 : 11, weight: bold ? .semibold : .medium).monospacedDigit())
            .foregroundStyle(Color.primary.opacity(0.88))
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .glassEffect(tint.map { Glass.regular.tint($0) } ?? .regular, in: Capsule())
    }

    @ViewBuilder
    private func photoLibraryFormatChips(for item: PhotoItem) -> some View {
        let jpg = item.jpg_ext.isEmpty ? "JPG" : item.jpg_ext.dropFirst().uppercased()
        let raw = item.raw_ext.isEmpty ? "RAW" : item.raw_ext.dropFirst().uppercased()
        if item.hasJpgLane && item.hasRawLane {
            photoPreviewButton(kind: "jpg", label: jpg)
            photoPreviewButton(kind: "raw", label: raw)
        } else if item.hasJpgLane {
            photoChip(jpg)
        } else if item.hasRawLane {
            photoChip(raw)
        }
    }

    private func photoPreviewButton(kind: String, label: String) -> some View {
        let selected = (store.photoPreviewWhich.isEmpty ? "jpg" : store.photoPreviewWhich) == kind
        return Button {
            store.photoPreviewWhich = kind
            store.prefetchAroundCurrent()
        } label: {
            Text(label).font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(selected ? .white : .primary)
        }
        .buttonStyle(StudioGlassButtonStyle(tint: selected ? StudioColors.filed : nil, height: 28, horizontalPadding: 10))
        .help(tr("预览 \(label)", "Preview \(label)"))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func formatLaneChip(item: PhotoItem, kind: String, label: String) -> some View {
        let state = item.laneState(for: kind)
        let tint: Color? = {
            switch state {
            case .assigned, .moved, .kept: return StudioColors.filed.opacity(0.60)
            case .trashed: return StudioColors.danger.opacity(0.68)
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
                if state == .todo {
                    Circle().fill(dotColor).frame(width: 5.5, height: 5.5)
                }
                Text(label + suffix)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tint == nil ? Color.primary.opacity(0.88) : .white)
                    .lineLimit(1)
            }
        }
        .buttonStyle(StudioGlassButtonStyle(tint: tint, height: 28, horizontalPadding: 10))
        .help(store.isPhotosMode ? label : tr("点击单独安排 \(label) 去向", "Assign \(label) separately"))
        .popover(isPresented: Binding(
            get: { lanePopoverKind == kind },
            set: { if !$0 { lanePopoverKind = nil } }
        ), arrowEdge: .bottom) {
            SingleLanePopover(item: item, kind: kind) { lanePopoverKind = nil }
                .environment(store)
        }
    }

    // MARK: - Unified Full-Height Right Floating Liquid Glass Sidebar (Original Panels.swift Rhythm + De-Boxed Hairlines)

    private var hairline: some View {
        Rectangle()
            .fill(StudioColors.hairline)
            .frame(height: 0.5)
    }

    private func unifiedGlassSidebar(item: PhotoItem) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                // 1. Conditional Alert Cards (Dupe Hit / Pre-check)
                if let hit = store.dupesHits[item.id] {
                    sidebarDupeCard(item: item, hit: hit)
                }
                if let check = item.check {
                    sidebarCheckCard(item: item, check: check)
                }

                // 2. Destination Slots 1-4 (Primary P0 — expanded by default, borderless hairline list!)
                sidebarDestinationSection(item: item)

                hairline

                // 3. Trash D + Scope Switcher (Primary P0)
                sidebarDeleteSection(item: item)

                if !store.isPhotosMode {
                    hairline
                    // 4. Archive Roots + Cleanup Archived (P1/P2)
                    sidebarArchiveSection
                }

                hairline

                // 5. Recent Decisions (P2)
                sidebarRecentSection

                hairline

                // 6. Camera EXIF & File Sizes (P1)
                sidebarExifSection
            }
            .padding(14)
        }
        .modifier(StudioFloatingWing())
    }

    private func sidebarDupeCard(item: PhotoItem, hit: DupeItemHit) -> some View {
        let color = hit.state == "clash" ? StudioColors.danger : (hit.state == "same" ? StudioColors.filed : StudioColors.jpgTint)
        return VStack(alignment: .leading, spacing: 6) {
            Label(hit.state == "same" ? tr("已在归档文件夹中", "Already archived") : (hit.state == "clash" ? tr("目标存在同名不同大小", "Same name, different size") : tr("同组另一格式已归档", "Other format archived")),
                  systemImage: "doc.on.doc.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(color)
            ForEach(hit.hits.prefix(3)) { row in
                HStack {
                    Text(row.folder).font(.system(size: 11, weight: .medium)).lineLimit(1)
                    Spacer()
                    Text(row.name).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            if hit.state == "same" && !hit.filed.isEmpty {
                Button(tr("把已归档副本排入待删", "Queue archived copies")) {
                    let scope: TrashScope = hit.all_filed ? .both : (hit.filed.contains("raw") ? .raw : .jpg)
                    store.markTrash(forceScope: scope)
                }
                .buttonStyle(StudioPillButtonStyle(role: .tinted(StudioColors.danger), size: .mini))
                .padding(.top, 2)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(color.opacity(0.09)))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(color.opacity(0.22), lineWidth: 0.5))
    }

    private func sidebarCheckCard(item: PhotoItem, check: PhotoCheck) -> some View {
        let color = check.isSure ? StudioColors.danger : StudioColors.amber
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label(check.label, systemImage: "sparkles")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(color)
                Spacer()
                Button(tr("忽略", "Dismiss")) { store.dismissChecks(ids: [item.id]) }
                    .buttonStyle(StudioPillButtonStyle(role: .secondary, size: .mini))
            }
            if let why = check.why, !why.isEmpty {
                Text(ServiceText.display(why)).font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(color.opacity(0.09)))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(color.opacity(0.22), lineWidth: 0.5))
    }

    private func sidebarDestinationSection(item: PhotoItem) -> some View {
        let configuredCount = store.isPhotosMode
            ? store.photoAlbumSlots.compactMap { $0 }.count
            : store.destinations.compactMap { $0 }.count

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(store.isPhotosMode ? tr("候选相册", "Albums") : tr("候选文件夹", "Folders"))
                    .font(.system(size: 12.5, weight: .semibold))
                Text("\(configuredCount)/4")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.tertiary)
                Spacer()
                Button(tr("管理", "Manage")) {
                    store.activeSheet = store.isPhotosMode ? .managePhotoAlbums : .manageDestinations
                }
                .buttonStyle(StudioPillButtonStyle(role: .subtle, size: .mini))

                Button {
                    withAnimation(.snappy(duration: 0.24)) { destExpanded.toggle() }
                } label: {
                    Image(systemName: destExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(StudioCircleIconButtonStyle(diameter: 22, showRestSurface: false))
                .help(destExpanded ? tr("收起候选位置", "Hide destinations") : tr("展开候选位置", "Show destinations"))
            }

            if destExpanded {
                VStack(spacing: 6) {
                    ForEach(0..<4, id: \.self) { idx in
                        destinationRow(slotIndex: idx, item: item)
                    }

                    if store.isPhotosMode {
                        Button { store.toggleFavoritePhotos() } label: {
                            HStack(spacing: 8) {
                                StudioKeycap(text: "F", prominent: false)
                                Text(tr("个人收藏", "Favorites")).font(.system(size: 12.5, weight: .medium))
                                Spacer()
                                if item.hasPendingFavoriteChange {
                                    Text(tr("待同步", "To sync")).font(.system(size: 10, weight: .medium))
                                }
                                Image(systemName: item.effectiveFavorite ? "heart.fill" : "heart")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .foregroundStyle(item.effectiveFavorite ? StudioColors.danger : .secondary)
                        }
                        .buttonStyle(EditorialRowButtonStyle(active: item.effectiveFavorite, tint: StudioColors.danger,
                                                             padding: EdgeInsets(top: 8, leading: 11, bottom: 8, trailing: 13)))
                        Button { store.toggleKeepPhotos() } label: {
                            HStack(spacing: 8) {
                                StudioKeycap(text: "K", prominent: false)
                                Text(item.kept ? tr("取消保留", "Unmark") : tr("保留这张照片", "Keep this photo"))
                                    .font(.system(size: 12.5, weight: item.kept ? .semibold : .medium))
                                    .foregroundStyle(item.kept ? StudioColors.filed : .primary)
                                Spacer()
                                if item.kept {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 10.5, weight: .bold))
                                        .foregroundStyle(StudioColors.filed)
                                }
                            }
                        }
                        .buttonStyle(EditorialRowButtonStyle(active: item.kept, tint: StudioColors.filed,
                                                             padding: EdgeInsets(top: 8, leading: 11, bottom: 8, trailing: 13)))
                    }
                }
            } else {
                Text(tr("数字键 1–4 仍可直接归类", "Press 1–4 to assign"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func destinationRow(slotIndex: Int, item: PhotoItem) -> some View {
        let slot = store.isPhotosMode ? nil : store.destinations[slotIndex]
        let album = store.isPhotosMode ? store.photoAlbumSlots[slotIndex] : nil
        let name = album?.name ?? slot?.name
        let membership = album.map { item.albumMembership(id: $0.id) } ?? (staged: false, synced: false)
        let assignedHere = store.isPhotosMode ? (membership.staged || membership.synced)
            : (item.assign?.moveSlot(for: "jpg") == slotIndex + 1 ||
               item.assign?.moveSlot(for: "raw") == slotIndex + 1)

        return Button {
            store.runDestinationSlot(slotIndex)
        } label: {
            HStack(spacing: 9) {
                StudioKeycap(text: "\(slotIndex + 1)", prominent: false)
                    .opacity(name == nil ? 0.55 : 0.88)

                VStack(alignment: .leading, spacing: 1) {
                    Text(name ?? (store.isPhotosMode ? tr("设置候选相册", "Set albums") : tr("设置候选文件夹", "Set folders")))
                        .font(.system(size: 12.5, weight: assignedHere ? .semibold : (name == nil ? .regular : .medium)))
                        .foregroundStyle(assignedHere ? StudioColors.filed : (name == nil ? Color.secondary.opacity(0.75) : Color.primary))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if let slot {
                        Text(StudioFormat.shortPath(slot.path, keep: 2))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if membership.staged {
                    Label(tr("待同步", "To sync"), systemImage: "checkmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(StudioColors.filed)
                } else if membership.synced {
                    Text(tr("已在相册", "In album")).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
                } else if assignedHere {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(StudioColors.filed)
                } else if let slot {
                    FormatTag(
                        scope: slot.scope,
                        word: slot.scope == "both" ? tr("全", "All") : slot.scope.uppercased(),
                        ok: slot.available,
                        minimal: true
                    )
                }
            }
        }
        .buttonStyle(EditorialRowButtonStyle(
            active: assignedHere,
            tint: StudioColors.filed,
            padding: EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 14)
        ))
        .help(slot.map { "\($0.name)（\($0.scopeWord)）· \($0.path)" } ?? name ?? tr("设置归类槽 \(slotIndex + 1)", "Set slot \(slotIndex + 1)"))
    }

    private func sidebarDeleteSection(item: PhotoItem) -> some View {
        let isTrashed = !item.trash.isEmpty
        return VStack(alignment: .leading, spacing: 9) {
            Button { store.toggleTrash() } label: {
                HStack(spacing: 7) {
                    Image(systemName: isTrashed ? "arrow.uturn.backward" : "trash.fill")
                        .font(.system(size: 12, weight: .semibold))
                    Text(isTrashed ? tr("移出待删", "Remove from queue") : tr("加入待删", "Queue for deletion"))
                        .font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                    StudioKeycap(text: "D", prominent: true)
                }
            }
            .buttonStyle(StudioPillButtonStyle(role: .prominent(StudioColors.danger), size: .large, fullWidth: true))

            if !store.isPhotosMode {
                HStack(spacing: 8) {
                    Text(tr("D 键范围", "D key"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    StudioSegmentedPicker(
                        title: tr("待删格式", "Formats"),
                        items: scopeSegmentItems,
                        selection: store.trashScope.rawValue,
                        size: .small,
                        insideGlassPanel: true
                    ) { raw in
                        if let scope = TrashScope(rawValue: raw) {
                            store.setTrashScope(scope)
                        }
                    }
                }
            }
        }
    }

    private var sidebarArchiveSection: some View {
        let usableCount = store.archiveRoots.compactMap { $0 }.filter { $0.available }.count

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(tr("归档大文件夹", "Archive folders"))
                    .font(.system(size: 12.5, weight: .semibold))
                Text(tr("\(usableCount) 可用", "\(usableCount) free"))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.tertiary)
                Spacer(minLength: 0)
                Button(tr("管理", "Manage")) { store.activeSheet = .manageArchiveRoots }
                    .buttonStyle(StudioPillButtonStyle(role: .subtle, size: .mini))
                Button {
                    withAnimation(.snappy(duration: 0.24)) { archiveExpanded.toggle() }
                } label: {
                    Image(systemName: archiveExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(StudioCircleIconButtonStyle(diameter: 22, showRestSurface: false))
            }

            if let stats = store.dupesStats, stats.filed > 0 {
                Button {
                    store.activeSheet = .cleanupArchivedConfirm
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "archivebox.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(tr("一键清理已归档", "Queue archived copies"))
                                .font(.system(size: 12, weight: .semibold))
                            Text(tr("\(stats.filed) 组候选 · \(stats.human) · 逐字节核对", "\(stats.filed, noun: "group") · \(stats.human) · Verify bytes"))
                                .font(.system(size: 10.5).monospacedDigit())
                                .opacity(0.85)
                        }
                        Spacer()
                    }
                    .foregroundStyle(StudioColors.danger)
                }
                .buttonStyle(EditorialRowButtonStyle(active: true, tint: StudioColors.danger,
                                                     padding: EdgeInsets(top: 9, leading: 13, bottom: 9, trailing: 13)))
                .disabled(!store.dupesReady || store.archiveCleanupBusy)
            }

            if archiveExpanded {
                VStack(spacing: 0) {
                    ForEach(0..<2, id: \.self) { idx in
                        if idx > 0 { hairline.padding(.horizontal, 4) }
                        HStack(spacing: 7) {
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
        }
    }

    private var sidebarRecentSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(tr("本次最近操作", "Recent actions"))
                .font(.system(size: 12.5, weight: .semibold))
            if store.recentDecisions.isEmpty {
                Text(tr("按 1–4 归类，按 D 排入待删", "1–4 to assign, D to queue"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)
            } else {
                ForEach(store.recentDecisions.prefix(4)) { rec in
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

    private var sidebarExifSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(tr("拍摄信息与文件", "Details and files"))
                .font(.system(size: 12.5, weight: .semibold))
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

    // MARK: - Decision Banner Data

    private struct DecisionBanner {
        var text: String
        var tint: Color
        var undoTitle: String?
        var undoAction: () -> Void
    }

    private func decisionStatus(for item: PhotoItem) -> DecisionBanner? {
        if store.isPhotosMode {
            if !item.trash.isEmpty {
                return DecisionBanner(text: tr("待删", "Queue"), tint: StudioColors.danger, undoTitle: tr("移出", "Remove")) {
                    store.unmarkTrash(ids: [item.id])
                }
            }
            if let staged = item.photo_albums?.first {
                let names = (item.photo_albums ?? []).map(\.name).joined(separator: tr("、", ", "))
                return DecisionBanner(text: tr("待同步 → \(names)", "To sync → \(names)"), tint: StudioColors.filed, undoTitle: tr("撤回 \(staged.name)", "Undo \(staged.name)")) {
                    store.retractPhotoAlbum(staged, item: item)
                }
            }
            if item.effectiveFavorite || item.hasPendingFavoriteChange {
                let label = item.effectiveFavorite ? tr("♥ 已收藏", "♥ Favorite") : tr("待取消收藏", "Unfavorite pending")
                return DecisionBanner(text: label, tint: StudioColors.danger,
                                      undoTitle: item.hasPendingFavoriteChange ? tr("撤回", "Undo") : tr("取消收藏", "Unfavorite")) {
                    store.toggleFavoritePhotos(ids: [item.id], advance: false)
                }
            }
            let synced = store.systemAlbums(for: item)
            if !synced.isEmpty {
                return DecisionBanner(text: tr("已在相册：\(synced.map(\.name).joined(separator: tr("、", ", ")))", "In album: \(synced.map(\.name).joined(separator: tr("、", ", ")))"),
                                      tint: StudioColors.filed, undoTitle: nil, undoAction: {})
            }
        }
        if item.kept {
            return DecisionBanner(text: tr("已保留", "Kept"), tint: StudioColors.filed, undoTitle: tr("取消", "Cancel")) {
                store.toggleKeepPhotos(ids: [item.id])
            }
        }
        var parts: [String] = []
        var hasTrash = false
        var hasAssign = false
        if let assign = item.assign, let moves = assign.moves, !moves.isEmpty {
            hasAssign = true
            parts.append(tr("待保存 → \(assign.preset ?? tr("文件夹", "Folder"))", "Pending → \(assign.preset ?? tr("文件夹", "Folder"))"))
        }
        if !item.trash.isEmpty {
            hasTrash = true
            let kinds = item.trash.filter { $0 != "sidecar" }.map { $0.uppercased() }.joined(separator: "+")
            parts.append(tr("待删 \(kinds)", "Queued \(kinds)"))
        }
        if !parts.isEmpty {
            return DecisionBanner(
                text: parts.joined(separator: " · "),
                tint: hasTrash && !hasAssign ? StudioColors.danger : StudioColors.filed,
                undoTitle: hasTrash && !hasAssign ? tr("移出", "Remove") : tr("撤回", "Undo")
            ) {
                if hasTrash && !hasAssign { store.unmarkTrash(ids: [item.id]) }
                else { store.unassignItem(item) }
            }
        }
        if !item.log.isEmpty {
            return DecisionBanner(
                text: tr("已归类 → \(item.log.last?.preset ?? tr("文件夹", "Folder"))", "Filed → \(item.log.last?.preset ?? tr("文件夹", "Folder"))"),
                tint: StudioColors.filed,
                undoTitle: tr("撤销归类", "Undo filing")
            ) {
                store.undoSavedItem(id: item.id)
            }
        }
        return nil
    }

    // MARK: - Bottom Aligned Filmstrip

    private var scopeSegmentItems: [StudioSegmentItem] {
        TrashScope.allCases.map { sc in
            StudioSegmentItem(id: sc.rawValue, title: sc.title, tip: tr("D 键范围：\(sc.title) (\(sc.keyHint))", "D key: \(sc.title) (\(sc.keyHint))"))
        }
    }

    private var filmFilterSegmentItems: [StudioSegmentItem] {
        let base = store.scopedItems
        var pending = 0
        for item in base where !item.isDecided { pending += 1 }
        let decided = base.count - pending
        let counts: [FilmFilter: Int] = [.all: base.count, .todo: pending, .decided: decided]
        return FilmFilter.allCases.map { f in
            StudioSegmentItem(id: f.rawValue, title: f.title, badge: "\(counts[f] ?? 0)")
        }
    }

    private func filmstripTray(availableWidth: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)

        return HStack(spacing: 10) {
            HStack(spacing: 6) {
                StudioSegmentedPicker(
                    title: tr("胶片条筛选", "Filmstrip filter"),
                    items: filmFilterSegmentItems,
                    selection: filmFilterSelection.rawValue,
                    insideGlassPanel: true
                ) { raw in
                    guard let f = FilmFilter(rawValue: raw) else { return }
                    filmFilterSelection = f
                    filmFilterToken &+= 1
                    let token = filmFilterToken
                    if reduceMotion {
                        store.filmFilter = f
                        store.goToIndex(0)
                    } else {
                        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(135)) {
                            guard filmFilterToken == token else { return }
                            store.filmFilter = f
                            store.goToIndex(0)
                        }
                    }
                }

                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass").font(.system(size: 10.5)).foregroundStyle(.secondary)
                    TextField(tr("跳到文件名…", "Find file…"), text: $jumpText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5))
                        .focused($jumpFocused)
                        .frame(width: availableWidth < 860 ? 74 : 96)
                        .onChange(of: jumpText) { store.jumpToFilename(jumpText) }
                        .onSubmit { jumpFocused = false }
                    StudioKeycap(text: "G")
                }
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(Capsule().fill(Color.primary.opacity(0.055)))
            }

            Rectangle().fill(StudioColors.hairline).frame(width: 0.5, height: 34)

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 6) {
                        ForEach(Array(store.cullItems.enumerated()), id: \.element.id) { idx, it in
                            FilmstripThumbCell(
                                item: it,
                                selected: idx == store.currentIndex,
                                isPhotosMode: store.isPhotosMode,
                                dotColor: statusDotColor(for: it),
                                entranceOrder: store.photoBatchAnimatingIds[it.id]
                            ) {
                                store.goToIndex(idx)
                            }
                            .id(it.id)
                        }
                        if store.isPhotosMode && store.photosBackgroundLoading {
                            FilmstripBatchLoadingTail()
                                .id("photoBatchLoadingTail")
                                .transition(reduceMotion ? .opacity : .scale(scale: 0.82, anchor: .leading).combined(with: .opacity))
                        } else if store.isPhotosMode && store.photoBatch.has_more == true {
                            PhotoBatchLoadButton(compact: true)
                                .id("photoBatchLoadButton")
                                .transition(.opacity)
                        }
                    }
                    .padding(.vertical, 2)
                    .animation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.80), value: store.photosBackgroundLoading)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 52)
                .onChange(of: store.currentItem?.id) { _, newId in
                    if let newId {
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.24)) {
                            proxy.scrollTo(newId, anchor: .center)
                        }
                    }
                }
                .onChange(of: store.photosBackgroundLoading) { _, loading in
                    guard loading, store.isPhotosMode else { return }
                    if store.photoBatchWaitingForNext || store.currentIndex >= max(0, store.cullItems.count - 3) {
                        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(40)) {
                            withAnimation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.84)) {
                                proxy.scrollTo("photoBatchLoadingTail", anchor: .trailing)
                            }
                        }
                    }
                }
                .onChange(of: store.photoBatchEntranceToken) {
                    guard store.isPhotosMode, let curId = store.currentItem?.id else { return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(30)) {
                        withAnimation(reduceMotion ? nil : .spring(response: 0.38, dampingFraction: 0.84)) {
                            proxy.scrollTo(curId, anchor: .center)
                        }
                    }
                }
            }

            Button {
                withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                    store.filmstripVisible = false
                }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(StudioCircleIconButtonStyle(diameter: 26, showRestSurface: false))
            .help(tr("收起胶片条", "Hide filmstrip"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity)
        .glassEffect(.regular, in: shape)
        .overlay {
            shape.strokeBorder(
                colorScheme == .dark ? Color.white.opacity(0.13) : Color.black.opacity(0.075),
                lineWidth: 0.5
            )
            .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.24 : 0.055), radius: 14, y: 5)
    }

    private func statusDotColor(for it: PhotoItem) -> Color {
        if !it.trash.isEmpty && (it.assign?.moves ?? []).isEmpty { return StudioColors.danger }
        if it.hasAnyDecision {
            return it.isDecided ? StudioColors.filed : StudioColors.partial
        }
        return Color.secondary.opacity(0.45)
    }

    // MARK: - 1:1 Focus Controls

    private func zoomControlsOverlay(item: PhotoItem) -> some View {
        VStack {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.stem).font(.system(size: 13, weight: .semibold))
                    Text(tr("1:1 对焦检查 · 滚轮/捏合缩放 · 拖动平移", "1:1 Focus · Scroll or pinch to zoom · Drag to pan")).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 18).padding(.vertical, 8)
                .glassEffect(.regular, in: Capsule())
                .padding(.leading, 84)

                Spacer()

                Button {
                    store.zoomOpen = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                }
                .buttonStyle(StudioGlassButtonStyle(height: 36, circle: true))
                .help(tr("关闭 (Esc / Z)", "Close (Esc / Z)"))
            }
            .padding(.top, 12)
            .padding(.horizontal, 16)

            Spacer()

            HStack(spacing: 4) {
                Button {
                    withAnimation(.snappy(duration: 0.2)) { zoomScale = max(1.0, zoomScale / 1.35) }
                } label: {
                    Image(systemName: "minus")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(StudioCircleIconButtonStyle(diameter: 30, showRestSurface: false))

                Text("\(Int((zoomScale * 100).rounded()))%")
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .frame(width: 54)

                Button {
                    withAnimation(.snappy(duration: 0.2)) { zoomScale = min(6.0, zoomScale * 1.35) }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(StudioCircleIconButtonStyle(diameter: 30, showRestSurface: false))

                Divider().frame(height: 16).padding(.horizontal, 4)

                Button(tr("适合", "Fit")) {
                    withAnimation(.snappy(duration: 0.22)) {
                        zoomScale = 1.0
                        zoomOffset = .zero
                        lastDragOffset = .zero
                    }
                }
                .buttonStyle(StudioPillButtonStyle(role: .subtle, size: .mini))

                Button("1:1") {
                    withAnimation(.snappy(duration: 0.22)) {
                        zoomScale = 2.5
                        zoomOffset = .zero
                        lastDragOffset = .zero
                    }
                }
                .buttonStyle(StudioPillButtonStyle(role: .subtle, size: .mini))
            }
            .padding(.horizontal, 6)
            .frame(height: 40)
            .glassEffect(.regular, in: Capsule())
            .padding(.bottom, 22)
        }
    }

    private var batchLoadingStage: some View {
        let isDark = colorScheme == .dark
        let stageShape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        return ZStack {
            stageShape
                .fill(isDark ? Color(white: 0.10) : Color(white: 0.968))
                .overlay {
                    stageShape.strokeBorder(StudioColors.hairline, lineWidth: 0.5)
                }
            VStack(spacing: 12) {
                ProgressView()
                    .controlSize(.large)
                Text(tr("正在载入下一批照片…", "Loading next batch…"))
                    .font(.system(size: 16, weight: .semibold))
                Text(tr("加载完成后将自动接续到下一张", "Review will resume automatically"))
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var emptyCullPlaceholder: some View {
        let loading = store.photosBackgroundLoading || store.photoBatchWaitingForNext
        return VStack(spacing: 12) {
            if loading {
                ProgressView()
                    .controlSize(.large)
            } else {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(StudioColors.filed)
            }
            Text(loading ? tr("正在载入下一批照片…", "Loading next batch…")
                 : (store.filmFilter == .todo ? tr("当前范围全部筛完了！", "Review complete") : tr("当前筛选下没有照片", "No photos match this filter")))
                .font(.system(size: 16, weight: .semibold))
            HStack(spacing: 10) {
                if !loading && store.filmFilter != .all {
                    Button(tr("查看全部", "Show all")) { store.filmFilter = .all }
                        .buttonStyle(StudioPillButtonStyle(role: .prominent(StudioColors.filed), size: .regular, useGlassProminent: true))
                }
                if !loading && store.activeScopeChip != nil {
                    Button(tr("恢复全部范围", "Reset range")) { store.clearActiveScope() }
                        .buttonStyle(StudioPillButtonStyle(role: .glass, size: .regular))
                }
                if store.isPhotosMode && (store.photoBatch.has_more == true || store.photosBackgroundLoading) {
                    PhotoBatchLoadButton()
                }
            }
        }
    }
}

// MARK: - Filmstrip Thumbnail & Animated Batch Tail

private struct FilmstripThumbCell: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let item: PhotoItem
    let selected: Bool
    let isPhotosMode: Bool
    let dotColor: Color
    let entranceOrder: Int?
    let action: () -> Void

    @State private var revealed: Bool

    init(item: PhotoItem, selected: Bool, isPhotosMode: Bool, dotColor: Color, entranceOrder: Int?, action: @escaping () -> Void) {
        self.item = item
        self.selected = selected
        self.isPhotosMode = isPhotosMode
        self.dotColor = dotColor
        self.entranceOrder = entranceOrder
        self.action = action
        _revealed = State(initialValue: entranceOrder == nil)
    }

    var body: some View {
        let shown = revealed || reduceMotion
        Button(action: action) {
            ZStack(alignment: .bottomTrailing) {
                StudioAsyncPhoto(itemId: item.id, rev: item.prev, size: "thumb", contentMode: .fill)
                    .frame(width: 64, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(selected ? Color.primary : Color.clear, lineWidth: 2)
                    )
                    .overlay(alignment: .topLeading) {
                        if isPhotosMode && (item.effectiveFavorite || item.isLiveMedia) {
                            HStack(spacing: 3) {
                                if item.effectiveFavorite {
                                    Image(systemName: "heart.fill").foregroundStyle(StudioColors.danger)
                                }
                                if item.isLiveMedia { Image(systemName: "livephoto").foregroundStyle(.white) }
                            }
                            .font(.system(size: 8, weight: .semibold))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
                            .background(.black.opacity(0.58), in: Capsule())
                            .padding(3)
                        }
                    }

                Circle()
                    .fill(dotColor)
                    .frame(width: 7.5, height: 7.5)
                    .overlay(Circle().strokeBorder(.white.opacity(0.88), lineWidth: 1))
                    .padding(3.5)
            }
            .scaleEffect(selected ? 1.04 : 1.0)
            .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: selected)
            .scaleEffect(shown ? 1.0 : 0.72, anchor: .leading)
            .offset(x: shown ? 0 : -22, y: shown ? 0 : 4)
            .opacity(shown ? 1 : 0)
        }
        .buttonStyle(.plain)
        .onAppear {
            guard !revealed else { return }
            if reduceMotion {
                revealed = true
            } else {
                let delay = Double(min(entranceOrder ?? 0, 10)) * 0.032
                withAnimation(.spring(response: 0.44, dampingFraction: 0.70).delay(delay)) {
                    revealed = true
                }
            }
        }
        .onChange(of: entranceOrder == nil) { _, cleared in
            if cleared && !revealed {
                revealed = true
            }
        }
    }
}

private struct FilmstripBatchLoadingTail: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false
    @State private var pulsing = false

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<3, id: \.self) { idx in
                let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
                let baseAlpha = colorScheme == .dark ? 0.14 : 0.08
                shape
                    .fill(Color.primary.opacity(pulsing ? baseAlpha * 1.9 : baseAlpha * 0.75))
                    .overlay {
                        shape.strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08), lineWidth: 0.5)
                    }
                    .frame(width: 64, height: 48)
                    .scaleEffect((appeared || reduceMotion) ? 1.0 : 0.74, anchor: .leading)
                    .offset(x: (appeared || reduceMotion) ? 0 : -18)
                    .opacity((appeared || reduceMotion) ? 1.0 - Double(idx) * 0.18 : 0)
                    .animation(
                        reduceMotion ? nil : .spring(response: 0.40, dampingFraction: 0.74).delay(Double(idx) * 0.055),
                        value: appeared
                    )
                    .animation(
                        reduceMotion ? nil : .easeInOut(duration: 0.85).repeatForever(autoreverses: true).delay(Double(idx) * 0.15),
                        value: pulsing
                    )
            }

            HStack(spacing: 5) {
                ProgressView().controlSize(.small)
                Text(tr("载入中…", "Loading…"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06)))
        }
        .onAppear {
            appeared = true
            if !reduceMotion {
                pulsing = true
            }
        }
    }
}

// MARK: - Single Format Lane Quick Menu Popover

struct SingleLanePopover: View {
    @Environment(AppStore.self) private var store
    var item: PhotoItem
    var kind: String
    var dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(tr("单独安排 \(kind.uppercased()) 的去向", "Assign \(kind.uppercased()) separately"))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)

            ForEach(0..<4, id: \.self) { idx in
                if let slot = store.destinations[idx],
                   slot.scope == "both" || slot.scope == kind {
                    Button {
                        store.setLane(ids: [item.id], kind: kind, to: "\(idx)")
                        dismiss()
                    } label: {
                        HStack(spacing: 8) {
                            StudioKeycap(text: "\(idx + 1)")
                            Text("→ \(slot.name)").font(.system(size: 12, weight: .medium))
                            Spacer()
                        }
                    }
                    .buttonStyle(SubtleRowButtonStyle(padding: EdgeInsets(top: 7, leading: 11, bottom: 7, trailing: 12)))
                }
            }

            Divider()

            Button {
                store.setLane(ids: [item.id], kind: kind, to: "trash")
                dismiss()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "trash").foregroundStyle(StudioColors.danger)
                    Text(tr("仅 \(kind.uppercased()) 排入待删", "Queue \(kind.uppercased()) only")).foregroundStyle(StudioColors.danger)
                    Spacer()
                }
                .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(SubtleRowButtonStyle(padding: EdgeInsets(top: 7, leading: 11, bottom: 7, trailing: 12)))

            Button {
                store.setLane(ids: [item.id], kind: kind, to: "todo")
                dismiss()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.uturn.backward").foregroundStyle(.secondary)
                    Text(tr("改回未决定", "Mark undecided"))
                    Spacer()
                }
                .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(SubtleRowButtonStyle(padding: EdgeInsets(top: 7, leading: 11, bottom: 7, trailing: 12)))
        }
        .padding(10)
        .frame(width: 224)
    }
}
