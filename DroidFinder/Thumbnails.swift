import AppKit
import CryptoKit
import ImageIO

/// Stable cache key for a phone file version.
func cacheKey(_ f: RemoteFile) -> String {
    let s = "\(f.path)|\(f.size)|\(Int(f.modified.timeIntervalSince1970))"
    return SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined().prefix(32).description
}

enum CacheDirs {
    static let base: URL = {
        let u = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "DroidFinder")
        return u
    }()
    static let thumbs = base.appendingPathComponent("Thumbnails")
    static let previews = base.appendingPathComponent("Previews")

    /// Removes previews older than a day so the cache doesn't grow forever.
    static func prune() {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: previews, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for u in items {
            let d = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if Date().timeIntervalSince(d) > 86_400 { try? fm.removeItem(at: u) }
        }
    }
}

/// Loads thumbnails for photos/videos on the phones: memory cache → disk cache → phone.
@MainActor
final class ThumbnailLoader {
    static let shared = ThumbnailLoader()
    static let maxPixel = 320

    private struct Job { let file: RemoteFile; let backend: PhoneBackend; let key: String }

    private let memory = NSCache<NSString, NSImage>()
    private var waiting: [String: [(NSImage?) -> Void]] = [:]
    private var queue: [Job] = []                 // LIFO: most recently requested first
    private var wanted: Set<String> = []          // jobs still on screen
    private var failed: Set<String> = []
    private var running = 0
    private var runningMTP = 0

    init() {
        memory.countLimit = 1500
        try? FileManager.default.createDirectory(at: CacheDirs.thumbs, withIntermediateDirectories: true)
    }

    private func jobKey(_ f: RemoteFile, _ b: PhoneBackend) -> String { "\(ObjectIdentifier(b).hashValue)|\(f.path)" }

    func cached(_ f: RemoteFile) -> NSImage? { memory.object(forKey: cacheKey(f) as NSString) }

    func request(_ f: RemoteFile, backend: PhoneBackend?, completion: @escaping (NSImage?) -> Void) {
        guard let backend, f.hasThumbnail else { completion(nil); return }
        let jk = jobKey(f, backend)
        guard !failed.contains(jk) else { completion(nil); return }
        let key = cacheKey(f)
        if let img = memory.object(forKey: key as NSString) { completion(img); return }
        let file = CacheDirs.thumbs.appendingPathComponent(key + ".jpg")
        if let img = NSImage(contentsOf: file) {
            memory.setObject(img, forKey: key as NSString)
            completion(img); return
        }
        wanted.insert(jk)
        if waiting[jk] != nil { waiting[jk]!.append(completion); return }
        waiting[jk] = [completion]
        queue.append(Job(file: f, backend: backend, key: jk))
        pump()
    }

    /// The item scrolled off screen: don't fetch it unless asked again.
    func cancel(_ f: RemoteFile, backend: PhoneBackend?) {
        guard let backend else { return }
        wanted.remove(jobKey(f, backend))
    }

    private func pump() {
        // Up to 4 at once, but only one over MTP (it is one USB pipe and would block browsing).
        while running < 4 {
            guard let i = queue.lastIndex(where: { !($0.backend.kind == .mtp && runningMTP > 0) || !wanted.contains($0.key) }) else { return }
            let job = queue.remove(at: i)
            guard wanted.contains(job.key) else { waiting[job.key] = nil; continue }
            let isMTP = job.backend.kind == .mtp
            running += 1
            if isMTP { runningMTP += 1 }
            Task {
                let data = await job.backend.thumbnailData(job.file)
                let image = await Task.detached(priority: .utility) { () -> (NSImage, Data)? in
                    guard let data else { return nil }
                    return makeThumbnail(data, maxPixel: ThumbnailLoader.maxPixel)
                }.value
                self.running -= 1
                if isMTP { self.runningMTP -= 1 }
                let key = cacheKey(job.file)
                if let (img, jpeg) = image {
                    self.memory.setObject(img, forKey: key as NSString)
                    try? jpeg.write(to: CacheDirs.thumbs.appendingPathComponent(key + ".jpg"))
                } else {
                    self.failed.insert(job.key)
                }
                let callbacks = self.waiting.removeValue(forKey: job.key) ?? []
                callbacks.forEach { $0(image?.0) }
                self.pump()
            }
        }
    }
}

/// Downscales image data (prefers an embedded thumbnail) and returns the image plus JPEG data for the disk cache.
func makeThumbnail(_ data: Data, maxPixel: Int) -> (NSImage, Data)? {
    guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    let base: [CFString: Any] = [kCGImageSourceThumbnailMaxPixelSize: maxPixel,
                                 kCGImageSourceCreateThumbnailWithTransform: true]
    var opts = base
    opts[kCGImageSourceCreateThumbnailFromImageIfAbsent] = false
    var cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    if cg == nil {
        opts = base
        opts[kCGImageSourceCreateThumbnailFromImageAlways] = true
        cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }
    guard let cg else { return nil }
    let rep = NSBitmapImageRep(cgImage: cg)
    guard let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.8]) else { return nil }
    let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    return (img, jpeg)
}
