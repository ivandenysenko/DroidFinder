#if DEBUG
// Demo mode for recording the promo video. Debug builds only; started with the `--demo` argument.
// Phones are folders on the Mac (see Demo.root); `democtl` (scripts/promo) drives it via distributed notifications.
import AppKit
import AVFoundation

enum Demo {
    static let enabled = ProcessInfo.processInfo.arguments.contains("--demo")
    static let root = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent("Library/Caches/DroidFinderDemo")

    @MainActor static var phoneCount = 0
    @MainActor static let backends: [DemoBackend] = [
        DemoBackend(name: "Pixel 9 Pro", folder: "phone1", kind: .adb, capacity: 256_000_000_000, used: 141_300_000_000, speed: 14_000_000),
        DemoBackend(name: "Pixel 8", folder: "phone2", kind: .adbWiFi, capacity: 128_000_000_000, used: 52_800_000_000, speed: 7_000_000),
    ]

    @MainActor static func devices() -> [PhoneDevice] {
        backends.prefix(phoneCount).enumerated().map { i, b in
            PhoneDevice(id: "demo-\(i + 1)", name: b.deviceName, state: .ready, backend: b)
        }
    }

    @MainActor static func start(_ devices: DeviceManager) {
        let dnc = DistributedNotificationCenter.default()
        func on(_ name: String, _ f: @escaping @MainActor ([String: Any]) -> Void) {
            dnc.addObserver(forName: Notification.Name("DroidFinderDemo." + name), object: nil, queue: .main) { n in
                let info = (n.userInfo as? [String: Any]) ?? [:]
                MainActor.assumeIsolated { f(info) }
            }
        }
        on("phones") { info in
            phoneCount = Int(info["n"] as? String ?? "1") ?? 1
            Task { await devices.poll() }
        }
        on("record") { info in DemoRecorder.shared.start(URL(fileURLWithPath: info["path"] as? String ?? "/tmp/demo.mov")) }
        on("stop") { _ in DemoRecorder.shared.stop() }
        on("layout") { info in layout(info["mode"] as? String ?? "1") }
    }

    /// Stage on screen (top-left global coordinates) that the recorder captures.
    @MainActor static var stage: CGRect {
        let s = NSScreen.screens[0].frame   // the main screen holds global (0,0)
        let w = min(s.width - 40, 1440.0), h = (w * 9 / 16).rounded()
        return CGRect(x: ((s.width - w) / 2).rounded(), y: max(30, ((s.height - h) / 2).rounded()), width: w, height: h)
    }

    /// Cocoa frame (bottom-left origin) for a stage rect given in top-left coordinates.
    @MainActor static func cocoa(_ r: CGRect) -> NSRect {
        let h = NSScreen.screens[0].frame.height
        return NSRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height)
    }

    @MainActor static func layout(_ mode: String) {
        let st = stage
        let wins = NSApp.windows.filter { $0.isVisible && $0.styleMask.contains(.titled) && !($0 is NSPanel) }
            .sorted { $0.frame.minX < $1.frame.minX }
        if mode == "center", let win = NSApp.keyWindow {
            // Keep the size, put it in the middle of the stage (Settings, sheets' parents…).
            let f = win.frame
            win.setFrameOrigin(cocoa(CGRect(x: (st.midX - f.width / 2).rounded(), y: (st.midY - f.height / 2).rounded(), width: f.width, height: f.height)).origin)
            return
        }
        if mode == "2", wins.count >= 2 {
            // Slightly overlapping, the right window in front.
            let w = ((st.width - 2 * 30 + 110) / 2).rounded(), h = st.height - 2 * 56
            for (i, win) in wins.prefix(2).enumerated() {
                let x = i == 0 ? st.minX + 30 : st.maxX - 30 - w
                win.setFrame(cocoa(CGRect(x: x, y: st.minY + 56 + CGFloat(i) * 0, width: w, height: h)), display: true, animate: false)
            }
            wins[1].makeKeyAndOrderFront(nil)
        } else if let win = NSApp.keyWindow ?? wins.first {
            let w = (st.width * 0.86).rounded(), h = (st.height * 0.86).rounded()
            win.setFrame(cocoa(CGRect(x: st.midX - w / 2, y: st.midY - h / 2, width: w, height: h)), display: true, animate: false)
        }
    }
}

/// A phone backed by a folder on the Mac, with transfer speed slowed down to look like a real phone.
final class DemoBackend: PhoneBackend, @unchecked Sendable {
    let kind: ConnectionKind
    let deviceName: String
    let base: URL
    let capacity: Int64, used: Int64, speed: Int64

