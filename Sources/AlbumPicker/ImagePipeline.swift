import AppKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers

final class ImageBox {
    let image: CGImage
    init(_ image: CGImage) { self.image = image }
}

enum Decode {
    /// Downsampled, orientation-corrected decode. ImageIO decodes JPEGs at reduced scale, so this is fast.
    static func image(_ url: URL, maxPixel: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    static let ciContext = CIContext(options: [.cacheIntermediates: false, .name: "raw"])

    /// Renders the RAW itself through Apple's RAW engine (GPU). `maxPixel` = 0 for full resolution.
    static func raw(_ url: URL, maxPixel: Int) -> CGImage? {
        guard let f = CIRAWFilter(imageURL: url) else { return nil }
        let native = f.nativeSize
        let longest = max(native.width, native.height)
        if maxPixel > 0, longest > CGFloat(maxPixel) { f.scaleFactor = Float(CGFloat(maxPixel) / longest) }
        guard let out = f.outputImage else { return nil }
        let cs = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        return ciContext.createCGImage(out, from: out.extent.integral, format: .RGBA8, colorSpace: cs)
    }

    static func writeJPEG(_ img: CGImage, to url: URL, quality: Double) {
        guard let dst = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { return }
        CGImageDestinationAddImage(dst, img, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        CGImageDestinationFinalize(dst)
    }
}

/// A cancellable unit of decode work.
final class DecodeOp: Operation, @unchecked Sendable {
    private let work: (DecodeOp) -> Void
    init(_ work: @escaping (DecodeOp) -> Void) { self.work = work }
    override func main() { if !isCancelled { work(self) } }
}

final class ImagePipeline {
    static let shared = ImagePipeline()
    static let thumbPixels = 480

    private let thumbMem = NSCache<NSString, ImageBox>()
    private let thumbQueue = OperationQueue()
    private let warmQueue = OperationQueue()
    private let previewQueue = OperationQueue()
    private let fullQueue = OperationQueue()
    let thumbDir: URL

    private init() {
        thumbMem.totalCostLimit = 700 * 1024 * 1024
        thumbQueue.maxConcurrentOperationCount = 6
        thumbQueue.qualityOfService = .userInitiated
        warmQueue.maxConcurrentOperationCount = 4
        warmQueue.qualityOfService = .utility
        previewQueue.maxConcurrentOperationCount = 3
        previewQueue.qualityOfService = .userInitiated
        fullQueue.maxConcurrentOperationCount = 1
        fullQueue.qualityOfService = .userInitiated
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        thumbDir = caches.appendingPathComponent("AlbumPicker/thumbs-\(ImagePipeline.thumbPixels)", isDirectory: true)
        try? FileManager.default.createDirectory(at: thumbDir, withIntermediateDirectories: true)
    }

    // MARK: Thumbnails (memory → disk cache → decode)

    private func thumbKey(_ p: Photo) -> String {
        stableHash("\(p.displayURL.path)|\(p.jpg != nil ? p.jpgSize : p.rawSize)|\(p.modified.timeIntervalSince1970)")
    }

    func cachedThumb(_ p: Photo) -> CGImage? { thumbMem.object(forKey: p.id as NSString)?.image }

    private func store(_ img: CGImage, for p: Photo) {
        thumbMem.setObject(ImageBox(img), forKey: p.id as NSString, cost: img.bytesPerRow * img.height)
    }

    /// Loads a thumbnail synchronously on the calling (background) thread.
    func loadThumb(_ p: Photo) -> CGImage? {
        if let c = cachedThumb(p) { return c }
        let file = thumbDir.appendingPathComponent(thumbKey(p) + ".jpg")
        if let src = CGImageSourceCreateWithURL(file as CFURL, nil),
           let img = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) {
            store(img, for: p)
            return img
        }
        guard let img = Decode.image(p.displayURL, maxPixel: ImagePipeline.thumbPixels) else { return nil }
        Decode.writeJPEG(img, to: file, quality: 0.82)
        store(img, for: p)
        return img
    }

    @discardableResult
    func thumb(_ p: Photo, completion: @escaping (CGImage?) -> Void) -> Operation? {
        if let c = cachedThumb(p) { completion(c); return nil }
        let op = DecodeOp { [weak self] op in
            let img = self?.loadThumb(p)
            DispatchQueue.main.async { if !op.isCancelled { completion(img) } }
        }
        op.queuePriority = .veryHigh
        thumbQueue.addOperation(op)
        return op
    }

    /// Builds every thumbnail in the background so later scrolling never waits.
    func warm(_ photos: [Photo], progress: @escaping (Int) -> Void) {
        warmQueue.cancelAllOperations()
        var done = 0
        let lock = NSLock()
        for p in photos {
            warmQueue.addOperation { [weak self] in
                let file = self.map { $0.thumbDir.appendingPathComponent($0.thumbKey(p) + ".jpg") }
                if let file, !FileManager.default.fileExists(atPath: file.path),
                   let img = Decode.image(p.displayURL, maxPixel: ImagePipeline.thumbPixels) {
                    Decode.writeJPEG(img, to: file, quality: 0.82)
                }
                lock.lock(); done += 1; let d = done; lock.unlock()
                if d % 25 == 0 || d == photos.count { DispatchQueue.main.async { progress(d) } }
            }
        }
    }

    // MARK: Screen previews (bounded LRU + prefetch)

    struct PreviewKey: Hashable { let id: String; let raw: Bool; let full: Bool }
    private var previews: [PreviewKey: ImageBox] = [:]
    private var previewOrder: [PreviewKey] = []
    private var inflight: [PreviewKey: [(CGImage?) -> Void]] = [:]
    private var inflightOps: [PreviewKey: Operation] = [:]
    private let wantedLock = NSLock()
    private var wanted: Set<PreviewKey> = []   // guarded by wantedLock
    var screenPixels: Int = 3456

    func previewKey(_ p: Photo, raw: Bool, full: Bool) -> PreviewKey { PreviewKey(id: p.id, raw: raw && p.hasRaw, full: full) }

    /// The previews the viewer currently cares about. Queued work for anything else is skipped when it
    /// reaches the front of the queue, so holding an arrow key never builds a backlog.
    func setWanted(_ keys: Set<PreviewKey>) { wantedLock.lock(); wanted = keys; wantedLock.unlock() }
    private func isWanted(_ k: PreviewKey) -> Bool { wantedLock.lock(); defer { wantedLock.unlock() }; return wanted.contains(k) }

    func cachedPreview(_ key: PreviewKey) -> CGImage? { previews[key]?.image }

    /// Main thread only. Callbacks come back on the main thread.
    func preview(_ p: Photo, raw: Bool, full: Bool, urgent: Bool, completion: ((CGImage?) -> Void)? = nil) {
        let key = previewKey(p, raw: raw, full: full)
        if urgent { wantedLock.lock(); wanted.insert(key); wantedLock.unlock() }
        if let c = previews[key] {
            touch(key)
            completion?(c.image)
            return
        }
        if inflight[key] != nil {
            if let completion { inflight[key]!.append(completion) }
            if urgent, let op = inflightOps[key], !op.isExecuting { op.queuePriority = .veryHigh }
            return
        }
        inflight[key] = completion.map { [$0] } ?? []
        let maxPixel = full ? 0 : screenPixels
        let op = DecodeOp { [weak self] _ in
            guard let self, self.isWanted(key) else {
                DispatchQueue.main.async { [weak self] in self?.finish(key, nil) }
                return
            }
            var img: CGImage?
            if key.raw, let r = p.raw {
                img = Decode.raw(r, maxPixel: maxPixel)
            } else {
                let longest = max(p.meta?.width ?? 0, p.meta?.height ?? 0)
                img = Decode.image(p.displayURL, maxPixel: maxPixel == 0 ? max(longest, 1) : maxPixel)
            }
            DispatchQueue.main.async { [weak self] in self?.finish(key, img) }
        }
        op.queuePriority = urgent ? .veryHigh : .low
        inflightOps[key] = op
        (full ? fullQueue : previewQueue).addOperation(op)
    }

    private func finish(_ key: PreviewKey, _ img: CGImage?) {
        let waiting = inflight.removeValue(forKey: key) ?? []
        inflightOps.removeValue(forKey: key)
        if let img {
            previews[key] = ImageBox(img)
            touch(key)
            trim()
        }
        waiting.forEach { $0(img) }
    }

    private func touch(_ key: PreviewKey) {
        if let i = previewOrder.firstIndex(of: key) { previewOrder.remove(at: i) }
        previewOrder.append(key)
    }

    /// Keeps at most 14 screen previews and 2 full-resolution images in memory.
    private func trim() {
        func evict(where match: (PreviewKey) -> Bool, keep: Int) {
            var count = previewOrder.filter(match).count
            var i = 0
            while count > keep, i < previewOrder.count {
                let k = previewOrder[i]
                if match(k) { previews.removeValue(forKey: k); previewOrder.remove(at: i); count -= 1 } else { i += 1 }
            }
        }
        evict(where: { !$0.full }, keep: 14)
        evict(where: { $0.full }, keep: 2)
    }
}
