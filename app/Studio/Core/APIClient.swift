import Cocoa
import Foundation
import ImageIO

// MARK: - API Errors

struct APIError: LocalizedError {
    let message: String
    let statusCode: Int
    let missing: Bool

    var errorDescription: String? { message }
}

// MARK: - Local HTTP API Client

actor APIClient {
    private var baseURL: URL?
    private var token: String = ""
    private let session: URLSession

    init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 120
        cfg.httpMaximumConnectionsPerHost = 12
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: cfg)
    }

    func configure(from urlString: String) -> Bool {
        guard let comps = URLComponents(string: urlString.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = comps.scheme, let host = comps.host, let port = comps.port, scheme == "http", host == "127.0.0.1" else {
            return false
        }
        let tok = comps.queryItems?.first(where: { $0.name == "t" })?.value ?? ""
        var base = URLComponents()
        base.scheme = scheme
        base.host = host
        base.port = port
        guard let url = base.url, !tok.isEmpty else { return false }
        self.baseURL = url
        self.token = tok
        return true
    }

    func previewURL(itemId: String, size: String, rev: String, which: String = "") -> URL? {
        guard let baseURL else { return nil }
        var comps = URLComponents(url: baseURL.appendingPathComponent("api/preview"), resolvingAgainstBaseURL: false)
        var items = [
            URLQueryItem(name: "id", value: itemId),
            URLQueryItem(name: "size", value: size),
        ]
        if !rev.isEmpty { items.append(URLQueryItem(name: "v", value: rev)) }
        if !which.isEmpty { items.append(URLQueryItem(name: "which", value: which)) }
        comps?.queryItems = items
        return comps?.url
    }

    func logPreviewURL(eventId: String, size: String = "peek", member: String = "") -> URL? {
        guard let baseURL else { return nil }
        var comps = URLComponents(url: baseURL.appendingPathComponent("api/log/preview"), resolvingAgainstBaseURL: false)
        var items = [
            URLQueryItem(name: "event_id", value: eventId),
            URLQueryItem(name: "size", value: size),
        ]
        if !member.isEmpty { items.append(URLQueryItem(name: "member", value: member)) }
        comps?.queryItems = items
        return comps?.url
    }

    func get<T: Decodable>(_ path: String, query: [String: String] = [:]) async throws -> T {
        guard let baseURL else { throw APIError(message: tr("本地服务尚未就绪", "Local service is not ready"), statusCode: 0, missing: false) }
        var comps = URLComponents(url: baseURL.appendingPathComponent(path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))),
                                  resolvingAgainstBaseURL: false)
        if !query.isEmpty {
            comps?.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = comps?.url else { throw APIError(message: tr("请求地址无效", "Invalid request URL"), statusCode: 0, missing: false) }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue(token, forHTTPHeaderField: "X-Token")
        return try await execute(req)
    }

    func post<T: Decodable>(_ path: String, body: [String: Any] = [:]) async throws -> T {
        guard let baseURL else { throw APIError(message: tr("本地服务尚未就绪", "Local service is not ready"), statusCode: 0, missing: false) }
        let url = baseURL.appendingPathComponent(path.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(token, forHTTPHeaderField: "X-Token")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try await execute(req)
    }

    func postRaw(_ path: String, body: [String: Any] = [:]) async {
        guard let baseURL else { return }
        let url = baseURL.appendingPathComponent(path.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(token, forHTTPHeaderField: "X-Token")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        _ = try? await session.data(for: req)
    }

    func fetchImageData(from url: URL) async throws -> Data {
        var req = URLRequest(url: url)
        req.setValue(token, forHTTPHeaderField: "X-Token")
        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw APIError(message: tr("图片加载失败 (\(http.statusCode))", "Could not load image (\(http.statusCode))"), statusCode: http.statusCode, missing: false)
        }
        return data
    }

    private func execute<T: Decodable>(_ req: URLRequest) async throws -> T {
        let (data, resp) = try await session.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if !(200..<300).contains(status) {
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let msg = (obj["error"] as? String) ?? "HTTP \(status)"
                let missing = (obj["missing"] as? Bool) == true
                throw APIError(message: ServiceText.display(msg), statusCode: status, missing: missing)
            }
            throw APIError(message: tr("服务返回错误 (HTTP \(status))", "Service error (HTTP \(status))"), statusCode: status, missing: false)
        }
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let ok = obj["ok"] as? Bool, ok == false {
            let msg = (obj["error"] as? String) ?? tr("操作失败", "Action failed")
            let missing = (obj["missing"] as? Bool) == true
            throw APIError(message: ServiceText.display(msg), statusCode: status, missing: missing)
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw APIError(message: tr("响应解析失败：\(error.localizedDescription)", "Could not read response: \(error.localizedDescription)"), statusCode: status, missing: false)
        }
    }
}

