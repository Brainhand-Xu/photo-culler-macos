import Foundation
import ImageIO
import Vision
import Accelerate
import CoreGraphics

private let tileSize = 64
private let analysisSide = 1600
private let blurSmall: Float = 1.5
private let blurLarge: Float = 3
private let pairLimit: Float = 0.35
private let directions = [0, 45, 90, 135]
private let dctBasis: [[Double]] = (0..<8).map { frequency in
    (0..<32).map { cos(.pi * (Double($0) + 0.5) * Double(frequency) / 32) }
}

private struct Item: Decodable {
    let path: String
    let isScreenshot: Bool?

    enum CodingKeys: String, CodingKey {
        case path
        case isScreenshot = "is_screenshot"
    }
}

private struct Batch: Decodable {
    let items: [Item]
    let maxSide: Int?
    let workers: Int?

    enum CodingKeys: String, CodingKey {
        case items, workers
        case maxSide = "max_side"
    }
}

private func emit(_ row: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: row, options: [.fragmentsAllowed]) else {
        return
    }
    // FileHandle writes directly to the descriptor without a stdio buffer.
    FileHandle.standardOutput.write(data + Data([10]))
}

private func decode(_ path: String, maxSide: Int) -> (CGImage, Int, Int)? {
    let options = [kCGImageSourceShouldCache: false] as CFDictionary
    guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, options),
          CGImageSourceGetCount(source) > 0 else { return nil }
    let primary = CGImageSourceGetPrimaryImageIndex(source)
    let index = (0..<CGImageSourceGetCount(source)).contains(primary) ? primary : 0
    let thumbnailOptions = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: maxSide,
        kCGImageSourceShouldCacheImmediately: true,
    ] as CFDictionary
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, thumbnailOptions) else { return nil }
    let properties = CGImageSourceCopyPropertiesAtIndex(source, index, options) as? [CFString: Any]
    guard let width = properties?[kCGImagePropertyPixelWidth] as? Int, width > 0,
          let height = properties?[kCGImagePropertyPixelHeight] as? Int, height > 0 else {
        return (image, image.width, image.height)
    }
    let orientation = properties?[kCGImagePropertyOrientation] as? Int ?? 1
    return (5...8).contains(orientation) ? (image, height, width) : (image, width, height)
}

private struct Raster {
    let width: Int
    let height: Int
    let gray: [UInt8]
    let color: [Int]

