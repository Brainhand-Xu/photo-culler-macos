import Foundation
import CoreLocation

// MARK: - App Views & Appearance

enum StudioView: String, CaseIterable, Identifiable {
    case cull, overview, trash, check, progress, log
    var id: String { rawValue }

    var title: String {
        switch self {
        case .cull: return tr("筛查", "Cull")
        case .overview: return tr("概览", "Grid")
        case .trash: return tr("待删", "Queue")
        case .check: return tr("预检", "Scan")
        case .progress: return tr("进度", "Progress")
        case .log: return tr("日志", "Activity")
        }
    }

    var symbol: String {
        switch self {
        case .cull: return "photo"
        case .overview: return "square.grid.2x2"
        case .trash: return "trash"
        case .check: return "sparkles.rectangle.stack"
        case .progress: return "chart.pie"
        case .log: return "clock.arrow.circlepath"
        }
    }

    var shortcutNumber: Int {
        (Self.allCases.firstIndex(of: self) ?? 0) + 1
    }
}

enum StudioAppearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return tr("跟随系统", "System")
        case .light: return tr("明亮画廊", "Light")
        case .dark: return tr("深邃暗房", "Dark")
        }
    }

    var symbol: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max"
        case .dark: return "moon.stars"
        }
    }
}

enum FilmFilter: String, CaseIterable, Identifiable {
    case all, todo, decided
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: return tr("全部", "All")
        case .todo: return tr("未决定", "Undecided")
        case .decided: return tr("已决定", "Reviewed")
        }
    }
}

enum OverviewFilter: String, CaseIterable, Identifiable {
    case all, todo, filed, trash
    var id: String { rawValue }
    func title(isPhotos: Bool) -> String {
        switch self {
        case .all: return tr("全部", "All")
        case .todo: return tr("未决定", "Undecided")
        case .filed: return isPhotos ? tr("已保留", "Kept") : tr("已归类", "Filed")
        case .trash: return tr("待删", "Queue")
        }
    }
}

enum OverviewGroupMode: String, CaseIterable, Identifiable {
    case day, place
    var id: String { rawValue }
    var title: String { self == .day ? tr("按天", "Date") : tr("按地点", "Place") }
}

enum StudioMapStyle: String, CaseIterable, Identifiable {
    case standard, satellite, hybrid
    var id: String { rawValue }

    var title: String {
        switch self {
        case .standard: return tr("标准", "Standard")
        case .satellite: return tr("卫星", "Satellite")
        case .hybrid: return tr("混合", "Hybrid")
        }
    }
}

enum MapDrawCommand: Equatable {
    case cancel
    case finish
    case undoVertex
}

enum FateBucket: String, CaseIterable, Identifiable {
    case all = ""
    case jpgLeft = "jpgLeft"
    case rawLeft = "rawLeft"
    case both = "both"
    var id: String { rawValue }
}

enum TrashScope: String, CaseIterable, Identifiable {
    case both, jpg, raw
    var id: String { rawValue }
    var title: String {
        switch self {
        case .both: return tr("两者", "Both")
        case .jpg: return tr("仅 JPG", "JPG only")
        case .raw: return tr("仅 RAW", "RAW only")
        }
    }
    var keyHint: String {
        switch self {
        case .both: return "B"
        case .jpg: return "J"
        case .raw: return "R"
        }
    }
}

enum FormatKeyScope: String {
    case auto = "both"
    case jpg = "jpg"
    case raw = "raw"

    var label: String {
        switch self {
        case .auto: return tr("自动 · 改未定", "Auto · Undecided")
        case .jpg: return tr("仅改 JPG", "JPG only")
        case .raw: return tr("仅改 RAW", "RAW only")
        }
    }
}

// MARK: - Core Photo & Project Models

struct PhotoGPS: Codable, Equatable, Hashable {
    var lat: Double
    var lon: Double
    var alt: Double?

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }
}

struct PhotoAssign: Codable, Equatable {
    var preset: String?
    var at: Double?
    var moves: [[String]]?
    var labels: [String: String]?
    var slots: [String: Int]?
    var bytes: Int64?

    func moveDest(for kind: String) -> String? {
        moves?.first(where: { $0.count >= 2 && $0[0] == kind })?[1]
    }

    func moveLabel(for kind: String) -> String? {
        if let l = labels?[kind], !l.isEmpty { return l }
        if let dest = moveDest(for: kind) {
            return URL(fileURLWithPath: dest).lastPathComponent
        }
        return nil
    }

    func moveSlot(for kind: String) -> Int? {
        slots?[kind]
    }
}

struct PhotoCheck: Codable, Equatable {
    var flag: String
    var why: String?
    var level: String?
    var score: Double?
    var at: Double?

    var isSure: Bool {
        flag == "dark" || flag == "blown" || flag == "empty"
    }