    init(name: String, folder: String, kind: ConnectionKind, capacity: Int64, used: Int64, speed: Int64) {
        deviceName = name
        base = Demo.root.appendingPathComponent(folder)
        self.kind = kind; self.capacity = capacity; self.used = used; self.speed = speed
    }

    private let fm = FileManager.default

    func local(_ p: String) -> URL {
        var rel = p.hasPrefix(PhonePaths.root) ? String(p.dropFirst(PhonePaths.root.count)) : p
        while rel.hasPrefix("/") { rel.removeFirst() }
        return rel.isEmpty ? base : base.appendingPathComponent(rel)
    }

    private func file(_ url: URL, path: String) -> RemoteFile? {
        guard let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]) else { return nil }
        return RemoteFile(path: path, name: url.lastPathComponent, isDirectory: v.isDirectory ?? false,
                          size: Int64(v.fileSize ?? 0), modified: v.contentModificationDate ?? Date())
    }

    func list(_ dir: String) async throws -> [RemoteFile] {
        let names = try fm.contentsOfDirectory(atPath: local(dir).path)
        return names.compactMap { n in
            n == ".DS_Store" ? nil : file(local(dir).appendingPathComponent(n), path: (dir as NSString).appendingPathComponent(n))
        }
    }

    func exists(_ path: String) async -> Bool { fm.fileExists(atPath: local(path).path) }

    func isDirectory(_ path: String) async -> Bool {
        var d: ObjCBool = false
        return fm.fileExists(atPath: local(path).path, isDirectory: &d) && d.boolValue
    }

    func totalSize(_ path: String) async -> Int64 { localSize(local(path)) }

    func mkdir(_ path: String) async throws { try fm.createDirectory(at: local(path), withIntermediateDirectories: false) }

    func move(_ from: String, to: String) async throws {
        if fm.fileExists(atPath: local(to).path) { throw PhoneError.failed("An item named “\((to as NSString).lastPathComponent)” already exists.") }
        try fm.moveItem(at: local(from), to: local(to))
    }

    func delete(_ path: String) async throws { try fm.removeItem(at: local(path)) }

    func uniquePath(in dir: String, name: String) async -> String {
        let basePath = (dir as NSString).appendingPathComponent(name)
        if !(await exists(basePath)) { return basePath }
        let ext = (name as NSString).pathExtension, stem = (name as NSString).deletingPathExtension
        for i in 2..<1000 {
            let p = (dir as NSString).appendingPathComponent(ext.isEmpty ? "\(stem) \(i)" : "\(stem) \(i).\(ext)")
            if !(await exists(p)) { return p }
        }
        return basePath
    }

    func storageInfo() async -> StorageInfo? {
        StorageInfo(total: capacity, free: capacity - used - localSize(base))
    }

    func search(in dir: String, query: String, cancel: CancelToken, onResults: @escaping ([RemoteFile]) -> Void) async throws {
        let start = local(dir)
        guard let e = fm.enumerator(at: start, includingPropertiesForKeys: nil) else { return }
        var out: [RemoteFile] = []
        while let u = e.nextObject() as? URL {
            if cancel.isCancelled { return }
            guard nameMatches(u.lastPathComponent, query) else { continue }
            let rel = String(u.path.dropFirst(base.path.count))
            if let f = file(u, path: PhonePaths.root + rel) { out.append(f) }
        }
        try await Task.sleep(nanoseconds: 250_000_000)
        onResults(out)
    }

    func thumbnailData(_ f: RemoteFile) async -> Data? {
        if f.isImage { return try? Data(contentsOf: local(f.path)) }
        if f.isVideo { return try? Data(contentsOf: Demo.root.appendingPathComponent("thumbs/\(f.name).jpg")) }
        return nil
    }

    func download(_ remote: String, to dest: URL, progress: ProgressCounter, cancel: CancelToken) async throws {
        try await copy(local(remote), dest, progress, cancel)
    }

    func upload(_ src: URL, to remote: String, progress: ProgressCounter, cancel: CancelToken) async throws {
        try await copy(src, local(remote), progress, cancel)
    }

    /// Copies a file or folder in 1 MB chunks at `speed` bytes per second.
    private func copy(_ src: URL, _ dst: URL, _ progress: ProgressCounter, _ cancel: CancelToken) async throws {
        var d: ObjCBool = false
        guard fm.fileExists(atPath: src.path, isDirectory: &d) else { throw PhoneError.failed("Not found") }
        if d.boolValue {
            try fm.createDirectory(at: dst, withIntermediateDirectories: false)
            for n in try fm.contentsOfDirectory(atPath: src.path) where n != ".DS_Store" {
                try await copy(src.appendingPathComponent(n), dst.appendingPathComponent(n), progress, cancel)
            }
            return
        }
        fm.createFile(atPath: dst.path, contents: nil)
        let r = try FileHandle(forReadingFrom: src), w = try FileHandle(forWritingTo: dst)
        defer { try? r.close(); try? w.close() }
        let chunk = 1 << 20
        while true {
            if cancel.isCancelled { throw CancellationError() }
            let data = r.readData(ofLength: chunk)
            if data.isEmpty { break }
            w.write(data)
            progress.value += Int64(data.count)
            try await Task.sleep(nanoseconds: UInt64(Double(data.count) / Double(speed) * 1e9))
        }
    }
}

