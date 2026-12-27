import AppKit
import SwiftUI

@MainActor
private enum OverviewLanePopoverPresenter {
    private static var activePopover: NSPopover?

    static func show(item: PhotoItem, kind: String, store: AppStore) {
        activePopover?.performClose(nil)
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow,
              let contentView = window.contentView else { return }
        let screenPoint = NSEvent.mouseLocation
        let winPoint = window.convertPoint(fromScreen: screenPoint)
        let viewPoint = contentView.convert(winPoint, from: nil)
        let anchor = CGRect(x: viewPoint.x - 1, y: viewPoint.y - 1, width: 2, height: 2)

        let popover = NSPopover()
        popover.behavior = .transient
        let root = SingleLanePopover(item: item, kind: kind) {
            popover.performClose(nil)
        }
        .environment(store)
        popover.contentViewController = NSHostingController(rootView: root)
        popover.show(relativeTo: anchor, of: contentView, preferredEdge: .minY)
        activePopover = popover
    }
}

struct OverviewView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var filterSelection: OverviewFilter = .all
    @State private var groupSelection: OverviewGroupMode = .day
    @State private var filterSwitchToken = 0
    @State private var groupSwitchToken = 0

    var body: some View {
        ZStack(alignment: .bottom) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // Top clearance below floating top glass bar
                    Color.clear.frame(height: 54)

                    overviewToolbar
                        .padding(.horizontal, 20)

                    dayProgressBar
                        .padding(.horizontal, 20)

                    if store.ovGroup == .place {
                        StudioMapWorkspace()
                            .padding(.horizontal, 20)
                    }

                    if store.ovFilter == .filed && !store.isPhotosMode {
                        formatFatePanel
                            .padding(.horizontal, 20)
                    }

                    photoGridSections
                        .padding(.horizontal, 20)

                    if store.isPhotosMode && (store.photoBatch.has_more == true || store.photosBackgroundLoading) {
                        VStack(spacing: 12) {
                            if store.photosBackgroundLoading {
                                OverviewBatchLoadingStrip(tileWidth: store.tileWidth)
                                    .padding(.horizontal, 20)
                                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                            }
                            HStack(spacing: 10) {
                                Text(store.photoBatchProgressText)
                                    .font(.system(size: 12).monospacedDigit())
                                    .foregroundStyle(.secondary)
                                PhotoBatchLoadButton()
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .animation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.82), value: store.photosBackgroundLoading)
                    }

                    Color.clear.frame(height: store.selectedIds.isEmpty ? 18 : 82)
                }
            }

            if !store.selectedIds.isEmpty {
                floatingBatchBar
                    .padding(.horizontal, 20)
                    .padding(.bottom, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.25), value: store.selectedIds.isEmpty)
        .onChange(of: store.ovFilter, initial: true) { filterSelection = store.ovFilter }
        .onChange(of: store.ovGroup, initial: true) {
            groupSelection = store.ovGroup
            if store.ovGroup == .place {
                Task { await store.loadPlaces() }
            }
        }
    }

    // MARK: - Overview Floating Toolbar

    private var overviewToolbar: some View {
        @Bindable var bindable = store
        let counts = overviewCounts()
        let filterItems = OverviewFilter.allCases.map { f in
            let c = counts[f] ?? 0
            return StudioSegmentItem(
                id: f.rawValue,
                title: f.title(isPhotos: store.isPhotosMode),
                badge: "\(c)",
                alert: f == .trash && c > 0
            )
        }
        let groupItems = OverviewGroupMode.allCases.map { g in
            StudioSegmentItem(id: g.rawValue, title: g.title)
        }

        return HStack(spacing: 10) {
            // Authentic LiquidSegmented Filter
            StudioSegmentedPicker(
                title: tr("概览筛选", "Grid filter"),
                items: filterItems,
                selection: filterSelection.rawValue
            ) { raw in
                guard let f = OverviewFilter(rawValue: raw) else { return }
                filterSelection = f
                filterSwitchToken &+= 1
                let token = filterSwitchToken
                if reduceMotion {
                    store.ovFilter = f
                    if f != .filed { store.ovBucket = .all }
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(135)) {
                        guard filterSwitchToken == token else { return }
                        store.ovFilter = f
                        if f != .filed { store.ovBucket = .all }
                    }
                }
            }

            // Tile Size Slider
            HStack(spacing: 7) {
                Image(systemName: "square.grid.3x3").font(.system(size: 11)).foregroundStyle(.secondary)
                Slider(value: $bindable.tileWidth, in: 110...260, step: 8)
                    .controlSize(.small)
                    .frame(width: 104)
                Image(systemName: "square.grid.2x2").font(.system(size: 13)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .frame(height: 34)
            .glassEffect(.regular, in: Capsule())

            // Authentic LiquidSegmented Group Mode (By Day / By Place)
            StudioSegmentedPicker(
                title: tr("概览分组", "Group by"),
                items: groupItems,
                selection: groupSelection.rawValue
            ) { raw in
                guard let g = OverviewGroupMode(rawValue: raw) else { return }
                groupSelection = g
                groupSwitchToken &+= 1
                let token = groupSwitchToken
                if reduceMotion {
                    store.ovGroup = g
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(135)) {
                        guard groupSwitchToken == token else { return }
                        store.ovGroup = g
                    }
                }
            }

            if store.ovGroup == .place {
                HStack(spacing: 8) {
                    Text(tr("\(store.places.count) 个地点 · \(store.placesWithGPS)/\(store.placesTotal) 有坐标", "\(store.places.count, noun: "place") · \(store.placesWithGPS)/\(store.placesTotal) geotagged"))
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()
        }
    }

    private func overviewCounts() -> [OverviewFilter: Int] {
        let base = store.scopedItems
        let isPhotos = store.isPhotosMode
        var todo = 0, filed = 0, trash = 0
        for item in base {
            if !item.isDecided { todo += 1 }
            if isPhotos ? (item.isDecided && item.trash.isEmpty) : (!(item.assign?.moves ?? []).isEmpty || !item.log.isEmpty) {
                filed += 1
            }
            if !item.trash.isEmpty { trash += 1 }
        }
        return [.all: base.count, .todo: todo, .filed: filed, .trash: trash]
    }

    // MARK: - Day Progress Chip Strip

    private var dayProgressBar: some View {
        let grouped = Dictionary(grouping: store.liveItems) { $0.day.isEmpty ? "未知日期" : $0.day }
        let days = grouped.keys.sorted()
        return ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 8) {
                Button {
                    store.dayRange = ("", "")
                } label: {
                    Text(tr("全部 \(days.count) 天", "All \(days.count, noun: "day")"))
                        .font(.system(size: 11.5, weight: store.dayRange.0.isEmpty ? .semibold : .medium).monospacedDigit())
                        .foregroundStyle(store.dayRange.0.isEmpty ? StudioColors.filed : Color.primary)
                }
                .buttonStyle(StudioSurfaceCapsuleButtonStyle(
                    isSelected: store.dayRange.0.isEmpty,
                    height: 37,
                    horizontalPadding: 15
                ))

                ForEach(days, id: \.self) { day in
                    let list = grouped[day] ?? []
                    let decided = list.filter(\.isDecided).count
                    let trashed = list.filter { !$0.trash.isEmpty && ($0.assign?.moves ?? []).isEmpty }.count
                    let filed = max(0, decided - trashed)
                    let selected = !store.dayRange.0.isEmpty && day >= store.dayRange.0 && day <= (store.dayRange.1.isEmpty ? store.dayRange.0 : store.dayRange.1)

                    Button {
                        if NSEvent.modifierFlags.contains(.shift), !store.rangeAnchor.isEmpty {
                            store.setDayRange(store.rangeAnchor, day)
                        } else if selected && store.dayRange.0 == day && store.dayRange.1 == day {
                            store.dayRange = ("", "")
                        } else {
                            store.setDayRange(day)
                        }
                    } label: {
                        VStack(spacing: 3) {
                            HStack(spacing: 5) {
                                Text(StudioFormat.shortDay(day))
                                    .font(.system(size: 11.5, weight: selected ? .semibold : .medium).monospacedDigit())
                                    .foregroundStyle(selected ? StudioColors.filed : Color.primary)
                                Text("\(list.count)")
                                    .font(.system(size: 10.5).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Canvas { ctx, size in
                                let total = CGFloat(max(1, list.count))
                                let filedW = size.width * CGFloat(filed) / total
                                let trashedW = size.width * CGFloat(trashed) / total
                                ctx.fill(Path(CGRect(origin: .zero, size: size)),
                                         with: .color(Color.primary.opacity(0.09)))
                                if filedW > 0 {
                                    ctx.fill(Path(CGRect(x: 0, y: 0, width: filedW, height: size.height)),
                                             with: .color(StudioColors.filed))
                                }
                                if trashedW > 0 {
                                    ctx.fill(Path(CGRect(x: filedW, y: 0, width: trashedW, height: size.height)),
                                             with: .color(StudioColors.danger))
                                }
                            }
                            .clipShape(Capsule())
                            .frame(height: 3.5)
                        }
                    }
                    .buttonStyle(StudioSurfaceCapsuleButtonStyle(
                        isSelected: selected,
                        height: 37,
                        horizontalPadding: 15
                    ))
                    .help(tr("点选该天；按住 ⇧ 点另一天选一段行程", "Click a day. Shift-click another to select a range."))
                }
            }
            .padding(.horizontal, 2)
        }
        .frame(height: 44)
    }

    // MARK: - Format Fate Panel (RAW / JPG Split Overview)

    private var formatFatePanel: some View {
        let base = store.scopedItems.filter { !(($0.assign?.moves ?? []).isEmpty) || !$0.log.isEmpty }
        let jpgLeft = base.filter { $0.fateBucket == .jpgLeft }
        let rawLeft = base.filter { $0.fateBucket == .rawLeft }
        let bothDone = base.filter { $0.fateBucket == .both }

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(tr("格式去留", "Format status")).font(.system(size: 13.5, weight: .semibold))
                Text(tr("分别处理每组还没决定去向的 RAW 或 JPG", "Manage undecided RAW or JPG files separately")).font(.system(size: 11.5)).foregroundStyle(.secondary)
                Spacer()
                if store.ovBucket != .all {
                    Button(tr("显示全部已归类", "All filed")) { store.ovBucket = .all }
                        .buttonStyle(StudioPillButtonStyle(role: .subtle, size: .mini))
                }
            }

            HStack(spacing: 12) {
                fateCard(bucket: .jpgLeft, title: tr("还剩 JPG 没定", "JPG pending"), count: jpgLeft.count,
                         bytes: jpgLeft.reduce(0) { $0 + $1.jpg_size },
                         accent: StudioColors.jpgTint,
                         quickActionTitle: jpgLeft.isEmpty ? nil : tr("全部 JPG 待删", "Queue all JPGs")) {
                    store.setLane(ids: jpgLeft.map(\.id), kind: "jpg", to: "trash")
                }
                fateCard(bucket: .rawLeft, title: tr("还剩 RAW 没定", "RAW pending"), count: rawLeft.count,
                         bytes: rawLeft.reduce(0) { $0 + $1.raw_size },
                         accent: StudioColors.rawTint,
                         quickActionTitle: rawLeft.isEmpty ? nil : tr("全部 RAW 待删", "Queue all RAWs")) {
                    store.setLane(ids: rawLeft.map(\.id), kind: "raw", to: "trash")
                }
                fateCard(bucket: .both, title: tr("两份都定了", "Both reviewed"), count: bothDone.count,
                         bytes: bothDone.reduce(0) { $0 + $1.size },
                         accent: StudioColors.filed,
                         quickActionTitle: nil, onQuick: {})
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(StudioColors.surface))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(StudioColors.subtleStroke, lineWidth: 1))
    }

    private func fateCard(bucket: FateBucket, title: String, count: Int, bytes: Int64, accent: Color,
                          quickActionTitle: String?, onQuick: @escaping () -> Void) -> some View {
        let on = store.ovBucket == bucket
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                    Text(tr("\(count) 组", "\(count, noun: "group")")).font(.system(size: 12.5, weight: .bold).monospacedDigit()).foregroundStyle(accent)
                }
                Text(StudioFormat.bytes(bytes)).font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if let quickActionTitle {
                Button(quickActionTitle, action: onQuick)
                    .buttonStyle(StudioPillButtonStyle(role: .tinted(StudioColors.danger), size: .mini))
            }
        }
        .padding(.leading, 18)
        .padding(.trailing, quickActionTitle == nil ? 18 : 10)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
        .background(Capsule().fill(on ? accent.opacity(0.14) : StudioColors.surfaceElevated))
        .overlay(Capsule().strokeBorder(on ? accent.opacity(0.65) : StudioColors.subtleStroke, lineWidth: on ? 1.2 : 0.7))
        .shadow(color: .black.opacity(on ? 0.06 : 0.04), radius: 5, y: 1.5)
        .contentShape(Capsule())
        .onTapGesture {
            withAnimation(.snappy(duration: 0.2)) {
                store.ovBucket = (store.ovBucket == bucket) ? .all : bucket
            }
        }
    }

    // MARK: - Day-Grouped Photo Grid

    private var photoGridSections: some View {
        let grouped = Dictionary(grouping: store.overviewItems) { $0.day.isEmpty ? "未知日期" : $0.day }
        let days = grouped.keys.sorted()
        let cols = [GridItem(.adaptive(minimum: store.tileWidth, maximum: store.tileWidth + 50), spacing: 12)]

        return LazyVStack(alignment: .leading, spacing: 20) {
            if store.overviewItems.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "photo.on.rectangle")
                        .font(.system(size: 32))
                        .foregroundStyle(.secondary)
                    Text(tr("当前筛选条件下没有照片", "No matching photos")).font(.system(size: 14, weight: .medium)).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 80)
            } else {
                ForEach(days, id: \.self) { day in
                    let dayItems = grouped[day] ?? []
                    let totalBytes = dayItems.reduce(Int64(0)) { $0 + $1.size }
                    let doneCount = dayItems.filter(\.isDecided).count
                    let pct = dayItems.isEmpty ? 0 : Int(round(Double(doneCount) * 100 / Double(dayItems.count)))

                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(StudioFormat.displayDay(day)).font(.system(size: 15, weight: .bold).monospacedDigit())
                            Text(tr("\(dayItems.count) 组 · \(StudioFormat.bytes(totalBytes))", "\(dayItems.count, noun: "group") · \(StudioFormat.bytes(totalBytes))"))
                                .font(.system(size: 12).monospacedDigit())
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(tr("完成 \(pct)%", "\(pct)% done"))
                                .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(pct == 100 ? StudioColors.filed : .secondary)
                        }

                        LazyVGrid(columns: cols, spacing: 12) {
                            ForEach(dayItems) { item in
                                overviewTile(item: item)
                                    .modifier(OverviewBatchRevealModifier(entranceOrder: store.photoBatchAnimatingIds[item.id]))
                            }
                        }
                    }
                }
            }
        }
    }

    private func overviewTile(item: PhotoItem) -> some View {
        let selected = store.selectedIds.contains(item.id)
        let cursor = store.ovCursorId == item.id

        return VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topTrailing) {
                StudioAsyncPhoto(itemId: item.id, rev: item.prev, size: "thumb", contentMode: .fill)
                    .frame(height: max(96, store.tileWidth * 0.72))
                    .frame(maxWidth: .infinity)
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))

                // Selection Checkbox + Media / Check Badges (High-contrast over dark & bright thumbnails)
                HStack(spacing: 4) {
                    if store.isPhotosMode {
                        if item.effectiveFavorite {
                            overviewMediaPill(symbol: "heart.fill", text: nil, symbolColor: StudioColors.danger)
                        }
                        if item.isLiveMedia {
                            overviewMediaPill(symbol: "livephoto", text: tr("实况", "Live"), symbolColor: .white)
                        }
                        if item.isScreenshotMedia {
                            overviewMediaPill(symbol: nil, text: tr("截屏", "Screenshots"), symbolColor: .white)
                        }
                    }
                    if let ck = item.check {
                        StudioBadge(text: ck.label, tint: ck.isSure ? StudioColors.danger : StudioColors.amber)
                    }
                    Spacer(minLength: 2)
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(selected ? StudioColors.filed : Color.white.opacity(0.9))
                        .padding(2)
                        .background(Circle().fill(Color.black.opacity(0.28)))
                        .onTapGesture {
                            if selected { store.selectedIds.remove(item.id) }
                            else { store.selectedIds.insert(item.id) }
                        }
                }
                .padding(7)
            }

            if store.isPhotosMode {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.friendlyPhotoTitle)
                        .font(.system(size: 12, weight: .semibold))
                    Text(item.stem)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                .monospacedDigit()
                .lineLimit(1)
                .truncationMode(.middle)

                photoLibraryStatus(item)
            } else {
                Text(item.stem)
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 4) {
                    if item.hasRawLane || item.laneState(for: "raw") != .absent {
                        tileLaneChip(item: item, kind: "raw")
                    }
                    if item.hasJpgLane || item.laneState(for: "jpg") != .absent {
                        tileLaneChip(item: item, kind: "jpg")
                    }
                }
            }
        }
        .padding(7)
        .background(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .fill(selected ? StudioColors.filed.opacity(0.12) : StudioColors.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(cursor ? Color.primary.opacity(0.65) : (selected ? StudioColors.filed : StudioColors.subtleStroke),
                              lineWidth: (cursor || selected) ? 1.8 : 0.8)
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            store.focusItem(id: item.id)
        }
        .onTapGesture {
            let mods = NSEvent.modifierFlags
            let flat = store.overviewItems
            if mods.contains(.shift), let anchorIdx = flat.firstIndex(where: { $0.id == store.ovAnchorId }),
               let curIdx = flat.firstIndex(where: { $0.id == item.id }) {
                let lo = min(anchorIdx, curIdx), hi = max(anchorIdx, curIdx)
                store.selectedIds = Set(flat[lo...hi].map(\.id))
                store.ovCursorId = item.id
            } else if mods.contains(.command) {
                if selected { store.selectedIds.remove(item.id) } else { store.selectedIds.insert(item.id) }
                store.ovCursorId = item.id
                store.ovAnchorId = item.id
            } else {
                store.selectedIds = [item.id]
                store.ovCursorId = item.id
                store.ovAnchorId = item.id
            }
        }
    }

    private func overviewMediaPill(symbol: String?, text: String?, symbolColor: Color) -> some View {
        HStack(spacing: 3) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(symbolColor)
            }
            if let text {
                Text(text)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.95))
            }
        }
        .padding(.horizontal, text == nil ? 5.5 : 6.5)
        .frame(height: 19)
        .background(Capsule().fill(Color.black.opacity(0.48)))
    }

    private func photoLibraryStatus(_ item: PhotoItem) -> some View {
        HStack(spacing: 4) {
            if !item.trash.isEmpty {
                StudioBadge(text: tr("待删", "Queue"), tint: StudioColors.danger)
            } else {
                let staged = item.photo_albums ?? []
                let stagedIDs = Set(staged.map(\.id))
                let synced = store.systemAlbums(for: item).filter { !stagedIDs.contains($0.id) }
                let albumBadges: [(String, Color)] =
                    staged.map { ("→ \($0.name)", StudioColors.filed) } +
                    synced.map { ("✓ \($0.name)", StudioColors.filed) }
                if let first = albumBadges.first {
                    StudioBadge(text: first.0, tint: first.1)
                    if albumBadges.count > 1 {
                        StudioBadge(text: "+\(albumBadges.count - 1)", tint: StudioColors.filed)
                    }
                }
                if item.hasPendingFavoriteChange {
                    StudioBadge(text: item.effectiveFavorite ? tr("♥ 待同步", "♥ Pending") : tr("取消收藏", "Unfavorite"), tint: StudioColors.danger)
                } else if albumBadges.isEmpty && item.effectiveFavorite {
                    StudioBadge(text: tr("♥ 收藏", "♥ Favorite"), tint: StudioColors.danger)
                } else if albumBadges.isEmpty && item.isDecided {
                    StudioBadge(text: tr("已保留", "Kept"), tint: StudioColors.filed)
                } else if albumBadges.isEmpty {
                    StudioBadge(text: tr("未决定", "Undecided"))
                }
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 19)
        .monospacedDigit()
        .lineLimit(1)
    }

    private func tileLaneChip(item: PhotoItem, kind: String) -> some View {
        let state = item.laneState(for: kind)
        let title: String
        let color: Color
        switch state {
        case .assigned(let l, _): title = "\(kind.uppercased()) → \(l)"; color = StudioColors.filed
        case .moved(let l): title = "\(kind.uppercased()) ✓ \(l)"; color = StudioColors.filed
        case .trashed: title = tr("\(kind.uppercased()) 待删", "\(kind.uppercased()) queued"); color = StudioColors.danger
        case .kept: title = tr("\(kind.uppercased()) 保留", "\(kind.uppercased()) kept"); color = StudioColors.filed
        case .todo: title = tr("\(kind.uppercased()) 未定", "\(kind.uppercased()) undecided"); color = kind == "raw" ? StudioColors.rawTint : StudioColors.jpgTint
        case .absent: title = ""; color = .secondary
        }

        return Button {
            OverviewLanePopoverPresenter.show(item: item, kind: kind, store: store)
        } label: {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .lineLimit(1)
                .foregroundStyle(state == .todo ? color : .white)
                .padding(.horizontal, 6)
                .frame(height: 20)
                .background(Capsule().fill(state == .todo ? color.opacity(0.14) : color))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Floating Batch Action Bar

    private var floatingBatchBar: some View {
        let ids = Array(store.selectedIds)
        return VStack(spacing: 7) {
            HStack(spacing: 8) {
                Text(tr("已选 \(ids.count) 组", "\(ids.count) selected"))
                    .font(.system(size: 12.5, weight: .bold).monospacedDigit())
                    .padding(.leading, 6)

                if store.isPhotosMode {
                    ForEach(0..<4, id: \.self) { idx in
                        if let slot = store.photoAlbumSlots[idx] {
                            Button {
                                store.runDestinationSlot(idx)
                            } label: {
                                HStack(spacing: 4) {
                                    StudioKeycap(text: "\(idx + 1)")
                                    Text(slot.name).lineLimit(1)
                                }
                                .monospacedDigit()
                            }
                            .buttonStyle(StudioPillButtonStyle(role: .secondary, size: .small))
                            .help(slot.name)
                        }
                    }
                    Button(tr("收藏 ♥ (F)", "Favorite ♥ (F)")) { store.toggleFavoritePhotos() }
                        .buttonStyle(StudioPillButtonStyle(role: .tinted(StudioColors.danger), size: .small))
                    Button(tr("保留 (K)", "Keep (K)")) { store.toggleKeepPhotos() }
                        .buttonStyle(StudioPillButtonStyle(role: .tinted(StudioColors.filed), size: .small))
                    Button(tr("待删 (D)", "Queue (D)")) { store.markTrash() }
                        .buttonStyle(StudioPillButtonStyle(role: .prominent(StudioColors.danger), size: .small,
                                                         useGlassProminent: false))
                    Button(tr("重置 (0)", "Reset (0)")) { store.resetPhotosDecision() }
                        .buttonStyle(StudioPillButtonStyle(role: .secondary, size: .small))
                        .monospacedDigit()
                } else {
                    ForEach(0..<4, id: \.self) { idx in
                        if let slot = store.destinations[idx] {
                            Button {
                                store.runDestinationSlot(idx)
                            } label: {
                                HStack(spacing: 5) {
                                    StudioKeycap(text: "\(idx + 1)")
                                    Text(slot.name).lineLimit(1)
                                }
                            }
                            .buttonStyle(StudioPillButtonStyle(role: .secondary, size: .small))
                        }
                    }
                    Button(tr("待删 (D)", "Queue (D)")) { store.markTrash() }
                        .buttonStyle(StudioPillButtonStyle(role: .prominent(StudioColors.danger), size: .small))
                }

                Spacer(minLength: 8)

                if !store.isPhotosMode {
                    StudioBadge(text: store.ovKeyScope.label,
                                tint: store.ovKeyScope == .raw ? StudioColors.rawTint
                                    : (store.ovKeyScope == .jpg ? StudioColors.jpgTint : nil))
                }

                Button(tr("取消 (Esc)", "Cancel (Esc)")) { store.selectedIds.removeAll() }
                    .buttonStyle(StudioPillButtonStyle(role: .subtle, size: .small))
            }

            HStack(spacing: 12) {
                keyHintItem("←→↑↓", tr("移动", "Move"))
                keyHintItem("1–4", tr("归类", "Assign"))
                keyHintItem("D", tr("待删", "Queue"))
                keyHintItem("0", tr("未定", "Undecided"))
                if store.isPhotosMode {
                    keyHintItem("F", tr("收藏", "Favorite"))
                    keyHintItem("K", tr("保留", "Keep"))
                } else {
                    keyHintItem("R/J/B", tr("限定格式", "Format"))
                }
                keyHintItem("↵", tr("进筛查", "Cull"))
                Spacer()
            }
            .padding(.horizontal, 6)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .frame(maxWidth: 880)
    }

    private func keyHintItem(_ key: String, _ text: String) -> some View {
        HStack(spacing: 4) {
            StudioKeycap(text: key)
            Text(text).font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }
}

private struct OverviewBatchRevealModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let entranceOrder: Int?
    @State private var revealed: Bool

    init(entranceOrder: Int?) {
        self.entranceOrder = entranceOrder
        _revealed = State(initialValue: entranceOrder == nil)
    }

    func body(content: Content) -> some View {
        let shown = revealed || reduceMotion
        content
            .scaleEffect(shown ? 1.0 : 0.86, anchor: .top)
            .offset(y: shown ? 0 : 14)
            .opacity(shown ? 1.0 : 0.0)
            .onAppear {
                guard !revealed else { return }
                if reduceMotion {
                    revealed = true
                } else {
                    let delay = Double(min(entranceOrder ?? 0, 12)) * 0.025
                    withAnimation(.spring(response: 0.42, dampingFraction: 0.76).delay(delay)) {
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

private struct OverviewBatchLoadingStrip: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var tileWidth: Double
    @State private var pulsing = false

    var body: some View {
        let cols = [GridItem(.adaptive(minimum: tileWidth, maximum: tileWidth + 50), spacing: 12)]
        let baseAlpha = colorScheme == .dark ? 0.14 : 0.075
        LazyVGrid(columns: cols, spacing: 12) {
            ForEach(0..<4, id: \.self) { idx in
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(Color.primary.opacity(pulsing ? baseAlpha * 1.8 : baseAlpha * 0.75))
                    .frame(height: max(96, tileWidth * 0.72) + 46)
                    .overlay(
                        RoundedRectangle(cornerRadius: 15, style: .continuous)
                            .strokeBorder(StudioColors.subtleStroke, lineWidth: 0.8)
                    )
                    .animation(
                        reduceMotion ? nil : .easeInOut(duration: 0.85).repeatForever(autoreverses: true).delay(Double(idx) * 0.12),
                        value: pulsing
                    )
            }
        }
        .onAppear {
            if !reduceMotion { pulsing = true }
        }
    }
}
