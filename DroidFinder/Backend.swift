import Foundation
import UniformTypeIdentifiers

/// Which protocol the app is using to talk to the phone.
enum ConnectionKind: String {
    case adb, adbWiFi, mtp

    var shortName: String {
        switch self {
        case .adb: return "ADB"
        case .adbWiFi: return "WI-FI"
        case .mtp: return "MTP"
        }
    }
    var longName: String {
        switch self {
        case .adb: return "ADB (USB debugging)"
        case .adbWiFi: return "ADB over Wi-Fi"
        case .mtp: return "MTP (File transfer)"
        }
    }
    var symbol: String {
        switch self {
        case .adb: return "cable.connector"
        case .adbWiFi: return "wifi"
        case .mtp: return "cable.connector.horizontal"
        }
    }
    var isADB: Bool { self != .mtp }
}

/// User preference for choosing a protocol.
enum ConnectionPreference: String, CaseIterable, Identifiable {
    case automatic, adbOnly, mtpOnly
    var id: String { rawValue }
    var title: String {
        switch self {
        case .automatic: return "Automatic (ADB first, then MTP)"
        case .adbOnly: return "ADB Only"
        case .mtpOnly: return "MTP Only"
        }
    }
}

enum PhoneError: LocalizedError {
    case failed(String)
    var errorDescription: String? {
        switch self { case .failed(let m): return m }
    }
}

enum PhonePaths {
    /// Path of the phone's shared storage. Both backends expose it under this path.
    static let root = "/storage/emulated/0"
}

/// Capacity of the phone's shared storage, in bytes.
struct StorageInfo: Equatable {
    var total: Int64
    var free: Int64
    var used: Int64 { max(0, total - free) }
    var fraction: Double { total > 0 ? Double(used) / Double(total) : 0 }
}

/// Everything the browser and the transfer queue need from a connection.
protocol PhoneBackend: AnyObject {
    var kind: ConnectionKind { get }
    var deviceName: String { get }

    func list(_ dir: String) async throws -> [RemoteFile]
    func exists(_ path: String) async -> Bool
    func isDirectory(_ path: String) async -> Bool
    /// Total bytes of regular files at path (file or folder, recursive).
    func totalSize(_ path: String) async -> Int64
    func mkdir(_ path: String) async throws
    /// Rename and/or move to another folder (`to` is the full new path; it must not exist).
    func move(_ from: String, to: String) async throws
    func delete(_ path: String) async throws
    func uniquePath(in dir: String, name: String) async -> String

    /// Copies a phone file/folder to `local` (which must not exist), reporting bytes copied.
    func download(_ remote: String, to local: URL, progress: ProgressCounter, cancel: CancelToken) async throws
    /// Copies a Mac file/folder to `remote` (which must not exist), reporting bytes copied.
    func upload(_ local: URL, to remote: String, progress: ProgressCounter, cancel: CancelToken) async throws
    /// Total and free space of the phone's shared storage.
    func storageInfo() async -> StorageInfo?
    /// Recursive search below `dir` (name contains `query`, case-insensitive). Results may arrive in batches.
    func search(in dir: String, query: String, cancel: CancelToken,
                onResults: @escaping ([RemoteFile]) -> Void) async throws
    /// Image data a small thumbnail can be made from (an embedded thumbnail is enough), or nil.
    func thumbnailData(_ file: RemoteFile) async -> Data?
    /// Called after an upload has been renamed to its final name.
    func didFinishUpload(_ path: String) async
    /// Releases the connection.
    func close()
}

extension PhoneBackend {
    func thumbnailData(_ file: RemoteFile) async -> Data? { nil }
    func didFinishUpload(_ path: String) async {}
    func close() {}
}

final class ProgressCounter: @unchecked Sendable {
    private var v: Int64 = 0
    private let lock = NSLock()
    var value: Int64 {
        get { lock.lock(); defer { lock.unlock() }; return v }
        set { lock.lock(); v = newValue; lock.unlock() }
    }
}

final class CancelToken: @unchecked Sendable {
    private var cancelled = false
    private var handlers: [() -> Void] = []
    private let lock = NSLock()

    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }

    func cancel() {
        lock.lock()
        cancelled = true
        let hs = handlers
        handlers = []
        lock.unlock()
        hs.forEach { $0() }
    }

    /// Runs `f` on cancel (immediately if already cancelled).
    func onCancel(_ f: @escaping () -> Void) {
        lock.lock()
        if cancelled { lock.unlock(); f(); return }
        handlers.append(f)
        lock.unlock()
    }
}

extension RemoteFile {
    var isImage: Bool { !isDirectory && utType.conforms(to: .image) }
    var isVideo: Bool { !isDirectory && (utType.conforms(to: .movie) || utType.conforms(to: .video)) }
    var hasThumbnail: Bool { isImage || isVideo }
}

/// Case/diacritic-insensitive name match used by search on both backends.
func nameMatches(_ name: String, _ query: String) -> Bool {
    name.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
}