// MARK: - Recorder

/// Records this app's own windows onto a 1920×1080 stage with a smoothed cursor. Frames where nothing
/// changes for more than `idleKeep` seconds are dropped, so pauses between scripted steps disappear.
final class DemoRecorder: @unchecked Sendable {
    static let shared = DemoRecorder()

    private typealias CaptureFn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    private let capture: CaptureFn? = {
        guard let h = dlopen(nil, RTLD_NOW), let s = dlsym(h, "CGWindowListCreateImage") else { return nil }
        return unsafeBitCast(s, to: CaptureFn.self)
    }()

    private let W = 1920, H = 1080
    private let queue = DispatchQueue(label: "DroidFinder.demo.recorder", qos: .userInteractive)
    private var timer: DispatchSourceTimer?
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var background: CGImage?
    private var stage = CGRect.zero
    private var lastWall: CFTimeInterval = 0
    private var videoTime: Double = 0
    private var lastHash: UInt64 = 0
    private var sameSince: CFTimeInterval = 0
    private let idleKeep = 1.5
    private var cursor = CGPoint.zero
    private var cursorImage: CGImage?
    private var cursorHot = CGPoint.zero
    private var clicks: [(CGPoint, CFTimeInterval)] = []
    private var monitor: Any?
    private let lock = NSLock()

