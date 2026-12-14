import Foundation
import Combine

@MainActor
final class Transfer: ObservableObject, Identifiable {
    enum Direction { case toMac, toPhone, phoneToPhone }
    enum State: Equatable {
        case queued, running, done, failed(String), cancelled
        var isFinished: Bool {
            switch self { case .done, .failed, .cancelled: return true; default: return false }
        }
    }

    let id = UUID()
    let direction: Direction
    let name: String
    /// toMac / phoneToPhone: path on `backend`. toPhone: local path.
    let source: String
    /// toMac: local folder, or the exact local file URL when `exactDestination`.
    /// toPhone: folder on `backend`. phoneToPhone: folder on `target`.
    let destination: String
    /// The phone the transfer reads from (toMac, phoneToPhone) or writes to (toPhone).
    let backend: PhoneBackend
    /// phoneToPhone only: the receiving phone.
    let target: PhoneBackend?
    let exactDestination: Bool
    var completion: ((Error?) -> Void)?

    @Published var state: State = .queued
    @Published var totalBytes: Int64 = 0
    @Published var transferredBytes: Int64 = 0
    @Published var speed: Double = 0  // bytes/sec
    @Published var finalPath: String = ""
    @Published var protocolName: String = ""

    fileprivate let token = CancelToken()

    init(direction: Direction, backend: PhoneBackend, target: PhoneBackend? = nil,
         name: String, source: String, destination: String,
         exactDestination: Bool = false, completion: ((Error?) -> Void)? = nil) {
        self.direction = direction
        self.backend = backend
        self.target = target
        self.name = name
        self.source = source
        self.destination = destination
        self.exactDestination = exactDestination
        self.completion = completion
    }

    var fraction: Double {
        if state == .done { return 1 }
        guard totalBytes > 0 else { return 0 }
        return min(1, Double(transferredBytes) / Double(totalBytes))
    }

    var eta: Double {
        guard speed > 1 else { return .infinity }
        return Double(max(0, totalBytes - transferredBytes)) / speed
    }
}

@MainActor
final class TransferManager: ObservableObject {
    static let shared = TransferManager()
    /// Posted when a copy changed a folder on a phone; object is the backend, userInfo["dir"] the folder.
    static let phoneChanged = Notification.Name("DroidFinder.phoneChanged")

    @Published private(set) var transfers: [Transfer] = []
    @Published var panelVisible = false

    private var running = false
    private var bag: [UUID: AnyCancellable] = [:]
    /// Transfers that belong to the current batch (reset when the queue goes idle).
    private var batch: Set<UUID> = []

    var active: [Transfer] { transfers.filter { !$0.state.isFinished } }
    var hasActive: Bool { !active.isEmpty }

    /// Overall progress of the current batch (cancelled/failed items excluded).
    var overall: (done: Int64, total: Int64, speed: Double) {
        let relevant = transfers.filter {
            guard batch.contains($0.id) else { return false }
            if case .failed = $0.state { return false }
            return $0.state != .cancelled
        }
        let total = relevant.reduce(0) { $0 + $1.totalBytes }
        let done = relevant.reduce(0) { $0 + ($1.state == .done ? $1.totalBytes : $1.transferredBytes) }
        let speed = relevant.filter { $0.state == .running }.reduce(0) { $0 + $1.speed }
        return (done, total, speed)
    }

    func enqueue(_ t: Transfer) {
        bag[t.id] = t.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        if !hasActive { batch = [] }
        batch.insert(t.id)
        transfers.append(t)
        panelVisible = true
        pump()
    }

    func cancel(_ t: Transfer) {
        if t.state == .queued {
            t.state = .cancelled
            t.completion?(CocoaError(.userCancelled))
            t.completion = nil
        } else if t.state == .running {
            t.token.cancel()
        }
    }

    func cancelAll() { transfers.forEach(cancel) }

    func clearFinished() {
        transfers.removeAll { $0.state.isFinished }
        bag = bag.filter { id, _ in transfers.contains { $0.id == id } }
    }

    private func pump() {
        guard !running, let next = transfers.first(where: { $0.state == .queued }) else { return }
        running = true
        Task {
            await self.run(next, next.backend)
            self.running = false
            self.pump()
        }
    }

    private func run(_ t: Transfer, _ backend: PhoneBackend) async {
        t.state = .running
        t.protocolName = t.target.map { "\(backend.kind.shortName)→\($0.kind.shortName)" } ?? backend.kind.shortName
        var resultError: Error?
        do {
            switch t.direction {
            case .toMac: try await pull(t, backend)
            case .toPhone: try await push(t, backend)
            case .phoneToPhone: try await relay(t, backend, t.target!)
            }
            t.transferredBytes = t.totalBytes
            t.state = .done
        } catch {
            if t.token.isCancelled {
                t.state = .cancelled
                resultError = CocoaError(.userCancelled)
            } else {
                t.state = .failed(error.localizedDescription)
                resultError = error
            }
        }
        t.speed = 0
        t.completion?(resultError)
        t.completion = nil
    }

