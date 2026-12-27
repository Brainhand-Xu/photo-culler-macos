import SwiftUI

struct StudioSheetHost: View {
    @Environment(AppStore.self) private var store
    var sheet: ActiveSheet

    var body: some View {
        switch sheet {
        case .inspectionReview:
            InspectionReviewSheet()
        case .saveConfirm:
            SaveConfirmSheet()
        case .manageDestinations:
            ManageDestinationsSheet()
        case .manageArchiveRoots:
            ManageArchiveRootsSheet()
        case .cleanupArchivedConfirm:
            CleanupArchivedConfirmSheet()
        case .photosLibrary:
            PhotosLibrarySheet()
        case .photosSyncConfirm:
            PhotosSyncConfirmSheet()
        case .managePhotoAlbums:
            ManagePhotoAlbumsSheet()
        case .settings:
            SettingsSheet()
        case .shortcuts:
            ShortcutsSheet()
        case .quitConfirm:
            QuitConfirmSheet()
        }
    }
}

// MARK: - 1. Save Confirmation Sheet (Selective Folders + Conflicts)

struct SaveConfirmSheet: View {
    @Environment(AppStore.self) private var store
    @State private var selectedPaths: Set<String> = []
    @State private var conflictPolicy: String = "skip"

    private var dests: [PendingDestSummary] {
        store.savePendingSnapshot.destinations ?? []
    }

    private var activeConflicts: [SaveConflictItem] {
        let all = store.saveConflicts?.items ?? []
        if dests.count <= 1 { return all }
        return all.filter { selectedPaths.contains($0.destination_path) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(tr("保存归类到磁盘", "Save to disk")).font(.system(size: 18, weight: .bold))
                Text(tr("确认后才会搬运文件；待删清单不受本次保存影响。", "Files move only after confirmation. The deletion queue stays unchanged.")).font(.system(size: 12)).foregroundStyle(.secondary)
            }

            // Destination selection pills
            VStack(spacing: 8) {
                ForEach(dests) { d in
                    let on = selectedPaths.contains(d.path)
                    let rowContent = HStack(spacing: 11) {
                        if dests.count > 1 {
                            Image(systemName: on ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(on ? StudioColors.filed : Color.secondary.opacity(0.6))
                        } else {
                            Image(systemName: "folder.fill")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(StudioColors.filed)
                                .frame(width: 30, height: 30)
                                .background(Circle().fill(StudioColors.filed.opacity(0.14)))
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(d.name).font(.system(size: 13, weight: .semibold))
                            Text(StudioFormat.shortPath(d.path, keep: 3)).font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(tr("\(d.groups) 组 · \(d.files) 文件 · \(StudioFormat.bytes(d.bytes))", "\(d.groups, noun: "group") · \(d.files, noun: "file") · \(StudioFormat.bytes(d.bytes))"))
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    if dests.count > 1 {
                        Button {
                            if on { selectedPaths.remove(d.path) } else { selectedPaths.insert(d.path) }
                        } label: {
                            rowContent
                        }
                        .buttonStyle(SubtleRowButtonStyle(highlighted: on, padding: EdgeInsets(top: 9, leading: 14, bottom: 9, trailing: 16)))
                    } else {
                        rowContent
                            .padding(.vertical, 9)
                            .padding(.leading, 10)
                            .padding(.trailing, 16)
                            .background(Capsule().fill(Color.primary.opacity(0.045)))
                            .overlay(Capsule().strokeBorder(StudioColors.subtleStroke, lineWidth: 0.6))
                    }
                }
            }

            // Conflict Resolution
            if !activeConflicts.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Label(tr("目标文件夹已有 \(activeConflicts.count) 个同名文件（绝不覆盖）", "\(activeConflicts.count) name conflicts. No files will be overwritten."), systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(StudioColors.amber)
                    VStack(spacing: 6) {
                        conflictOptionRow(tag: "skip", title: tr("跳过同名文件（留在来源）", "Skip conflicts and leave originals in place"))
                        conflictOptionRow(tag: "rename", title: tr("自动加 -1 后缀保留两份", "Keep both by adding -1"))
                        if activeConflicts.contains(where: \.reusable) {
                            conflictOptionRow(tag: "use_existing", title: tr("内容逐字节一致时使用目标现有副本", "Reuse only byte-identical copies"))
                        }
                    }
                }
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(StudioColors.amber.opacity(0.10)))
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(StudioColors.amber.opacity(0.22), lineWidth: 0.6))
            }

            HStack(spacing: 10) {
                Spacer()
                Button(tr("取消", "Cancel")) { store.activeSheet = nil }
                    .buttonStyle(StudioPillButtonStyle(role: .secondary, size: .regular))
                    .keyboardShortcut(.cancelAction)
                Button(tr("确认搬运", "Move files")) {
                    let picked = dests.count > 1 ? Array(selectedPaths) : nil
                    let policy = activeConflicts.isEmpty ? "" : conflictPolicy
                    Task { _ = await store.executeSave(selectedDests: picked, conflictPolicy: policy) }
                }
                .buttonStyle(StudioPillButtonStyle(role: .prominent(StudioColors.filed), size: .regular))
                .disabled((dests.count > 1 && selectedPaths.isEmpty) || store.isBusy)
            }
        }
        .padding(22)
        .frame(width: 520)
        .onAppear {
            selectedPaths = Set(dests.map(\.path))
        }
    }

    private func conflictOptionRow(tag: String, title: String) -> some View {
        let selected = conflictPolicy == tag
        return Button {
            withAnimation(.snappy(duration: 0.18)) { conflictPolicy = tag }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(selected ? StudioColors.amber : .secondary)
                Text(title)
                    .font(.system(size: 12, weight: selected ? .semibold : .medium))
                Spacer()
            }
        }
        .buttonStyle(SubtleRowButtonStyle(highlighted: selected, tint: StudioColors.amber,
                                          padding: EdgeInsets(top: 7, leading: 12, bottom: 7, trailing: 14)))
    }
}

