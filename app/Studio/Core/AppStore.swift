import Cocoa
import CoreLocation
import Observation
import Photos
import SwiftUI

enum ActiveSheet: Identifiable, Equatable {
    case inspectionReview
    case saveConfirm
    case manageDestinations
    case manageArchiveRoots
    case cleanupArchivedConfirm
    case photosLibrary
    case photosSyncConfirm
    case managePhotoAlbums
    case settings
    case shortcuts
    case quitConfirm

    var id: String {
        switch self {
        case .inspectionReview: return "inspectionReview"
        case .saveConfirm: return "saveConfirm"
        case .manageDestinations: return "manageDestinations"
        case .manageArchiveRoots: return "manageArchiveRoots"
        case .cleanupArchivedConfirm: return "cleanupArchivedConfirm"
        case .photosLibrary: return "photosLibrary"
        case .photosSyncConfirm: return "photosSyncConfirm"
        case .managePhotoAlbums: return "managePhotoAlbums"
        case .settings: return "settings"
        case .shortcuts: return "shortcuts"
        case .quitConfirm: return "quitConfirm"
        }
    }
}

@MainActor
@Observable
final class AppStore {
    let api = APIClient()
    let photos = PhotoLibraryBridge.shared

    // MARK: Lifecycle & Boot
    var serverReady = false
    var bootError: String? = nil
    var isScanning = false
    var isBusy = false
    var quitCallback: (() -> Void)? = nil

    // MARK: Appearance & Chrome
    var appearance: StudioAppearance {
        didSet { UserDefaults.standard.set(appearance.rawValue, forKey: "PCAppearance") }
    }
    var viewMode: StudioView = .cull
    var renderedViewMode: StudioView = .cull
    @ObservationIgnored private var viewSwitchToken: Int = 0
    var inspectorPresented = true
    var floatingInspectorPresented = false
    var filmstripVisible = true

    var currentInspectorPresented: Bool {
        viewMode == .cull ? inspectorPresented : floatingInspectorPresented
    }

    func toggleCurrentInspector() {
        if viewMode == .cull {
            inspectorPresented.toggle()
        } else {
            floatingInspectorPresented.toggle()
        }
    }
    var zoomOpen = false
    var jumpFieldTrigger = 0
    var activeSheet: ActiveSheet? = nil
    var toasts: [StudioToast] = []

    // MARK: Source & Items
    var root: String = ""
    var sourceKind: String = "folder"   // folder | photos
    var sourceName: String = ""
    var config = AppConfig()
    var volumes: [VolumeInfo] = []
    var items: [PhotoItem] = []
    var itemsById: [String: PhotoItem] = [:]
    var scanStats = ScanStats()
    var disk = DiskInfo()
    var cacheBytes: Int64 = 0

    // MARK: Project State
    var destinations: [DestinationSlot?] = [nil, nil, nil, nil]
    var archiveRoots: [ArchiveRootSlot?] = [nil, nil]
    var photoAlbumSlots: [PhotoAlbumSlot?] = [nil, nil, nil, nil]
    var photoBatch = PhotoBatchConfig()
    var photoPending = PhotoPendingSummary.empty
    var photosCacheBytes: Int64 = 0
    var photoBatches: [String: PhotoBatchConfig] = [:]
    var photoTimeScope: PhotoTimeScope = .all
    var photoLocalOnly = true
    var photosCloudActive = false
    var photosCloudProgress = 0.0
    var photosBackgroundLoading = false
    var photoBatchWaitingForNext = false
    var photoBatchAnimatingIds: [String: Int] = [:]
    var photoBatchEntranceToken: Int = 0
    var photoBatchTransitionToken: Int = 0
    var photoPreviewWhich = ""

    var photoBatchProgressText: String {
        tr("已载入 \(photoBatch.batch_count ?? liveItems.count) / \(photoBatch.total ?? liveItems.count) 张", "Loaded \(photoBatch.batch_count ?? liveItems.count) of \(photoBatch.total ?? liveItems.count, noun: "photo")")
    }

    var photosCloudStatus: String {
        tr("☁️ 正在从 iCloud 下载… \(Int(photosCloudProgress * 100))%", "Downloading from iCloud… \(Int(photosCloudProgress * 100))%")
    }
    var pending = PendingSummary.empty
    var trashSummary = TrashSummary.empty
    var actionSummary = ActionSummary.empty
    var archiveStats = ArchiveProjectStats()
    var trashScope: TrashScope = .both
    var autoAdvance = true
    var moveSidecars = true

    // MARK: Cull & Filter State
    var filmFilter: FilmFilter = .all
    var dayRange: (String, String) = ("", "")
    var rangeAnchor: String = ""
    var mapAreaIds: Set<String>? = nil
    var mapAreaPolygon: [CLLocationCoordinate2D] = []
    var checkIds: Set<String>? = nil
    var currentIndex: Int = 0
    var currentExif: ExifResponse? = nil
    var recentDecisions: [RecentDecision] = []

    // MARK: Map Workspace State
    var inspectionTargets: [PhotoItem] = []
    var inspectionBest: String?
    var inspectionRoot = ""
    var inspectionScope = TrashScope.both
    var mapStyle: StudioMapStyle = .standard {
        didSet { UserDefaults.standard.set(mapStyle.rawValue, forKey: "PCMapStyle") }
    }
    var mapWorkspaceHeight: CGFloat = 420 {
        didSet { UserDefaults.standard.set(Double(mapWorkspaceHeight), forKey: "PCMapWorkspaceHeight") }
    }
    var mapSidebarWidth: CGFloat = 248 {
        didSet { UserDefaults.standard.set(Double(mapSidebarWidth), forKey: "PCMapSidebarWidth") }
    }
    var mapSidebarCollapsed: Bool = false {
        didSet { UserDefaults.standard.set(mapSidebarCollapsed, forKey: "PCMapSidebarCollapsed") }
    }
    var mapWorkspaceExpanded: Bool = false
    var mapDrawingActive: Bool = false
    var mapDrawCommand: MapDrawCommand? = nil
    var mapDrawCommandToken: Int = 0
    var mapFocusPlaceId: Int? = nil

    // MARK: Overview State
    var ovFilter: OverviewFilter = .all
    var ovBucket: FateBucket = .all
    var ovGroup: OverviewGroupMode = .day
    var tileWidth: Double = 160
    var selectedIds: Set<String> = []
    var ovCursorId: String = ""
    var ovAnchorId: String = ""
    var ovKeyScope: FormatKeyScope = .auto

    // MARK: Secondary View Payloads
    var dupesReady = false
    var dupesHits: [String: DupeItemHit] = [:]
    var dupesStats: DupeStats? = nil
    var dupesTruncated = false
    var dupesLoading = false
    var archiveCleanupBusy = false

    var trashRows: [TrashRow] = []
    var trashRevision = ""
    private var trashLoadID = UUID()
    var inspectList: InspectListResponse? = nil
    var inspectStatus = InspectStatusResponse(ok: true, running: false, done: 0, total: 0, error: "", counts: nil, groups: 0, uninspected: 0, failed: 0, engine: "", finished_at: nil, flagged: 0, sure: 0)
    var places: [PlaceCluster] = []
    var placesWithGPS = 0
    var placesTotal = 0

    var historyData: HistoryResponse? = nil
    var logEvents: [LogEvent] = []
    var logTotal = 0

    // MARK: Save Conflicts Staging
    var saveConflicts: SaveConflictsSummary? = nil
    var savePendingSnapshot: PendingSummary = .empty

    // MARK: Photos Library Modal State
    var photoAlbums: [NativePhotoAlbum] = []
    var editablePhotoAlbums: [NativePhotoAlbum] = []
    var photosLoadingText: String? = nil
    var photosProgress: (done: Int, total: Int, name: String)? = nil
    var currentIsLivePhoto = false
    var activeLivePhoto: PHLivePhoto? = nil
    var isLoadingLivePhoto = false
    private var livePhotoCache: [String: PHLivePhoto] = [:]
    private var livePhotoCacheOrder: [String] = []
    private var livePhotoTasks: [String: Task<Void, Never>] = [:]
    private var photoDisplayId: String?
    private var livePhotoPlaybackId: String?

    // MARK: Internal Undo / Debounce / Polling
    private var lastMarkerUndoId: String = ""
    private var lastKeyName: String = ""
    private var lastKeyAt: CFAbsoluteTime = 0
    private var queuedAction: (() -> Void)? = nil
    private var queuedAt: CFAbsoluteTime = 0
    private var exifTask: Task<Void, Never>? = nil
    private var inspectPollTask: Task<Void, Never>? = nil
    private var photosForegroundLoading = false
    private var photosRescanning = false
    private var photosProgressToken = UUID()
    private var photoAlbumFetchToken = UUID()
    private var activeBatchLoadToken = UUID()
    private var photoCacheClearing = false
    @ObservationIgnored private var pendingAdvanceToNewBatch = false
    @ObservationIgnored private var pendingBatchAdvanceAnchorId: String? = nil
    @ObservationIgnored private var batchEntranceClearTask: Task<Void, Never>? = nil
    @ObservationIgnored private var browseDirection: Int = 1
    @ObservationIgnored private var viewPrefetchTask: Task<Void, Never>? = nil
    @ObservationIgnored private var thumbPrefetchTask: Task<Void, Never>? = nil
    @ObservationIgnored private var batchThumbWarmTask: Task<Void, Never>? = nil

    var canLoadMorePhotos: Bool {
        guard isPhotosMode else { return false }
        if photosBackgroundLoading { return true }
        return photoBatch.has_more == true && photoBatch.album_id != nil && photoBatch.path == root
    }

    private func clearPendingBatchAdvance() {
        pendingAdvanceToNewBatch = false
        pendingBatchAdvanceAnchorId = nil
        photoBatchWaitingForNext = false
    }