    init?(_ image: CGImage) {
        let w = image.width
        let h = image.height
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let rendered = rgba.withUnsafeMutableBufferPointer { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 4 * w,
                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard rendered else { return nil }
        // A blocked HEIC decoder can return a thumbnail that never wrote to the bitmap.
        let alpha = image.alphaInfo
        if (alpha == .none || alpha == .noneSkipFirst || alpha == .noneSkipLast),
           rgba[3] == 0, rgba.allSatisfy({ $0 == 0 }) {
            return nil
        }
        width = w
        height = h
        var luminance = [UInt8](repeating: 0, count: w * h)
        var grid = [Int]()
        for j in 0..<4 {
            let y0 = min(h - 1, (j * h + 2) / 4)
            let y1 = max(y0 + 1, ((j + 1) * h + 2) / 4)
            for i in 0..<4 {
                let x0 = min(w - 1, (i * w + 2) / 4)
                let x1 = max(x0 + 1, ((i + 1) * w + 2) / 4)
                var r = 0, g = 0, b = 0
                for y in y0..<y1 {
                    for x in x0..<x1 {
                        let pixel = y * w + x
                        let red = Int(rgba[4 * pixel])
                        let green = Int(rgba[4 * pixel + 1])
                        let blue = Int(rgba[4 * pixel + 2])
                        r += red
                        g += green
                        b += blue
                        luminance[pixel] = UInt8((299 * red + 587 * green + 114 * blue + 500) / 1000)
                    }
                }
                let count = (y1 - y0) * (x1 - x0)
                grid.append(contentsOf: [r, g, b].map { ($0 + count / 2) / count })
            }
        }
        gray = luminance
        color = grid
    }

    func resized(_ w: Int, _ h: Int) -> [UInt8] {
        var result = [UInt8](repeating: 0, count: w * h)
        gray.withUnsafeBufferPointer { pixels in
            result.withUnsafeMutableBufferPointer { output in
                var src = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: pixels.baseAddress),
                                        height: vImagePixelCount(height), width: vImagePixelCount(width),
                                        rowBytes: width)
                var dst = vImage_Buffer(data: output.baseAddress, height: vImagePixelCount(h),
                                        width: vImagePixelCount(w), rowBytes: w)
                vImageScale_Planar8(&src, &dst, nil, vImage_Flags(kvImageHighQualityResampling))
            }
        }
        return result
    }

    func dHash(vertical: Bool) -> String {
        let w = vertical ? 8 : 9
        let h = vertical ? 9 : 8
        let small = resized(w, h)
        let step = vertical ? w : 1
        var hash: UInt64 = 0
        for y in 0..<8 {
            for x in 0..<8 {
                let i = y * w + x
                hash = (hash << 1) | (small[i] > small[i + step] ? 1 : 0)
            }
        }
        return String(format: "%016llx", hash)
    }

    func pHash() -> String {
        let small = resized(32, 32)
        var rows = [Double](repeating: 0, count: 32 * 8)
        for y in 0..<32 {
            for u in 0..<8 {
                for x in 0..<32 {
                    rows[8 * y + u] += Double(small[32 * y + x]) * dctBasis[u][x]
                }
            }
        }
        var low = [Double](repeating: 0, count: 64)
        for v in 0..<8 {
            for u in 0..<8 {
                for y in 0..<32 {
                    low[8 * v + u] += rows[8 * y + u] * dctBasis[v][y]
                }
            }
        }
        let median = low.dropFirst().sorted()[31]
        var hash: UInt64 = 0
        for (i, value) in low.enumerated() {
            hash = (hash << 1) | (i != 0 && value > median + 1e-7 ? 1 : 0)
        }
        return String(format: "%016llx", hash)
    }
}

private func percentile(_ histogram: [Int], _ fraction: Double) -> Int {
    var rank = Int(Double(histogram.reduce(0, +) - 1) * fraction)
    for (value, count) in histogram.enumerated() {
        rank -= count
        if rank < 0 { return value }
    }
    return 0
}

private func noiseSigma(_ gray: [UInt8], width: Int, height: Int) -> Float {
    guard width > 2, height > 2 else { return 0 }
    var lap = [Int](repeating: 0, count: 2041)
    for y in 1..<(height - 1) {
        for x in 1..<(width - 1) {
            let i = y * width + x
            let horizontal = Int(gray[i - 1]) + Int(gray[i + 1])
            let vertical = Int(gray[i - width]) + Int(gray[i + width])
            lap[1020 + horizontal + vertical - 4 * Int(gray[i])] += 1
        }
    }
    let center = percentile(lap, 0.5)
    var absolute = [Int](repeating: 0, count: lap.count)
    for (i, count) in lap.enumerated() {
        absolute[abs(i - center)] += count
    }
    return Float(percentile(absolute, 0.5)) / (0.67449 * sqrt(20))
}

private func gaussian(_ pixels: [Float], width: Int, height: Int, sigma: Float) -> [Float] {
    let radius = Int(ceil(3 * sigma))
    var kernel = (-radius...radius).map { exp(-Float($0 * $0) / (2 * sigma * sigma)) }
    let normalization = kernel.reduce(0, +)
    kernel = kernel.map { $0 / normalization }
    var tmp = [Float](repeating: 0, count: pixels.count)
    var output = tmp
    let stride = width * MemoryLayout<Float>.stride
    pixels.withUnsafeBufferPointer { input in
        tmp.withUnsafeMutableBufferPointer { intermediate in
            output.withUnsafeMutableBufferPointer { blurred in
                var src = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: input.baseAddress),
                                        height: vImagePixelCount(height), width: vImagePixelCount(width),
                                        rowBytes: stride)
                var mid = vImage_Buffer(data: intermediate.baseAddress, height: src.height, width: src.width,
                                        rowBytes: stride)
                var dst = vImage_Buffer(data: blurred.baseAddress, height: src.height, width: src.width,
                                        rowBytes: stride)
                let flags = vImage_Flags(kvImageEdgeExtend)
                vImageConvolve_PlanarF(&src, &mid, nil, 0, 0, kernel, 1, UInt32(kernel.count), 0, flags)
                vImageConvolve_PlanarF(&mid, &dst, nil, 0, 0, kernel, UInt32(kernel.count), 1, 0, flags)
            }
        }
    }
    return output
}