// MARK: - High-Performance Native HDR Image Decoder, Priority Scheduler & Cache

enum StudioDecodePriority: Int, Comparable, Sendable {
    case prefetchThumb = 0
    case prefetchView = 10
    case visibleThumb = 20
    case activeView = 30

    static func < (lhs: StudioDecodePriority, rhs: StudioDecodePriority) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

final class StudioDecodedImage: @unchecked Sendable {
    let cgImage: CGImage
    let headroom: Float
    let costBytes: Int

    var isHDR: Bool { headroom > 1.05 }

    init(cgImage: CGImage) {
        self.cgImage = cgImage
        self.headroom = cgImage.contentHeadroom
        self.costBytes = max(1, cgImage.bytesPerRow * cgImage.height)
    }
}

/// Bounds concurrent ImageIO / network decodes so scrolling grids or rapid arrow-key
/// flips never saturate the media engine or starve the active HDR stage photo.
actor StudioDecodeScheduler {
    static let shared = StudioDecodeScheduler()

    private struct Waiter {
        let id: UUID
        let key: String
        var priority: StudioDecodePriority
        let continuation: CheckedContinuation<Bool, Never>
    }

    private let maxConcurrent = 3
    private let maxActiveBurst = 4
    private var running = 0
    private var waiters: [Waiter] = []

    nonisolated func run<T: Sendable>(key: String, priority: StudioDecodePriority,
                                      operation: @escaping @Sendable () async -> T?) async -> T? {
        guard await acquire(key: key, priority: priority) else { return nil }
        let result: T?
        if Task.isCancelled {
            result = nil
        } else {
            result = await operation()
        }
        await release()
        return result
    }

    func promote(key: String, to priority: StudioDecodePriority) {
        var changed = false
        for idx in waiters.indices where waiters[idx].key == key && waiters[idx].priority < priority {
            waiters[idx].priority = priority
            changed = true
        }
        guard changed else { return }
        waiters.sort { $0.priority > $1.priority }
        drainIfPossible()
    }

    private func acquire(key: String, priority: StudioDecodePriority) async -> Bool {
        if Task.isCancelled { return false }
        let limit = priority >= .activeView ? maxActiveBurst : maxConcurrent
        if running < limit {
            running += 1
            return true
        }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                if Task.isCancelled {
                    cont.resume(returning: false)
                    return
                }
                waiters.append(Waiter(id: id, key: key, priority: priority, continuation: cont))
                waiters.sort { $0.priority > $1.priority }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id: id) }
        }
    }

    private func cancelWaiter(id: UUID) {
        guard let idx = waiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = waiters.remove(at: idx)
        waiter.continuation.resume(returning: false)
    }

    private func release() {
        running = max(0, running - 1)
        drainIfPossible()
    }

    private func drainIfPossible() {
        while let next = waiters.first {
            let limit = next.priority >= .activeView ? maxActiveBurst : maxConcurrent
            guard running < limit else { break }
            waiters.removeFirst()
            running += 1
            next.continuation.resume(returning: true)
        }
    }
}

enum StudioImageDecoder {
    private static let directExtensions: Set<String> = [
        "heic", "heif", "hif", "jpg", "jpeg", "jpe", "png", "avif", "webp", "tif", "tiff", "jxl",
    ]
    private static let embeddedThumbExtensions: Set<String> = ["heic", "heif", "hif"]
    private static let hdrRawExtensions: Set<String> = ["dng"]

    static func maxPixelSize(for tier: String) -> Int {
        switch tier {
        case "thumb": return 260
        case "peek": return 960
        case "view": return 2560
        case "full": return 0
        default: return 2560
        }
    }

    static func prefersHDR(for tier: String) -> Bool {
        tier != "thumb"
    }

    static func isFastDirectExtension(path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        return directExtensions.contains(ext)
    }

    static func canDecodeDirectly(path: String, tier: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        if directExtensions.contains(ext) { return true }
        if hdrRawExtensions.contains(ext) && (tier == "view" || tier == "full") {
            return fileHasHDRMetadata(at: path)
        }
        return false
    }