    private func triggerPhotoBatchEntrance(appendedIds: [String]) {
        guard !appendedIds.isEmpty else { return }
        var map: [String: Int] = [:]
        let cap = min(appendedIds.count, 18)
        map.reserveCapacity(cap)
        for i in 0..<cap {
            map[appendedIds[i]] = i
        }
        photoBatchAnimatingIds = map
        photoBatchEntranceToken &+= 1
        batchEntranceClearTask?.cancel()
        batchEntranceClearTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1150))
            guard !Task.isCancelled, let self else { return }
            self.photoBatchAnimatingIds = [:]
        }
    }

    var photoCacheClearUnavailable: Bool {
        photoCacheClearing || photosBackgroundLoading || photosForegroundLoading || isScanning || isBusy
    }

    init() {
        let saved = UserDefaults.standard.string(forKey: "PCAppearance") ?? "system"
        self.appearance = StudioAppearance(rawValue: saved) ?? .system
        if let rawStyle = UserDefaults.standard.string(forKey: "PCMapStyle"),
           let parsedStyle = StudioMapStyle(rawValue: rawStyle) {
            self.mapStyle = parsedStyle
        }
        let savedH = UserDefaults.standard.double(forKey: "PCMapWorkspaceHeight")
        if savedH >= 240 && savedH <= 900 {
            self.mapWorkspaceHeight = CGFloat(savedH)
        }
        let savedW = UserDefaults.standard.double(forKey: "PCMapSidebarWidth")
        if savedW >= 180 && savedW <= 420 {
            self.mapSidebarWidth = CGFloat(savedW)
        }
        self.mapSidebarCollapsed = UserDefaults.standard.bool(forKey: "PCMapSidebarCollapsed")
    }

    var preferredColorScheme: ColorScheme? {
        switch appearance {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    var hasSource: Bool { !root.isEmpty }
    var isPhotosMode: Bool { sourceKind == "photos" }

    var sourceDisplayName: String {
        if !hasSource { return tr("选择位置", "Choose Source") }
        if isPhotosMode { return sourceName.isEmpty ? tr("系统照片图库", "Apple Photos") : sourceName }
        let url = URL(fileURLWithPath: root)
        return url.lastPathComponent.isEmpty ? root : url.lastPathComponent
    }

    var sourceSubtitle: String {
        if !hasSource { return "" }
        if isPhotosMode {
            let total = photoBatch.total ?? items.count
            return tr("系统相册 · \(items.count) / \(total) 张", "Photos · \(items.count) / \(total)")
        }
        return StudioFormat.shortPath(root, keep: 2)
    }

    var liveItems: [PhotoItem] {
        items.filter { !$0.isGone }
    }

    var activeScopeChip: (label: String, count: String)? {
        if let checkIds {
            return (tr("预检结果", "Scan Results"), tr("\(checkIds.count) 组", "\(checkIds.count, noun: "group")"))
        }
        if let mapAreaIds {
            return (tr("地图区域", "Map Selection"), tr("\(mapAreaIds.count) 组", "\(mapAreaIds.count, noun: "group")"))
        }
        if !dayRange.0.isEmpty {
            let label = dayRange.0 == dayRange.1 || dayRange.1.isEmpty
                ? StudioFormat.shortDay(dayRange.0)
                : "\(StudioFormat.shortDay(dayRange.0)) – \(StudioFormat.shortDay(dayRange.1))"
            return (label, tr("\(scopedItems.count) 组", "\(scopedItems.count, noun: "group")"))
        }
        return nil
    }

    var scopedItems: [PhotoItem] {
        liveItems.filter { inActiveScope($0) }
    }

    func inActiveScope(_ item: PhotoItem) -> Bool {
        if let checkIds, !checkIds.contains(item.id) { return false }
        if let mapAreaIds, !mapAreaIds.contains(item.id) { return false }
        if !dayRange.0.isEmpty {
            let lo = min(dayRange.0, dayRange.1.isEmpty ? dayRange.0 : dayRange.1)
            let hi = max(dayRange.0, dayRange.1.isEmpty ? dayRange.0 : dayRange.1)
            let day = item.day.isEmpty ? "未知日期" : item.day
            if day < lo || day > hi { return false }
        }
        return true
    }

    var cullItems: [PhotoItem] {
        let base = scopedItems
        switch filmFilter {
        case .all: return base
        case .todo: return base.filter { !$0.isDecided }
        case .decided: return base.filter { $0.isDecided }
        }
    }

    var currentItem: PhotoItem? {
        let list = cullItems
        guard !list.isEmpty else { return nil }
        let idx = max(0, min(currentIndex, list.count - 1))
        return list[idx]
    }

    var overviewItems: [PhotoItem] {
        let base = scopedItems
        let filtered: [PhotoItem]
        switch ovFilter {
        case .all:
            filtered = base
        case .todo:
            filtered = base.filter { !$0.isDecided }
        case .filed:
            filtered = base.filter { item in
                if isPhotosMode { return item.isDecided && item.trash.isEmpty }
                return !(item.assign?.moves ?? []).isEmpty || !item.log.isEmpty
            }
        case .trash:
            filtered = base.filter { !$0.trash.isEmpty }
        }
        if ovFilter == .filed && !isPhotosMode && ovBucket != .all {
            return filtered.filter { $0.fateBucket == ovBucket }
        }
        return filtered
    }

    var pendingCountInScope: Int {
        scopedItems.filter { !$0.isDecided }.count
    }

    var decidedCountInScope: Int {
        scopedItems.count - pendingCountInScope
    }

    var canUndo: Bool {
        actionSummary.can_undo || !lastMarkerUndoId.isEmpty
    }

    var diskOverview: DiskOverviewSnapshot? {
        guard hasSource else { return nil }
        var extCounts: [String: Int] = [:]
        var photoCount = 0
        var videoCount = 0
        let live = liveItems
        for item in live {
            let exts = item.photo_exts ?? []
            if !exts.isEmpty {
                for raw in exts {
                    let clean = raw.trimmingCharacters(in: CharacterSet(charactersIn: ".")).uppercased()
                    let key = clean == "JPEG" ? "JPG" : (clean.isEmpty ? "PHOTO" : clean)
                    extCounts[key, default: 0] += 1
                    photoCount += 1
                }
            } else {
                if item.jpg > 0 {
                    let k = item.jpg_ext.trimmingCharacters(in: CharacterSet(charactersIn: ".")).uppercased()
                    extCounts[k.isEmpty ? "JPG" : k, default: 0] += item.jpg
                    photoCount += item.jpg
                }
                if item.raw > 0 {
                    let k = item.raw_ext.trimmingCharacters(in: CharacterSet(charactersIn: ".")).uppercased()
                    extCounts[k.isEmpty ? "RAW" : k, default: 0] += item.raw
                    photoCount += item.raw
                }
            }
            videoCount += item.video
        }
        let rows: [FormatCountRow] = extCounts.map { key, value in
            FormatCountRow(name: key, count: value)
        }
        let sorted = rows.sorted { a, b in
            a.count == b.count ? a.name < b.name : a.count > b.count
        }
        return DiskOverviewSnapshot(
            title: isPhotosMode ? tr("\(sourceDisplayName)（当前批次）", "\(sourceDisplayName) (current batch)") : sourceDisplayName,
            photos: photoCount,
            groups: live.count,
            videos: videoCount,
            totalCapacity: StudioFormat.bytes(disk.totalBytes),
            freeText: StudioFormat.bytes(disk.freeBytes),
            freeRatio: disk.freeRatio,
            isTight: disk.isTight,
            formats: sorted
        )
    }

    // MARK: - Boot & State Sync

    func connect(urlString: String) async {
        guard await api.configure(from: urlString) else {
            bootError = tr("无法解析本地服务地址", "Invalid local service address")
            return
        }
        do {
            let st: StateResponse = try await api.get("/api/state")
            applyState(st)
            serverReady = true
            bootError = nil
        } catch {
            bootError = error.localizedDescription
        }
    }

    func refreshState() async {
        guard serverReady else { return }
        if let st: StateResponse = try? await api.get("/api/state") {
            if isPhotosMode || photosForegroundLoading || isScanning {
                volumes = st.volumes
                cacheBytes = st.cache_bytes
                if let bytes = st.photos_cache_bytes { photosCacheBytes = bytes }
            } else {
                applyState(st)
            }
        }
    }

    private func applyState(_ st: StateResponse) {
        config = st.config
        volumes = st.volumes
        cacheBytes = st.cache_bytes
        destinations = st.destinations
        archiveRoots = st.archive_roots
        pending = st.pending
        trashSummary = st.trash
        actionSummary = st.summary
        archiveStats = st.archive
        disk = st.disk
        photoAlbumSlots = st.config.photo_album_slots ?? [nil, nil, nil, nil]
        photoBatch = st.config.photo_batch ?? PhotoBatchConfig()
        photoBatches = st.config.photo_batches ?? [:]
        if let albumId = photoBatch.album_id, let path = photoBatch.path, !path.isEmpty {
            let key = batchKey(albumId: albumId, timeScope: timeScope(for: photoBatch))
            if photoBatches[key] == nil { photoBatches[key] = photoBatch }
        }
        photoPending = st.photo_pending ?? .empty
        photosCacheBytes = st.photos_cache_bytes ?? 0
        photoTimeScope = timeScope(for: photoBatch)
        photoLocalOnly = photoBatch.local_only ?? true
        autoAdvance = st.config.auto_advance ?? true
        moveSidecars = st.config.move_sidecars ?? true
        if let sc = st.config.scope, let parsed = TrashScope(rawValue: sc) {
            trashScope = parsed
        }
        // 每次启动停留在来源选择页，不自动扫描上一次来源
    }

    func absorbItems(_ newItems: [PhotoItem]) {
        items = newItems
        var map: [String: PhotoItem] = [:]
        map.reserveCapacity(newItems.count)
        for it in newItems { map[it.id] = it }
        itemsById = map
        clampCurrentIndex()
    }

    func absorbItem(_ updated: PhotoItem) {
        itemsById[updated.id] = updated
        if let idx = items.firstIndex(where: { $0.id == updated.id }) {
            items[idx] = updated
        }
        clampCurrentIndex()
    }

    private func clampCurrentIndex() {
        let count = cullItems.count
        if count == 0 { currentIndex = 0 }
        else if currentIndex >= count { currentIndex = count - 1 }
        else if currentIndex < 0 { currentIndex = 0 }
    }

    // MARK: - Toasts

    func showToast(_ text: String, kind: StudioToast.Kind = .ok, undo: Bool = false) {
        let item = StudioToast(text: text, kind: kind, showUndo: undo)
        withAnimation(.snappy(duration: 0.28, extraBounce: 0.12)) {
            toasts.append(item)
            if toasts.count > 3 { toasts.removeFirst(toasts.count - 3) }
        }
        let life: Double = kind == .err ? 4.2 : 2.4
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(life))
            await MainActor.run {
                withAnimation(.easeOut(duration: 0.24)) {
                    self?.toasts.removeAll { $0.id == item.id }
                }
            }
        }
    }

    // MARK: - Source Scanning & Native Folder Picker

    func pickFolderNative(prompt: String = tr("选择要筛查的照片文件夹", "Choose a folder to review"), multiple: Bool = false) -> [String] {
        let panel = NSOpenPanel()
        panel.message = prompt
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = multiple
        panel.canCreateDirectories = true
        let response = panel.runModal()
        guard response == .OK else { return [] }
        return panel.urls.map(\.path)
    }

    func scanPickedFolder() {
        let picked = pickFolderNative(prompt: tr("选择要筛查的存储卡或照片文件夹", "Choose a card or folder to review"))
        if let dir = picked.first {
            Task { await scan(dir: dir) }
        }
    }

    @discardableResult
    func scan(dir: String, sourceKind: String = "folder", sourceName: String = "",
              allowPhotoRebuild: Bool = false, resumePhotoCursor: Bool = false) async -> Bool {
        guard !isBusy, !isScanning, !photoCacheClearing, !photosRescanning,
              sourceKind == "photos" || !photosForegroundLoading else { return false }
        savePhotoCursor()
        isScanning = true
        defer { isScanning = false; flushQueuedAction() }
        do {
            let res: ScanResponse = try await api.post("/api/scan", body: [
                "dir": dir,
                "recursive": true,
                "source_kind": sourceKind,
                "source_name": sourceName,
                "native_preview": true,
            ])
            root = res.root ?? dir
            self.sourceKind = res.source_kind ?? sourceKind
            self.sourceName = res.source_name ?? sourceName
            photoDisplayId = nil
            photoPreviewWhich = ""
            clearPendingBatchAdvance()
            batchEntranceClearTask?.cancel()
            batchEntranceClearTask = nil
            photoBatchAnimatingIds = [:]
            cancelLivePhotoPrefetch()
            photoPending = res.photo_pending ?? .empty
            if let bytes = res.photos_cache_bytes { photosCacheBytes = bytes }
            scanStats = res.stats ?? ScanStats()
            disk = res.disk ?? DiskInfo()
            pending = res.pending ?? .empty
            trashRevision = ""
            trashRows = []
            trashSummary = res.trash ?? .empty
            actionSummary = res.summary ?? .empty
            destinations = res.destinations ?? [nil, nil, nil, nil]
            archiveRoots = res.archive_roots ?? [nil, nil]
            archiveStats = res.archive ?? ArchiveProjectStats()
            dayRange = ("", "")
            mapAreaIds = nil
            mapAreaPolygon = []
            mapFocusPlaceId = nil
            mapDrawingActive = false
            checkIds = nil
            inspectList = nil
            inspectStatus = InspectStatusResponse(ok: true, running: false, done: 0, total: 0, error: "", counts: nil, groups: 0, uninspected: 0, failed: 0, engine: "", finished_at: nil, flagged: 0, sure: 0)
            selectedIds = []
            recentDecisions = []
            lastMarkerUndoId = ""
            cancelAllPrefetches()
            browseDirection = 1
            queuedAction = nil
            filmFilter = .all
            ovFilter = .all
            ovBucket = .all
            currentIndex = 0
            absorbItems(res.items ?? [])
            if resumePhotoCursor, let cursor = UserDefaults.standard.string(forKey: photoCursorKey),
               let index = cullItems.firstIndex(where: { $0.id == cursor }) {
                currentIndex = index
            }
            viewSwitchToken &+= 1
            floatingInspectorPresented = false
            viewMode = .cull
            renderedViewMode = .cull
            loadCurrentExifAndLive()
            prefetchAroundCurrent()
            if !isPhotosMode {
                Task { await loadArchived(force: false) }
            } else {
                dupesReady = false
                dupesHits = [:]
                dupesStats = nil
            }
            if isPhotosMode {
                Task { await refreshPhotosCacheBytes() }
            }
            Task { await loadInspectList() }
            showToast(tr("已载入 \(liveItems.count) 组照片", "Loaded \(liveItems.count, noun: "group")"))
            return true
        } catch let err as APIError where err.missing && sourceKind == "photos" && allowPhotoRebuild {
            isScanning = false
            return await attemptPhotoBatchRebuild()
        } catch {
            showToast(error.localizedDescription, kind: .err)
            return false
        }
    }

    // MARK: - Apple Photos Library Workflow

    func openPhotosLibrarySheet() {
        activeSheet = .photosLibrary
        reloadPhotoAlbums()
    }

    func reloadPhotoAlbums() {
        let scope = photoTimeScope
        let token = UUID()
        photoAlbumFetchToken = token
        photosLoadingText = tr("正在读取系统相册…", "Reading albums…")
        Task {
            do {
                let list = try await photos.fetchAlbums(timeScope: scope)
                guard photoAlbumFetchToken == token else { return }
                photoAlbums = list
                photosLoadingText = nil
            } catch {
                guard photoAlbumFetchToken == token else { return }
                photosLoadingText = nil
                showToast(error.localizedDescription, kind: .err)
            }
        }
    }

    func batchKey(albumId: String, timeScope: PhotoTimeScope) -> String {
        "\(albumId)|\(timeScope.rawValue)"
    }

    private func timeScope(for batch: PhotoBatchConfig) -> PhotoTimeScope {
        PhotoTimeScope(rawValue: batch.time_scope ?? "") ?? .all
    }

    func savedBatch(for album: NativePhotoAlbum) -> PhotoBatchConfig? {
        let key = batchKey(albumId: album.id, timeScope: photoTimeScope)
        if let saved = photoBatches[key] { return saved }
        if photoBatch.album_id == album.id, timeScope(for: photoBatch) == photoTimeScope {
            return photoBatch
        }
        return nil
    }

    var photoImportUnavailable: Bool {
        photosForegroundLoading || photosBackgroundLoading || isBusy || isScanning || photoCacheClearing
    }

    private var photoCursorKey: String { "PCPhotoBatchCursor." + photos.stablePhotoID(root) }

    private func savePhotoCursor() {
        if isPhotosMode, !root.isEmpty, let id = currentItem?.id {
            UserDefaults.standard.set(id, forKey: photoCursorKey)
        }
    }

    func openPhotoAlbum(_ album: NativePhotoAlbum, resume: Bool) {
        guard !photoImportUnavailable else { return }
        photosForegroundLoading = true
        let previous = photoBatch
        let saved = savedBatch(for: album)
        let scope = photoTimeScope
        let localOnly = photoLocalOnly
        Task {
            defer { photosForegroundLoading = false }
            if resume, let saved, let path = saved.path, !path.isEmpty {
                photoBatch = saved
                if await openPhotoBatch(path: path, albumName: album.name, allowRebuild: true) {
                    activeSheet = nil
                    photoBatch.batch_count = liveItems.count
                    await savePhotoBatchConfig(photoBatch)
                    photosForegroundLoading = false
                    Task {
                        await refreshPhotoBatchHeadIfNeeded()
                        checkPhotoBatchAutoRefill()
                    }
                } else {
                    photoBatch = previous
                }
                return
            }
            let token = beginPhotoProgress(name: tr("准备读取「\(album.name)」…", "Opening “\(album.name)”…"), limit: 18)
            do {
                let res = try await photos.importAlbum(
                    identifier: album.id, name: album.name, limit: 18, timeScope: scope, localOnly: localOnly,
                    onCloudProgress: photoCloudReporter(token), onProgress: photoProgressReporter(token)
                )
                finishPhotoProgress()
                guard res.assets > 0 || res.hasMore else {
                    showToast(res.skippedCloud > 0 ? tr("这些照片尚未下载到本机", "These photos are not on this Mac yet") : tr("此范围内没有可读取的照片", "No readable photos in this range"), kind: .info)
                    return
                }
                let batch = PhotoBatchConfig(
                    album_id: album.id, album_name: album.name, path: res.path,
                    last_asset_id: res.lastAssetID, head_asset_id: res.firstAssetID,
                    batch_start: res.batchStart, batch_count: res.assets, batch_size: 100,
                    next_offset: res.nextOffset, total: res.totalAssets, has_more: res.hasMore,
                    refill_at: 50, time_scope: scope.rawValue, local_only: localOnly, skipped_cloud: res.skippedCloud
                )
                activeSheet = nil
                photoBatch = batch
                guard await scan(dir: res.path, sourceKind: "photos", sourceName: album.name) else {
                    photoBatch = previous
                    return
                }
                await savePhotoBatchConfig(batch)
                photosForegroundLoading = false
                if res.hasMore { Task { await loadMorePhotoBatch(limit: 82) } }
                if res.failed > 0 { showToast(tr("有 \(res.failed) 个照片资源读取失败", "Could not read \(res.failed, noun: "asset")"), kind: .err) }
            } catch PhotoBridgeError.cancelled {
                finishPhotoProgress()
                showToast(tr("已停止读取系统照片", "Stopped loading photos"), kind: .info)
            } catch {
                finishPhotoProgress()
                showToast(error.localizedDescription, kind: .err)
            }
        }
    }

    private func openPhotoBatch(path: String, albumName: String, allowRebuild: Bool) async -> Bool {
        await scan(dir: path, sourceKind: "photos", sourceName: albumName,
                   allowPhotoRebuild: allowRebuild, resumePhotoCursor: true)
    }

    private func attemptPhotoBatchRebuild() async -> Bool {
        guard let albumId = photoBatch.album_id, let albumName = photoBatch.album_name,
              let path = photoBatch.path, !path.isEmpty else {
            showToast(tr("缓存副本已清理，请重新选择相册", "Cached copies cleared. Choose the album again."), kind: .err)
            return false
        }
        let token = beginPhotoProgress(name: tr("正在自动恢复上次相册副本…", "Restoring the last batch…"), limit: photoBatch.batch_count ?? 100)
        defer { finishPhotoProgress() }
        do {
            let res = try await photos.rebuildAlbum(
                identifier: albumId, name: albumName, rootPath: path,
                headIdentifier: photoBatch.head_asset_id ?? "", lastIdentifier: photoBatch.last_asset_id ?? "",
                batchStart: photoBatch.batch_start ?? 0, batchCount: photoBatch.batch_count ?? 100,
                timeScope: timeScope(for: photoBatch), localOnly: photoBatch.local_only ?? true,
                onCloudProgress: photoCloudReporter(token), onProgress: photoProgressReporter(token)
            )
            guard res.assets > 0 else {
                showToast(tr("上次批次没有可恢复的本机照片", "No local photos to restore in the last batch"), kind: .info)
                return false
            }
            photoBatch.head_asset_id = res.firstAssetID
            photoBatch.last_asset_id = res.lastAssetID
            photoBatch.total = res.totalAssets
            photoBatch.batch_count = res.assets
            photoBatch.next_offset = res.nextOffset
            photoBatch.has_more = res.nextOffset < res.totalAssets
            photoBatch.skipped_cloud = res.skippedCloud
            return await openPhotoBatch(path: res.path, albumName: albumName, allowRebuild: false)
        } catch PhotoBridgeError.cancelled {
            showToast(tr("已取消恢复，可再次选择该相册继续", "Restore canceled. Choose the album again to resume."), kind: .info)
        } catch {
            showToast(tr("恢复失败，请重新选择相册：\(error.localizedDescription)", "Restore failed. Choose the album again: \(error.localizedDescription)"), kind: .err)
        }
        return false
    }

    private func beginPhotoProgress(name: String, limit: Int) -> UUID {
        let token = UUID()
        photosProgressToken = token
        photosProgress = (0, limit, name)
        photosCloudActive = false
        photosCloudProgress = 0
        return token
    }

    private func finishPhotoProgress() {
        photosProgressToken = UUID()
        photosProgress = nil
        photosCloudActive = false
        photosCloudProgress = 0
    }

    private func photoProgressReporter(_ token: UUID) -> @Sendable (Int, Int, String) -> Void {
        { [weak self] done, total, name in
            Task { @MainActor in
                guard let self, self.photosProgressToken == token,
                      done >= (self.photosProgress?.done ?? 0) else { return }
                self.photosProgress = (done, total, name)
            }
        }
    }

    private func photoCloudReporter(_ token: UUID) -> @Sendable (Double?) -> Void {
        { [weak self] progress in
            Task { @MainActor in
                guard let self, self.photosProgressToken == token else { return }
                self.photosCloudActive = progress != nil
                self.photosCloudProgress = progress ?? 0
            }
        }
    }

    func loadMorePhotoBatch(limit: Int = 50) async {
        guard photoBatch.has_more == true else { return }
        await extendPhotoBatch(limit: limit, refreshHead: false)
    }

    private func refreshPhotoBatchHeadIfNeeded() async {
        await extendPhotoBatch(limit: 100, refreshHead: true)
    }

    private func extendPhotoBatch(limit: Int, refreshHead: Bool) async {
        guard isPhotosMode, !photoImportUnavailable,
              let albumId = photoBatch.album_id, let albumName = photoBatch.album_name,
              let path = photoBatch.path, path == root else {
            if !photosBackgroundLoading && photoBatchWaitingForNext {
                clearPendingBatchAdvance()
            }
            return
        }
        let loadToken = UUID()
        activeBatchLoadToken = loadToken
        photosBackgroundLoading = true
        let batch = photoBatch
        let token = beginPhotoProgress(name: tr("正在载入系统照片…", "Loading photos…"), limit: limit)
        var shouldChainTailLoad = false
        var appendedNewItems = false
        let releaseLoading = { [weak self] in
            guard let self, self.activeBatchLoadToken == loadToken else { return }
            self.photosBackgroundLoading = false
            self.finishPhotoProgress()
        }
        defer {
            releaseLoading()
            if shouldChainTailLoad || (refreshHead && pendingAdvanceToNewBatch && photoBatch.has_more == true) {
                Task { await loadMorePhotoBatch() }
            } else if !appendedNewItems && photoBatchWaitingForNext {
                clearPendingBatchAdvance()
            }
        }
        do {
            let scope = timeScope(for: batch)
            let progress = photoProgressReporter(token)
            let cloudProgress = photoCloudReporter(token)
            let res: PhotoBatchResult
            if refreshHead {
                res = try await photos.refreshAlbumHead(
                    identifier: albumId, name: albumName, rootPath: path,
                    anchorIdentifier: batch.refresh_anchor_id ?? batch.head_asset_id ?? "",
                    afterIdentifier: batch.refresh_after_id ?? "",
                    timeScope: scope, localOnly: batch.local_only ?? true,
                    onCloudProgress: cloudProgress, onProgress: progress
                )
            } else {
                res = try await photos.importAlbum(
                    identifier: albumId, name: albumName, offset: batch.next_offset ?? 0, limit: limit,
                    afterIdentifier: batch.last_asset_id ?? "", rootPath: path,
                    timeScope: scope, localOnly: batch.local_only ?? true,
                    onCloudProgress: cloudProgress, onProgress: progress
                )
            }
            guard root == path, isPhotosMode else { return }
            var updated = batch
            updated.batch_count = (batch.batch_count ?? 0) + res.assets
            updated.total = res.totalAssets
            updated.skipped_cloud = (batch.skipped_cloud ?? 0) + res.skippedCloud
            if refreshHead {
                if !res.firstAssetID.isEmpty { updated.head_asset_id = res.firstAssetID }
                updated.refresh_anchor_id = res.hasMoreNew ? res.refreshAnchorID : nil
                updated.refresh_after_id = res.hasMoreNew ? res.refreshAfterID : nil
                updated.refresh_pending = res.hasMoreNew
            } else {
                updated.last_asset_id = res.lastAssetID
                updated.next_offset = res.nextOffset
                updated.has_more = res.hasMore
            }
            // Rescan even when a retried export only finds work already written to disk.
            guard let appendedCount = await rescanPhotosSilently(animateAppend: !refreshHead),
                  root == path, isPhotosMode else { return }
            appendedNewItems = appendedCount > 0
            updated.batch_count = liveItems.count
            photoBatch = updated
            if refreshHead && pendingAdvanceToNewBatch && updated.has_more == true {
                shouldChainTailLoad = true
            }
            // Release loading indicator immediately as new thumbnails pop in, before housekeeping IPC completes.
            if !shouldChainTailLoad {
                releaseLoading()
            }
            await savePhotoBatchConfig(updated)
            await refreshPhotosCacheBytes()
            if !refreshHead && res.failed > 0 {
                showToast(tr("有 \(res.failed) 个照片资源读取失败", "Could not read \(res.failed, noun: "asset")"), kind: .err)
            } else if !refreshHead && appendedCount == 0 && res.skippedCloud > 0 {
                showToast(tr("后续 \(res.skippedCloud) 张照片尚未下载到本机", "The next \(res.skippedCloud, noun: "photo") are not on this Mac yet"), kind: .info)
            }
        } catch PhotoBridgeError.cancelled {
            return
        } catch {
            if !refreshHead { showToast(error.localizedDescription, kind: .err) }
        }
    }

    @discardableResult
    func rescanPhotosSilently(animateAppend: Bool = true) async -> Int? {
        guard isPhotosMode, !photosRescanning else { return nil }
        let path = root
        while isBusy || isScanning {
            try? await Task.sleep(for: .milliseconds(30))
            guard !Task.isCancelled, root == path, isPhotosMode else { return nil }
        }
        photosRescanning = true
        defer { photosRescanning = false; flushQueuedAction() }

        let anchorId = currentItem?.id
        let knownLiveIds = Set(liveItems.map(\.id))
        do {
            let res: PhotoRescanResponse = try await api.post("/api/photos/rescan")
            guard root == path, isPhotosMode else { return nil }
            let latestAnchor = currentItem?.id ?? anchorId
            let appendedIds = res.items.filter { !$0.isGone && !knownLiveIds.contains($0.id) }.map(\.id)
            if animateAppend && !appendedIds.isEmpty {
                triggerPhotoBatchEntrance(appendedIds: appendedIds)
            }
            applyPhotosItems(res.items, anchorId: latestAnchor, appendedIds: animateAppend ? appendedIds : [])
            if let stats = res.stats { scanStats = stats }
            photoPending = res.photo_pending
            if let t = res.trash { trashSummary = t }
            if let p = res.pending { pending = p }
            if let a = res.archive { archiveStats = a }
            if let d = res.disk { disk = d }
            if let summary = res.summary { actionSummary = summary }
            if let bytes = res.photos_cache_bytes { photosCacheBytes = bytes }
            if viewMode == .check || inspectList != nil {
                Task { await loadInspectList() }
            }
            batchThumbWarmTask?.cancel()
            batchThumbWarmTask = Task {
                let serverIds = appendedIds.filter { id in
                    guard let p = itemsById[id]?.localPreviewPath() else { return true }
                    return !StudioImageDecoder.isFastDirectExtension(path: p)
                }
                for start in stride(from: 0, to: serverIds.count, by: 60) {
                    guard !Task.isCancelled, self.root == path else { return }
                    await api.postRaw("/api/prefetch", body: ["ids": Array(serverIds[start..<min(start + 60, serverIds.count)]),
                                                              "size": "thumb"])
                }
                for id in appendedIds.prefix(24) {
                    guard !Task.isCancelled, self.root == path else { return }
                    if let it = itemsById[id], let localPath = it.localPreviewPath(),
                       StudioImageDecoder.isFastDirectExtension(path: localPath) {
                        let key = "\(it.id):\(it.prev):thumb:"
                        if StudioImageCache.shared.cached(forKey: key, tier: "thumb") != nil { continue }
                        _ = await StudioImageCache.shared.load(
                            localPath: localPath, url: nil, cacheKey: key, tier: "thumb",
                            client: api, priority: .prefetchThumb
                        )
                    }
                }
            }
            return appendedIds.count
        } catch {
            showToast(error.localizedDescription, kind: .err)
            return nil
        }
    }

    private func applyPhotosItems(_ list: [PhotoItem], anchorId: String?, appendedIds: [String] = []) {
        absorbItems(list)
        if pendingAdvanceToNewBatch && !appendedIds.isEmpty {
            let appendedSet = Set(appendedIds)
            let cull = cullItems
            let targetIndex: Int? = {
                if let prevAnchor = pendingBatchAdvanceAnchorId,
                   let anchorIdx = cull.firstIndex(where: { $0.id == prevAnchor }) {
                    if let afterAnchor = ((anchorIdx + 1)..<cull.count).first(where: { appendedSet.contains(cull[$0].id) }) {
                        return afterAnchor
                    }
                    if anchorIdx + 1 < cull.count { return anchorIdx + 1 }
                }
                return cull.firstIndex(where: { appendedSet.contains($0.id) })
            }()
            clearPendingBatchAdvance()
            if let targetIndex {
                stopLivePhoto()
                photoBatchTransitionToken &+= 1
                currentIndex = targetIndex
                loadCurrentExifAndLive()
                prefetchAroundCurrent()
                return
            }
        }
        if let anchorId, let next = cullItems.firstIndex(where: { $0.id == anchorId }) {
            currentIndex = next
        }
        if currentItem?.id != anchorId {
            loadCurrentExifAndLive()
            prefetchAroundCurrent()
        }
    }

    private func checkPhotoBatchAutoRefill(force: Bool = false) {
        guard isPhotosMode, !photoImportUnavailable, photoBatch.has_more == true else { return }
        if !force {
            let live = liveItems
            let undecidedCount = live.lazy.filter({ !$0.isDecided }).count
            let cull = cullItems
            let remainingAhead = cull.isEmpty ? 0 : max(0, cull.count - 1 - currentIndex)
            let shouldRefill = live.isEmpty
                || undecidedCount <= (photoBatch.refill_at ?? 50)
                || remainingAhead <= 15
            guard shouldRefill else { return }
        }
        Task { await loadMorePhotoBatch() }
    }

    private func savePhotoBatchConfig(_ batch: PhotoBatchConfig) async {
        if let albumId = batch.album_id {
            photoBatches[batchKey(albumId: albumId, timeScope: timeScope(for: batch))] = batch
        }
        if photoBatches.count > 24 {
            let activeKey = batchKey(albumId: batch.album_id ?? "", timeScope: timeScope(for: batch))
            if let old = photoBatches.keys.sorted().first(where: { $0 != activeKey }) {
                photoBatches.removeValue(forKey: old)
            }
        }
        guard let data = try? JSONEncoder().encode(photoBatches),
              let batches = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let data = try? JSONEncoder().encode(batch),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        do {
            let _: ConfigUpdateResponse = try await api.post(
                "/api/config", body: ["config": ["photo_batch": dict, "photo_batches": batches]]
            )
        } catch {
            showToast(tr("保存相册批次进度失败：\(error.localizedDescription)", "Could not save batch progress: \(error.localizedDescription)"), kind: .err)
        }
    }

    private func refreshPhotosCacheBytes() async {
        if let state: StateResponse = try? await api.get("/api/state"),
           let bytes = state.photos_cache_bytes {
            photosCacheBytes = bytes
        }
    }

    // MARK: - View Switching & Navigation

    func switchView(_ mode: StudioView) {
        if mode != viewMode {
            floatingInspectorPresented = false
        }
        if mode != .cull {
            zoomOpen = false
            stopLivePhoto()
        }
        checkIds = nil
        viewMode = mode
        viewSwitchToken &+= 1
        let token = viewSwitchToken

        if renderedViewMode == mode || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            commitViewSwitch(mode, token: token)
        } else {
            // Defer heavy page teardown/mount until the pill's main glide lands (~135ms)
            // so WindowServer renders the full 120Hz trajectory with zero mid-flight GPU stall.
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(135)) { [weak self] in
                self?.commitViewSwitch(mode, token: token)
            }
        }
    }

    private func commitViewSwitch(_ mode: StudioView, token: Int) {
        guard viewSwitchToken == token else { return }
        renderedViewMode = mode
        switch mode {
        case .trash: Task { await loadTrashList() }
        case .check: Task { await loadInspectList() }
        case .progress: Task { await loadHistory() }
        case .log: Task { await loadLog() }
        case .overview:
            viewPrefetchTask?.cancel()
            viewPrefetchTask = nil
            if ovGroup == .place { Task { await loadPlaces() } }
            prefetchOverviewThumbs()
        case .cull:
            loadCurrentExifAndLive()
            prefetchAroundCurrent()
        }
    }

    func go(delta: Int) {
        let list = cullItems
        guard !list.isEmpty else {
            if delta > 0 && canLoadMorePhotos {
                pendingAdvanceToNewBatch = true
                pendingBatchAdvanceAnchorId = nil
                photoBatchWaitingForNext = true
                checkPhotoBatchAutoRefill(force: true)
            }
            return
        }
        let next = max(0, min(list.count - 1, currentIndex + delta))
        if next == currentIndex {
            if delta > 0 && currentIndex == list.count - 1 && canLoadMorePhotos {
                pendingAdvanceToNewBatch = true
                pendingBatchAdvanceAnchorId = currentItem?.id
                photoBatchWaitingForNext = true
                checkPhotoBatchAutoRefill(force: true)
            }
            return
        }
        clearPendingBatchAdvance()
        stopLivePhoto()
        if delta != 0 { browseDirection = delta > 0 ? 1 : -1 }
        currentIndex = next
        loadCurrentExifAndLive()
        prefetchAroundCurrent()
        if isPhotosMode { checkPhotoBatchAutoRefill() }
    }

    func goToIndex(_ idx: Int) {
        clearPendingBatchAdvance()
        let list = cullItems
        guard !list.isEmpty else { return }
        stopLivePhoto()
        let clamped = max(0, min(list.count - 1, idx))
        if clamped != currentIndex { browseDirection = clamped > currentIndex ? 1 : -1 }
        currentIndex = clamped
        loadCurrentExifAndLive()
        prefetchAroundCurrent()
        if isPhotosMode { checkPhotoBatchAutoRefill() }
    }

    func focusItem(id: String) {
        clearPendingBatchAdvance()
        if filmFilter != .all && !cullItems.contains(where: { $0.id == id }) {
            filmFilter = .all
        }
        viewSwitchToken &+= 1
        floatingInspectorPresented = false
        viewMode = .cull
        renderedViewMode = .cull
        if let idx = cullItems.firstIndex(where: { $0.id == id }) {
            goToIndex(idx)
        }
    }

    func jumpToFilename(_ query: String) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return }
        if let idx = cullItems.firstIndex(where: { $0.stem.lowercased().contains(q) }) {
            goToIndex(idx)
        }
    }

    func cycleFilmFilter() {
        clearPendingBatchAdvance()
        let all = FilmFilter.allCases
        let cur = all.firstIndex(of: filmFilter) ?? 0
        filmFilter = all[(cur + 1) % all.count]
        clampCurrentIndex()
        loadCurrentExifAndLive()
    }

    func setDayRange(_ from: String, _ to: String = "") {
        clearPendingBatchAdvance()
        let actualTo = to.isEmpty ? from : to
        dayRange = (min(from, actualTo), max(from, actualTo))
        rangeAnchor = from
        clampCurrentIndex()
        loadCurrentExifAndLive()
    }

    func clearActiveScope() {
        clearPendingBatchAdvance()
        if checkIds != nil { checkIds = nil }
        else if mapAreaIds != nil {
            mapAreaIds = nil
            mapAreaPolygon = []
            mapFocusPlaceId = nil
        } else {
            dayRange = ("", "")
            rangeAnchor = ""
        }
        clampCurrentIndex()
        loadCurrentExifAndLive()
    }

    var availableDays: [String] {
        Array(Set(liveItems.map(\.day).filter { !$0.isEmpty })).sorted()
    }

    func stepDay(delta: Int) {
        let days = availableDays
        guard !days.isEmpty else { return }
        if dayRange.0.isEmpty {
            let pick = delta > 0 ? days.first! : days.last!
            setDayRange(pick)
        } else if let idx = days.firstIndex(of: dayRange.0) {
            let next = idx + delta
            if next < 0 || next >= days.count {
                dayRange = ("", "")
                showToast(tr("已恢复全部拍摄日", "Showing all dates"), kind: .info)
            } else {
                setDayRange(days[next])
            }
        }
    }

    // MARK: - EXIF, Live Photo & Prefetch

    func loadCurrentExifAndLive() {
        exifTask?.cancel()
        let item = currentItem
        if photoDisplayId != item?.id {
            photoDisplayId = item?.id
            photoPreviewWhich = ""
            stopLivePhoto()
            currentExif = nil
        }
        currentIsLivePhoto = isPhotosMode && (item?.isLiveMedia == true || item.map { livePhotoCache[$0.id] != nil } == true)
        guard let item else { return }
        savePhotoCursor()
        let itemId = item.id
        let path = root
        exifTask = Task { [weak self] in
            guard let self else { return }
            if let resp: ExifResponse = try? await api.get("/api/exif", query: ["id": itemId]),
               !Task.isCancelled, root == path, currentItem?.id == itemId {
                currentExif = resp
            }
        }
        prefetchLivePhotos()
    }

    private func prefetchLivePhotos() {
        guard isPhotosMode, let item = currentItem else { return }
        let targetSize = CGSize(width: 1600, height: 1200)
        if item.isLiveMedia || item.photo_meta == nil {
            fetchLivePhotoIfNeeded(item, targetSize: targetSize)
        }
        let next = cullItems.dropFirst(currentIndex + 1).first { $0.isLiveMedia }
        if let next { fetchLivePhotoIfNeeded(next, targetSize: targetSize) }
    }

    private func fetchLivePhotoIfNeeded(_ item: PhotoItem, targetSize: CGSize) {
        let id = item.id
        guard livePhotoCache[id] == nil, livePhotoTasks[id] == nil else { return }
        let path = root
        let localOnly = photoBatch.local_only ?? true
        livePhotoTasks[id] = Task { [weak self] in
            guard let self else { return }
            defer {
                if root == path, !Task.isCancelled { livePhotoTasks[id] = nil }
            }
            guard let res: PhotoAssetIdentitiesResponse = try? await api.post("/api/photos/asset-identities", body: ["ids": [id]]),
                  let ref = res.assets?.first, !Task.isCancelled, root == path else {
                if livePhotoPlaybackId == id { isLoadingLivePhoto = false }
                return
            }
            if item.photo_meta == nil {
                let isLive = await photos.checkIsLivePhoto(ref: ref)
                guard !Task.isCancelled, root == path else { return }
                if currentItem?.id == id { currentIsLivePhoto = isLive }
                guard isLive else { return }
            }
            let photo = await photos.fetchLivePhoto(ref: ref, targetSize: targetSize, localOnly: localOnly)
            guard !Task.isCancelled, root == path else { return }
            if let photo {
                livePhotoCacheOrder.removeAll { $0 == id }
                livePhotoCacheOrder.append(id)
                livePhotoCache[id] = photo
                if livePhotoCacheOrder.count > 4 {
                    livePhotoCache.removeValue(forKey: livePhotoCacheOrder.removeFirst())
                }
            }
            if livePhotoPlaybackId == id, currentItem?.id == id {
                isLoadingLivePhoto = false
                activeLivePhoto = photo
            }
        }
    }

    private func cancelLivePhotoPrefetch() {
        stopLivePhoto()
        for task in livePhotoTasks.values { task.cancel() }
        livePhotoTasks.removeAll()
        livePhotoCache.removeAll()
        livePhotoCacheOrder.removeAll()
    }

    func startLivePhotoPlayback(targetSize: CGSize = CGSize(width: 1600, height: 1200)) {
        guard isPhotosMode, currentIsLivePhoto, let item = currentItem else { return }
        livePhotoPlaybackId = item.id
        if let cached = livePhotoCache[item.id] {
            livePhotoCacheOrder.removeAll { $0 == item.id }
            livePhotoCacheOrder.append(item.id)
            activeLivePhoto = cached
            return
        }
        isLoadingLivePhoto = true
        fetchLivePhotoIfNeeded(item, targetSize: targetSize)
    }

    func stopLivePhoto() {
        livePhotoPlaybackId = nil
        isLoadingLivePhoto = false
        activeLivePhoto = nil
    }

    private func cancelAllPrefetches() {
        viewPrefetchTask?.cancel()
        viewPrefetchTask = nil
        thumbPrefetchTask?.cancel()
        thumbPrefetchTask = nil
        batchThumbWarmTask?.cancel()
        batchThumbWarmTask = nil
        StudioImageCache.shared.cancelPrefetches(keeping: [])
    }

    static func prefetchOffsets(direction: Int) -> (views: [Int], thumbs: [Int]) {
        let sign = direction < 0 ? -1 : 1
        // 8-photo directional HDR sliding window: 6 ahead + 2 behind, ordered closest first.
        let views = [1, 2, 3, -1, 4, 5, 6, -2].map { $0 * sign }
        var thumbs: [Int] = []
        thumbs.reserveCapacity(36)
        for step in 1...24 {
            thumbs.append(step * sign)
            if step <= 12 {
                thumbs.append(-step * sign)
            }
        }
        return (views, thumbs)
    }

    func prefetchOverviewThumbs() {
        let targets = Array(overviewItems.prefix(40))
        guard !targets.isEmpty else { return }
        thumbPrefetchTask?.cancel()
        let expectedRoot = root
        let api = self.api
        thumbPrefetchTask = Task {
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled, self.root == expectedRoot else { return }
            let serverIds = targets.compactMap { it -> String? in
                guard let path = it.localPreviewPath() else { return it.id }
                return StudioImageDecoder.isFastDirectExtension(path: path) ? nil : it.id
            }
            if !serverIds.isEmpty {
                await api.postRaw("/api/prefetch", body: ["ids": serverIds, "size": "thumb"])
            }
            for it in targets {
                guard !Task.isCancelled, self.root == expectedRoot else { return }
                let key = "\(it.id):\(it.prev):thumb:"
                if StudioImageCache.shared.cached(forKey: key, tier: "thumb") != nil { continue }
                let localPath = it.localPreviewPath()
                _ = await StudioImageCache.shared.load(
                    localPath: localPath,
                    url: nil,
                    cacheKey: key,
                    tier: "thumb",
                    client: api,
                    priority: .prefetchThumb,
                    urlProvider: {
                        await api.previewURL(itemId: it.id, size: "thumb", rev: it.prev)
                    }
                )
            }
        }
    }

    func prefetchAroundCurrent() {
        let list = cullItems
        guard !list.isEmpty else {
            cancelAllPrefetches()
            return
        }
        let idx = max(0, min(currentIndex, list.count - 1))
        let which = isPhotosMode ? photoPreviewWhich : ""
        let offsets = Self.prefetchOffsets(direction: browseDirection)

        let viewTargets: [PhotoItem] = offsets.views.compactMap { delta in
            let j = idx + delta
            return (j >= 0 && j < list.count) ? list[j] : nil
        }
        let thumbTargets: [PhotoItem] = offsets.thumbs.compactMap { delta in
            let j = idx + delta
            return (j >= 0 && j < list.count) ? list[j] : nil
        }

        // Preserve current stage item + new sliding window; immediately cancel out-of-window prefetches.
        var keepKeys = Set<String>()
        keepKeys.reserveCapacity(viewTargets.count + thumbTargets.count + 2)
        let cur = list[idx]
        keepKeys.insert("\(cur.id):\(cur.prev):view:\(which)")
        keepKeys.insert("\(cur.id):\(cur.prev):thumb:")
        for it in viewTargets { keepKeys.insert("\(it.id):\(it.prev):view:\(which)") }
        for it in thumbTargets { keepKeys.insert("\(it.id):\(it.prev):thumb:") }
        StudioImageCache.shared.cancelPrefetches(keeping: keepKeys)

        viewPrefetchTask?.cancel()
        thumbPrefetchTask?.cancel()

        let expectedRoot = root
        let api = self.api

        viewPrefetchTask = Task {
            // Brief debounce so fast key-repeat scrubbing skips intermediate frames cleanly.
            try? await Task.sleep(for: .milliseconds(45))
            guard !Task.isCancelled, self.root == expectedRoot else { return }

            let serverViewIds = viewTargets.compactMap { it -> String? in
                guard let path = it.localPreviewPath(which: which) else { return it.id }
                return StudioImageDecoder.isFastDirectExtension(path: path) ? nil : it.id
            }
            if !serverViewIds.isEmpty {
                await api.postRaw("/api/prefetch", body: ["ids": serverViewIds, "size": "view"])
            }

            let uncached = viewTargets.filter {
                StudioImageCache.shared.cached(forKey: "\($0.id):\($0.prev):view:\(which)", tier: "view") == nil
            }
            guard !uncached.isEmpty else { return }

            // Pre-decode up to 2 adjacent HDR views in parallel (bounded by StudioDecodeScheduler,
            // so the active stage photo always preempts immediately).
            await withTaskGroup(of: Void.self) { group in
                var iter = uncached.makeIterator()
                func enqueueNext() {
                    guard !Task.isCancelled, let it = iter.next() else { return }
                    let key = "\(it.id):\(it.prev):view:\(which)"
                    let localPath = it.localPreviewPath(which: which)
                    group.addTask {
                        guard !Task.isCancelled else { return }
                        _ = await StudioImageCache.shared.load(
                            localPath: localPath,
                            url: nil,
                            cacheKey: key,
                            tier: "view",
                            client: api,
                            priority: .prefetchView,
                            urlProvider: {
                                await api.previewURL(itemId: it.id, size: "view", rev: it.prev, which: which)
                            }
                        )
                    }
                }
                enqueueNext()
                enqueueNext()
                while await group.next() != nil {
                    guard !Task.isCancelled, self.root == expectedRoot else {
                        group.cancelAll()
                        break
                    }
                    enqueueNext()
                }
            }
        }

        thumbPrefetchTask = Task {
            // Let active stage photo and immediate +1/+2 HDR views decode first.
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled, self.root == expectedRoot else { return }

            let serverThumbIds = thumbTargets.compactMap { it -> String? in
                guard let path = it.localPreviewPath() else { return it.id }
                return StudioImageDecoder.isFastDirectExtension(path: path) ? nil : it.id
            }
            if !serverThumbIds.isEmpty {
                await api.postRaw("/api/prefetch", body: ["ids": serverThumbIds, "size": "thumb"])
            }

            for it in thumbTargets {
                guard !Task.isCancelled, self.root == expectedRoot else { return }
                let key = "\(it.id):\(it.prev):thumb:"
                if StudioImageCache.shared.cached(forKey: key, tier: "thumb") != nil { continue }
                let localPath = it.localPreviewPath()
                _ = await StudioImageCache.shared.load(
                    localPath: localPath,
                    url: nil,
                    cacheKey: key,
                    tier: "thumb",
                    client: api,
                    priority: .prefetchThumb,
                    urlProvider: {
                        await api.previewURL(itemId: it.id, size: "thumb", rev: it.prev)
                    }
                )
            }
        }
    }

    // MARK: - Core Culling Actions (with Bounce Guard & Queue)

    func triggerDebounced(key: String, action: @escaping () -> Void) {
        let now = CFAbsoluteTimeGetCurrent()
        if key == lastKeyName && (now - lastKeyAt) < 0.09 { return }
        lastKeyName = key
        lastKeyAt = now
        if !isBusy && !photosRescanning && !isScanning {
            action()
        } else {
            queuedAction = action
            queuedAt = now
        }
    }

    private func flushQueuedAction() {
        guard !isBusy, !isScanning, !photosRescanning, let fn = queuedAction else { return }
        let fresh = (CFAbsoluteTimeGetCurrent() - queuedAt) < 1.5
        queuedAction = nil
        if fresh { fn() }
    }

    func targetItems() -> [PhotoItem] {
        if viewMode == .overview && !selectedIds.isEmpty {
            return overviewItems.filter { selectedIds.contains($0.id) }
        }
        if let cur = currentItem { return [cur] }
        return []
    }

    func systemAlbums(for item: PhotoItem) -> [SyncedPhotoAlbum] {
        var result = item.synced_albums ?? []
        var known = Set(result.map(\.id))
        let original = Set(item.photo_meta?.albums ?? [])
        for slot in photoAlbumSlots.compactMap({ $0 }) where original.contains(slot.id) && known.insert(slot.id).inserted {
            result.append(SyncedPhotoAlbum(id: slot.id, name: slot.name))
        }
        for album in photoAlbums where original.contains(album.id) && known.insert(album.id).inserted {
            result.append(SyncedPhotoAlbum(id: album.id, name: album.name))
        }
        return result
    }

    func retractPhotoAlbum(_ album: StagedPhotoAlbum, item: PhotoItem) {
        guard isPhotosMode else { return }
        guard let slot = photoAlbumSlots.firstIndex(where: { $0?.id == album.id })
            ?? photoAlbumSlots.firstIndex(where: { $0 == nil }) else {
            showToast(tr("请先将「\(album.name)」设为候选相册，或重置此照片的标记", "Add “\(album.name)” to your destinations first or reset the photo’s flags"), kind: .info)
            return
        }
        Task {
            await executeBatchAction(items: [item], advancesCull: false, bodyFor: {
                ["id": $0.id, "op": "photo_album", "slot": slot, "album_id": album.id, "album_name": album.name]
            })
        }
    }

    func runDestinationSlot(_ slotIndex: Int, ids: [String]? = nil) {
        guard slotIndex >= 0 && slotIndex < 4 else { return }
        if isPhotosMode {
            guard photoAlbumSlots.indices.contains(slotIndex), photoAlbumSlots[slotIndex] != nil else {
                activeSheet = .managePhotoAlbums
                return
            }
            let targets = actionTargets(ids)
            guard !targets.isEmpty else { return }
            Task {
                await executeBatchAction(items: targets, bodyFor: { ["id": $0.id, "op": "photo_album", "slot": slotIndex] })
            }
            return
        }
        if destinations[slotIndex] == nil {
            let picked = pickFolderNative(prompt: tr("设置候选文件夹 \(slotIndex + 1)", "Set destination \(slotIndex + 1)"))
            if let path = picked.first {
                var next = destinations
                let name = URL(fileURLWithPath: path).lastPathComponent
                next[slotIndex] = DestinationSlot(slot: slotIndex + 1, name: name, path: path, scope: "both", available: true, writable: true)
                Task { await saveDestinations(next) }
            }
            return
        }
        let targets = targetItems()
        guard !targets.isEmpty else { return }
        Task { await executeBatchAction(items: targets, bodyFor: { ["id": $0.id, "op": "route", "slot": slotIndex] }) }
    }

    private func actionTargets(_ ids: [String]?) -> [PhotoItem] {
        if let ids { return ids.compactMap { itemsById[$0] } }
        return targetItems()
    }

    func toggleFavoritePhotos(ids: [String]? = nil, advance: Bool = true) {
        guard isPhotosMode else { return }
        let targets = actionTargets(ids)
        guard !targets.isEmpty else { return }
        let target = !targets.allSatisfy(\.effectiveFavorite)
        Task {
            await executeBatchAction(items: targets, advancesCull: advance, bodyFor: { ["id": $0.id, "op": "photo_fav", "favorite": target] })
        }
    }

    func resetPhotosDecision(ids: [String]? = nil) {
        guard isPhotosMode else { return }
        let targets = actionTargets(ids)
        guard !targets.isEmpty else { return }
        Task {
            await executeBatchAction(items: targets, advancesCull: false, bodyFor: { ["id": $0.id, "op": "photo_reset"] })
        }
    }

    func toggleKeepPhotos(ids: [String]? = nil) {
        guard isPhotosMode else { return }
        let targets = actionTargets(ids)
        guard !targets.isEmpty else { return }
        let allKept = targets.allSatisfy(\.kept)
        let op = allKept ? "unkeep" : "keep"
        Task {
            await executeBatchAction(items: targets, bodyFor: { ["id": $0.id, "op": op] })
        }
    }

    func setTrashScope(_ scope: TrashScope) {
        trashScope = scope
        Task { await api.postRaw("/api/config", body: ["config": ["scope": scope.rawValue]]) }
    }

    func toggleTrash() {
        let targets = targetItems()
        guard !targets.isEmpty else { return }
        if targets.count == 1, let single = targets.first, !single.trash.isEmpty {
            Task { await executeBatchAction(items: [single], bodyFor: { ["id": $0.id, "op": "untrash"] }) }
        } else {
            markTrash()
        }
    }

    func markTrash(forceScope: TrashScope? = nil, ids: [String]? = nil) {
        let targets = actionTargets(ids)
        guard !targets.isEmpty else { return }
        let sc = (isPhotosMode ? TrashScope.both : (forceScope ?? trashScope)).rawValue
        Task {
            await executeBatchAction(items: targets, bodyFor: { ["id": $0.id, "op": "trash", "scope": sc] })
        }
    }

    func unmarkTrash(ids: [String]) {
        let targets = ids.compactMap { itemsById[$0] }
        guard !targets.isEmpty else { return }
        Task {
            await executeBatchAction(items: targets, bodyFor: { ["id": $0.id, "op": "untrash"] })
        }
    }

    func unassignItem(_ item: PhotoItem, kinds: [String]? = nil) {
        Task {
            await executeBatchAction(items: [item], bodyFor: {
                var b: [String: Any] = ["id": $0.id, "op": "unassign"]
                if let kinds { b["kinds"] = kinds }
                return b
            })
        }
    }

    func setLane(ids: [String], kind: String, to target: String) {
        let targets = ids.compactMap { itemsById[$0] }
        guard !targets.isEmpty else { return }
        Task {
            await executeBatchAction(items: targets, bodyFor: { item in
                if target == "trash" {
                    return ["id": item.id, "op": "trash", "scope": kind]
                } else if target == "todo" {
                    if item.trash.contains(kind) {
                        return ["id": item.id, "op": "untrash", "kinds": [kind]]
                    } else {
                        return ["id": item.id, "op": "unassign", "kinds": [kind]]
                    }
                } else if let slot = Int(target) {
                    return ["id": item.id, "op": "route", "slot": slot, "kinds": [kind]]
                }
                return ["id": item.id, "op": "unassign", "kinds": [kind]]
            })
        }
    }

    private func executeBatchAction(items targets: [PhotoItem], advancesCull: Bool = true,
                                    bodyFor: (PhotoItem) -> [String: Any]) async {
        let path = root
        while photosRescanning || isBusy {
            try? await Task.sleep(for: .milliseconds(20))
            guard !Task.isCancelled, root == path else { return }
        }
        guard !isScanning else { return }
        isBusy = true
        defer {
            isBusy = false
            flushQueuedAction()
            if isPhotosMode { checkPhotoBatchAutoRefill(force: photoBatchWaitingForNext) }
        }

        let single = targets.count == 1 ? targets[0] : nil
        let wasTodo = single.map { !$0.isDecided } ?? false
        let cullListBefore = (advancesCull && viewMode == .cull) ? cullItems : []
        let singleIndexBefore = single.flatMap { s in cullListBefore.firstIndex(where: { $0.id == s.id }) }
        let hadUndecidedAheadBefore: Bool = {
            guard let idx = singleIndexBefore, idx + 1 < cullListBefore.count else { return false }
            return cullListBefore[(idx + 1)...].contains { !$0.isDecided }
        }()
        var lastRecord: ActionRecord? = nil
        var succeeded = 0
        var lastError: String? = nil

        for item in targets {
            do {
                let res: ActionResponse = try await api.post("/api/action", body: bodyFor(item))
                if let updated = res.item { absorbItem(updated) }
                applyMutationSummaries(res)
                lastRecord = res.record
                succeeded += 1
                if let evId = res.record?.event_id, !evId.isEmpty {
                    lastMarkerUndoId = evId
                }
            } catch {
                lastError = error.localizedDescription
            }
        }

        if succeeded == 0 {
            if let lastError { showToast(lastError, kind: .err) }
            return
        }

        if let rec = lastRecord {
            noteRecent(rec, itemId: single?.id ?? targets[0].id, count: succeeded)
            let msg = formatActionToast(rec, count: succeeded)
            showToast(msg, kind: .ok, undo: rec.undoable == true && succeeded == 1)
        }

        if advancesCull, viewMode == .cull, let single {
            afterCullAction(itemId: single.id, wasTodo: wasTodo, hadUndecidedAheadBefore: hadUndecidedAheadBefore)
        }
        if viewMode == .cull && photoDisplayId != currentItem?.id { loadCurrentExifAndLive() }
        if viewMode == .trash { await loadTrashList() }
    }

    private func applyMutationSummaries(_ res: ActionResponse) {
        if let p = res.photo_pending { photoPending = p }
        if let bytes = res.photos_cache_bytes { photosCacheBytes = bytes }
        if let p = res.pending { pending = p }
        if let t = res.trash { trashSummary = t }
        if let s = res.summary { actionSummary = s }
        if let a = res.archive { archiveStats = a }
        if let d = res.disk { disk = d }
    }

    private func noteRecent(_ rec: ActionRecord, itemId: String, count: Int) {
        let text: String
        let kind: String
        switch rec.op {
        case "assign", "photo_album":
            text = "→ \(rec.preset ?? tr("归类", "Assign"))"
            kind = "filed"
        case "photo_fav":
            text = tr("收藏标记", "Favorite")
            kind = "filed"
        case "photo_reset":
            text = tr("重置照片标记", "Reset flags")
            kind = "neutral"
        case "trash":
            text = tr("待删", "Queue")
            kind = "trash"
        case "keep":
            text = tr("已保留", "Kept")
            kind = "filed"
        default:
            text = rec.op ?? tr("更新", "Update")
            kind = "neutral"
        }
        let entry = RecentDecision(
            itemId: itemId,
            stem: count > 1 ? tr("\(count) 组", "\(count, noun: "group")") : (rec.stem ?? ""),
            text: text,
            kind: kind,
            time: StudioFormat.timeHM.string(from: Date())
        )
        recentDecisions.insert(entry, at: 0)
        if recentDecisions.count > 8 { recentDecisions.removeLast() }
    }

    private func formatActionToast(_ rec: ActionRecord, count: Int) -> String {
        let prefix = count > 1 ? tr("已处理 \(count) 组 · ", "\(count, noun: "group") · ") : ""
        switch rec.op {
        case "assign": return tr("\(prefix)归类 → \(rec.preset ?? tr("文件夹", "Folder"))", "\(prefix)Assigned → \(rec.preset ?? tr("文件夹", "Folder"))")
        case "photo_album": return tr("\(prefix)已更新相册标记「\(rec.preset ?? tr("相册", "Album"))」", "\(prefix)Updated album “\(rec.preset ?? tr("相册", "Album"))”")
        case "photo_fav": return tr("\(prefix)已更新个人收藏标记", "\(prefix)Updated favorites")
        case "photo_reset": return tr("\(prefix)已重置照片标记", "\(prefix)Reset photo flags")
        case "trash": return tr("\(prefix)已加入待删", "\(prefix)Queued for deletion")
        case "untrash": return tr("\(prefix)已移出待删", "\(prefix)Removed from queue")
        case "unassign": return tr("\(prefix)已取消归类", "\(prefix)Assignment removed")
        case "keep": return tr("\(prefix)已标记保留", "\(prefix)Marked as kept")
        case "unkeep": return tr("\(prefix)已取消保留", "\(prefix)Keep flag removed")
        default: return tr("\(prefix)已更新", "\(prefix)Updated")
        }
    }

    private func afterCullAction(itemId: String, wasTodo: Bool, hadUndecidedAheadBefore: Bool) {
        guard autoAdvance else { return }
        let updated = itemsById[itemId]
        // 若单格式还没全定，停留在当前张继续定另一份
        if let updated, !updated.isDecided { return }
        let list = cullItems
        if filmFilter == .todo {
            if !hadUndecidedAheadBefore && canLoadMorePhotos {
                pendingAdvanceToNewBatch = true
                pendingBatchAdvanceAnchorId = nil
                photoBatchWaitingForNext = true
                return
            }
            guard !list.isEmpty else { return }
            clampCurrentIndex()
            loadCurrentExifAndLive()
            prefetchAroundCurrent()
            return
        }
        guard !list.isEmpty else { return }
        if wasTodo {
            // 优先跳到后面第一张未决定；系统图库仍有下一批时绝不绕回第一张，直接加载下一批接续
            let start = min(currentIndex + 1, list.count)
            if let next = (start..<list.count).first(where: { !list[$0].isDecided }) {
                goToIndex(next)
                return
            }
            if canLoadMorePhotos {
                pendingAdvanceToNewBatch = true
                pendingBatchAdvanceAnchorId = itemId
                photoBatchWaitingForNext = true
                return
            }
            if let wrapped = (0..<min(currentIndex, list.count)).first(where: { !list[$0].isDecided }) {
                goToIndex(wrapped)
                return
            }
        }
        if currentIndex + 1 < list.count {
            goToIndex(currentIndex + 1)
        } else if canLoadMorePhotos {
            pendingAdvanceToNewBatch = true
            pendingBatchAdvanceAnchorId = itemId
            photoBatchWaitingForNext = true
        }
    }

    // MARK: - Save & Undo

    func prepareSave() {
        guard !isBusy, !isScanning else { return }
        if isPhotosMode {
            if photoPending.groups > 0 { activeSheet = .photosSyncConfirm }
            else { showToast(tr("当前没有待同步的相册或收藏变更", "No album or favorite changes to sync"), kind: .info) }
            return
        }
        guard pending.groups > 0 else {
            showToast(tr("当前没有待保存的归类", "No assignments to save"), kind: .info)
            return
        }
        Task {
            do {
                let res: SaveConflictsResponse = try await api.get("/api/save/conflicts")
                savePendingSnapshot = res.pending
                saveConflicts = res.conflicts
                activeSheet = .saveConfirm
            } catch {
                showToast(error.localizedDescription, kind: .err)
            }
        }
    }

    func executePhotosSync(selectedAlbumIds: [String]?, includeFav: Bool) async -> Bool {
        guard isPhotosMode, !isBusy, !isScanning, !photosRescanning else { return false }
        isBusy = true
        defer { isBusy = false; flushQueuedAction() }
        let plan = photoPending
        let selected = selectedAlbumIds.map { Set($0) }
        let adds = plan.albums.filter { selected?.contains($0.id) ?? true }
        let favOn = includeFav ? plan.fav_on.assets : []
        let favOff = includeFav ? plan.fav_off.assets : []
        guard !adds.isEmpty || !favOn.isEmpty || !favOff.isEmpty else { return false }
        do {
            try await photos.performPhotoSync(albumAdds: adds.map { ($0.id, $0.assets) }, favOn: favOn, favOff: favOff)
        } catch {
            showToast(error.localizedDescription, kind: .err)
            return false
        }
        do {
            var body: [String: Any] = ["include_fav": includeFav]
            if let selectedAlbumIds { body["selected_albums"] = selectedAlbumIds }
            let res: PhotoCommitSyncResponse = try await api.post("/api/photos/commit-sync", body: body)
            applyPhotosItems(res.items, anchorId: currentItem?.id)
            photoPending = res.photo_pending
            if let trash = res.trash { trashSummary = trash }
            if let summary = res.summary { actionSummary = summary }
            if let archive = res.archive { archiveStats = archive }
            if activeSheet == .photosSyncConfirm { activeSheet = nil }
            showToast(tr("已同步 \(res.groups) 张照片", "Synced \(res.groups, noun: "photo")"))
            return true
        } catch {
            showToast(tr("系统照片已更新，记录同步进度失败，可重试：\(error.localizedDescription)", "Photos updated, but progress could not be saved. Retry: \(error.localizedDescription)"), kind: .err)
            return false
        }
    }

    func executeSave(selectedDests: [String]?, conflictPolicy: String) async -> Bool {
        isBusy = true
        defer { isBusy = false; flushQueuedAction() }
        var body: [String: Any] = ["expect_root": root]
        if let selectedDests { body["dests"] = selectedDests }
        if !conflictPolicy.isEmpty { body["conflict"] = conflictPolicy }
        do {
            let res: SaveResponse = try await api.post("/api/save", body: body)
            if let list = res.items { absorbItems(list) }
            if let p = res.pending { pending = p }
            if let t = res.trash { trashSummary = t }
            if let s = res.summary { actionSummary = s }
            if let a = res.archive { archiveStats = a }
            if let d = res.disk { disk = d }
            lastMarkerUndoId = ""
            activeSheet = nil
            let moved = res.saved ?? 0
            let human = res.human ?? "0 B"
            if let failed = res.failed, !failed.isEmpty {
                showToast(tr("已保存 \(moved) 个文件（\(human)），\(failed.count) 项失败", "Saved \(moved, noun: "file") (\(human)), \(failed.count) failed"), kind: .err)
            } else {
                showToast(tr("已保存 \(res.groups ?? 0) 组 / \(moved) 个文件（\(human)）", "Saved \(res.groups ?? 0, noun: "group") / \(moved, noun: "file") (\(human))"))
            }
            Task { await loadArchived(force: true) }
            loadCurrentExifAndLive()
            return true
        } catch {
            showToast(error.localizedDescription, kind: .err)
            return false
        }
    }

    func undoSavedItem(id: String) {
        Task {
            isBusy = true
            defer { isBusy = false }
            do {
                let res: UndoResponse = try await api.post("/api/save/undo_item", body: ["id": id])
                if let list = res.items { absorbItems(list) }
                if let p = res.pending { pending = p }
                if let t = res.trash { trashSummary = t }
                if let s = res.summary { actionSummary = s }
                if let a = res.archive { archiveStats = a }
                if let d = res.disk { disk = d }
                showToast(tr(res.message ?? "已撤回这张照片的归类", "Assignment undone"))
                loadCurrentExifAndLive()
            } catch {
                showToast(error.localizedDescription, kind: .err)
            }
        }
    }

    func performUndo() {
        guard !isBusy, !isScanning, !photosRescanning else { return }
        Task {
            isBusy = true
            defer { isBusy = false; flushQueuedAction() }
            if !lastMarkerUndoId.isEmpty {
                let eid = lastMarkerUndoId
                lastMarkerUndoId = ""
                do {
                    let res: UndoResponse = try await api.post("/api/log/undo", body: ["event_id": eid])
                    await applyUndoResponse(res)
                    return
                } catch {
                    showToast(error.localizedDescription, kind: .err)
                    return
                }
            }
            do {
                let res: UndoResponse = try await api.post("/api/undo")
                await applyUndoResponse(res)
            } catch {
                showToast(error.localizedDescription, kind: .err)
            }
        }
    }

    private func applyUndoResponse(_ res: UndoResponse) async {
        if let p = res.photo_pending { photoPending = p }
        if let bytes = res.photos_cache_bytes { photosCacheBytes = bytes }
        if let list = res.items { absorbItems(list) }
        else if let single = res.item { absorbItem(single) }
        if let p = res.pending { pending = p }
        if let t = res.trash { trashSummary = t }
        if let s = res.summary { actionSummary = s }
        if let a = res.archive { archiveStats = a }
        if let d = res.disk { disk = d }
        if viewMode == .trash { await loadTrashList() }
        if viewMode == .check { await loadInspectList() }
        showToast(tr(res.message ?? "已撤销上一步", "Last action undone"))
        loadCurrentExifAndLive()
    }

    // MARK: - Destinations, Archive Roots & Archived Cleanup

    func saveDestinations(_ slots: [DestinationSlot?]) async {
        let payload: [Any] = slots.map { slot in
            guard let slot else { return NSNull() }
            return ["name": slot.name, "path": slot.path, "scope": slot.scope]
        }
        do {
            let res: DestinationsUpdateResponse = try await api.post("/api/destinations", body: ["slots": payload])
            if let updated = res.destinations { destinations = updated }
            if let recent = res.recent_destinations { config.recent_destinations = recent }
            showToast(tr("候选文件夹已更新", "Folders updated"))
            Task { await loadArchived(force: true) }
        } catch {
            showToast(error.localizedDescription, kind: .err)
        }
    }

    func savePhotoAlbumSlots(_ slots: [PhotoAlbumSlot?]) async {
        let payload: [Any] = slots.map { slot in
            guard let slot else { return NSNull() }
            return ["id": slot.id, "name": slot.name]
        }
        do {
            let res: ConfigUpdateResponse = try await api.post("/api/config", body: ["config": ["photo_album_slots": payload]])
            photoAlbumSlots = res.config?.photo_album_slots ?? slots
            showToast(tr("候选相册已更新", "Albums updated"))
        } catch {
            showToast(error.localizedDescription, kind: .err)
        }
    }

    func saveArchiveRoots(_ roots: [ArchiveRootSlot?]) async {
        let payload: [Any] = roots.map { r in
            guard let r else { return NSNull() }
            return ["name": r.name, "path": r.path]
        }
        do {
            let res: ArchiveRootsUpdateResponse = try await api.post("/api/archive-roots", body: ["roots": payload])
            if let updated = res.archive_roots { archiveRoots = updated }
            showToast(tr("归档大文件夹已更新", "Archive folders updated"))
            Task { await loadArchived(force: true) }
        } catch {
            showToast(error.localizedDescription, kind: .err)
        }
    }

    func loadArchived(force: Bool) async {
        guard hasSource, !isPhotosMode else { return }
        dupesLoading = true
        defer { dupesLoading = false }
        if let res: ArchivedReportResponse = try? await api.get("/api/archived", query: force ? ["force": "1"] : [:]) {
            dupesReady = res.ready
            dupesHits = res.hits
            dupesStats = res.stats
            dupesTruncated = res.truncated
        }
    }

    func executeArchivedCleanup() async {
        archiveCleanupBusy = true
        defer { archiveCleanupBusy = false }
        do {
            let res: ArchivedCleanupResponse = try await api.post("/api/archived/cleanup", body: [
                "confirm": "queue", "expect_root": root
            ])
            if let list = res.items { absorbItems(list) }
            if let p = res.pending { pending = p }
            if let t = res.trash { trashSummary = t }
            if let s = res.summary { actionSummary = s }
            if let a = res.archive { archiveStats = a }
            if let d = res.disk { disk = d }
            if let eid = res.event_id, !eid.isEmpty { lastMarkerUndoId = eid }
            activeSheet = nil
            let g = res.groups ?? 0
            if g > 0 {
                showToast(tr("已将 \(g) 组已归档副本（\(res.human ?? "0 B")）排入待删", "Queued \(g) archived groups (\(res.human ?? "0 B")) for deletion"), kind: .ok, undo: true)
            } else {
                showToast(tr("没有需要排入待删的已归档副本", "No archived copies to queue"), kind: .info)
            }
        } catch {
            showToast(error.localizedDescription, kind: .err)
        }
    }

    // MARK: - Trash Purge

    func loadTrashList() async {
        let key = UUID(), source = root
        trashLoadID = key
        trashRevision = ""
        do {
            let res: TrashListResponse = try await api.get("/api/trash")
            guard source == root, key == trashLoadID else { return }
            if trashRows != res.items { trashRows = res.items }
            if trashSummary != res.stats { trashSummary = res.stats }
            trashRevision = res.revision
        } catch {
            guard source == root, key == trashLoadID else { return }
            trashRows = []
            showToast(tr("待删清单读取失败，重新打开此页后再试", "Could not read queue. Reopen this page to retry."), kind: .err)
        }
    }

    func clearAllTrash() async {
        guard !isBusy, !isScanning, !photosRescanning else { return }
        isBusy = true
        defer { isBusy = false; flushQueuedAction() }
        do {
            let res: SimpleOKResponse = try await api.post("/api/trash/clear")
            if let list = res.items { absorbItems(list) }
            if let t = res.trash { trashSummary = t }
            if let s = res.summary { actionSummary = s }
            await loadTrashList()
            if isPhotosMode { await refreshPhotoPending() }
            showToast(tr("已将全部待删照片恢复", "Restored all queued photos"))
        } catch {
            showToast(error.localizedDescription, kind: .err)
        }
    }

    func confirmFolderCleanup(confirmWord: String, permanent: Bool, revision: String) async -> Bool {
        guard !revision.isEmpty, trashRevision == revision else {
            showToast(tr("清单已变化，请重新核对", "The list changed. Review it again."), kind: .err)
            return true
        }
        guard !permanent || confirmWord.trimmingCharacters(in: .whitespacesAndNewlines) == tr("删除", "DELETE") else {
            showToast(tr("请输入「删除」二字确认", "Type DELETE to confirm"), kind: .err)
            return false
        }
        guard !isPhotosMode else { return false }
        return await purgeCurrentTrash(fromPhotos: false, permanent: permanent)
    }

    func purgePhotosDirectly() async -> Bool {
        guard isPhotosMode else { return false }
        return await purgeCurrentTrash(fromPhotos: true)
    }

    private func purgeCurrentTrash(fromPhotos: Bool, permanent: Bool = false) async -> Bool {
        guard !isBusy, !isScanning, !photosRescanning, trashSummary.files > 0 else { return false }
        let path = root
        let expectedFiles = trashSummary.files
        let reviewed = trashRevision
        guard !reviewed.isEmpty else { return false }
        let oldCullIds = cullItems.map(\.id)
        let oldAnchorId = currentItem?.id
        let oldIndex = currentIndex
        var libraryUpdated = false
        var shouldForcePhotoRefill = false
        isBusy = true
        defer {
            isBusy = false
            flushQueuedAction()
            if fromPhotos {
                checkPhotoBatchAutoRefill(force: shouldForcePhotoRefill)
            }
        }
        do {
            if fromPhotos {
                let mapped: TrashPhotoAssetsResponse = try await api.post("/api/trash/photo-assets", body: [
                    "expect_root": path, "expect_files": expectedFiles, "revision": reviewed
                ])
                if (mapped.partial_assets ?? 0) > 0 {
                    showToast(tr("系统照片必须按完整资产删除，请先勾选整组照片", "Select the entire group to delete an Apple Photos asset"), kind: .err)
                    return false
                }
                guard (mapped.unlinked_groups ?? 0) == 0, let assets = mapped.assets, !assets.isEmpty else {
                    showToast(tr("无法确认待删清单中所有系统照片的身份", "Could not identify every queued photo"), kind: .err)
                    return false
                }
                _ = try await photos.deleteAssets(assets)
                libraryUpdated = true
            }
            let res: TrashConfirmResponse = try await api.post("/api/trash/confirm", body: [
                "revision": reviewed, "confirm": "删除", "mode": fromPhotos ? "photos" : (permanent ? "permanent" : "trash"),
                "expect_files": expectedFiles,
                "expect_root": path,
            ])
            if let list = res.items { absorbItems(list) }
            lastMarkerUndoId = ""
            let updatedCull = cullItems
            if let oldAnchorId, let idx = updatedCull.firstIndex(where: { $0.id == oldAnchorId }) {
                currentIndex = idx
            } else if oldIndex < oldCullIds.count {
                let remaining = Set(updatedCull.map(\.id))
                if let nextId = oldCullIds.dropFirst(oldIndex + 1).first(where: { remaining.contains($0) }),
                   let idx = updatedCull.firstIndex(where: { $0.id == nextId }) {
                    currentIndex = idx
                }
            }
            if let t = res.trash { trashSummary = t }
            if let s = res.summary { actionSummary = s }
            if let a = res.archive { archiveStats = a }
            if let d = res.disk { disk = d }
            await loadTrashList()
            if fromPhotos {
                cancelLivePhotoPrefetch()
                photoBatch.batch_count = liveItems.count
                if let prevTotal = photoBatch.total {
                    photoBatch.total = max(liveItems.count, prevTotal - (res.groups ?? 0))
                }
                await savePhotoBatchConfig(photoBatch)
                await refreshPhotoPending()
                await refreshPhotosCacheBytes()
                let noPendingLeft = liveItems.isEmpty || cullItems.isEmpty || liveItems.allSatisfy(\.isDecided)
                if noPendingLeft && canLoadMorePhotos {
                    shouldForcePhotoRefill = photoBatch.has_more == true
                    pendingAdvanceToNewBatch = true
                    pendingBatchAdvanceAnchorId = currentItem?.id
                    photoBatchWaitingForNext = true
                }
            }
            if currentItem?.id != oldAnchorId {
                loadCurrentExifAndLive()
                prefetchAroundCurrent()
            }
            if let failed = res.failed, let first = failed.first {
                let prefix = fromPhotos ? tr("已移入最近删除，副本清理", "Moved to Recently Deleted. Copy cleanup: ") : tr("已处理 \(res.removed ?? 0) 个文件，", "Processed \(res.removed ?? 0, noun: "file"), ")
                showToast(tr("\(prefix)失败 \(failed.count) 项 · \(first.stem) \(ServiceText.display(first.error))", "\(prefix)Failed: \(failed.count) · \(first.stem) \(ServiceText.display(first.error))"), kind: .err)
                return true
            }
            if !fromPhotos && !permanent {
                showToast(tr("已移入废纸篓 \(res.removed ?? 0) 个文件", "Moved \(res.removed ?? 0, noun: "file") to Trash"))
                return true
            }
            let autoLoadingNote = shouldForcePhotoRefill ? tr("，正在加载下一批…", ", loading next batch…") : ""
            showToast(fromPhotos
                      ? tr("已移入「最近删除」\(res.groups ?? 0) 组并清理工作副本\(autoLoadingNote)", "Moved \(res.groups ?? 0, noun: "group") to Recently Deleted and cleared working copies\(autoLoadingNote)")
                      : tr("已永久删除 \(res.removed ?? 0) 个文件，释放 \(res.human ?? "0 B")", "Permanently deleted \(res.removed ?? 0, noun: "file"), freed \(res.human ?? "0 B")"))
            return true
        } catch {
            await loadTrashList()
            let prefix = libraryUpdated ? tr("系统照片已移入最近删除，工作副本未清理完成。", "Moved to Recently Deleted. Some working copies remain.") : ""
            showToast(prefix + error.localizedDescription, kind: .err)
            return true
        }
    }

    // MARK: - Inspect

    func loadInspectList() async {
        if let res: InspectListResponse = try? await api.get("/api/inspect/list") {
            if inspectList != res { inspectList = res }
        }
        if let st: InspectStatusResponse = try? await api.get("/api/inspect/status") {
            if inspectStatus != st { inspectStatus = st }
            if st.running { startInspectPolling() }
        }
    }

    func startInspect(onlyNew: Bool = false) {
        Task {
            do {
                let st: InspectStatusResponse = try await api.post("/api/inspect/start", body: ["only_new": onlyNew])
                inspectStatus = st
                startInspectPolling()
            } catch {
                showToast(error.localizedDescription, kind: .err)
            }
        }
    }

    func cancelInspect() {
        Task {
            if let st: InspectStatusResponse = try? await api.post("/api/inspect/cancel") {
                inspectStatus = st
            }
        }
    }

    private func startInspectPolling() {
        inspectPollTask?.cancel()
        inspectPollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(350))
                guard let self else { return }
                if let st: InspectStatusResponse = try? await self.api.get("/api/inspect/status") {
                    self.inspectStatus = st
                    if !st.running {
                        await self.loadInspectList()
                        if let itemsResp: ScanResponse = try? await self.api.get("/api/items"),
                           let list = itemsResp.items {
                            self.absorbItems(list)
                        }
                        if !st.error.isEmpty {
                            self.showToast(tr("预检出错：\(ServiceText.display(st.error))", "Scan failed: \(ServiceText.display(st.error))"), kind: .err)
                        } else {
                            let flagged = st.flagged ?? self.inspectList?.stats.total ?? 0
                            let groups = st.groups ?? self.inspectList?.stats.sim_groups ?? 0
                            let failed = st.failed ?? self.inspectList?.failed ?? 0
                            var parts: [String] = []
                            if flagged > 0 { parts.append(tr("标出 \(flagged) 张可疑废片", "\(flagged, noun: "photo") flagged")) }
                            if groups > 0 { parts.append(tr("发现 \(groups) 组重复/连拍", "\(groups) duplicate or burst groups")) }
                            let summary = parts.isEmpty ? tr("未发现明显废片或重复照片", "No obvious issues or duplicates") : parts.joined(separator: tr("，", ", "))
                            let failNote = failed > 0 ? tr("（\(failed) 张未能解码）", " (\(failed) unreadable)") : ""
                            self.showToast(tr("预检完成：\(summary)\(failNote)", "Scan complete: \(summary)\(failNote)"), kind: failed > 0 && parts.isEmpty ? .info : .ok)
                        }
                        return
                    }
                }
            }
        }
    }

    func reviewInspection(ids: [String], best: String? = nil) {
        guard !isBusy, !isScanning, !photosRescanning else { return }
        if let best {
            guard let item = itemsById[best], item.trash.isEmpty, !item.isGone else {
                showToast(tr("推荐照片已待删或移走，请先复核", "The suggested pick was moved or queued. Review it first."), kind: .err)
                return
            }
        }
        inspectionScope = isPhotosMode ? .both : trashScope
        inspectionTargets = ids.compactMap { itemsById[$0] }.filter { item in
            guard !item.hasAnyDecision, !item.effectiveFavorite, !item.isGone,
                  item.photo_meta?.albums?.isEmpty != false, item.photo_meta?.is_favorite != true else { return false }
            switch inspectionScope {
            case .jpg: return item.jpg > 0
            case .raw: return item.raw > 0
            case .both: return true
            }
        }
        guard !inspectionTargets.isEmpty else {
            showToast(tr("没有符合范围的未决定照片，已跳过收藏和归类项", "No undecided photos in range. Favorites and assignments skipped."), kind: .info)
            return
        }
        inspectionBest = best
        inspectionRoot = root
        activeSheet = .inspectionReview
    }

    func confirmInspection() async {
        guard !isBusy, !isScanning, !photosRescanning, activeSheet == .inspectionReview else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let res: ArchivedCleanupResponse = try await api.post("/api/inspect/queue", body: [
                "ids": inspectionTargets.map(\.id), "scope": inspectionScope.rawValue,
                "best": inspectionBest ?? "", "expect_root": inspectionRoot
            ])
            if let list = res.items { absorbItems(list) }
            if let t = res.trash { trashSummary = t }
            if let a = res.archive { archiveStats = a }
            lastMarkerUndoId = res.event_id ?? ""
            activeSheet = nil
            await loadInspectList()
            showToast(tr("已将 \(res.groups ?? 0) 组排入待删，可整批撤销", "Queued \(res.groups ?? 0, noun: "group"). You can undo the batch."), kind: .ok, undo: true)
        } catch {
            activeSheet = nil
            showToast(error.localizedDescription, kind: .err)
        }
    }

    func dismissChecks(ids: [String], isGroup: Bool = false) {
        Task {
            do {
                let res: SimpleOKResponse = try await api.post("/api/inspect/dismiss", body: [
                    "ids": ids, "group": isGroup
                ])
                if let list = res.items { absorbItems(list) }
                await loadInspectList()
                showToast(tr("已忽略，后续重检不再提示", "Dismissed. Future scans will skip this alert."))
            } catch {
                showToast(error.localizedDescription, kind: .err)
            }
        }
    }

    // MARK: - Places & Polygon Area

    func loadPlaces() async {
        guard hasSource else { return }
        if let res: PlacesResponse = try? await api.get("/api/places", query: ["radius": "\(config.place_radius ?? 350)"]) {
            places = res.places
            placesWithGPS = res.with_gps
            placesTotal = res.total
        }
    }

    func clearMapAreaFilter() {
        mapAreaIds = nil
        mapAreaPolygon = []
        mapFocusPlaceId = nil
        clampCurrentIndex()
    }

    func issueMapDrawCommand(_ cmd: MapDrawCommand) {
        mapDrawCommand = cmd
        mapDrawCommandToken &+= 1
    }

    func applyPolygonArea(_ polygon: [CLLocationCoordinate2D]) {
        guard polygon.count >= 3 else { return }
        mapAreaPolygon = polygon
        mapFocusPlaceId = nil
        var hit = Set<String>()
        for item in liveItems {
            if let gps = item.gps, pointInPolygon(lat: gps.lat, lon: gps.lon, poly: polygon) {
                hit.insert(item.id)
            }
        }
        mapAreaIds = hit
        clampCurrentIndex()
        if hit.isEmpty {
            showToast(tr("所选区域内没有带 GPS 坐标的照片", "No geotagged photos in this area"), kind: .info)
        } else {
            showToast(tr("已圈选 \(hit.count) 组照片", "Selected \(hit.count, noun: "group")"))
        }
    }

    private func pointInPolygon(lat: Double, lon: Double, poly: [CLLocationCoordinate2D]) -> Bool {
        guard poly.count >= 3 else { return false }
        // Unwrap longitudes continuously so antimeridian-crossing polygons (±180°) evaluate accurately,
        // and project latitudes with Web Mercator Y so diagonal screen edges match map geometry.
        func mercatorY(_ deg: Double) -> Double {
            let clamped = max(-85.05112878, min(85.05112878, deg))
            let rad = clamped * .pi / 180.0
            return log(tan(.pi / 4.0 + rad / 2.0))
        }
        func wrapDelta(_ d: Double) -> Double {
            var x = (d + 180.0).truncatingRemainder(dividingBy: 360.0)
            if x < 0 { x += 360.0 }
            return x - 180.0
        }

        var xs: [Double] = []
        var ys: [Double] = []
        xs.reserveCapacity(poly.count)
        ys.reserveCapacity(poly.count)

        var prevLon = poly[0].longitude
        var sumX = 0.0
        for p in poly {
            let unwrapped = prevLon + wrapDelta(p.longitude - prevLon)
            xs.append(unwrapped)
            ys.append(mercatorY(p.latitude))
            sumX += unwrapped
            prevLon = unwrapped
        }
        let centerX = sumX / Double(poly.count)
        let px = centerX + wrapDelta(lon - centerX)
        let py = mercatorY(lat)

        var inside = false
        var j = poly.count - 1
        for i in 0..<poly.count {
            let xi = xs[i], yi = ys[i]
            let xj = xs[j], yj = ys[j]
            let intersect = ((yi > py) != (yj > py)) &&
                (px < (xj - xi) * (py - yi) / ((yj - yi) == 0 ? 1e-12 : (yj - yi)) + xi)
            if intersect { inside.toggle() }
            j = i
        }
        return inside
    }

    // MARK: - History & Log

    func loadHistory() async {
        if let res: HistoryResponse = try? await api.get("/api/history") {
            historyData = res
        }
    }

    func resetHistory(cardKey: String? = nil, forgetKey: String? = nil, all: Bool = false) async {
        var body: [String: Any] = [:]
        if all { body["all"] = true }
        else if let forgetKey { body["forget"] = forgetKey }
        else if let cardKey { body["card"] = cardKey }
        if let res: HistoryResponse = try? await api.post("/api/history/reset", body: body) {
            historyData = res
            showToast(tr("历史统计已重置", "Statistics reset"))
        }
    }

    func loadLog() async {
        if let res: LogListResponse = try? await api.get("/api/log") {
            logEvents = res.events
            logTotal = res.total
        }
    }

    func undoLogEvent(id: String) async {
        isBusy = true
        defer { isBusy = false }
        do {
            let res: UndoResponse = try await api.post("/api/log/undo", body: ["event_id": id])
            if lastMarkerUndoId == id { lastMarkerUndoId = "" }
            await applyUndoResponse(res)
            await loadLog()
        } catch {
            showToast(error.localizedDescription, kind: .err)
        }
    }

    // MARK: - Settings & Quit

    func updateBoolConfig(key: String, value: Bool) {
        if key == "auto_advance" { autoAdvance = value }
        if key == "move_sidecars" { moveSidecars = value }
        Task { await api.postRaw("/api/config", body: ["config": [key: value]]) }
    }

    func clearPreviewCache() async {
        if let res: SimpleOKResponse = try? await api.post("/api/cache/clear") {
            cacheBytes = res.cache_bytes ?? 0
            StudioImageCache.shared.clearAll()
            showToast(tr("预览缓存已清空", "Preview cache cleared"))
        }
    }

    private func refreshPhotoPending() async {
        struct Response: Decodable { let photo_pending: PhotoPendingSummary }
        if let res: Response = try? await api.get("/api/photos/sync-plan") {
            photoPending = res.photo_pending
        }
    }

    func clearInactivePhotosCache() async {
        guard !photoCacheClearUnavailable else { return }
        photoCacheClearing = true
        defer { photoCacheClearing = false }
        do {
            let res: CacheClearResponse = try await api.post("/api/cache/clear", body: ["scope": "photos_inactive"])
            photosCacheBytes = res.photos_cache_bytes
            cacheBytes = res.cache_bytes
            showToast(tr("已释放 \(StudioFormat.bytes(res.freed_photos_bytes)) 工作副本空间", "Cleared \(StudioFormat.bytes(res.freed_photos_bytes)) of working copies"))
        } catch {
            showToast(error.localizedDescription, kind: .err)
        }
    }

    func requestQuit() {
        guard !isBusy, !isScanning else { return }
        if pending.groups > 0 || trashSummary.groups > 0 || (isPhotosMode && photoPending.groups > 0) {
            activeSheet = .quitConfirm
        } else {
            performQuitNow()
        }
    }

    func performQuitNow() {
        savePhotoCursor()
        Task {
            await api.postRaw("/api/quit")
            quitCallback?()
        }
    }
}