private struct Tile {
    let bounds: CGRect
    let variance: Float
    let sharp: SIMD4<Float>
    let small: SIMD4<Float>
    let large: SIMD4<Float>

    // The four normalized directions together measure twice the tensor trace.
    var contrast: Float { large.sum() * 0.5 }
    var structure: Float { small.sum() * 0.5 }
}

private func gradient(_ p: UnsafePointer<Float>, at i: Int, stride w: Int) -> SIMD4<Float> {
    let tl = p[i - w - 1], tr = p[i - w + 1], bl = p[i + w - 1], br = p[i + w + 1]
    let x = (tr - tl + br - bl + 2 * (p[i + 1] - p[i - 1])) * 0.25
    let y = (bl - tl + br - tr + 2 * (p[i + w] - p[i - w])) * 0.25
    let vector = SIMD4(x, (x + y) * 0.70710678, y, (y - x) * 0.70710678)
    return vector * vector
}

private struct TileAnalysis {
    let width: Int
    let height: Int
    let pixels: [Float]
    let small: [Float]
    let large: [Float]

    init(_ raster: Raster) {
        width = raster.width
        height = raster.height
        pixels = raster.gray.map(Float.init)
        small = gaussian(pixels, width: width, height: height, sigma: blurSmall)
        large = gaussian(pixels, width: width, height: height, sigma: blurLarge)
    }

    func tiles(in region: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1),
               side: Int = tileSize) -> [Tile] {
        let w = width, h = height
        let region = region.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !region.isNull, !region.isEmpty else { return [] }
        let left = max(1, Int(floor(region.minX * Double(w))))
        let right = min(w - 1, Int(ceil(region.maxX * Double(w))))
        // Vision uses a bottom-left origin, while the raster starts at the top.
        let top = max(1, Int(floor((1 - region.maxY) * Double(h))))
        let bottom = min(h - 1, Int(ceil((1 - region.minY) * Double(h))))
        guard right - left >= 6, bottom - top >= 6 else { return [] }
        let cols = max(1, Int((Double(right - left) / Double(side)).rounded()))
        let rows = max(1, Int((Double(bottom - top) / Double(side)).rounded()))
        var tiles = [Tile]()
        pixels.withUnsafeBufferPointer { sharpPixels in
            small.withUnsafeBufferPointer { smallPixels in
                large.withUnsafeBufferPointer { largePixels in
                    guard let p = sharpPixels.baseAddress, let ps = smallPixels.baseAddress,
                          let pl = largePixels.baseAddress else { return }
                    for row in 0..<rows {
                        let y0 = top + (row * (bottom - top) + rows / 2) / rows
                        let y1 = top + ((row + 1) * (bottom - top) + rows / 2) / rows
                        for col in 0..<cols {
                            let x0 = left + (col * (right - left) + cols / 2) / cols
                            let x1 = left + ((col + 1) * (right - left) + cols / 2) / cols
                            var e = SIMD4<Float>.zero, s = e, l = e
                            var sum: Float = 0, squared: Float = 0
                            for y in y0..<y1 {
                                for x in x0..<x1 {
                                    let i = y * w + x
                                    let value = p[i]
                                    sum += value
                                    squared += value * value
                                    e += gradient(p, at: i, stride: w)
                                    s += gradient(ps, at: i, stride: w)
                                    l += gradient(pl, at: i, stride: w)
                                }
                            }
                            let n = Float((y1 - y0) * (x1 - x0))
                            let bounds = CGRect(x: Double(x0) / Double(w), y: 1 - Double(y1) / Double(h),
                                                width: Double(x1 - x0) / Double(w),
                                                height: Double(y1 - y0) / Double(h))
                            tiles.append(Tile(bounds: bounds, variance: squared / n - (sum / n) * (sum / n),
                                              sharp: e / n, small: s / n, large: l / n))
                        }
                    }
                }
            }
        }
        return tiles
    }
}