    var label: String {
        switch flag {
        case "dark": return tr("过暗", "Too dark")
        case "blown": return tr("过曝", "Overexposed")
        case "empty": return tr("无内容", "Blank")
        case "soft": return tr("可能失焦", "Soft focus")
        case "shake": return tr("可能手抖", "Camera shake")
        case "softer": return tr("连拍偏软", "Soft in burst")
        default: return flag
        }
    }
}

struct ItemMoveLog: Codable, Equatable {
    var op: String?
    var at: Double?
    var preset: String?
    var dest: String?
    var slot: String?
    var kinds: [String]?
    var deduplicated: Bool?
}

enum PhotoTimeScope: String, CaseIterable, Identifiable {
    case all, d7, d30, d90, year

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: tr("全部", "All")
        case .d7: tr("近 7 天", "7 days")
        case .d30: tr("近 30 天", "30 days")
        case .d90: tr("近 90 天", "90 days")
        case .year: tr("今年", "This year")
        }
    }

    func cutoffDate(from now: Date = Date()) -> Date? {
        let calendar = Calendar.current
        switch self {
        case .all: return nil
        case .d7: return calendar.date(byAdding: .day, value: -7, to: now)
        case .d30: return calendar.date(byAdding: .day, value: -30, to: now)
        case .d90: return calendar.date(byAdding: .day, value: -90, to: now)
        case .year: return calendar.dateInterval(of: .year, for: now)?.start
        }
    }
}

struct PhotoMeta: Codable, Equatable {
    var is_live, is_favorite, is_screenshot, is_burst, is_hdr, in_cloud: Bool?
    var albums: [String]?
    var shot_at: Double?
    var camera: String?
    var burst_id: String?
}

struct StagedPhotoAlbum: Codable, Equatable, Identifiable {
    var slot: Int
    var id: String
    var name: String
}

struct SyncedPhotoAlbum: Codable, Equatable, Identifiable {
    var id: String
    var name: String
}

struct PhotoItem: Codable, Equatable, Identifiable {
    var id: String
    var stem: String
    var rel: String
    var day: String
    var trash: [String]
    var kept: Bool
    var gps: PhotoGPS?
    var assign: PhotoAssign?
    var check: PhotoCheck?
    var jpg: Int
    var raw: Int
    var video: Int
    var sidecar: Int
    var jpg_ext: String
    var raw_ext: String
    var jpg_path: String?
    var raw_path: String?
    var preview_path: String?
    var photo_exts: [String]?
    var size: Int64
    var jpg_size: Int64
    var raw_size: Int64
    var mtime: Double
    var status: String
    var log: [ItemMoveLog]
    var prev: String
    var photo_meta: PhotoMeta?
    var photo_albums: [StagedPhotoAlbum]?
    var synced_albums: [SyncedPhotoAlbum]?
    var photo_fav: Bool?
    var synced_fav: Bool?

    var effectiveFavorite: Bool { photo_fav ?? synced_fav ?? photo_meta?.is_favorite ?? false }
    var hasPendingFavoriteChange: Bool { photo_fav != nil }
    var isLiveMedia: Bool { photo_meta?.is_live == true }
    var isScreenshotMedia: Bool { photo_meta?.is_screenshot == true }

    var friendlyPhotoTitle: String {
        guard let timestamp = photo_meta?.shot_at ?? (mtime > 0 ? mtime : nil) else { return stem }
        return StudioFormat.photoTitle.string(from: Date(timeIntervalSince1970: timestamp))
    }

    func albumMembership(id: String) -> (staged: Bool, synced: Bool) {
        ((photo_albums ?? []).contains { $0.id == id },
         (synced_albums ?? []).contains { $0.id == id } || (photo_meta?.albums ?? []).contains(id))
    }

    var isGone: Bool { status == "gone" }
    var hasJpgLane: Bool { jpg > 0 || video > 0 }

    func localPreviewPath(which: String = "") -> String? {
        if which == "raw", let p = raw_path, !p.isEmpty { return p }
        if which == "jpg", let p = jpg_path, !p.isEmpty { return p }
        if let p = preview_path, !p.isEmpty { return p }
        if let p = jpg_path, !p.isEmpty { return p }
        if let p = raw_path, !p.isEmpty { return p }
        return nil
    }
    var hasRawLane: Bool { raw > 0 }

    var isDecided: Bool {
        if isGone || kept { return true }
        if trash.isEmpty && (!(photo_albums ?? []).isEmpty || !(synced_albums ?? []).isEmpty) {
            return true
        }
        var decided = Set<String>()
        for k in trash {
            decided.insert(k == "video" ? "jpg" : k)
        }
        for m in assign?.moves ?? [] where !m.isEmpty {
            decided.insert(m[0] == "video" ? "jpg" : m[0])
        }
        var required: [String] = []
        if hasJpgLane { required.append("jpg") }
        if hasRawLane { required.append("raw") }
        return !required.isEmpty && required.allSatisfy { decided.contains($0) }
    }