    static func fileHasHDRMetadata(at path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return false }
        if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any],
           let headroom = props["Headroom"] as? NSNumber, headroom.doubleValue > 1.05 {
            return true
        }
        if CGImageSourceCopyAuxiliaryDataInfoAtIndex(src, 0, kCGImageAuxiliaryDataTypeHDRGainMap) != nil {
            return true
        }
        if CGImageSourceCopyAuxiliaryDataInfoAtIndex(src, 0, kCGImageAuxiliaryDataTypeISOGainMap) != nil {
            return true
        }
        return false
    }

    static func decodeFile(at path: String, tier: String) -> StudioDecodedImage? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let url = URL(fileURLWithPath: path)
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let ext = (path as NSString).pathExtension.lowercased()
        let allowEmbeddedThumb = tier == "thumb" && embeddedThumbExtensions.contains(ext)
        return decodeSource(
            src,
            maxSide: maxPixelSize(for: tier),
            preferHDR: prefersHDR(for: tier),
            allowEmbeddedThumb: allowEmbeddedThumb
        )
    }

    static func decodeData(_ data: Data, tier: String = "view") -> StudioDecodedImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        if prefersHDR(for: tier) {
            let hdrOpts: [CFString: Any] = [
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR,
            ]
            if let cg = CGImageSourceCreateImageAtIndex(src, 0, hdrOpts as CFDictionary) {
                return StudioDecodedImage(cgImage: cg)
            }
        }
        let sdrOpts: [CFString: Any] = [
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceDecodeRequest: kCGImageSourceDecodeToSDR,
        ]
        if let cg = CGImageSourceCreateImageAtIndex(src, 0, sdrOpts as CFDictionary) {
            return StudioDecodedImage(cgImage: cg)
        }
        if let cg = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) {
            return StudioDecodedImage(cgImage: cg)
        }
        return nil
    }

    private static func decodeSource(_ src: CGImageSource, maxSide: Int,
                                     preferHDR: Bool, allowEmbeddedThumb: Bool) -> StudioDecodedImage? {
        var targetSide = maxSide
        if targetSide <= 0,
           let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any] {
            let pw = (props[kCGImagePropertyPixelWidth as String] as? Int) ?? 0
            let ph = (props[kCGImagePropertyPixelHeight as String] as? Int) ?? 0
            targetSide = max(pw, ph)
        }
        if targetSide > 0 {
            var baseOpts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: targetSide,
            ]
            if allowEmbeddedThumb {
                baseOpts[kCGImageSourceCreateThumbnailFromImageIfAbsent] = true
            } else {
                baseOpts[kCGImageSourceCreateThumbnailFromImageAlways] = true
            }
            if preferHDR {
                var hdrOpts = baseOpts
                hdrOpts[kCGImageSourceDecodeRequest] = kCGImageSourceDecodeToHDR
                if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, hdrOpts as CFDictionary) {
                    return StudioDecodedImage(cgImage: cg)
                }
            }
            var sdrOpts = baseOpts
            sdrOpts[kCGImageSourceDecodeRequest] = kCGImageSourceDecodeToSDR
            if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, sdrOpts as CFDictionary) {
                return StudioDecodedImage(cgImage: cg)
            }
            if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, baseOpts as CFDictionary) {
                return StudioDecodedImage(cgImage: cg)
            }
        }
        if preferHDR {
            let fullHdrOpts: [CFString: Any] = [
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR,
            ]
            if let cg = CGImageSourceCreateImageAtIndex(src, 0, fullHdrOpts as CFDictionary) {
                return StudioDecodedImage(cgImage: cg)
            }
        }
        let fullSdrOpts: [CFString: Any] = [
            kCGImageSourceShouldCacheImmediately: true,
        ]
        if let cg = CGImageSourceCreateImageAtIndex(src, 0, fullSdrOpts as CFDictionary) {
            return StudioDecodedImage(cgImage: cg)
        }
        return nil
    }
}

@MainActor
final class StudioImageCache {
    static let shared = StudioImageCache()

    private struct InflightEntry {
        let task: Task<StudioDecodedImage?, Never>
        var priority: StudioDecodePriority
        var isPrefetchOnly: Bool
        var subscribers: Int
    }

    private let thumbCache: NSCache<NSString, StudioDecodedImage> = {
        let c = NSCache<NSString, StudioDecodedImage>()
        c.countLimit = 1000
        c.totalCostLimit = 160 * 1024 * 1024
        return c
    }()

    private let viewCache: NSCache<NSString, StudioDecodedImage> = {
        let c = NSCache<NSString, StudioDecodedImage>()
        c.countLimit = 28
        c.totalCostLimit = 380 * 1024 * 1024
        return c
    }()

    private var inflight: [String: InflightEntry] = [:]

    private func cache(for tier: String) -> NSCache<NSString, StudioDecodedImage> {
        tier == "thumb" ? thumbCache : viewCache
    }

    func cached(forKey key: String, tier: String) -> StudioDecodedImage? {
        cache(for: tier).object(forKey: key as NSString)
    }

    func cached(for url: URL, tier: String) -> StudioDecodedImage? {
        cached(forKey: url.absoluteString, tier: tier)
    }