private func radius(_ energy: Float, _ blurred: Float, _ blur: Float) -> Float {
    let r = min(0.999, max(0, blurred / max(0.01, energy)))
    return min(6, blur * r / sqrt(1 - r * r))
}

private func sigma(_ energy: Float, _ small: Float, _ large: Float) -> Float {
    0.4 * radius(energy, small, blurSmall) + 0.6 * radius(energy, large, blurLarge)
}

private func ellipse(_ values: [Float]) -> [Float] {
    let v = values.map { $0 * $0 }
    let a = v.reduce(0, +) / 4
    let b = (v[0] - v[2]) / 2
    let c = (v[1] - v[3]) / 2
    let amplitude = hypot(b, c)
    let angle = atan2(c, b) * (90 / Float.pi)
    return [sqrt(a + amplitude), sqrt(max(0, a - amplitude)), angle < 0 ? angle + 180 : angle]
}

private func effective(_ ellipse: [Float]) -> Float {
    0.65 * ellipse[0] + 0.35 * ellipse[1]
}

private func validTiles(_ tiles: [Tile], luminance: Float, noise: Float) -> [Tile] {
    let lum2 = luminance * luminance
    let noise2 = noise * noise
    return tiles.filter { tile in
        let s = tile.structure, l = tile.contrast
        guard s >= max(2.5 * lum2, 0.035 * noise2), l >= 0.3 * lum2,
              s - l >= 0.10 * s, tile.variance >= 64 * lum2 else { return false }
        let coherence = hypot(tile.small[0] - tile.small[2], tile.small[1] - tile.small[3]) / s
        return coherence >= 0.15 || s >= max(10 * lum2, 0.2 * noise2)
    }
}

private func estimate(_ tiles: [Tile], luminance: Float, noise: Float, scale: Float,
                      minimumTiles: Int = 3) -> [[Float]] {
    guard tiles.count >= minimumTiles else { return [] }
    let top = tiles.sorted { $0.contrast > $1.contrast }.prefix(max(6, tiles.count * 15 / 100))
    let floor = 0.75 * noise * noise
    return (0..<4).map { d in
        var e: Float = 0, s: Float = 0, l: Float = 0
        for tile in top {
            e += max(tile.small[d], tile.sharp[d] - floor)
            s += tile.small[d]
            l += tile.large[d]
        }
        let hc = sigma(e, s, l)
        let weak = max(0.12 * luminance * luminance, 0.015 * noise * noise)
        let best = tiles.map { tile in
            // Regularize weak directions toward the aggregate from the same tiles.
            let weight = min(1, tile.small[d] / weak)
            let local = sigma(max(tile.small[d], tile.sharp[d] - floor), tile.small[d], tile.large[d])
            return weight * local + (1 - weight) * hc
        }.sorted()
        return [scale * best[min(2, best.count - 1)], scale * hc]
    }
}

private struct VisionFeatures {
    var print: VNFeaturePrintObservation?
    var faces: [VNFaceObservation] = []
    var subjects: [VNRectangleObservation] = []
    var unavailable = false
}