    var hasAnyDecision: Bool {
        kept || !trash.isEmpty || !(assign?.moves ?? []).isEmpty || !log.isEmpty
            || !(photo_albums ?? []).isEmpty || !(synced_albums ?? []).isEmpty || hasPendingFavoriteChange
    }

    enum LaneState: Equatable {
        case absent
        case todo
        case assigned(label: String, slot: Int?)
        case trashed
        case moved(label: String)
        case kept

        var isKept: Bool {
            switch self {
            case .assigned, .moved, .kept: return true
            case .absent, .todo, .trashed: return false
            }
        }
    }

    func laneState(for kind: String) -> LaneState {
        let present = (kind == "jpg") ? hasJpgLane : hasRawLane
        if !present {
            if let last = log.last(where: { ($0.kinds ?? []).contains(kind) || (kind == "jpg" && ($0.kinds ?? []).contains("video")) }) {
                return .moved(label: last.preset ?? last.slot ?? tr("已搬运", "Moved"))
            }
            return .absent
        }
        if kept { return .kept }
        if trash.contains(kind) || (kind == "jpg" && trash.contains("video")) {
            return .trashed
        }
        if let label = assign?.moveLabel(for: kind) {
            return .assigned(label: label, slot: assign?.moveSlot(for: kind))
        }
        return .todo
    }

    var fateBucket: FateBucket {
        let j = laneState(for: "jpg")
        let r = laneState(for: "raw")
        guard j.isKept || r.isKept else { return .all }
        if j == .todo { return .jpgLeft }
        if r == .todo { return .rawLeft }
        return .both
    }
}

// MARK: - Config, Volumes, Slots & Stats

struct VolumeInfo: Codable, Equatable, Identifiable {
    var name: String
    var path: String
    var is_card: Bool
    var total: Int64
    var free: Int64
    var id: String { path }

    var freeRatio: Double {
        guard total > 0 else { return 0 }
        return max(0, min(1, Double(free) / Double(total)))
    }
}

struct DestinationSlot: Codable, Equatable, Identifiable {
    var slot: Int
    var name: String
    var path: String
    var scope: String
    var available: Bool
    var writable: Bool
    var id: Int { slot }

    var scopeWord: String {
        switch scope {
        case "jpg": return tr("仅 JPG", "JPG only")
        case "raw": return tr("仅 RAW", "RAW only")
        default: return tr("两者", "Both")
        }
    }
}

struct ArchiveRootSlot: Codable, Equatable, Identifiable {
    var slot: Int
    var name: String
    var path: String
    var available: Bool
    var id: Int { slot }
}

struct PhotoAlbumSlot: Codable, Equatable, Identifiable {
    var id: String
    var name: String
}

struct PhotoBatchConfig: Codable, Equatable {
    var album_id: String?
    var album_name: String?
    var path: String?
    var last_asset_id: String?
    var head_asset_id: String?
    var refresh_anchor_id: String?
    var refresh_after_id: String?
    var refresh_pending: Bool?
    var batch_start: Int?
    var batch_count: Int?
    var batch_size: Int?
    var next_offset: Int?
    var total: Int?
    var has_more: Bool?
    var refill_at: Int?
    var time_scope: String?
    var local_only: Bool?
    var skipped_cloud: Int?
}

struct AppConfig: Codable, Equatable {
    var source: String?
    var source_kind: String?
    var source_name: String?
    var photo_batch: PhotoBatchConfig?
    var photo_batches: [String: PhotoBatchConfig]?
    var photo_album_slots: [PhotoAlbumSlot?]?
    var scope: String?
    var auto_advance: Bool?
    var view: String?
    var sort: String?
    var filter: String?
    var move_sidecars: Bool?
    var overview_group: String?
    var day_range: [String]?
    var recent_sources: [String]?
    var recent_destinations: [String]?
    var place_radius: Int?
}

struct ConfigUpdateResponse: Codable {
    var ok: Bool
    var error: String?
    var config: AppConfig?
}

struct PendingDestSummary: Codable, Equatable, Identifiable {
    var name: String
    var path: String
    var groups: Int
    var files: Int
    var bytes: Int64
    var id: String { path }
}

struct PendingSummary: Codable, Equatable {
    var groups: Int
    var files: Int
    var bytes: Int64
    var destinations: [PendingDestSummary]?

    static let empty = PendingSummary(groups: 0, files: 0, bytes: 0, destinations: [])
}

struct TrashSummary: Codable, Equatable {
    var groups: Int
    var files: Int
    var bytes: Int64

    static let empty = TrashSummary(groups: 0, files: 0, bytes: 0)
}

struct ActionSummary: Codable, Equatable {
    var moved: Int
    var deleted: Int
    var freed: Int64
    var can_undo: Bool