    @MainActor func start(_ url: URL) {
        stop()
        stage = Demo.stage
        try? FileManager.default.removeItem(at: url)
        guard let w = try? AVAssetWriter(outputURL: url, fileType: .mov) else { return }
        let inp = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: W, AVVideoHeightKey: H,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 40_000_000, AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel],
        ])
        inp.expectsMediaDataInRealTime = true
        let ad = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: inp, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: W, kCVPixelBufferHeightKey as String: H,
        ])
        w.add(inp)
        w.startWriting()
        w.startSession(atSourceTime: .zero)
        writer = w; input = inp; adaptor = ad
        background = Self.makeBackground(W, H)
        let ci = NSCursor.arrow.image
        cursorImage = ci.cgImage(forProposedRect: nil, context: nil, hints: nil)
        cursorHot = NSCursor.arrow.hotSpot
        cursor = mouseTopLeft()
        videoTime = 0; lastWall = CACurrentMediaTime(); sameSince = lastWall; lastHash = 0
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] e in
            guard let self else { return e }
            let p = self.mouseTopLeft()
            self.lock.lock(); self.clicks.append((p, CACurrentMediaTime())); self.lock.unlock()
            return e
        }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: 1.0 / 30)
        t.setEventHandler { [weak self] in self?.tick() }
        timer = t
        t.resume()
    }

    @MainActor func stop() {
        guard let t = timer else { return }
        t.cancel(); timer = nil
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
        queue.sync {
            input?.markAsFinished()
            let w = writer
            let done = DispatchSemaphore(value: 0)
            w?.finishWriting { done.signal() }
            done.wait()
            writer = nil; input = nil; adaptor = nil
        }
    }

    private func mouseTopLeft() -> CGPoint {
        let p = NSEvent.mouseLocation
        return CGPoint(x: p.x, y: (NSScreen.screens.first?.frame.height ?? 0) - p.y)
    }

    private func tick() {
        guard let adaptor, let input, input.isReadyForMoreMediaData, let pool = adaptor.pixelBufferPool, let capture else { return }
        let now = CACurrentMediaTime()
        let dt = min(now - lastWall, 0.2)
        lastWall = now

        // Smooth the cursor toward the real mouse (computer-use moves it in jumps).
        let target = mouseTopLeft()
        let k = 1 - exp(-dt * 9)
        cursor.x += (target.x - cursor.x) * k
        cursor.y += (target.y - cursor.y) * k
        if hypot(target.x - cursor.x, target.y - cursor.y) < 0.5 { cursor = target }

        var pb: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
        guard let pb else { return }
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: W, height: H, bitsPerComponent: 8,
                                  bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return }
        ctx.interpolationQuality = .high
        if let background { ctx.draw(background, in: CGRect(x: 0, y: 0, width: W, height: H)) }
        let s = CGFloat(W) / stage.width
        // Map a top-left screen rect to the bottom-left canvas.
        func canvas(_ r: CGRect) -> CGRect {
            CGRect(x: (r.minX - stage.minX) * s, y: CGFloat(H) - (r.maxY - stage.minY) * s, width: r.width * s, height: r.height * s)
        }

        // Own on-screen windows, back to front (menus, sheets and Quick Look included).
        let pid = ProcessInfo.processInfo.processIdentifier
        let info = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
        for w in info.reversed() {
            guard (w[kCGWindowOwnerPID as String] as? Int32) == pid,
                  let num = w[kCGWindowNumber as String] as? UInt32,
                  let bd = w[kCGWindowBounds as String] as? NSDictionary,
                  let b = CGRect(dictionaryRepresentation: bd), b.width > 2, b.height > 2,
                  (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.01
            else { continue }
            let layer = w[kCGWindowLayer as String] as? Int ?? 0
            // .optionIncludingWindow = 8; .boundsIgnoreFraming = 1, .bestResolution = 8
            guard let img = capture(.null, 8, num, 1 | 8)?.takeRetainedValue() else { continue }
            let r = canvas(b)
            ctx.saveGState()
            if layer == 0 { ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: 50, color: NSColor.black.withAlphaComponent(0.55).cgColor) }
            else { ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 18, color: NSColor.black.withAlphaComponent(0.35).cgColor) }
            ctx.draw(img, in: r)
            ctx.restoreGState()
        }

        // Click ripples.
        lock.lock(); clicks = clicks.filter { now - $0.1 < 0.5 }; let cs = clicks; lock.unlock()
        for (p, t0) in cs {
            let a = (now - t0) / 0.5
            let c = CGPoint(x: (p.x - stage.minX) * s, y: CGFloat(H) - (p.y - stage.minY) * s)
            let rad = 10 + 26 * a
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.85 * (1 - a)).cgColor)
            ctx.setLineWidth(3)
            ctx.strokeEllipse(in: CGRect(x: c.x - rad, y: c.y - rad, width: rad * 2, height: rad * 2))
        }

        if let ci = cursorImage {
            let cw = CGFloat(17) * s * 1.15, ch = CGFloat(23) * s * 1.15
            let x = (cursor.x - stage.minX) * s - cursorHot.x * s * 1.15
            let yTop = (cursor.y - stage.minY) * s - cursorHot.y * s * 1.15
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: 4, color: NSColor.black.withAlphaComponent(0.4).cgColor)
            ctx.draw(ci, in: CGRect(x: x, y: CGFloat(H) - yTop - ch, width: cw, height: ch))
            ctx.restoreGState()
        }

        // Drop long stretches of identical frames.
        let h = hash(pb)
        if h == lastHash {
            if now - sameSince > idleKeep { return }
        } else { lastHash = h; sameSince = now }
        let time = CMTime(seconds: videoTime, preferredTimescale: 600)
        videoTime += 1.0 / 30
        adaptor.append(pb, withPresentationTime: time)
    }

    private func hash(_ pb: CVPixelBuffer) -> UInt64 {
        guard let p = CVPixelBufferGetBaseAddress(pb)?.assumingMemoryBound(to: UInt64.self) else { return 0 }
        let n = CVPixelBufferGetBytesPerRow(pb) * H / 8
        var h: UInt64 = 1469598103934665603
        var i = 0
        while i < n { h = (h ^ p[i]) &* 1099511628211; i += 97 }
        return h
    }

    static func makeBackground(_ w: Int, _ h: Int) -> CGImage? {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) else { return nil }
        let g = CGGradient(colorsSpace: cs, colors: [CGColor(srgbRed: 0.07, green: 0.09, blue: 0.20, alpha: 1),
                                                    CGColor(srgbRed: 0.10, green: 0.06, blue: 0.22, alpha: 1)] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(g, start: .zero, end: CGPoint(x: w, y: h), options: [])
        for (x, y, r, c) in [(0.18, 0.85, 0.55, CGColor(srgbRed: 0.20, green: 0.75, blue: 0.45, alpha: 0.30)),
                             (0.85, 0.15, 0.60, CGColor(srgbRed: 0.30, green: 0.40, blue: 1.0, alpha: 0.30))] {
            let rg = CGGradient(colorsSpace: cs, colors: [c, c.copy(alpha: 0)!] as CFArray, locations: [0, 1])!
            let p = CGPoint(x: CGFloat(x) * CGFloat(w), y: CGFloat(y) * CGFloat(h))
            ctx.drawRadialGradient(rg, startCenter: p, startRadius: 0, endCenter: p, endRadius: CGFloat(r) * CGFloat(w), options: [])
        }
        return ctx.makeImage()
    }
}
#endif
