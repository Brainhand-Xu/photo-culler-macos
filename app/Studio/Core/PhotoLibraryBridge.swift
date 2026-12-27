import Cocoa
import Photos
import PhotosUI
import SwiftUI

// MARK: - Native PhotoKit Types

struct NativePhotoAlbum: Identifiable, Equatable {
    var id: String
    var name: String
    var count: Int
    var kind: String   // library | smart | album
    var symbol: String = "rectangle.stack.fill"
}

struct PhotoBatchResult {
    var path: String
    var name: String
    var assets: Int
    var files: Int
    var failed: Int
    var batchStart: Int
    var nextOffset: Int
    var totalAssets: Int
    var firstAssetID: String
    var lastAssetID: String
    var hasMore: Bool
    var append: Bool
    var refreshAnchorID: String = ""
    var refreshAfterID: String = ""
    var hasMoreNew: Bool = false
    var skippedCloud: Int = 0
}

enum PhotoBridgeError: LocalizedError {
    case message(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .message(let m): return m
        case .cancelled: return tr("已取消读取系统照片", "Photos import canceled")
        }
    }
}

private struct PhotoResourceJob {
    let date: Date?
    let resource: PHAssetResource
    let destination: URL
}

private struct PhotoAssetSelection: RandomAccessCollection {
    let result: PHFetchResult<PHAsset>
    var filteredIndices: [Int]? = nil

    var startIndex: Int { 0 }
    var endIndex: Int { filteredIndices?.count ?? result.count }

    subscript(index: Int) -> PHAsset {
        result.object(at: filteredIndices?[index] ?? index)
    }
}

private struct PhotoExportResult {
    var assets = 0
    var files = 0
    var failed = 0
    var skippedCloud = 0
}

private final class PhotoCloudProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var active: [UUID: Double] = [:]
    private let report: @Sendable (Double?) -> Void

    init(report: @escaping @Sendable (Double?) -> Void) {
        self.report = report
    }

    func update(_ id: UUID, progress: Double?) {
        lock.lock()
        defer { lock.unlock() }
        if let progress {
            guard progress.isFinite else { return }
            active[id] = min(1, max(0, progress))
        } else if active.removeValue(forKey: id) == nil {
            return
        }
        report(active.isEmpty ? nil : active.values.reduce(0, +) / Double(active.count))
    }
}

// MARK: - Native PhotoKit Bridge (Direct Swift, Zero WebView)

final class PhotoLibraryBridge: @unchecked Sendable {
    static let shared = PhotoLibraryBridge()

    private let lock = NSLock()
    private var importing = false
    private var cancelled = false