    static let empty = ActionSummary(moved: 0, deleted: 0, freed: 0, can_undo: false)
}

struct DiskInfo: Codable, Equatable {
    var free: Int64?
    var total: Int64?

    var freeBytes: Int64 { free ?? 0 }
    var totalBytes: Int64 { total ?? 0 }
    var freeRatio: Double {
        guard totalBytes > 0 else { return 0 }
        return max(0, min(1, Double(freeBytes) / Double(totalBytes)))
    }
    var isTight: Bool { totalBytes > 0 && freeRatio < 0.12 }
}

struct ScanStats: Codable, Equatable {
    var files: Int?
    var bytes: Int64?
    var dirs: Int?
    var skipped: Int?
    var items: Int?
    var days: Int?
}

struct RouteLane: Codable, Equatable, Identifiable {
    var name: String
    var slot: Int
    var kind: String
    var id: String { name }
}

struct RoutesData: Codable, Equatable {
    var lanes: [RouteLane]
    var points: [[Double]]
}

struct CardLedgerStats: Codable, Equatable {
    var filed: Int?
    var purged: Int?
    var kept: Int?
    var freed: Int64?
    var checked: Int?
    var sessions: Int?
    var first: Double?
}

struct ArchiveProjectStats: Codable, Equatable {
    var trash_items: Int?
    var filed_items: Int?
    var assigned_items: Int?
    var destinations: Int?
    var events: Int?
    var checked: Int?
    var freed: Int64?
    var sessions: Int?
    var trend: [[Double]]?
    var routes: RoutesData?
    var started: Double?
    var updated: Double?
    var card: CardLedgerStats?
}

// MARK: - API Responses

struct StateResponse: Codable {
    var ok: Bool
    var photo_pending: PhotoPendingSummary?
    var photos_cache_bytes: Int64?
    var config: AppConfig
    var root: String
    var pending: PendingSummary
    var stats: ScanStats
    var summary: ActionSummary
    var trash: TrashSummary
    var cache_bytes: Int64
    var volumes: [VolumeInfo]
    var destinations: [DestinationSlot?]
    var archive_roots: [ArchiveRootSlot?]
    var saved_at: Double
    var archive: ArchiveProjectStats
    var disk: DiskInfo
}

struct ScanResponse: Codable {
    var ok: Bool
    var photo_pending: PhotoPendingSummary?
    var photos_cache_bytes: Int64?
    var error: String?
    var missing: Bool?
    var items: [PhotoItem]?
    var stats: ScanStats?
    var pending: PendingSummary?
    var root: String?
    var source_kind: String?
    var source_name: String?
    var disk: DiskInfo?
    var summary: ActionSummary?
    var trash: TrashSummary?
    var destinations: [DestinationSlot?]?
    var archive_roots: [ArchiveRootSlot?]?
    var saved_at: Double?
    var archive: ArchiveProjectStats?
}

struct ActionRecord: Codable, Equatable {
    var op: String?
    var preset: String?
    var stem: String?
    var at: Double?
    var bytes: Int64?
    var human: String?
    var kinds: [String]?
    var slot: Int?
    var event_id: String?
    var undoable: Bool?
    var dest: String?
}

struct ActionResponse: Codable {
    var ok: Bool
    var photo_pending: PhotoPendingSummary?
    var photos_cache_bytes: Int64?
    var error: String?
    var record: ActionRecord?
    var pending: PendingSummary?
    var item: PhotoItem?
    var stats: ScanStats?
    var summary: ActionSummary?
    var trash: TrashSummary?
    var archive: ArchiveProjectStats?
    var disk: DiskInfo?
}

struct ExifData: Codable, Equatable {
    var camera: String?
    var lens: String?
    var shutter: String?
    var aperture: String?
    var iso: String?
    var focal: String?
    var ev: String?
    var shot_at: String?
    var orientation: Int?
    var dimensions: String?
    var px_w: Int?
    var px_h: Int?

    var chips: [String] {
        [focal, aperture, shutter, iso, ev].compactMap { $0 }.filter { !$0.isEmpty }
    }

    var rows: [(String, String)] {
        var out: [(String, String)] = []
        if let v = camera, !v.isEmpty { out.append((tr("相机", "Camera"), v)) }
        if let v = lens, !v.isEmpty { out.append((tr("镜头", "Lens"), v)) }
        if let v = focal, !v.isEmpty { out.append((tr("焦距", "Focal length"), v)) }
        if let v = aperture, !v.isEmpty { out.append((tr("光圈", "Aperture"), v)) }
        if let v = shutter, !v.isEmpty { out.append((tr("快门", "Shutter"), v)) }
        if let v = iso, !v.isEmpty { out.append((tr("感光度", "ISO"), v)) }
        if let v = ev, !v.isEmpty { out.append((tr("曝光补偿", "Exposure bias"), v)) }
        if let v = dimensions, !v.isEmpty { out.append((tr("尺寸", "Dimensions"), v)) }
        if let v = shot_at, !v.isEmpty { out.append((tr("拍摄时间", "Captured"), v)) }
        return out
    }
}