// MARK: - 2. Manage 4 Destination Slots Sheet

struct ManageDestinationsSheet: View {
    @Environment(AppStore.self) private var store
    @State private var draft: [DestinationSlot?] = [nil, nil, nil, nil]

    private let scopeItems: [StudioSegmentItem] = [
        StudioSegmentItem(id: "both", title: tr("两者", "Both")),
        StudioSegmentItem(id: "jpg", title: tr("仅 JPG", "JPG only")),
        StudioSegmentItem(id: "raw", title: tr("仅 RAW", "RAW only")),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(tr("管理候选文件夹（快捷键 1–4）", "Destination folders (1–4)")).font(.system(size: 17, weight: .bold))
                    Text(tr("每个槽独立决定只收 JPG、只收 RAW 或两者一起。修改槽位不影响已暂存记录。", "Choose JPG, RAW or both for each slot. Existing assignments stay unchanged.")).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer()
                Button(tr("批量选择…", "Select multiple…")) {
                    let paths = store.pickFolderNative(prompt: tr("一次选择最多 4 个候选文件夹", "Choose up to 4 folders"), multiple: true)
                    for (i, p) in paths.prefix(4).enumerated() {
                        draft[i] = DestinationSlot(slot: i + 1, name: URL(fileURLWithPath: p).lastPathComponent,
                                                   path: p, scope: draft[i]?.scope ?? "both", available: true, writable: true)
                    }
                }
                .buttonStyle(StudioPillButtonStyle(role: .secondary, size: .small))
            }

            VStack(spacing: 9) {
                ForEach(0..<4, id: \.self) { idx in
                    HStack(spacing: 10) {
                        StudioKeycap(text: "\(idx + 1)")
                        if let slot = draft[idx] {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(slot.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                                Text(slot.path).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                            Spacer(minLength: 6)
                            StudioSegmentedPicker(
                                title: tr("槽位 \(idx + 1) 格式范围", "Slot \(idx + 1) formats"),
                                items: scopeItems,
                                selection: draft[idx]?.scope ?? "both",
                                size: .small,
                                insideGlassPanel: true
                            ) { next in
                                draft[idx]?.scope = next
                            }

                            Button(tr("换", "Edit")) { pickOne(idx) }
                                .buttonStyle(StudioPillButtonStyle(role: .secondary, size: .small))
                            Button { draft[idx] = nil } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(StudioCircleIconButtonStyle(diameter: 26))
                        } else {
                            Text(tr("未设置", "Unset")).font(.system(size: 12.5)).foregroundStyle(.secondary)
                            Spacer()
                            Button(tr("选择文件夹…", "Choose folder…")) { pickOne(idx) }
                                .buttonStyle(StudioPillButtonStyle(role: .secondary, size: .small))
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Capsule().fill(Color.primary.opacity(0.045)))
                    .overlay(Capsule().strokeBorder(StudioColors.subtleStroke, lineWidth: 0.6))
                }
            }

            HStack(spacing: 10) {
                Spacer()
                Button(tr("取消", "Cancel")) { store.activeSheet = nil }
                    .buttonStyle(StudioPillButtonStyle(role: .secondary, size: .regular))
                    .keyboardShortcut(.cancelAction)
                Button(tr("保存设置", "Save")) {
                    Task {
                        await store.saveDestinations(draft)
                        store.activeSheet = nil
                    }
                }
                .buttonStyle(StudioPillButtonStyle(role: .prominent(StudioColors.filed), size: .regular))
            }
        }
        .padding(22)
        .frame(width: 630)
        .onAppear { draft = store.destinations }
    }

    private func pickOne(_ idx: Int) {
        if let p = store.pickFolderNative(prompt: tr("选择候选文件夹 \(idx + 1)", "Choose folder \(idx + 1)")).first {
            draft[idx] = DestinationSlot(slot: idx + 1, name: URL(fileURLWithPath: p).lastPathComponent,
                                         path: p, scope: draft[idx]?.scope ?? "both", available: true, writable: true)
        }
    }
}