private func visionFeatures(_ image: CGImage, screenshot: Bool) -> VisionFeatures {
    let feature = VNGenerateImageFeaturePrintRequest()
    feature.revision = VNGenerateImageFeaturePrintRequestRevision2
    let face = VNDetectFaceCaptureQualityRequest()
    let saliency = VNGenerateAttentionBasedSaliencyImageRequest()
    let handler = VNImageRequestHandler(cgImage: image, orientation: .up)
    var features = VisionFeatures()
    do {
        try handler.perform([feature])
        features.print = feature.results?.first
        features.unavailable = features.print == nil
    } catch {
        features.unavailable = true
    }
    if !screenshot && !features.unavailable {
        // A failure in one optional request should still leave the ImageIO measurements intact.
        do {
            try handler.perform([face])
            features.faces = (face.results ?? []).filter {
                let bounds = $0.boundingBox
                return bounds.height >= 0.04 || bounds.width * bounds.height >= 0.0025
            }
        } catch {
            features.unavailable = true
        }
        do {
            try handler.perform([saliency])
            features.subjects = saliency.results?.first?.salientObjects ?? []
        } catch {
            features.unavailable = true
        }
    }
    return features
}

private func inspect(_ item: Item, maxSide: Int) -> ([String: Any], VisionFeatures)? {
    guard let (image, width, height) = decode(item.path, maxSide: maxSide),
          let raster = Raster(image) else { return nil }
    let screenshot = item.isScreenshot ?? false
    let vision = visionFeatures(image, screenshot: screenshot)
    // A blocked high-bit-depth RAW conversion can produce an opaque black surface.
    if vision.unavailable, image.bitsPerComponent > 8, raster.color.allSatisfy({ $0 == 0 }),
       raster.gray.allSatisfy({ $0 == 0 }) {
        return nil
    }
    var histogram = [Int](repeating: 0, count: 256)
    for pixel in raster.gray { histogram[Int(pixel)] += 1 }
    let count = Double(raster.gray.count)
    let mean = histogram.enumerated().reduce(0.0) { $0 + Double($1.offset * $1.element) } / count
    let variance = histogram.enumerated().reduce(0.0) {
        let difference = Double($1.offset) - mean
        return $0 + difference * difference * Double($1.element)
    } / count
    let luminance = min(1, max(0.2, Float(mean) / 110))
    let noise = noiseSigma(raster.gray, width: raster.width, height: raster.height)
    let scale = Float(analysisSide) / Float(max(raster.width, raster.height))
    let analysis = TileAnalysis(raster)
    let valid = validTiles(analysis.tiles(), luminance: luminance, noise: noise)
    let estimates = estimate(valid, luminance: luminance, noise: noise, scale: scale)
    let fit = estimates.isEmpty ? nil : ellipse(estimates.map { $0[1] })
    let sigmaEff = fit.map(effective)

    func localSigma(_ region: CGRect) -> Float? {
        let localTiles = validTiles(analysis.tiles(in: region, side: 32), luminance: luminance, noise: noise)
        let local = estimate(localTiles, luminance: luminance, noise: noise, scale: scale, minimumTiles: 1)
        return local.isEmpty ? nil : effective(ellipse(local.map { $0[1] }))
    }

    func backgroundSigma(excluding regions: [CGRect]) -> Float? {
        guard !regions.isEmpty else { return nil }
        let outside = valid.filter { tile in !regions.contains { $0.intersects(tile.bounds) } }
        let estimates = estimate(outside, luminance: luminance, noise: noise, scale: scale)
        return estimates.isEmpty ? nil : effective(ellipse(estimates.map { $0[1] }))
    }

    func average(_ values: [Float]) -> Float? {
        values.isEmpty ? nil : values.reduce(0, +) / Float(values.count)
    }

    let faceBounds = vision.faces.map { $0.boundingBox }
    let faceSigma = average(faceBounds.compactMap(localSigma))
    let faceQuality = average(vision.faces.compactMap { $0.faceCaptureQuality })
    let faceArea = faceBounds.reduce(0.0) { $0 + $1.width * $1.height }
    let subjectBounds = vision.subjects.first?.boundingBox
    let subjectSigma = subjectBounds.flatMap(localSigma)
    let faceBackground = faceSigma.flatMap { _ in backgroundSigma(excluding: faceBounds) }
    let subjectBackground = subjectBounds.flatMap { backgroundSigma(excluding: [$0]) }
    let dirs = Dictionary(uniqueKeysWithValues: zip(directions.map(String.init), estimates))
    let null = NSNull()
    let measure: [String: Any] = [
        "hash": raster.dHash(vertical: false), "vhash": raster.dHash(vertical: true), "phash": raster.pHash(),
        "color": raster.color, "orig_w": width, "orig_h": height, "aspect": Double(width) / Double(height),
        "mean": mean, "sd": sqrt(variance), "p02": percentile(histogram, 0.02),
        "p98": percentile(histogram, 0.98), "struct": valid.count, "dirs": dirs,
        "best_sigma": estimates.map { $0[0] }.min() as Any? ?? null,
        "hc_sigma": estimates.map { $0[1] }.min() as Any? ?? null,
        "sigma_eff": sigmaEff as Any? ?? null, "ellipse": fit as Any? ?? null,
        "subject_sigma": subjectSigma as Any? ?? null, "face_sigma": faceSigma as Any? ?? null,
        "face_quality": faceQuality as Any? ?? null, "face_count": vision.faces.count, "face_area": faceArea,
        "face_background_sigma": faceBackground as Any? ?? null,
        "subject_background_sigma": subjectBackground as Any? ?? null,
        "noise_sigma": noise, "focus": sigmaEff.map { 1 / ($0 + 0.1) } ?? 0,
        "is_screenshot": screenshot,
    ]
    return (measure, vision)
}