struct ExifFileRow: Codable, Equatable, Identifiable {
    var name: String
    var kind: String
    var size: Int64
    var human: String
    var path: String
    var id: String { path }
}

struct ExifResponse: Codable {
    var ok: Bool
    var exif: ExifData
    var files: [ExifFileRow]
    var dir: String
    var stem: String
}

// MARK: - Dupe / Archive Models

struct DupeMatchRow: Codable, Equatable, Identifiable {
    var folder: String
    var slot: Int?
    var name: String
    var path: String
    var kind: String
    var ext: String
    var size: Int64
    var match: String
    var id: String { path }
}

struct DupeItemHit: Codable, Equatable {
    var state: String
    var hits: [DupeMatchRow]
    var folders: [String]
    var filed: [String]
    var clash: [String]
    var kin: [String]
    var all_filed: Bool
}

struct DupeStats: Codable, Equatable {
    var items: Int
    var filed: Int
    var clash: Int
    var kin: Int
    var bytes: Int64
    var human: String
}

struct ArchivedReportResponse: Codable {
    var ok: Bool
    var ready: Bool
    var hits: [String: DupeItemHit]
    var stats: DupeStats
    var files: Int
    var truncated: Bool
    var at: Double
}

struct ArchivedCleanupFailure: Codable, Equatable, Identifiable {
    var stem: String
    var error: String
    var id: String { stem + "|" + error }
}

struct ArchivedCleanupResponse: Codable {
    var ok: Bool
    var error: String?
    var groups: Int?
    var files: Int?
    var bytes: Int64?
    var human: String?
    var skipped: Int?
    var failed: [ArchivedCleanupFailure]?
    var event_id: String?
    var items: [PhotoItem]?
    var pending: PendingSummary?
    var trash: TrashSummary?
    var summary: ActionSummary?
    var archive: ArchiveProjectStats?
    var disk: DiskInfo?
}

// MARK: - Save & Conflicts

struct SaveConflictItem: Codable, Equatable, Identifiable {
    var stem: String
    var name: String
    var kind: String
    var destination: String
    var destination_path: String
    var size: Int64
    var human: String
    var identical: Bool
    var same_path: Bool
    var reusable: Bool
    var id: String { destination_path + "/" + name }
}

struct SaveConflictsSummary: Codable, Equatable {
    var count: Int
    var identical: Int
    var reusable: Int
    var different: Int
    var items: [SaveConflictItem]
}

struct SaveConflictsResponse: Codable {
    var ok: Bool
    var pending: PendingSummary
    var conflicts: SaveConflictsSummary
}

struct SaveResponse: Codable {
    var ok: Bool
    var error: String?
    var saved: Int?
    var groups: Int?
    var bytes: Int64?
    var human: String?
    var failed: [ArchivedCleanupFailure]?
    var skipped: Int?
    var deduplicated: Int?
    var renamed: Int?
    var items: [PhotoItem]?
    var pending: PendingSummary?
    var trash: TrashSummary?
    var summary: ActionSummary?
    var archive: ArchiveProjectStats?
    var disk: DiskInfo?
}

// MARK: - Trash View Models

struct TrashRow: Codable, Equatable, Identifiable {
    var id: String
    var stem: String
    var day: String
    var kinds: [String]
    var bytes: Int64
    var at: Double
    var human: String
    var files: [String]
}

struct TrashListResponse: Codable {
    var revision: String
    var ok: Bool
    var items: [TrashRow]
    var stats: TrashSummary
    var human: String
}

struct TrashConfirmResponse: Codable {
    var ok: Bool
    var photo_pending: PhotoPendingSummary?
    var photos_cache_bytes: Int64?
    var error: String?
    var removed: Int?
    var groups: Int?
    var bytes: Int64?
    var human: String?
    var failed: [ArchivedCleanupFailure]?
    var items: [PhotoItem]?
    var trash: TrashSummary?
    var summary: ActionSummary?
    var archive: ArchiveProjectStats?
    var disk: DiskInfo?
}

struct PhotoAssetRef: Codable, Equatable {
    var key: String
    var id: String
}

struct PhotoSyncFavPlan: Codable, Equatable {
    var count: Int
    var item_ids: [String]
    var assets: [PhotoAssetRef]

    static let empty = Self(count: 0, item_ids: [], assets: [])
}

struct PhotoSyncAlbumPlan: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var slot: Int?
    var count: Int
    var item_ids: [String]
    var assets: [PhotoAssetRef]
}