// MARK: - 3. Archive Roots & Cleanup Sheets

struct ManageArchiveRootsSheet: View {
    @Environment(AppStore.self) private var store
    @State private var draft: [ArchiveRootSlot?] = [nil, nil]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(tr("归档大文件夹", "Archive folders")).font(.system(size: 17, weight: .bold))
                Text(tr("设置两个长期归档总目录（递归查找所有子目录，不随四个快捷槽切换）。", "Choose two archive folders. All subfolders are included, independently of shortcuts.")).font(.system(size: 12)).foregroundStyle(.secondary)
            }

            ForEach(0..<2, id: \.self) { idx in
                HStack(spacing: 11) {
                    Image(systemName: "archivebox.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Color.primary.opacity(0.06)))
                    if let slot = draft[idx] {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(slot.name).font(.system(size: 13, weight: .semibold))
                            Text(slot.path).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        Button(tr("更换", "Change")) { pickRoot(idx) }
                            .buttonStyle(StudioPillButtonStyle(role: .secondary, size: .small))
                        Button { draft[idx] = nil } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(StudioCircleIconButtonStyle(diameter: 26))
                    } else {
                        Text(tr("归档位置 \(idx + 1) 未设置", "Archive \(idx + 1) not set")).foregroundStyle(.secondary)
                        Spacer()
                        Button(tr("选择文件夹…", "Choose folder…")) { pickRoot(idx) }
                            .buttonStyle(StudioPillButtonStyle(role: .secondary, size: .small))
                    }
                }
                .padding(.leading, 10)
                .padding(.trailing, 14)
                .padding(.vertical, 10)
                .background(Capsule().fill(Color.primary.opacity(0.045)))
                .overlay(Capsule().strokeBorder(StudioColors.subtleStroke, lineWidth: 0.6))
            }

            HStack(spacing: 10) {
                Spacer()
                Button(tr("取消", "Cancel")) { store.activeSheet = nil }
                    .buttonStyle(StudioPillButtonStyle(role: .secondary, size: .regular))
                    .keyboardShortcut(.cancelAction)
                Button(tr("保存", "Save")) {
                    Task {
                        await store.saveArchiveRoots(draft)
                        store.activeSheet = nil
                    }
                }
                .buttonStyle(StudioPillButtonStyle(role: .prominent(StudioColors.filed), size: .regular))
            }
        }
        .padding(22)
        .frame(width: 520)
        .onAppear { draft = store.archiveRoots }
    }

    private func pickRoot(_ idx: Int) {
        if let p = store.pickFolderNative(prompt: tr("选择归档大文件夹 \(idx + 1)", "Choose archive \(idx + 1)")).first {
            draft[idx] = ArchiveRootSlot(slot: idx + 1, name: URL(fileURLWithPath: p).lastPathComponent, path: p, available: true)
        }
    }
}

struct CleanupArchivedConfirmSheet: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(tr("逐字节核对并清理已归档副本", "Verify archived copies")).font(.system(size: 17, weight: .bold))
            Text(tr("系统会重新扫描归档大文件夹与候选文件夹，只有来源之外存在独立且逐字节完全一致的副本，才会将卡中对应格式排入待删清单。此步不会立即删文件，稍后仍需在「待删」页确认。", "Rescan archives and destinations. Only queue card files with a separate, byte-identical copy outside the source. Review the queue before deleting anything."))
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
            if let st = store.dupesStats {
                Text(tr("当前快速索引命中：\(st.filed) 组 · 预计可腾出 \(st.human)", "Potential matches: \(st.filed, noun: "group") · Up to \(st.human)"))
                    .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
            }
            if store.dupesTruncated {
                Text(tr("提示：归档目录文件数达到索引上限，未覆盖到的照片不会误删。", "Index limit reached. Unchecked photos will be skipped."))
                    .font(.system(size: 11.5))
                    .foregroundStyle(StudioColors.amber)
            }

            HStack(spacing: 10) {
                Spacer()
                Button(tr("取消", "Cancel")) { store.activeSheet = nil }
                    .buttonStyle(StudioPillButtonStyle(role: .secondary, size: .regular))
                    .keyboardShortcut(.cancelAction)
                Button(tr("开始核对并排入待删", "Verify and queue")) {
                    Task { await store.executeArchivedCleanup() }
                }
                .buttonStyle(StudioPillButtonStyle(role: .prominent(StudioColors.danger), size: .regular))
                .disabled(store.archiveCleanupBusy)
            }
        }
        .padding(22)
        .frame(width: 460)
    }
}

// MARK: - 4. Apple Photos Library & Albums Sheets

struct PhotosLibrarySheet: View {
    @Environment(AppStore.self) private var store
    @State private var search = ""