    func cancelImport() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    private func beginImport() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if importing { return false }
        importing = true
        cancelled = false
        return true
    }

    private func endImport() {
        lock.lock()
        importing = false
        lock.unlock()
    }

    private func isCancelled() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    private func ensureAccess() async throws {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status == .authorized || status == .limited { return }
        if status == .notDetermined {
            let next = await withCheckedContinuation { cont in
                PHPhotoLibrary.requestAuthorization(for: .readWrite) { cont.resume(returning: $0) }
            }
            if next == .authorized || next == .limited { return }
        }
        throw PhotoBridgeError.message(tr("没有获得照片图库读取权限。请在系统设置 → 隐私与安全性 → 照片中允许照片筛查器访问。", "Allow Photo Culler to access Photos in System Settings → Privacy & Security → Photos."))
    }

    private func photoFetchOptions(timeScope: PhotoTimeScope = .all) -> PHFetchOptions {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        if let cutoff = timeScope.cutoffDate(), let predicate = options.predicate {
            options.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                predicate, NSPredicate(format: "creationDate >= %@", cutoff as NSDate)
            ])
        }
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        return options
    }

    func stablePhotoID(_ value: String) -> String {
        var hash: UInt64 = 1469598103934665603
        for byte in value.utf8 { hash = (hash ^ UInt64(byte)) &* 1099511628211 }
        return String(format: "%016llx", hash)
    }

    private func safePhotoFilename(_ value: String, fallback: String) -> String {
        let clean = value.replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? fallback : clean
    }

    private func originalResources(_ asset: PHAsset) -> [PHAssetResource] {
        let resources = PHAssetResource.assetResources(for: asset)
        let adjusted = resources.filter { $0.type == .fullSizePhoto }
        let originals = resources.filter { $0.type == .photo }
        let alternates = resources.filter { $0.type == .alternatePhoto }
        // Edited photos in Apple Photos store their rendered color and HDR adjustments in .fullSizePhoto.
        if !adjusted.isEmpty { return adjusted + alternates }
        if !originals.isEmpty || !alternates.isEmpty { return originals + alternates }
        return []
    }

    private func fetchPhotoAssets(_ identifier: String, timeScope: PhotoTimeScope) -> PhotoAssetSelection? {
        let options = photoFetchOptions(timeScope: timeScope)
        let fetched: PHFetchResult<PHAsset>
        if identifier == "__all__" || identifier == "__unfiled__" {
            fetched = PHAsset.fetchAssets(with: options)
        } else {
            let collections = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [identifier], options: nil)
            guard let collection = collections.firstObject else { return nil }
            fetched = PHAsset.fetchAssets(in: collection, options: options)
        }
        guard identifier == "__unfiled__" else { return PhotoAssetSelection(result: fetched) }
        let filed = filedPhotoIDs(options: options)
        var indices: [Int] = []
        fetched.enumerateObjects { asset, index, _ in
            if !filed.contains(asset.localIdentifier) { indices.append(index) }
        }
        return PhotoAssetSelection(result: fetched, filteredIndices: indices)
    }

    private func filedPhotoIDs(options: PHFetchOptions) -> Set<String> {
        var ids = Set<String>()
        let collections = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
        collections.enumerateObjects { collection, _, _ in
            PHAsset.fetchAssets(in: collection, options: options).enumerateObjects { asset, _, _ in
                ids.insert(asset.localIdentifier)
            }
        }
        return ids
    }

    // MARK: Albums

    func fetchAlbums(timeScope: PhotoTimeScope = .all) async throws -> [NativePhotoAlbum] {
        try await ensureAccess()
        let options = photoFetchOptions(timeScope: timeScope)
        let all = PHAsset.fetchAssets(with: options)
        var albums = [NativePhotoAlbum(id: "__all__", name: tr("所有照片", "All Photos"), count: all.count,
                                       kind: "library", symbol: "photo.on.rectangle.angled")]
        let filed = filedPhotoIDs(options: options)
        var unfiled = 0
        all.enumerateObjects { asset, _, _ in
            if !filed.contains(asset.localIdentifier) { unfiled += 1 }
        }
        if unfiled > 0 {
            albums.append(NativePhotoAlbum(id: "__unfiled__", name: tr("未归入相册", "Not in an Album"), count: unfiled,
                                          kind: "smart", symbol: "tray.full"))
        }

        let smartKinds: [(PHAssetCollectionSubtype, String, String)] = [
            (.smartAlbumRecentlyAdded, tr("最近项目", "Recents"), "clock.arrow.circlepath"),
            (.smartAlbumFavorites, tr("个人收藏", "Favorites"), "heart.fill"),
            (.smartAlbumScreenshots, tr("截屏", "Screenshots"), "camera.viewfinder"),
            (.smartAlbumLivePhotos, tr("实况照片", "Live Photos"), "livephoto"),
            (.smartAlbumBursts, tr("连拍快照", "Bursts"), "square.stack.3d.forward.dottedline"),
            (.smartAlbumSelfPortraits, tr("自拍", "Selfies"), "person.crop.square"),
            (.smartAlbumDepthEffect, tr("人像", "Portraits"), "camera.aperture"),
            (.smartAlbumRAW, tr("RAW 原片", "RAW Photos"), "r.square.on.square"),
        ]
        for (subtype, name, symbol) in smartKinds {
            let found = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: subtype, options: nil)
            guard let collection = found.firstObject else { continue }
            let count = PHAsset.fetchAssets(in: collection, options: options).count
            if count > 0 {
                albums.append(NativePhotoAlbum(id: collection.localIdentifier, name: name,
                                               count: count, kind: "smart", symbol: symbol))
            }
        }

        var userAlbums: [NativePhotoAlbum] = []
        let found = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
        found.enumerateObjects { collection, _, _ in
            let count = PHAsset.fetchAssets(in: collection, options: options).count
            if count > 0 {
                userAlbums.append(NativePhotoAlbum(id: collection.localIdentifier,
                                                   name: collection.localizedTitle ?? tr("未命名相册", "Untitled Album"),
                                                   count: count, kind: "album"))
            }
        }
        albums.append(contentsOf: userAlbums.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        })
        return albums
    }

    func fetchEditableAlbums() async throws -> [NativePhotoAlbum] {
        try await ensureAccess()
        return await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let options = self.photoFetchOptions()
                var albums: [NativePhotoAlbum] = []
                let found = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
                found.enumerateObjects { collection, _, _ in
                    guard collection.canPerform(.addContent) else { return }
                    let count = PHAsset.fetchAssets(in: collection, options: options).count
                    albums.append(NativePhotoAlbum(id: collection.localIdentifier,
                                                   name: collection.localizedTitle ?? tr("未命名相册", "Untitled Album"),
                                                   count: count, kind: "album"))
                }
                albums.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                cont.resume(returning: albums)
            }
        }
    }

    func createAlbum(title: String) async throws -> NativePhotoAlbum {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty, cleanTitle.count <= 80 else {
            throw PhotoBridgeError.message(tr("请输入 1–80 个字符的相册名称。", "Use 1–80 characters for the album name."))
        }
        try await ensureAccess()
        return try await withCheckedThrowingContinuation { cont in
            var placeholderID = ""
            PHPhotoLibrary.shared().performChanges({
                let req = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: cleanTitle)
                placeholderID = req.placeholderForCreatedAssetCollection.localIdentifier
            }) { success, error in
                if success && !placeholderID.isEmpty {
                    cont.resume(returning: NativePhotoAlbum(id: placeholderID, name: cleanTitle, count: 0, kind: "album"))
                } else {
                    cont.resume(throwing: PhotoBridgeError.message(error?.localizedDescription ?? tr("无法创建相册。", "Could not create album.")))
                }
            }
        }
    }

    // MARK: Import / Rebuild / Refresh

    func importAlbum(identifier: String, name: String, offset: Int = 0, limit: Int = 100,
                     afterIdentifier: String = "", rootPath: String = "",
                     timeScope: PhotoTimeScope = .all, localOnly: Bool = false,
                     onCloudProgress: @escaping @Sendable (Double?) -> Void = { _ in },
                     onProgress: @escaping @Sendable (Int, Int, String) -> Void) async throws -> PhotoBatchResult {
        try await ensureAccess()
        guard beginImport() else { throw PhotoBridgeError.message(tr("另一个照片图库导入仍在进行中。", "Another Photos import is running.")) }
        defer { endImport() }

        guard let fetched = fetchPhotoAssets(identifier, timeScope: timeScope) else {
            throw PhotoBridgeError.message(tr("找不到这个相册，可能已经被移除。", "Album not found. It may have been removed."))
        }
        let totalAssets = fetched.count
        let cursor = fetched.firstIndex { $0.localIdentifier == afterIdentifier }
        let fallbackStart = !rootPath.isEmpty && !afterIdentifier.isEmpty ? 0 : max(0, min(offset, totalAssets))
        let start = cursor.map { $0 + 1 } ?? fallbackStart
        let batchLimit = max(1, min(limit, 100))
        let fm = FileManager.default
        guard let cache = fm.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            throw PhotoBridgeError.message(tr("无法创建照片图库工作区。", "Could not create a Photos workspace."))
        }
        let albumRoot = cache.appendingPathComponent("PhotoCullerPublic/Photos/" + stablePhotoID(identifier),
                                                     isDirectory: true).standardizedFileURL
        let appending = !rootPath.isEmpty
        let root: URL
        if appending {
            let candidate = URL(fileURLWithPath: rootPath, isDirectory: true).standardizedFileURL
            guard candidate.path.hasPrefix(albumRoot.path + "/") else {
                throw PhotoBridgeError.message(tr("照片工作区位置不安全，已停止继续读取。", "Unsafe workspace. Import stopped."))
            }
            root = candidate
        } else {
            root = albumRoot.appendingPathComponent("batch-\(UUID().uuidString)", isDirectory: true)
        }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)

        let seen = appending ? Set((try? fm.contentsOfDirectory(atPath: root.path)) ?? []) : []
        let indices = Array(fetched.indices[start...].lazy.filter { index in
            !appending || !seen.contains(self.stablePhotoID(fetched[index].localIdentifier))
        }.prefix(batchLimit + 1))
        let selected = indices.prefix(batchLimit)
        let assets = selected.map { fetched[$0] }
        let hasMore = indices.count > assets.count
        let nextOffset = selected.last.map { $0 + 1 } ?? start
        let firstAssetID = assets.first?.localIdentifier ?? ""
        let lastAssetID = assets.last?.localIdentifier ?? afterIdentifier
        let jobs = try buildJobs(assets: assets, root: root)
        if assets.isEmpty {
            return PhotoBatchResult(path: root.path, name: name, assets: 0, files: 0, failed: 0,
                                    batchStart: start, nextOffset: nextOffset, totalAssets: totalAssets,
                                    firstAssetID: firstAssetID, lastAssetID: lastAssetID, hasMore: false, append: appending)
        }
        let exported = try await runJobs(jobs, localOnly: localOnly,
                                         onCloudProgress: onCloudProgress, onProgress: onProgress)
        return PhotoBatchResult(path: root.path, name: name, assets: exported.assets,
                                files: exported.files, failed: exported.failed,
                                batchStart: start, nextOffset: nextOffset, totalAssets: totalAssets,
                                firstAssetID: firstAssetID, lastAssetID: lastAssetID,
                                hasMore: hasMore, append: appending, skippedCloud: exported.skippedCloud)
    }

    func rebuildAlbum(identifier: String, name: String, rootPath: String,
                      headIdentifier: String, lastIdentifier: String,
                      batchStart: Int, batchCount: Int,
                      timeScope: PhotoTimeScope = .all, localOnly: Bool = false,
                      onCloudProgress: @escaping @Sendable (Double?) -> Void = { _ in },
                      onProgress: @escaping @Sendable (Int, Int, String) -> Void) async throws -> PhotoBatchResult {
        try await ensureAccess()
        guard beginImport() else { throw PhotoBridgeError.message(tr("另一个照片图库导入仍在进行中。", "Another Photos import is running.")) }
        defer { endImport() }

        let fm = FileManager.default
        guard let cache = fm.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            throw PhotoBridgeError.message(tr("无法创建照片图库工作区。", "Could not create a Photos workspace."))
        }
        let albumRoot = cache.appendingPathComponent("PhotoCullerPublic/Photos/" + stablePhotoID(identifier),
                                                     isDirectory: true).standardizedFileURL
        let root = URL(fileURLWithPath: rootPath, isDirectory: true).standardizedFileURL
        guard root.path.hasPrefix(albumRoot.path + "/") else {
            throw PhotoBridgeError.message(tr("照片工作区位置不安全，已停止重新读取。", "Unsafe workspace. Reload stopped."))
        }
        guard let fetched = fetchPhotoAssets(identifier, timeScope: timeScope) else {
            throw PhotoBridgeError.message(tr("找不到这个相册，可能已经被移除。", "Album not found. It may have been removed."))
        }
        let totalAssets = fetched.count
        var start = max(0, min(batchStart, max(0, totalAssets - 1)))
        if let head = fetched.firstIndex(where: { $0.localIdentifier == headIdentifier }) {
            start = head
        }
        let lastIndex = fetched.firstIndex { $0.localIdentifier == lastIdentifier }
        let end = lastIndex.map { $0 + 1 } ?? (start + min(max(0, batchCount), totalAssets - start))
        guard start < end else { throw PhotoBridgeError.message(tr("上一批照片已不在相册里，请重新选择相册。", "The last batch is no longer in the album. Choose the album again.")) }
        guard end - start <= 1000 else { throw PhotoBridgeError.message(tr("这一批照片太多，无法自动恢复，请重新选择相册。", "Batch too large to restore. Choose the album again.")) }

        let assets = Array(fetched[start..<end])
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let jobs = try buildJobs(assets: assets, root: root)
        let exported = try await runJobs(jobs, localOnly: localOnly,
                                         onCloudProgress: onCloudProgress, onProgress: onProgress)
        return PhotoBatchResult(path: root.path, name: name, assets: exported.assets,
                                files: exported.files, failed: exported.failed,
                                batchStart: start, nextOffset: end, totalAssets: totalAssets,
                                firstAssetID: assets.first?.localIdentifier ?? "",
                                lastAssetID: assets.last?.localIdentifier ?? "",
                                hasMore: false, append: false, skippedCloud: exported.skippedCloud)
    }

    func refreshAlbumHead(identifier: String, name: String, rootPath: String,
                          anchorIdentifier: String, afterIdentifier: String,
                          timeScope: PhotoTimeScope = .all, localOnly: Bool = false,
                          onCloudProgress: @escaping @Sendable (Double?) -> Void = { _ in },
                          onProgress: @escaping @Sendable (Int, Int, String) -> Void) async throws -> PhotoBatchResult {
        try await ensureAccess()
        guard beginImport() else { throw PhotoBridgeError.message(tr("正在读取系统照片", "Reading Photos")) }
        defer { endImport() }

        let fm = FileManager.default
        guard let cache = fm.urls(for: .cachesDirectory, in: .userDomainMask).first,
              let fetched = fetchPhotoAssets(identifier, timeScope: timeScope) else {
            throw PhotoBridgeError.message(tr("无法检查系统相册的新照片。", "Could not check for new photos."))
        }
        let allowed = cache.appendingPathComponent("PhotoCullerPublic/Photos", isDirectory: true).standardizedFileURL.path + "/"
        let root = URL(fileURLWithPath: rootPath, isDirectory: true).standardizedFileURL
        guard root.path.hasPrefix(allowed) else {
            throw PhotoBridgeError.message(tr("照片工作区位置不安全，已停止刷新。", "Unsafe workspace. Refresh stopped."))
        }
        let existingKeys = Set((try? fm.contentsOfDirectory(atPath: root.path)) ?? [])
        let anchor = fetched.firstIndex { asset in
            !anchorIdentifier.isEmpty
                ? asset.localIdentifier == anchorIdentifier
                : existingKeys.contains(stablePhotoID(asset.localIdentifier))
        }
        guard let anchor else {
            throw PhotoBridgeError.message(tr("无法定位当前批次的起点，请重新选择相册。", "Could not locate this batch. Choose the album again."))
        }
        let anchorID = fetched[anchor].localIdentifier
        let start = fetched.firstIndex { $0.localIdentifier == afterIdentifier }.map { $0 + 1 } ?? 0
        let end = min(anchor, start + 100)
        let assets = start < end ? Array(fetched[start..<end]) : []
        let firstID = fetched.first?.localIdentifier ?? anchorID
        let lastID = assets.last?.localIdentifier ?? afterIdentifier
        if assets.isEmpty {
            return PhotoBatchResult(path: root.path, name: name, assets: 0, files: 0, failed: 0,
                                    batchStart: start, nextOffset: end, totalAssets: fetched.count,
                                    firstAssetID: firstID, lastAssetID: lastID, hasMore: false, append: true,
                                    refreshAnchorID: anchorID, refreshAfterID: lastID, hasMoreNew: false)
        }
        let jobs = try buildJobs(assets: assets, root: root)
        let exported = try await runJobs(jobs, localOnly: localOnly,
                                         onCloudProgress: onCloudProgress, onProgress: onProgress)
        return PhotoBatchResult(path: root.path, name: name, assets: exported.assets,
                                files: exported.files, failed: exported.failed,
                                batchStart: start, nextOffset: end, totalAssets: fetched.count,
                                firstAssetID: firstID, lastAssetID: lastID, hasMore: end < anchor, append: true,
                                refreshAnchorID: anchorID, refreshAfterID: lastID, hasMoreNew: end < anchor,
                                skippedCloud: exported.skippedCloud)
    }

    private func buildJobs(assets: [PHAsset], root: URL) throws -> [[PhotoResourceJob]] {
        let fm = FileManager.default
        var jobs: [[PhotoResourceJob]] = []
        for asset in assets {
            let resources = originalResources(asset)
            guard !resources.isEmpty else { continue }
            let assetDirectory = root.appendingPathComponent(stablePhotoID(asset.localIdentifier), isDirectory: true)
            try fm.createDirectory(at: assetDirectory, withIntermediateDirectories: true)
            try asset.localIdentifier.write(
                to: assetDirectory.appendingPathComponent(".photoculler-asset-id"),
                atomically: true, encoding: .utf8)
            let collections = PHAssetCollection.fetchAssetCollectionsContaining(asset, with: .album, options: nil)
            var albums: [String] = []
            collections.enumerateObjects { collection, _, _ in albums.append(collection.localIdentifier) }
            let meta = PhotoMeta(
                is_live: asset.mediaSubtypes.contains(.photoLive),
                is_favorite: asset.isFavorite,
                is_screenshot: asset.mediaSubtypes.contains(.photoScreenshot),
                is_burst: asset.representsBurst || asset.burstIdentifier != nil,
                is_hdr: asset.mediaSubtypes.contains(.photoHDR),
                albums: albums, shot_at: asset.creationDate?.timeIntervalSince1970,
                burst_id: asset.burstIdentifier
            )
            let data = try JSONEncoder().encode(meta)
            try data.write(to: assetDirectory.appendingPathComponent(".photoculler-meta.json"), options: .atomic)
            let primaryStem: String? = PHAssetResource.assetResources(for: asset)
                .first(where: { $0.type == .photo })
                .map { (safePhotoFilename($0.originalFilename, fallback: "") as NSString).deletingPathExtension }
                .flatMap { $0.isEmpty ? nil : $0 }
            var used: Set<String> = []
            var assetJobs: [PhotoResourceJob] = []
            for (index, resource) in resources.enumerated() {
                var filename = safePhotoFilename(resource.originalFilename, fallback: "照片-\(index + 1)")
                let rawExt = (filename as NSString).pathExtension
                if resource.type == .fullSizePhoto, let primaryStem {
                    filename = rawExt.isEmpty ? primaryStem : "\(primaryStem).\(rawExt)"
                }
                let ext = (filename as NSString).pathExtension
                let stem = (filename as NSString).deletingPathExtension
                var suffix = 2
                while !used.insert(filename.lowercased()).inserted {
                    filename = ext.isEmpty ? "\(stem)-\(suffix)" : "\(stem)-\(suffix).\(ext)"
                    suffix += 1
                }
                assetJobs.append(PhotoResourceJob(date: asset.creationDate, resource: resource,
                                                  destination: assetDirectory.appendingPathComponent(filename)))
            }
            jobs.append(assetJobs)
        }
        return jobs
    }

    private func runJobs(_ jobs: [[PhotoResourceJob]], localOnly: Bool,
                         onCloudProgress: @escaping @Sendable (Double?) -> Void,
                         onProgress: @escaping @Sendable (Int, Int, String) -> Void) async throws -> PhotoExportResult {
        let cloud = PhotoCloudProgress(report: onCloudProgress)
        let result = await withTaskGroup(of: (PhotoExportResult, String).self) { group in
            var queued = jobs.makeIterator()
            for _ in 0..<min(4, jobs.count) {
                if let next = queued.next() {
                    group.addTask { await self.exportAsset(next, localOnly: localOnly, cloud: cloud) }
                }
            }
            var result = PhotoExportResult()
            var done = 0
            while let (asset, name) = await group.next() {
                result.assets += asset.assets
                result.files += asset.files
                result.failed += asset.failed
                result.skippedCloud += asset.skippedCloud
                done += 1
                onProgress(done, jobs.count, name)
                if let next = queued.next() {
                    group.addTask { await self.exportAsset(next, localOnly: localOnly, cloud: cloud) }
                }
            }
            return result
        }
        if isCancelled() { throw PhotoBridgeError.cancelled }
        return result
    }

    private func exportAsset(_ jobs: [PhotoResourceJob], localOnly: Bool,
                             cloud: PhotoCloudProgress) async -> (PhotoExportResult, String) {
        let fm = FileManager.default
        var result = PhotoExportResult()
        var written: [URL] = []
        for job in jobs {
            if isCancelled() { break }
            if let size = (try? fm.attributesOfItem(atPath: job.destination.path)[.size]) as? NSNumber,
               size.int64Value > 0 {
                result.files += 1
                continue
            }
            let requestID = UUID()
            let temp = job.destination.deletingLastPathComponent()
                .appendingPathComponent(".export-\(requestID.uuidString)")
            let opts = PHAssetResourceRequestOptions()
            opts.isNetworkAccessAllowed = !localOnly
            if !localOnly {
                opts.progressHandler = { cloud.update(requestID, progress: $0) }
            }
            let error: Error? = await withCheckedContinuation { cont in
                PHAssetResourceManager.default().writeData(for: job.resource, toFile: temp, options: opts) {
                    cloud.update(requestID, progress: nil)
                    cont.resume(returning: $0)
                }
            }
            if let error = error as NSError? {
                try? fm.removeItem(at: temp)
                if localOnly && error.domain == PHPhotosErrorDomain && error.code == PHPhotosError.Code.networkAccessRequired.rawValue {
                    result.skippedCloud = 1
                    break
                }
                result.failed += 1
                continue
            }
            do {
                if fm.fileExists(atPath: job.destination.path) {
                    try fm.removeItem(at: job.destination)
                }
                try fm.moveItem(at: temp, to: job.destination)
                written.append(job.destination)
                result.files += 1
                if let date = job.date {
                    try? fm.setAttributes([.creationDate: date, .modificationDate: date],
                                          ofItemAtPath: job.destination.path)
                }
            } catch {
                result.failed += 1
                try? fm.removeItem(at: temp)
            }
        }
        if result.skippedCloud > 0 {
            for file in written { try? fm.removeItem(at: file) }
            result.files -= written.count
        }
        result.assets = result.files > 0 ? 1 : 0
        if result.files == 0, let directory = jobs.first?.destination.deletingLastPathComponent(),
           let contents = try? fm.contentsOfDirectory(atPath: directory.path),
           contents.allSatisfy({ $0 == ".photoculler-meta.json" || $0 == ".photoculler-asset-id" }) {
            try? fm.removeItem(at: directory)
        }
        return (result, jobs.first?.resource.originalFilename ?? "")
    }

    // MARK: Asset Resolution, Album Add, Delete & Live Photo

    func resolveAssets(_ refs: [PhotoAssetRef]) -> (assets: [PHAsset], missing: Int) {
        let requested = refs.filter { !$0.id.isEmpty || !$0.key.isEmpty }
        guard !requested.isEmpty else { return ([], refs.count) }

        var found: [String: PHAsset] = [:]
        let directIDs = Array(Set(requested.map(\.id).filter { !$0.isEmpty }))
        if !directIDs.isEmpty {
            let direct = PHAsset.fetchAssets(withLocalIdentifiers: directIDs, options: nil)
            direct.enumerateObjects { asset, _, _ in
                let key = self.stablePhotoID(asset.localIdentifier)
                if requested.contains(where: { $0.id == asset.localIdentifier && ($0.key.isEmpty || $0.key == key) }) {
                    found[asset.localIdentifier] = asset
                }
            }
        }
        let requestedKeys = Set(requested.map(\.key).filter { !$0.isEmpty })
        var resolvedKeys = Set(found.values.map { stablePhotoID($0.localIdentifier) })
        let unresolvedKeys = requestedKeys.subtracting(resolvedKeys)
        if !unresolvedKeys.isEmpty {
            let all = PHAsset.fetchAssets(with: photoFetchOptions())
            all.enumerateObjects { asset, _, stop in
                let key = self.stablePhotoID(asset.localIdentifier)
                if unresolvedKeys.contains(key) {
                    found[asset.localIdentifier] = asset
                    resolvedKeys.insert(key)
                    if unresolvedKeys.isSubset(of: resolvedKeys) { stop.pointee = true }
                }
            }
        }
        let missing = requested.filter { entry in
            if !entry.id.isEmpty && found[entry.id] != nil { return false }
            return entry.key.isEmpty || !resolvedKeys.contains(entry.key)
        }
        return (Array(found.values), missing.count)
    }

    func addAssets(_ refs: [PhotoAssetRef], toAlbum albumID: String) async throws -> String {
        try await ensureAccess()
        return try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let collections = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [albumID], options: nil)
                guard let album = collections.firstObject, album.canPerform(.addContent) else {
                    cont.resume(throwing: PhotoBridgeError.message(tr("这个相册已不存在或不允许加入照片，请重新选择。", "Album missing or read-only. Choose another album.")))
                    return
                }
                let resolved = self.resolveAssets(refs)
                guard resolved.missing == 0, !resolved.assets.isEmpty else {
                    cont.resume(throwing: PhotoBridgeError.message(tr("有 \(resolved.missing) 张照片无法在系统图库中重新定位，未执行归类。", "Could not locate \(resolved.missing, noun: "photo"). No assignments made.")))
                    return
                }
                PHPhotoLibrary.shared().performChanges({
                    let req = PHAssetCollectionChangeRequest(for: album)
                    req?.addAssets(resolved.assets as NSArray)
                }) { success, error in
                    if success {
                        cont.resume(returning: album.localizedTitle ?? tr("未命名相册", "Untitled Album"))
                    } else {
                        cont.resume(throwing: PhotoBridgeError.message(error?.localizedDescription ?? tr("无法把照片加入相册。", "Could not add photos to album.")))
                    }
                }
            }
        }
    }

    func performPhotoSync(albumAdds: [(albumID: String, refs: [PhotoAssetRef])],
                          favOn: [PhotoAssetRef], favOff: [PhotoAssetRef]) async throws {
        try await ensureAccess()

        func requireAssets(_ refs: [PhotoAssetRef]) throws -> [PHAsset] {
            let resolved = resolveAssets(refs)
            guard resolved.missing == 0 else {
                throw PhotoBridgeError.message(tr("有 \(resolved.missing) 张照片无法在系统图库中重新定位。", "Could not locate \(resolved.missing, noun: "photo") in the library."))
            }
            return resolved.assets
        }

        let additions = try albumAdds.map { entry in
            let collections = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [entry.albumID], options: nil)
            guard let album = collections.firstObject, album.canPerform(.addContent) else {
                throw PhotoBridgeError.message(tr("目标相册已不存在或不允许加入照片。", "Destination album missing or read-only."))
            }
            let assets = try requireAssets(entry.refs)
            let existing = PHAsset.fetchAssets(in: album, options: photoFetchOptions())
            var memberIDs = Set<String>()
            existing.enumerateObjects { asset, _, _ in memberIDs.insert(asset.localIdentifier) }
            return (album, assets.filter { !memberIDs.contains($0.localIdentifier) })
        }
        let on = try requireAssets(favOn).filter { !$0.isFavorite }
        let off = try requireAssets(favOff).filter { $0.isFavorite }
        guard (on + off).allSatisfy({ $0.canPerform(.properties) }) else {
            throw PhotoBridgeError.message(tr("有照片不允许修改收藏状态。", "Some photos cannot be marked as favorites."))
        }
        guard !on.isEmpty || !off.isEmpty || additions.contains(where: { !$0.1.isEmpty }) else { return }
        try await PHPhotoLibrary.shared().performChanges {
            for (album, assets) in additions where !assets.isEmpty {
                PHAssetCollectionChangeRequest(for: album)?.addAssets(assets as NSArray)
            }
            for asset in on { PHAssetChangeRequest(for: asset).isFavorite = true }
            for asset in off { PHAssetChangeRequest(for: asset).isFavorite = false }
        }
    }

    func deleteAssets(_ refs: [PhotoAssetRef]) async throws -> Int {
        try await ensureAccess()
        return try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let resolved = self.resolveAssets(refs)
                guard resolved.missing == 0, !resolved.assets.isEmpty else {
                    cont.resume(throwing: PhotoBridgeError.message(tr("有 \(resolved.missing) 张照片无法在系统图库中重新定位，未执行删除。", "Could not locate \(resolved.missing, noun: "photo"). Nothing deleted.")))
                    return
                }
                let count = resolved.assets.count
                PHPhotoLibrary.shared().performChanges({
                    PHAssetChangeRequest.deleteAssets(resolved.assets as NSArray)
                }) { success, error in
                    if success { cont.resume(returning: count) }
                    else { cont.resume(throwing: PhotoBridgeError.message(error?.localizedDescription ?? tr("系统相册取消了删除。", "Deletion canceled in Photos."))) }
                }
            }
        }
    }

    func checkIsLivePhoto(ref: PhotoAssetRef) async -> Bool {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited else { return false }
        return await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let resolved = self.resolveAssets([ref])
                let isLive = resolved.missing == 0 && (resolved.assets.first?.mediaSubtypes.contains(.photoLive) ?? false)
                cont.resume(returning: isLive)
            }
        }
    }

    func fetchLivePhoto(ref: PhotoAssetRef, targetSize: CGSize, localOnly: Bool = false) async -> PHLivePhoto? {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited else { return nil }
        let resolved = await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                cont.resume(returning: self.resolveAssets([ref]))
            }
        }
        guard resolved.missing == 0, let asset = resolved.assets.first,
              asset.mediaSubtypes.contains(.photoLive) else { return nil }

        return await withCheckedContinuation { cont in
            var resumed = false
            let opts = PHLivePhotoRequestOptions()
            opts.isNetworkAccessAllowed = !localOnly
            opts.deliveryMode = .highQualityFormat
            PHImageManager.default().requestLivePhoto(for: asset, targetSize: targetSize,
                                                      contentMode: .aspectFit, options: opts) { photo, info in
                if (info?[PHImageResultIsDegradedKey] as? Bool) == true { return }
                guard !resumed else { return }
                resumed = true
                cont.resume(returning: photo)
            }
        }
    }
}

// MARK: - SwiftUI Live Photo Overlay

struct LivePhotoPlayerRepresentable: NSViewRepresentable {
    let livePhoto: PHLivePhoto

    func makeNSView(context: Context) -> PHLivePhotoView {
        let v = PHLivePhotoView()
        v.contentMode = .aspectFit
        v.isMuted = false
        v.livePhoto = livePhoto
        v.startPlayback(with: .full)
        return v
    }

    func updateNSView(_ nsView: PHLivePhotoView, context: Context) {
        if nsView.livePhoto !== livePhoto {
            nsView.livePhoto = livePhoto
            nsView.startPlayback(with: .full)
        }
    }

    static func dismantleNSView(_ nsView: PHLivePhotoView, coordinator: ()) {
        nsView.stopPlayback()
        nsView.livePhoto = nil
    }
}