struct PhotoPendingSummary: Codable, Equatable {
    var groups: Int
    var albums: [PhotoSyncAlbumPlan]
    var fav_on: PhotoSyncFavPlan
    var fav_off: PhotoSyncFavPlan

    static let empty = Self(groups: 0, albums: [], fav_on: .empty, fav_off: .empty)
}

struct PhotoRescanResponse: Codable {
    var ok: Bool
    var items: [PhotoItem]
    var stats: ScanStats?
    var photo_pending: PhotoPendingSummary
    var trash: TrashSummary?
    var pending: PendingSummary?
    var summary: ActionSummary?
    var archive: ArchiveProjectStats?
    var disk: DiskInfo?
    var photos_cache_bytes: Int64?
}

struct PhotoCommitSyncResponse: Codable {
    var ok: Bool
    var groups: Int
    var items: [PhotoItem]
    var photo_pending: PhotoPendingSummary
    var trash: TrashSummary?
    var summary: ActionSummary?
    var archive: ArchiveProjectStats?
}

struct CacheClearResponse: Codable {
    var ok: Bool
    var cache_bytes: Int64
    var photos_cache_bytes: Int64
    var freed_photos_bytes: Int64
}

struct TrashPhotoAssetsResponse: Codable {
    var ok: Bool
    var error: String?
    var files: Int?
    var assets: [PhotoAssetRef]?
    var partial_assets: Int?
    var unlinked_groups: Int?
}

struct PhotoAssetIdentitiesResponse: Codable {
    var ok: Bool
    var error: String?
    var assets: [PhotoAssetRef]?
    var unlinked_items: [String]?
    var requested_items: Int?
}

// MARK: - Inspect Models

struct InspectRow: Codable, Equatable, Identifiable {
    var id: String
    var stem: String
    var day: String
    var flag: String
    var level: String
    var why: String
    var score: Double
    var sure: Bool
    var bytes: Int64
    var human: String
    var kinds: [String]
}

struct SimilarMember: Codable, Equatable, Identifiable {
    var id: String
    var stem: String
    var day: String
    var bytes: Int64
    var human: String
    var trash: [String]
    var kinds: [String]
    var flag: String?
    var score: Double?
}

struct SimilarGroup: Codable, Equatable, Identifiable {
    var ids: [String]
    var items: [SimilarMember]
    var day: String
    var kind: String?
    var similarity: Int?
    var reason: String?
    var extra: Int
    var extra_bytes: Int64
    var extra_human: String
    var id: String { ids.joined(separator: "-") }
    var isDuplicate: Bool { kind == "duplicate" }
}

struct InspectListStats: Codable, Equatable {
    var total: Int
    var sure: Int
    var soft: Int
    var bytes: Int64
    var sim_groups: Int
    var sim_extra: Int
    var sim_bytes: Int64
    var sim_human: String
}

struct InspectListResponse: Codable, Equatable {
    var ok: Bool
    var items: [InspectRow]
    var labels: [String: String]
    var groups: [SimilarGroup]
    var stats: InspectListStats
    var checked: Int
    var uninspected: Int?
    var total_live: Int?
    var engine: String?
    var failed: Int?
    var photos_only: Bool?
    var human: String
}

struct InspectStatusResponse: Codable, Equatable {
    var ok: Bool?
    var running: Bool
    var done: Int
    var total: Int
    var error: String
    var counts: [String: Int]?
    var groups: Int?
    var uninspected: Int?
    var failed: Int?
    var engine: String?
    var finished_at: Double?
    var flagged: Int?
    var sure: Int?
}

// MARK: - Places Models

struct PlaceCluster: Codable, Equatable, Identifiable {
    var idx: Int
    var lat: Double
    var lon: Double
    var count: Int
    var span: Int
    var first: Double?
    var last: Double?
    var name: String?
    var city: String?
    var ids: [String]
    var id: Int { idx }

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    var displayName: String {
        if let n = name, !n.isEmpty { return n }
        return String(format: "%.3f, %.3f", lat, lon)
    }
}

struct PlacesResponse: Codable {
    var ok: Bool
    var places: [PlaceCluster]
    var radius: Int
    var with_gps: Int
    var total: Int
}

// MARK: - History Models

struct HistoryDailyRow: Codable, Equatable, Identifiable {
    var day: String
    var filed: Int
    var purged: Int
    var kept: Int?
    var freed: Int64?
    var checked: Int?
    var sessions: Int?
    var total: Int?
    var id: String { day }
}

struct HistoryShootDay: Codable, Equatable, Identifiable {
    var day: String
    var total: Int
    var filed: Int
    var trash: Int
    var done: Int
    var left: Int
    var pct: Int
    var id: String { day }
}

struct HistoryCardProgress: Codable, Equatable {
    var total: Int
    var filed: Int
    var trash: Int
    var done: Int
    var left: Int
    var pct: Int
    var days: [HistoryShootDay]
}