    /// Cancels in-flight prefetch-only tasks that fell outside the active sliding window.
    func cancelPrefetches(keeping activeKeys: Set<String>) {
        let staleKeys = inflight.compactMap { key, entry in
            (entry.isPrefetchOnly && !activeKeys.contains(key)) ? key : nil
        }
        for key in staleKeys {
            inflight[key]?.task.cancel()
            inflight.removeValue(forKey: key)
        }
    }

    func load(localPath: String? = nil, url: URL? = nil, cacheKey: String? = nil,
              tier: String, client: APIClient,
              priority: StudioDecodePriority? = nil,
              urlProvider: (@Sendable () async -> URL?)? = nil) async -> StudioDecodedImage? {
        let effectivePriority = priority ?? ((tier == "view" || tier == "full") ? .activeView : .visibleThumb)
        let isPrefetch = effectivePriority <= .prefetchView
        let urlKey = url?.absoluteString
        let dedupKey = cacheKey ?? urlKey ?? (localPath.map { "file:\($0):\(tier)" } ?? "")
        guard !dedupKey.isEmpty else { return nil }

        if let cacheKey, let hit = cached(forKey: cacheKey, tier: tier) { return hit }
        if let urlKey, let hit = cached(forKey: urlKey, tier: tier) {
            if let cacheKey {
                cache(for: tier).setObject(hit, forKey: cacheKey as NSString, cost: hit.costBytes)
            }
            return hit
        }

        if var existing = inflight[dedupKey] {
            existing.subscribers += 1
            if !isPrefetch { existing.isPrefetchOnly = false }
            if effectivePriority > existing.priority {
                existing.priority = effectivePriority
                Task { await StudioDecodeScheduler.shared.promote(key: dedupKey, to: effectivePriority) }
            }
            inflight[dedupKey] = existing
            return await awaitSubscriber(key: dedupKey, task: existing.task)
        }

        let workTask = Task<StudioDecodedImage?, Never> {
            let decoded: StudioDecodedImage? = await StudioDecodeScheduler.shared.run(
                key: dedupKey,
                priority: effectivePriority
            ) {
                guard !Task.isCancelled else { return nil }
                if let localPath, !localPath.isEmpty,
                   StudioImageDecoder.canDecodeDirectly(path: localPath, tier: tier),
                   let direct = StudioImageDecoder.decodeFile(at: localPath, tier: tier) {
                    return direct
                }
                guard !Task.isCancelled else { return nil }
                let resolvedURL: URL?
                if let url {
                    resolvedURL = url
                } else if let urlProvider {
                    resolvedURL = await urlProvider()
                } else {
                    resolvedURL = nil
                }
                guard !Task.isCancelled, let resolvedURL,
                      let data = try? await client.fetchImageData(from: resolvedURL) else {
                    return nil
                }
                guard !Task.isCancelled else { return nil }
                return StudioImageDecoder.decodeData(data, tier: tier)
            }
            guard let decoded else { return nil }
            if tier == "thumb" {
                if let urlKey {
                    self.thumbCache.setObject(decoded, forKey: urlKey as NSString, cost: decoded.costBytes)
                }
                if let cacheKey {
                    self.thumbCache.setObject(decoded, forKey: cacheKey as NSString, cost: decoded.costBytes)
                }
            } else if tier != "full" {
                if let urlKey {
                    self.viewCache.setObject(decoded, forKey: urlKey as NSString, cost: decoded.costBytes)
                }
                if let cacheKey {
                    self.viewCache.setObject(decoded, forKey: cacheKey as NSString, cost: decoded.costBytes)
                }
            }
            return decoded
        }

        inflight[dedupKey] = InflightEntry(
            task: workTask,
            priority: effectivePriority,
            isPrefetchOnly: isPrefetch,
            subscribers: 1
        )
        let result = await awaitSubscriber(key: dedupKey, task: workTask)
        if let entry = inflight[dedupKey], entry.subscribers <= 0 || workTask.isCancelled {
            inflight.removeValue(forKey: dedupKey)
        } else if result != nil {
            inflight.removeValue(forKey: dedupKey)
        }
        return result
    }

    private func awaitSubscriber(key: String, task: Task<StudioDecodedImage?, Never>) async -> StudioDecodedImage? {
        defer {
            if var entry = inflight[key] {
                entry.subscribers -= 1
                if entry.subscribers <= 0 {
                    entry.task.cancel()
                    inflight.removeValue(forKey: key)
                } else {
                    inflight[key] = entry
                }
            }
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { @MainActor in
                if let entry = self.inflight[key], entry.subscribers <= 1 {
                    entry.task.cancel()
                }
            }
        }
    }

    func clearAll() {
        for entry in inflight.values { entry.task.cancel() }
        inflight.removeAll()
        thumbCache.removeAllObjects()
        viewCache.removeAllObjects()
    }
}