    private var filteredAlbums: [NativePhotoAlbum] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return store.photoAlbums.filter { query.isEmpty || $0.name.localizedStandardContains(query) }
    }

    var body: some View {
        @Bindable var bindable = store
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(tr("系统照片图库", "Apple Photos")).font(.system(size: 18, weight: .bold))
                Spacer()
                Button(tr("关闭", "Close")) { store.activeSheet = nil }
                    .buttonStyle(StudioPillButtonStyle(role: .secondary, size: .small))
                    .keyboardShortcut(.cancelAction)
            }

            StudioSegmentedPicker(
                title: tr("拍摄时间", "Captured"),
                items: PhotoTimeScope.allCases.map { StudioSegmentItem(id: $0.rawValue, title: $0.title) },
                selection: store.photoTimeScope.rawValue,
                insideGlassPanel: true
            ) { raw in
                guard let scope = PhotoTimeScope(rawValue: raw) else { return }
                store.photoTimeScope = scope
                store.reloadPhotoAlbums()
            }
            .disabled(store.photoImportUnavailable)

            HStack(spacing: 12) {
                StudioCapsuleTextField(placeholder: tr("搜索相册", "Search albums"), text: $search, icon: "magnifyingglass")
                Toggle(tr("仅本机已下载（跳过 iCloud）", "On this Mac only (skip iCloud)"), isOn: $bindable.photoLocalOnly)
                    .toggleStyle(.switch)
                    .font(.system(size: 11.5))
                    .tint(StudioColors.filed)
                    .disabled(store.photoImportUnavailable)
            }

            if let progress = store.photosProgress {
                progressPanel(done: progress.done, total: progress.total, name: progress.name)
            } else if let text = store.photosLoadingText {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(text).font(.system(size: 12.5)).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 170)
            } else {
                albumList
            }
        }
        .monospacedDigit()
        .padding(22)
        .frame(width: 560)
    }

    private func progressPanel(done: Int, total: Int, name: String) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(store.photosCloudActive ? store.photosCloudStatus : name)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(store.photosCloudActive ? StudioColors.filed : .primary)
                    .lineLimit(1)
                Spacer()
                Text("\(done) / \(total)").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            ProgressView(value: Double(done), total: Double(max(1, total)))
                .tint(StudioColors.filed)
            Button(tr("取消读取", "Stop loading")) { store.photos.cancelImport() }
                .buttonStyle(StudioPillButtonStyle(role: .secondary, size: .small))
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.primary.opacity(0.05)))
    }

    private var albumList: some View {
        let smart = filteredAlbums.filter { $0.kind != "album" }
        let personal = filteredAlbums.filter { $0.kind == "album" }
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !smart.isEmpty {
                    sectionTitle(tr("专项与智能分类", "Smart Albums & Media Types"))
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                        ForEach(smart) { album in albumRow(album, compact: true) }
                    }
                }
                if !personal.isEmpty {
                    sectionTitle(tr("我的相册", "My Albums"))
                    LazyVStack(spacing: 6) {
                        ForEach(personal) { album in albumRow(album, compact: false) }
                    }
                }
                if smart.isEmpty && personal.isEmpty {
                    Text(search.isEmpty ? tr("此时间范围内没有相册", "No albums in this range") : tr("没有匹配的相册", "No matching albums"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 170)
                }
            }
            .padding(.vertical, 3)
        }
        .frame(maxHeight: 380)
        .disabled(store.photoImportUnavailable)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func albumRow(_ album: NativePhotoAlbum, compact: Bool) -> some View {
        if let saved = store.savedBatch(for: album), let path = saved.path, !path.isEmpty {
            if compact {
                VStack(alignment: .leading, spacing: 4) {
                    albumLabel(album, saved: saved)
                    resumeActions(album)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(StudioColors.surfaceElevated, in: Capsule())
            } else {
                HStack(spacing: 8) {
                    albumLabel(album, saved: saved)
                    resumeActions(album)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(StudioColors.surfaceElevated, in: Capsule())
            }
        } else {
            Button {
                store.openPhotoAlbum(album, resume: false)
            } label: {
                albumLabel(album, saved: nil)
            }
            .buttonStyle(SubtleRowButtonStyle(padding: EdgeInsets(top: 5, leading: 8, bottom: 5, trailing: 10)))
        }
    }

    private func albumLabel(_ album: NativePhotoAlbum, saved: PhotoBatchConfig?) -> some View {
        HStack(spacing: 7) {
            Image(systemName: album.symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(StudioColors.filed)
                .frame(width: 27, height: 27)
                .background(StudioColors.filed.opacity(0.12), in: Circle())
            Text(album.name).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
            Spacer(minLength: 3)
            if let saved {
                StudioBadge(text: "\(saved.batch_count ?? 0) / \(saved.total ?? album.count)", tint: StudioColors.filed)
                    .accessibilityLabel(tr("上次已载入 \(saved.batch_count ?? 0) 张", "\(saved.batch_count ?? 0) loaded previously"))
            } else {
                Text(tr("\(album.count) 张", "\(album.count, noun: "photo")")).font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .monospacedDigit()
    }

    private func resumeActions(_ album: NativePhotoAlbum) -> some View {
        HStack(spacing: 5) {
            Button(tr("继续", "Resume")) { store.openPhotoAlbum(album, resume: true) }
                .buttonStyle(StudioPillButtonStyle(role: .tinted(StudioColors.filed), size: .mini))
                .accessibilityLabel(tr("继续 \(album.name)", "Resume \(album.name)"))
            Button(tr("重来", "Restart")) { store.openPhotoAlbum(album, resume: false) }
                .buttonStyle(StudioPillButtonStyle(role: .secondary, size: .mini))
                .accessibilityLabel(tr("重新开始 \(album.name)", "Restart \(album.name)"))
        }
    }
}

struct PhotosSyncConfirmSheet: View {
    @Environment(AppStore.self) private var store
    @State private var selectedAlbumIds: Set<String> = []
    @State private var includeFav = true

    private var plan: PhotoPendingSummary { store.photoPending }
    private var hasFavorites: Bool { plan.fav_on.count + plan.fav_off.count > 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(tr("同步到系统照片", "Sync to Photos")).font(.system(size: 18, weight: .bold))
                Text(tr("共 \(plan.groups) 张照片有待同步的相册或收藏变更", "\(plan.groups, noun: "photo") with pending album or favorite changes"))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            if !plan.albums.isEmpty {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(plan.albums) { album in
                            if plan.albums.count > 1 {
                                let selected = selectedAlbumIds.contains(album.id)
                                Button {
                                    if selected { selectedAlbumIds.remove(album.id) }
                                    else { selectedAlbumIds.insert(album.id) }
                                } label: {
                                    syncRow(album, selected: selected)
                                }
                                .buttonStyle(SubtleRowButtonStyle(highlighted: selected))
                                .accessibilityAddTraits(selected ? .isSelected : [])
                            } else {
                                syncRow(album, selected: nil).padding(.horizontal, 12).padding(.vertical, 6)
                            }
                        }
                    }
                }
                .frame(maxHeight: 200)
            }
            if hasFavorites {
                Button {
                    includeFav.toggle()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: includeFav ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(includeFav ? StudioColors.filed : .secondary)
                        Image(systemName: "heart.fill")
                            .foregroundStyle(StudioColors.danger)
                        Text(tr("个人收藏", "Favorites"))
                        Spacer()
                        Text(tr("新增 \(plan.fav_on.count) · 取消 \(plan.fav_off.count)", "\(plan.fav_on.count) added · \(plan.fav_off.count) removed")).foregroundStyle(.secondary)
                    }
                    .font(.system(size: 12.5))
                }
                .buttonStyle(SubtleRowButtonStyle(highlighted: includeFav))
                .accessibilityAddTraits(includeFav ? .isSelected : [])
            }
            HStack(spacing: 8) {
                Spacer()
                Button(tr("取消", "Cancel")) { store.activeSheet = nil }
                    .buttonStyle(StudioPillButtonStyle(role: .secondary, size: .regular))
                    .keyboardShortcut(.cancelAction)
                Button(tr("同步到系统照片", "Sync to Photos")) {
                    Task {
                        _ = await store.executePhotosSync(selectedAlbumIds: Array(selectedAlbumIds), includeFav: includeFav)
                    }
                }
                .buttonStyle(StudioPillButtonStyle(role: .prominent(StudioColors.filed), size: .regular,
                                                 useGlassProminent: false))
                .keyboardShortcut(.defaultAction)
                .disabled(selectedAlbumIds.isEmpty && !(includeFav && hasFavorites))
            }
        }
        .monospacedDigit()
        .padding(22)
        .frame(width: 480)
        .disabled(store.isBusy)
        .interactiveDismissDisabled(store.isBusy)
        .onAppear { selectedAlbumIds = Set(plan.albums.map(\.id)) }
    }

    private func syncRow(_ album: PhotoSyncAlbumPlan, selected: Bool?) -> some View {
        HStack(spacing: 8) {
            if let selected {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? StudioColors.filed : .secondary)
            }
            Label(album.name, systemImage: "rectangle.stack.fill").lineLimit(1)
            Spacer()
            Text(tr("\(album.count) 张", "\(album.count, noun: "photo")")).foregroundStyle(.secondary)
        }
        .font(.system(size: 12.5))
    }
}