struct HistoryCard: Codable, Equatable, Identifiable {
    var key: String
    var root: String
    var label: String
    var first: Double?
    var last: Double?
    var sessions: Int?
    var filed: Int
    var purged: Int
    var kept: Int?
    var freed: Int64
    var checked: Int?
    var total: Int
    var human: String?
    var current: Bool?
    var active_days: Int?
    var daily: [HistoryDailyRow]?
    var progress: HistoryCardProgress?
    var id: String { key }
}

struct HistoryTotals: Codable, Equatable {
    var filed: Int
    var purged: Int
    var kept: Int
    var freed: Int64
    var checked: Int
    var cards: Int
    var sessions: Int
    var total: Int
    var human: String?
}

struct HistoryResponse: Codable {
    var ok: Bool
    var started: Double
    var totals: HistoryTotals
    var cards: [HistoryCard]
    var series: [HistoryDailyRow]
    var active_days: Int
}

// MARK: - Log Models

struct LogMember: Codable, Equatable, Identifiable {
    var id: String
    var stem: String
    var stableId: String { id.isEmpty ? stem : id }
}

struct LogEvent: Codable, Equatable, Identifiable {
    var id: String?
    var t: Double
    var operation: String
    var item_id: String?
    var stem: String?
    var day: String?
    var preset: String?
    var kinds: [String]?
    var dests: [String]?
    var bytes: Int64?
    var human: String?
    var slot: Int?
    var groups: Int?
    var files: Int?
    var failed: Int?
    var skipped: Int?
    var deduplicated: Int?
    var source: String?
    var target: String?
    var target_op: String?
    var undone: Bool?
    var undone_at: Double?
    var can_undo: Bool?
    var previewable: Bool?
    var members: [LogMember]?
    var member_total: Int?
    var items: Int?
    var flagged: Int?

    private enum CodingKeys: String, CodingKey {
        case operation = "op"
        case id, t, item_id, stem, day
        case preset, kinds, dests, bytes, human, slot
        case groups, files, failed, skipped, deduplicated, source
        case target, target_op, undone, undone_at, can_undo, previewable
        case members, member_total, items, flagged
    }

    // The existing log view uses op for its category filters.
    var op: String {
        switch operation {
        case "photo_album", "photo_sync": "assign"
        case "photo_fav": "keep"
        case "photo_reset": "unassign"
        default: operation
        }
    }

    var stableId: String {
        if let id, !id.isEmpty { return id }
        return "\(operation)-\(t)-\(stem ?? "")"
    }

    var dayKey: String {
        let date = Date(timeIntervalSince1970: t)
        return StudioFormat.dayKey.string(from: date)
    }

    var shortTime: String {
        let date = Date(timeIntervalSince1970: t)
        return StudioFormat.timeHM.string(from: date)
    }

    var titleText: String {
        switch operation {
        case "assign":
            let k = (kinds ?? []).map { $0.uppercased() }.joined(separator: "+")
            return tr("归类\(k.isEmpty ? "" : " " + k) → \(preset ?? tr("文件夹", "Folder"))", "Assign\(k.isEmpty ? "" : " " + k) → \(preset ?? tr("文件夹", "Folder"))")
        case "photo_album": return tr("相册归类 · \(preset ?? tr("相册", "Album"))", "Add to album · \(preset ?? tr("相册", "Album"))")
        case "photo_fav": return tr("收藏标记", "Favorite")
        case "photo_reset": return tr("重置照片标记", "Reset flags")
        case "photo_sync": return tr("同步系统照片（\(groups ?? 0) 张）", "Sync Photos (\(groups ?? 0))")
        case "unassign": return tr("取消归类", "Unassign")
        case "assign_clear": return tr("清空暂存归类（\(groups ?? 0) 组）", "Clear assignments (\(groups ?? 0, noun: "group"))")
        case "trash":
            if source == "inspect" { return tr("预检排入待删（\(groups ?? 0) 组）", "Queue from scan (\(groups ?? 0, noun: "group"))") }
            if source == "archived" { return tr("已归档副本排入待删（\(groups ?? 0) 组）", "Queue archived copies (\(groups ?? 0, noun: "group"))") }
            let k = (kinds ?? []).map { $0.uppercased() }.joined(separator: "+")
            return tr("排入待删\(k.isEmpty ? "" : " " + k)", "Queue for deletion\(k.isEmpty ? "" : " " + k)")
        case "untrash": return tr("移出待删", "Remove from queue")
        case "trash_clear": return tr("清空待删清单（\(groups ?? 0) 组）", "Clear queue (\(groups ?? 0, noun: "group"))")
        case "keep": return tr("标记保留", "Keep")
        case "unkeep": return tr("取消保留", "Unmark")
        case "save": return tr("保存搬运 \(groups ?? 0) 组 / \(files ?? 0) 文件", "Save \(groups ?? 0, noun: "group") / \(files ?? 0, noun: "file")")
        case "purge":
            if source == "trash" { return tr("移入废纸篓 \(files ?? 0) 个文件", "Move \(files ?? 0, noun: "file") to Trash") }
            if source == "photos" { return tr("移入最近删除 \(groups ?? 0) 组", "Move \(groups ?? 0, noun: "group") to Recently Deleted") }
            return tr("永久删除 \(groups ?? 0) 组 / \(files ?? 0) 文件", "Delete \(groups ?? 0, noun: "group") / \(files ?? 0, noun: "file") permanently")
        case "undo": return tr("撤销\(target_op ?? tr("操作", "Action"))", "Undo \(target_op ?? tr("操作", "Action"))")
        case "inspect": return tr("预检扫描 \(items ?? 0) 组（标记 \(flagged ?? 0)）", "Scan \(items ?? 0, noun: "group") (\(flagged ?? 0) flagged)")
        case "open": return tr("打开来源（\(items ?? 0) 组）", "Open source (\(items ?? 0, noun: "group"))")
        default: return operation
        }
    }