    /// Runs a copy while mirroring the backend's byte counter into the UI with a speed estimate.
    private func withProgress(_ t: Transfer, base: Int64 = 0, _ work: (ProgressCounter) async throws -> Void) async throws {
        let counter = ProgressCounter()
        let poller = Task { @MainActor in
            var lastBytes: Int64 = 0
            var lastTime = Date()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 300_000_000)
                let bytes = counter.value
                let now = Date()
                let dt = now.timeIntervalSince(lastTime)
                if dt > 0, bytes >= lastBytes {
                    let inst = Double(bytes - lastBytes) / dt
                    t.speed = t.speed == 0 ? inst : t.speed * 0.7 + inst * 0.3
                }
                lastBytes = bytes
                lastTime = now
                t.transferredBytes = min(base + bytes, t.totalBytes)
            }
        }
        defer { poller.cancel() }
        try await work(counter)
    }

    // MARK: - Phone -> Mac

    private func pull(_ t: Transfer, _ backend: PhoneBackend) async throws {
        let fm = FileManager.default
        t.totalBytes = await backend.totalSize(t.source)

        var finalURL = t.exactDestination ? URL(fileURLWithPath: t.destination)
            : URL(fileURLWithPath: t.destination).appendingPathComponent(t.name)
        finalURL = uniqueLocalURL(finalURL)
        let partURL = finalURL.deletingLastPathComponent().appendingPathComponent(finalURL.lastPathComponent + ".part")
        try? fm.removeItem(at: partURL)
        t.finalPath = finalURL.path

        do {
            try await withProgress(t) { counter in
                try await backend.download(t.source, to: partURL, progress: counter, cancel: t.token)
            }
        } catch {
            try? fm.removeItem(at: partURL)
            throw error
        }
        if fm.fileExists(atPath: finalURL.path) { finalURL = uniqueLocalURL(finalURL); t.finalPath = finalURL.path }
        try fm.moveItem(at: partURL, to: finalURL)
    }

    // MARK: - Phone -> phone (through a temporary folder on the Mac)

    private func relay(_ t: Transfer, _ source: PhoneBackend, _ target: PhoneBackend) async throws {
        let fm = FileManager.default
        let size = await source.totalSize(t.source)
        t.totalBytes = size * 2   // copied twice: phone -> Mac -> phone
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "DroidFinder")
            .appendingPathComponent("Relay").appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let local = dir.appendingPathComponent(t.name)
        try await withProgress(t) { counter in
            try await source.download(t.source, to: local, progress: counter, cancel: t.token)
        }
        try await push(t, target, from: local, base: size)
    }

    // MARK: - Mac -> phone

    private func push(_ t: Transfer, _ backend: PhoneBackend, from local: URL? = nil, base: Int64 = 0) async throws {
        let srcURL = local ?? URL(fileURLWithPath: t.source)
        if local == nil { t.totalBytes = localSize(srcURL) }
        let finalPath = await backend.uniquePath(in: t.destination, name: t.name)
        let partPath = finalPath + ".part"
        if await backend.exists(partPath) { try? await backend.delete(partPath) }
        t.finalPath = finalPath

        do {
            try await withProgress(t, base: base) { counter in
                try await backend.upload(srcURL, to: partPath, progress: counter, cancel: t.token)
            }
        } catch {
            try? await backend.delete(partPath)
            throw error
        }
        try await backend.move(partPath, to: finalPath)
        await backend.didFinishUpload(finalPath)
        NotificationCenter.default.post(name: Self.phoneChanged, object: backend, userInfo: ["dir": t.destination])
    }
}

/// Sum of regular-file sizes at a local URL (file or folder).
func localSize(_ url: URL) -> Int64 {
    let fm = FileManager.default
    var isDir: ObjCBool = false
    guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
    if !isDir.boolValue {
        return (try? fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
    }
    var total: Int64 = 0
    if let e = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) {
        for case let f as URL in e {
            if let v = try? f.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), v.isRegularFile == true {
                total += Int64(v.fileSize ?? 0)
            }
        }
    }
    return total
}

func uniqueLocalURL(_ url: URL) -> URL {
    let fm = FileManager.default
    if !fm.fileExists(atPath: url.path) { return url }
    let dir = url.deletingLastPathComponent()
    let ext = url.pathExtension
    let stem = url.deletingPathExtension().lastPathComponent
    for i in 2..<10000 {
        let n = ext.isEmpty ? "\(stem) \(i)" : "\(stem) \(i).\(ext)"
        let u = dir.appendingPathComponent(n)
        if !fm.fileExists(atPath: u.path) { return u }
    }
    return url
}