struct ManagePhotoAlbumsSheet: View {
    @Environment(AppStore.self) private var store
    @State private var draft: [PhotoAlbumSlot?] = [nil, nil, nil, nil]
    @State private var newAlbumTitle = ""
    @State private var activeSlot = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(tr("管理候选 Apple 相册（快捷键 1–4）", "Photos albums (1–4)")).font(.system(size: 17, weight: .bold))

            let cols = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]
            LazyVGrid(columns: cols, spacing: 8) {
                ForEach(0..<4, id: \.self) { idx in
                    let on = activeSlot == idx
                    HStack(spacing: 8) {
                        StudioKeycap(text: "\(idx + 1)")
                        Text(draft[idx]?.name ?? tr("未设置", "Unset"))
                            .font(.system(size: 12.5, weight: on ? .semibold : .medium))
                            .foregroundStyle(draft[idx] == nil ? .secondary : .primary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if draft[idx] != nil {
                            Button { draft[idx] = nil } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(StudioCircleIconButtonStyle(diameter: 20))
                        }
                    }
                    .padding(.leading, 12)
                    .padding(.trailing, 10)
                    .frame(height: 40)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Capsule().fill(on ? StudioColors.filed.opacity(0.15) : Color.primary.opacity(0.045)))
                    .overlay(Capsule().strokeBorder(on ? StudioColors.filed.opacity(0.55) : StudioColors.subtleStroke, lineWidth: on ? 1.1 : 0.6))
                    .contentShape(Capsule())
                    .onTapGesture {
                        withAnimation(.snappy(duration: 0.18)) { activeSlot = idx }
                    }
                }
            }

            HStack(spacing: 8) {
                StudioCapsuleTextField(placeholder: tr("新建 Apple 相册名称…", "New album name…"), text: $newAlbumTitle)
                Button(tr("新建并填入槽 \(activeSlot + 1)", "Create in slot \(activeSlot + 1)")) {
                    Task {
                        do {
                            let created = try await store.photos.createAlbum(title: newAlbumTitle)
                            newAlbumTitle = ""
                            draft[activeSlot] = PhotoAlbumSlot(id: created.id, name: created.name)
                            store.editablePhotoAlbums.insert(created, at: 0)
                        } catch {
                            store.showToast(error.localizedDescription, kind: .err)
                        }
                    }
                }
                .buttonStyle(StudioPillButtonStyle(role: .secondary, size: .regular))
                .disabled(newAlbumTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            ScrollView {
                VStack(spacing: 6) {
                    ForEach(store.editablePhotoAlbums) { album in
                        Button {
                            draft[activeSlot] = PhotoAlbumSlot(id: album.id, name: album.name)
                        } label: {
                            HStack {
                                Text(album.name).font(.system(size: 12.5, weight: .medium))
                                Spacer()
                                Text(tr("\(album.count) 张", "\(album.count, noun: "photo")")).font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(SubtleRowButtonStyle(padding: EdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 14)))
                    }
                }
                .padding(.vertical, 2)
            }
            .frame(height: 200)

            HStack(spacing: 10) {
                Spacer()
                Button(tr("取消", "Cancel")) { store.activeSheet = nil }
                    .buttonStyle(StudioPillButtonStyle(role: .secondary, size: .regular))
                    .keyboardShortcut(.cancelAction)
                Button(tr("保存", "Save")) {
                    Task {
                        await store.savePhotoAlbumSlots(draft)
                        store.activeSheet = nil
                    }
                }
                .buttonStyle(StudioPillButtonStyle(role: .prominent(StudioColors.filed), size: .regular))
            }
        }
        .padding(22)
        .frame(width: 530)
        .onAppear {
            draft = store.photoAlbumSlots
            Task {
                if let list = try? await store.photos.fetchEditableAlbums() {
                    store.editablePhotoAlbums = list
                }
            }
        }
    }
}