    var tone: String {
        switch operation {
        case "assign", "save", "keep", "photo_album", "photo_fav", "photo_sync": return "filed"
        case "photo_reset": return "neutral"
        case "trash", "purge": return "danger"
        case "inspect": return "amber"
        default: return "neutral"
        }
    }
}

struct LogListResponse: Codable {
    var ok: Bool
    var events: [LogEvent]
    var total: Int
    var started: Double
    var sessions: Int
}

struct UndoResponse: Codable {
    var ok: Bool
    var photo_pending: PhotoPendingSummary?
    var photos_cache_bytes: Int64?
    var error: String?
    var message: String?
    var items: [PhotoItem]?
    var item: PhotoItem?
    var pending: PendingSummary?
    var trash: TrashSummary?
    var summary: ActionSummary?
    var archive: ArchiveProjectStats?
    var disk: DiskInfo?
}

struct DestinationsUpdateResponse: Codable {
    var ok: Bool
    var error: String?
    var destinations: [DestinationSlot?]?
    var recent_destinations: [String]?
}

struct ArchiveRootsUpdateResponse: Codable {
    var ok: Bool
    var error: String?
    var archive_roots: [ArchiveRootSlot?]?
}

struct SimpleOKResponse: Codable {
    var ok: Bool
    var error: String?
    var cache_bytes: Int64?
    var items: [PhotoItem]?
    var pending: PendingSummary?
    var trash: TrashSummary?
    var summary: ActionSummary?
}

// MARK: - Formatting & Helpers

enum StudioFormat {
    static var photoTitle: DateFormatter { LanguagePreferences.shared.english ? englishTitle : chineseTitle }
    private static let englishTitle = makeTitle(true)
    private static let chineseTitle = makeTitle(false)
    private static func makeTitle(_ english: Bool) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: english ? "en_US" : "zh_CN")
        formatter.dateFormat = english ? "MMM d, HH:mm" : "M月d日 HH:mm"
        return formatter
    }

    static let dayKey: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    static let timeHM: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    static let fullDateTime: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    static func bytes(_ n: Int64) -> String {
        if n <= 0 { return "0 B" }
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = Double(n)
        var i = 0
        while value >= 1024 && i < units.count - 1 {
            value /= 1024
            i += 1
        }
        return i == 0 ? "\(Int(value)) B" : String(format: "%.1f %@", value, units[i])
    }

    static func displayDay(_ day: String) -> String {
        day == "未知日期" ? tr("未知日期", "Unknown date") : day
    }

    static func shortDay(_ day: String) -> String {
        let parts = day.split(separator: "-")
        guard parts.count == 3 else { return displayDay(day) }
        return "\(Int(parts[1]) ?? 0)/\(Int(parts[2]) ?? 0)"
    }

    static func shortPath(_ path: String, keep: Int = 2) -> String {
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count > keep else { return path }
        return "…/" + parts.suffix(keep).joined(separator: "/")
    }
}

// MARK: - Toast & Recent Entry

struct StudioToast: Identifiable, Equatable {
    let id = UUID()
    var text: String
    var kind: Kind
    var showUndo: Bool

    enum Kind { case ok, err, info }
}

struct RecentDecision: Identifiable, Equatable {
    let id = UUID()
    var itemId: String
    var stem: String
    var text: String
    var kind: String
    var time: String
}

struct FormatCountRow: Identifiable, Equatable {
    var name: String
    var count: Int
    var id: String { name }
}

struct DiskOverviewSnapshot: Equatable {
    var title: String
    var photos: Int
    var groups: Int
    var videos: Int
    var totalCapacity: String
    var freeText: String
    var freeRatio: Double
    var isTight: Bool
    var formats: [FormatCountRow]
}