private struct Feature {
    let path: String
    let observation: VNFeaturePrintObservation
    let values: [Float]?

    init(path: String, observation: VNFeaturePrintObservation) {
        self.path = path
        self.observation = observation
        if observation.elementType == .float, observation.elementCount == 768,
           observation.data.count == 768 * MemoryLayout<Float>.size {
            var vector = [Float](repeating: 0, count: 768)
            _ = vector.withUnsafeMutableBytes { observation.data.copyBytes(to: $0) }
            values = vector
        } else {
            values = nil
        }
    }
}

private func visionPairs(_ features: [Feature]) -> [[Any]] {
    var pairs = [[Any]]()
    for (i, a) in features.enumerated() {
        for b in features[(i + 1)...] {
            if let left = a.values, let right = b.values {
                var squared: Float = 0
                vDSP_distancesq(left, 1, right, 1, &squared, vDSP_Length(left.count))
                if squared > 0.36 * 0.36 { continue }
            }
            var distance: Float = 0
            do {
                try a.observation.computeDistance(&distance, to: b.observation)
                if distance.isFinite && distance <= pairLimit {
                    pairs.append([a.path, b.path, distance])
                }
            } catch {
                continue
            }
        }
    }
    return pairs
}

private func run(_ batch: Batch) {
    let maxSide = min(analysisSide, max(8, batch.maxSide ?? analysisSide))
    let queue = OperationQueue()
    queue.maxConcurrentOperationCount = min(16, max(1, batch.workers ?? 4))
    let state = DispatchQueue(label: "PhotoInspect.results")
    var measures = [String: [String: Any]]()
    var features = [String: Feature]()
    var failed = [String]()
    var unavailable = false
    var done = 0
    let total = batch.items.count
    for item in batch.items {
        queue.addOperation {
            let result = autoreleasepool { inspect(item, maxSide: maxSide) }
            state.sync {
                if let (measure, vision) = result {
                    measures[item.path] = measure
                    unavailable = unavailable || vision.unavailable
                    if let observation = vision.print {
                        features[item.path] = Feature(path: item.path, observation: observation)
                    }
                } else {
                    failed.append(item.path)
                }
                done += 1
                emit(["type": "progress", "done": done, "total": total])
            }
        }
    }
    queue.waitUntilAllOperationsAreFinished()
    let pairs = visionPairs(features.values.sorted { $0.path < $1.path })
    emit(["type": "result", "engine": unavailable || features.isEmpty ? "imageio" : "vision",
          "measures": measures, "vision_pairs": pairs, "failed": failed.sorted()])
}

do {
    let input = FileHandle.standardInput.readDataToEndOfFile()
    run(try JSONDecoder().decode(Batch.self, from: input))
} catch {
    FileHandle.standardError.write(Data("PhotoInspect: invalid batch JSON\n".utf8))
    exit(1)
}