// MARK: - 5. Settings, Shortcuts & Quit Sheets

struct SettingsSheet: View {
    @Environment(AppStore.self) private var store

    private var appearanceOptions: [StudioCapsuleOptionPicker<StudioAppearance>.Option] {
        StudioAppearance.allCases.map { mode in
            .init(value: mode, title: mode.title, symbol: mode.symbol)
        }
    }

    var body: some View {
        @Bindable var bindable = store
        VStack(alignment: .leading, spacing: 18) {
            Text(tr("设置", "Settings")).font(.system(size: 18, weight: .bold))

            VStack(alignment: .leading, spacing: 8) {
                Text(tr("语言", "Language")).font(.system(size: 13, weight: .semibold))
                StudioCapsuleOptionPicker<AppLanguage>(options: [
                    .init(value: .system, title: tr("跟随系统", "System"), symbol: "globe"),
                    .init(value: .chinese, title: "简体中文", symbol: nil),
                    .init(value: .english, title: "English", symbol: nil)
                ], selection: Binding(
                    get: { LanguagePreferences.shared.selection },
                    set: { LanguagePreferences.shared.selection = $0 }
                ))
            }

            VStack(alignment: .leading, spacing: 8) {
                Text(tr("外观模式", "Appearance")).font(.system(size: 13, weight: .semibold))
                StudioCapsuleOptionPicker(options: appearanceOptions, selection: $bindable.appearance)
            }

            Divider()

            VStack(alignment: .leading, spacing: 11) {
                HStack(spacing: 12) {
                    Text(tr("归类或排入待删后自动跳到下一张未决定照片", "Auto-advance to the next undecided photo")).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Toggle("", isOn: Binding(
                        get: { store.autoAdvance },
                        set: { store.updateBoolConfig(key: "auto_advance", value: $0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(StudioColors.filed)
                }
                HStack(spacing: 12) {
                    Text(tr("同组所有主文件去同一目录时，自动携带 .xmp / .aae 附属文件", "Include .xmp and .aae when moving a group to one folder")).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Toggle("", isOn: Binding(
                        get: { store.moveSidecars },
                        set: { store.updateBoolConfig(key: "move_sidecars", value: $0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(StudioColors.filed)
                }
            }
            .font(.system(size: 12.5))

            Divider()

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(tr("本地预览缓存", "Preview cache")).font(.system(size: 13, weight: .semibold))
                    Text(tr("当前占用 \(StudioFormat.bytes(store.cacheBytes))（自动按 2 GB 上限回收）", "\(StudioFormat.bytes(store.cacheBytes)) used (2 GB automatic limit)"))
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(tr("清空缓存", "Clear cache")) {
                    Task { await store.clearPreviewCache() }
                }
                .buttonStyle(StudioPillButtonStyle(role: .secondary, size: .regular))
            }

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(tr("系统相册工作副本缓存", "Photos working copies")).font(.system(size: 13, weight: .semibold))
                    Text(tr("当前占用 \(StudioFormat.bytes(store.photosCacheBytes))", "\(StudioFormat.bytes(store.photosCacheBytes)) used"))
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(tr("清理旧批次", "Clear old batches")) { Task { await store.clearInactivePhotosCache() } }
                    .buttonStyle(StudioPillButtonStyle(role: .secondary, size: .regular))
                    .disabled(store.photosCacheBytes == 0 || store.photoCacheClearUnavailable)
            }

            HStack(spacing: 10) {
                Button(tr("查看快捷键 (?)", "Shortcuts (?)")) { store.activeSheet = .shortcuts }
                    .buttonStyle(StudioPillButtonStyle(role: .secondary, size: .regular))
                Spacer()
                Button(tr("完成", "Done")) { store.activeSheet = nil }
                    .buttonStyle(StudioPillButtonStyle(role: .prominent(StudioColors.filed), size: .regular))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 470)
    }
}

struct ShortcutsSheet: View {
    @Environment(AppStore.self) private var store

    private let rows: [(String, String)] = [
        ("⌘1 – ⌘6", tr("切换 筛查 / 概览 / 待删 / 预检 / 进度 / 日志", "Cull / Grid / Queue / Scan / Progress / Activity")),
        (tr("← / → (加 ⇧)", "← / → (+ ⇧)"), tr("上一张 / 下一张（按住 ⇧ 跳 10 张）", "Previous / next photo (hold ⇧ to skip 10)")),
        ("1 – 4", tr("按候选文件夹（或 Apple 相册）归类", "Assign to a folder or album")),
        ("D / Delete", tr("排入待删 / 移出待删", "Add to or remove from queue")),
        ("B / J / R", tr("切换待删或概览按键范围：两者 / 仅 JPG / 仅 RAW", "Switch format: Both / JPG / RAW")),
        ("K", tr("系统照片图库模式下标记 / 取消保留", "Toggle Keep in Photos")),
        ("F", tr("标记 / 取消个人收藏 ♥", "Toggle Favorite ♥")),
        (tr("按住 Space", "Hold Space"), tr("播放实况照片，松开停止", "Play Live Photo until released")),
        ("U / ⌘Z", tr("撤销上一步归类、待删或移动", "Undo last assignment, queue change or move")),
        ("⌘S", tr("保存文件夹归类，或同步相册与个人收藏", "Save assignments or sync albums and favorites")),
        ("Z", tr("打开 / 关闭 1:1 对焦检查", "Toggle 1:1 focus check")),
        ("I", tr("展开 / 收起右侧原生检查器（EXIF / 归档 / 最近）", "Toggle inspector (EXIF, archives and activity)")),
        ("G", tr("在胶片条中按文件名快速跳转", "Find a file in the filmstrip")),
        ("Tab", tr("切换胶片条筛选：全部 / 未决定 / 已决定", "Filter: All / Undecided / Reviewed")),
        ("[ / ]", tr("切换上一天 / 下一天拍摄范围", "Previous / next capture date")),
        (tr("概览 ↑↓←→ / 0 / ↵", "Grid ↑↓←→ / 0 / ↵"), tr("跨行移动选片 / 改回未定 / 回车进筛查", "Navigate / reset / open in Cull")),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(tr("快捷键速查", "Keyboard shortcuts")).font(.system(size: 18, weight: .bold))
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 7) {
                ForEach(rows, id: \.0) { row in
                    GridRow {
                        StudioKeycap(text: row.0)
                        Text(row.1).font(.system(size: 12.5).monospacedDigit())
                    }
                }
            }
            HStack {
                Spacer()
                Button(tr("关闭", "Close")) { store.activeSheet = nil }
                    .buttonStyle(StudioPillButtonStyle(role: .prominent(StudioColors.filed), size: .regular))
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(width: 480)
    }
}

struct QuitConfirmSheet: View {
    @Environment(AppStore.self) private var store

    private var hasPhotoChanges: Bool { store.isPhotosMode && store.photoPending.groups > 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(tr("退出前确认", "Before you quit")).font(.system(size: 18, weight: .bold))
            VStack(alignment: .leading, spacing: 6) {
                if hasPhotoChanges {
                    Label(tr("还有 \(store.photoPending.groups) 张照片有待同步的相册或收藏变更", "\(store.photoPending.groups, noun: "photo") with unsynced album or favorite changes"),
                          systemImage: "arrow.triangle.2.circlepath")
                        .foregroundStyle(StudioColors.filed)
                } else if store.pending.groups > 0 {
                    Label(tr("还有 \(store.pending.groups) 组归类尚未保存到目标文件夹（\(StudioFormat.bytes(store.pending.bytes))）", "\(store.pending.groups, noun: "group") not yet moved (\(StudioFormat.bytes(store.pending.bytes)))"),
                          systemImage: "tray.and.arrow.down")
                        .foregroundStyle(StudioColors.filed)
                }
                if store.trashSummary.groups > 0 {
                    Label(tr("待删清单里还有 \(store.trashSummary.groups) 组照片（不会在退出时自动删除）", "\(store.trashSummary.groups, noun: "group") queued. Quitting will not delete them."),
                          systemImage: "trash")
                        .foregroundStyle(StudioColors.danger)
                }
                Text(hasPhotoChanges ? tr("暂不同步退出后，可在上次批次继续处理这些标记。", "Resume the last batch to sync these changes later.")
                     : tr("如果选「暂不保存直接退出」，你的归类和待删标记都会安全保留，下次打开继续。", "Your assignments and queue will be kept for next time."))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 13)).monospacedDigit()

            HStack(spacing: 10) {
                Button(tr("取消", "Cancel")) { store.activeSheet = nil }
                    .buttonStyle(StudioPillButtonStyle(role: .secondary, size: .regular))
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(hasPhotoChanges ? tr("暂不同步退出", "Quit without syncing") : tr("暂不保存直接退出", "Quit without saving")) {
                    store.performQuitNow()
                }
                .buttonStyle(StudioPillButtonStyle(role: .secondary, size: .regular))

                if hasPhotoChanges {
                    Button(tr("同步并退出", "Sync and quit")) {
                        Task {
                            if await store.executePhotosSync(selectedAlbumIds: nil, includeFav: true) {
                                store.performQuitNow()
                            }
                        }
                    }
                    .buttonStyle(StudioPillButtonStyle(role: .prominent(StudioColors.filed), size: .regular,
                                                     useGlassProminent: false))
                } else if store.pending.groups > 0 {
                    Button(tr("保存并退出", "Save and quit")) {
                        Task {
                            if await store.executeSave(selectedDests: nil, conflictPolicy: "skip") {
                                store.performQuitNow()
                            }
                        }
                    }
                    .buttonStyle(StudioPillButtonStyle(role: .prominent(StudioColors.filed), size: .regular))
                }
            }
        }
        .padding(22)
        .frame(width: 490)
        .disabled(store.isBusy)
        .interactiveDismissDisabled(store.isBusy)
    }
}

struct InspectionReviewSheet: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        let scope = store.isPhotosMode ? tr("整张系统照片", "Entire Photos asset") : (store.inspectionScope == .both ? tr("全部格式", "All formats") : store.inspectionScope.title)
        VStack(alignment: .leading, spacing: 12) {
            Text(tr("复核待删候选 · \(store.inspectionTargets.count) 组", "Review queue · \(store.inspectionTargets.count, noun: "group")")).font(.headline)
            Text(tr("\(scope) · 已跳过收藏、归类和已有决定的照片。确认只会加入待删清单，可以整批撤销。", "\(scope) · Favorites, assignments and reviewed photos skipped. This only queues photos. Undo the batch at any time before deletion."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let best = store.inspectionBest, let keep = store.itemsById[best] {
                Label(tr("建议保留 · \(keep.stem)", "Suggested pick · \(keep.stem)"), systemImage: "checkmark.circle")
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(store.inspectionTargets) { item in
                        HStack {
                            StudioAsyncPhoto(itemId: item.id, rev: item.prev, size: "thumb", contentMode: .fill)
                                .frame(width: 64, height: 44).clipShape(RoundedRectangle(cornerRadius: 8))
                            VStack(alignment: .leading) {
                                Text(item.stem).lineLimit(1)
                                Text(item.rel.isEmpty ? item.day : item.rel).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                        }
                    }
                }
            }.frame(maxHeight: 320)
            HStack {
                Spacer()
                Button(tr("取消", "Cancel")) { store.activeSheet = nil }
                    .buttonStyle(StudioPillButtonStyle(role: .secondary, size: .regular))
                    .keyboardShortcut(.cancelAction)
                Button(tr("加入待删", "Queue for deletion")) { Task { await store.confirmInspection() } }
                    .buttonStyle(StudioPillButtonStyle(role: .tinted(StudioColors.danger), size: .regular))
            }.disabled(store.isBusy)
        }.padding(22).frame(width: 500)
    }
}
