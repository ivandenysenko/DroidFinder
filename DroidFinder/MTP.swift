import Foundation

/// libmtp is not thread-safe: every libmtp call runs on this one serial queue.
enum MTP {
    static let queue = DispatchQueue(label: "DroidFinder.mtp", qos: .userInitiated)
    private static var initialized = false
    private static let busyLock = NSLock()
    private static var busyCount = 0

    /// True while an MTP operation is queued or running (e.g. a long copy).
    static var isBusy: Bool { busyLock.lock(); defer { busyLock.unlock() }; return busyCount > 0 }

    private static func markBusy(_ d: Int) { busyLock.lock(); busyCount += d; busyLock.unlock() }

    /// Runs `body` on the MTP queue.
    static func run<T>(_ body: @escaping () throws -> T) async throws -> T {
        markBusy(+1)
        return try await withCheckedThrowingContinuation { c in
            queue.async {
                if !initialized { LIBMTP_Init(); initialized = true }
                let r = Result { try body() }
                markBusy(-1)
                c.resume(with: r)
            }
        }
    }

    struct DetectedDevice {
        let name: String
        let bus: UInt32
        let devnum: UInt8
        /// USB serial number (same as the ADB serial on most phones); empty if unreadable.
        let serial: String
        var key: String { "\(bus)-\(devnum)" }
        /// Stable identity of the phone.
        var id: String { serial.isEmpty ? "mtp:" + key : serial }
    }

    private static var usbContext: OpaquePointer?
    private static var serialCache: [String: String] = [:]

    /// Reads a USB device's serial number with libusb (no interface is claimed). MTP queue only.
    private static func usbSerial(bus: UInt32, devnum: UInt8) -> String {
        let key = "\(bus)-\(devnum)"
        if let s = serialCache[key] { return s }
        if usbContext == nil { libusb_init(&usbContext) }
        var list: UnsafeMutablePointer<OpaquePointer?>?
        let n = libusb_get_device_list(usbContext, &list)
        defer { if let list { libusb_free_device_list(list, 1) } }
        var serial = ""
        if n > 0, let list {
            for i in 0..<Int(n) {
                guard let d = list[i], UInt32(libusb_get_bus_number(d)) == bus,
                      libusb_get_device_address(d) == devnum else { continue }
                var desc = libusb_device_descriptor()
                guard libusb_get_device_descriptor(d, &desc) == 0, desc.iSerialNumber != 0 else { break }
                var h: OpaquePointer?
                guard libusb_open(d, &h) == 0, let h else { break }
                var buf = [UInt8](repeating: 0, count: 256)
                let len = libusb_get_string_descriptor_ascii(h, desc.iSerialNumber, &buf, Int32(buf.count))
                libusb_close(h)
                if len > 0 { serial = String(decoding: buf[0..<Int(len)], as: UTF8.self) }
                break
            }
        }
        serialCache[key] = serial
        return serial
    }

    /// Lists MTP devices on USB without opening them over MTP (so other apps can still use them).
    static func detect() async -> [DetectedDevice] {
        (try? await run { () -> [DetectedDevice] in
            var raw: UnsafeMutablePointer<LIBMTP_raw_device_t>?
            var n: Int32 = 0
            let err = LIBMTP_Detect_Raw_Devices(&raw, &n)
            defer { free(raw) }
            guard err == LIBMTP_ERROR_NONE, let raw, n > 0 else { serialCache = [:]; return [] }
            let present = Set((0..<Int(n)).map { "\(raw[$0].bus_location)-\(raw[$0].devnum)" })
            serialCache = serialCache.filter { present.contains($0.key) }
            return (0..<Int(n)).map { i in
                let e = raw[i].device_entry
                let vendor = e.vendor.map { String(cString: $0) } ?? ""
                let product = e.product.map { String(cString: $0) } ?? "MTP device"
                return DetectedDevice(name: vendor.isEmpty ? product : "\(vendor) \(product)",
                                      bus: raw[i].bus_location, devnum: raw[i].devnum,
                                      serial: usbSerial(bus: raw[i].bus_location, devnum: raw[i].devnum))
            }
        }) ?? []
    }
}

/// Progress context handed to libmtp's C callback.
private final class ProgressBox {
    let base: Int64
    let counter: ProgressCounter
    let cancel: CancelToken
    init(base: Int64, counter: ProgressCounter, cancel: CancelToken) {
        self.base = base; self.counter = counter; self.cancel = cancel
    }
}

private let mtpProgressCallback: LIBMTP_progressfunc_t = { sent, _, data in
    guard let data else { return 0 }
    let box = Unmanaged<ProgressBox>.fromOpaque(data).takeUnretainedValue()
    box.counter.value = box.base + Int64(sent)
    return box.cancel.isCancelled ? 1 : 0
}

/// Talks to the phone with MTP ("File transfer" USB mode). Works without USB debugging.
/// Paths use the same scheme as ADB: the phone's main storage is `PhonePaths.root`.
final class MTPBackend: PhoneBackend {
    let kind = ConnectionKind.mtp
    let deviceName: String
    private var dev: UnsafeMutablePointer<LIBMTP_mtpdevice_t>?
    private let storageId: UInt32

    private struct Node { let id: UInt32; let isDir: Bool; let size: Int64; let modified: Date }
    /// Folder path -> (child name -> node). Touched only on MTP.queue.
    private var children: [String: [String: Node]] = [:]
    private static let rootId: UInt32 = 0xFFFF_FFFF

    private init(dev: UnsafeMutablePointer<LIBMTP_mtpdevice_t>, storageId: UInt32, name: String) {
        self.dev = dev
        self.storageId = storageId
        self.deviceName = name
    }

    static let openHelp = "Unlock the phone, choose “File transfer” in its USB notification, and quit other apps that use the phone over MTP (Android File Transfer, OpenMTP, MacDroid)."

    /// Opens the MTP device at the given USB bus/address (the first one if nil).
    static func open(_ target: MTP.DetectedDevice? = nil) async throws -> MTPBackend {
        try await MTP.run {
            var raw: UnsafeMutablePointer<LIBMTP_raw_device_t>?
            var n: Int32 = 0
            let err = LIBMTP_Detect_Raw_Devices(&raw, &n)
            defer { free(raw) }
            guard err == LIBMTP_ERROR_NONE, let raw, n > 0 else {
                throw PhoneError.failed("No MTP device found.")
            }
            var idx = 0
            if let target {
                guard let i = (0..<Int(n)).first(where: { raw[$0].bus_location == target.bus && raw[$0].devnum == target.devnum }) else {
                    throw PhoneError.failed("The phone was disconnected.")
                }
                idx = i
            }
            guard let dev = LIBMTP_Open_Raw_Device_Uncached(&raw[idx]) else {
                throw PhoneError.failed("Could not open the phone over MTP. " + openHelp)
            }
            var name = ""
            if let m = LIBMTP_Get_Modelname(dev) { name = String(cString: m); free(m) }
            if name.isEmpty, let p = raw[idx].device_entry.product { name = String(cString: p) }
            LIBMTP_Get_Storage(dev, Int32(LIBMTP_STORAGE_SORTBY_NOTSORTED))
            guard let storage = dev.pointee.storage else {
                LIBMTP_Release_Device(dev)
                throw PhoneError.failed("The phone doesn’t share its storage yet. Unlock the phone and choose “File transfer” in its USB notification.")
            }
            return MTPBackend(dev: dev, storageId: storage.pointee.id, name: name.isEmpty ? "Android phone" : name)
        }
    }

    func close() {
        MTP.queue.async { [self] in
            if let dev { LIBMTP_Release_Device(dev) }
            dev = nil
        }
    }

    // MARK: Helpers (call only on MTP.queue)

    private func device() throws -> UnsafeMutablePointer<LIBMTP_mtpdevice_t> {
        guard let dev else { throw PhoneError.failed("The phone was disconnected.") }
        return dev
    }

    private func error(_ what: String) -> Error {
        var msg = what
        if let dev, let e = LIBMTP_Get_Errorstack(dev), let t = e.pointee.error_text {
            msg += ": " + String(cString: t).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let dev { LIBMTP_Clear_Errorstack(dev) }
        return PhoneError.failed(msg)
    }

    private func checkPath(_ path: String) throws {
        guard path == PhonePaths.root || path.hasPrefix(PhonePaths.root + "/") else {
            throw PhoneError.failed("This folder is not available over MTP.")
        }
    }

    private func parent(_ p: String) -> String { (p as NSString).deletingLastPathComponent }
    private func name(_ p: String) -> String { (p as NSString).lastPathComponent }

    /// Lists a folder on the phone and refreshes the cache for it.
    @discardableResult
    private func listSync(_ dir: String) throws -> [String: Node] {
        try checkPath(dir)
        let d = try device()
        let folderId: UInt32
        if dir == PhonePaths.root { folderId = Self.rootId }
        else {
            guard let node = try lookup(dir), node.isDir else { throw PhoneError.failed("Folder not found: \(name(dir))") }
            folderId = node.id
        }
        LIBMTP_Clear_Errorstack(d)
        var result: [String: Node] = [:]
        var f = LIBMTP_Get_Files_And_Folders(d, storageId, folderId)
        if f == nil, LIBMTP_Get_Errorstack(d) != nil { throw error("Could not list folder") }
        while let cur = f {
            let item = cur.pointee
            if let cname = item.filename {
                let n = String(cString: cname)
                let isDir = item.filetype == LIBMTP_FILETYPE_FOLDER
                result[n] = Node(id: item.item_id, isDir: isDir, size: isDir ? 0 : Int64(item.filesize),
                                 modified: Date(timeIntervalSince1970: TimeInterval(item.modificationdate)))
            }
            f = item.next
            LIBMTP_destroy_file_t(cur)
        }
        children[dir] = result
        return result
    }

    /// Finds a path using the cache (lists parent folders as needed).
    private func lookup(_ path: String, fresh: Bool = false) throws -> Node? {
        if path == PhonePaths.root { return Node(id: Self.rootId, isDir: true, size: 0, modified: Date()) }
        try checkPath(path)
        let p = parent(path)
        let kids: [String: Node]
        if !fresh, let cached = children[p] { kids = cached } else { kids = try listSync(p) }
        return kids[name(path)]
    }

    /// Parent id for creating objects (libmtp uses 0 for the storage root).
    private func createParentId(_ dir: String) throws -> UInt32 {
        if dir == PhonePaths.root { return 0 }
        guard let n = try lookup(dir), n.isDir else { throw PhoneError.failed("Folder not found: \(name(dir))") }
        return n.id
    }

    private func invalidate(_ dir: String) {
        children[dir] = nil
        children = children.filter { !$0.key.hasPrefix(dir + "/") }
    }

    private func sizeSync(_ path: String) throws -> Int64 {
        guard let n = try lookup(path) else { return 0 }
        if !n.isDir { return n.size }
        var sum: Int64 = 0
        for (n, node) in try listSync(path) {
            sum += try node.isDir ? sizeSync((path as NSString).appendingPathComponent(n)) : node.size
        }
        return sum
    }

    private func deleteSync(_ path: String, _ node: Node) throws {
        let d = try device()
        if node.isDir {
            for (n, child) in try listSync(path) {
                try deleteSync((path as NSString).appendingPathComponent(n), child)
            }
        }
        if LIBMTP_Delete_Object(d, node.id) != 0 { throw error("Could not delete “\(name(path))”") }
    }

    private func createFolderSync(_ path: String) throws -> UInt32 {
        let d = try device()
        let pid = try createParentId(parent(path))
        let cname = strdup(name(path))
        defer { free(cname) }
        let id = LIBMTP_Create_Folder(d, cname, pid, storageId)
        if id == 0 { throw error("Could not create folder “\(name(path))”") }
        invalidate(parent(path))
        return id
    }

    // MARK: PhoneBackend

    func list(_ dir: String) async throws -> [RemoteFile] {
        try await MTP.run { [self] in
            try listSync(dir).map { n, node in
                RemoteFile(path: (dir as NSString).appendingPathComponent(n), name: n, isDirectory: node.isDir,
                           size: node.size, modified: node.modified)
            }
        }
    }

    func exists(_ path: String) async -> Bool {
        (try? await MTP.run { [self] in try lookup(path, fresh: true) != nil }) ?? false
    }

    func isDirectory(_ path: String) async -> Bool {
        (try? await MTP.run { [self] in try lookup(path)?.isDir ?? false }) ?? false
    }

    func totalSize(_ path: String) async -> Int64 {
        (try? await MTP.run { [self] in try sizeSync(path) }) ?? 0
    }

    func storageInfo() async -> StorageInfo? {
        try? await MTP.run { [self] () -> StorageInfo? in
            let d = try device()
            LIBMTP_Get_Storage(d, Int32(LIBMTP_STORAGE_SORTBY_NOTSORTED))   // refreshes free space
            var s = d.pointee.storage
            while let cur = s {
                if cur.pointee.id == storageId {
                    return StorageInfo(total: Int64(cur.pointee.MaxCapacity), free: Int64(cur.pointee.FreeSpaceInBytes))
                }
                s = cur.pointee.next
            }
            return nil
        }
    }

    func mkdir(_ path: String) async throws {
        _ = try await MTP.run { [self] in try createFolderSync(path) }
    }

    func move(_ from: String, to: String) async throws {
        try await MTP.run { [self] in
            guard let node = try lookup(from, fresh: true) else { throw PhoneError.failed("“\(name(from))” no longer exists.") }
            if try lookup(to, fresh: true) != nil { throw PhoneError.failed("An item named “\(name(to))” already exists.") }
            let d = try device()
            if parent(from) != parent(to) {
                let newParent = try createParentId(parent(to))
                if LIBMTP_Move_Object(d, node.id, storageId, newParent) != 0 { throw error("Could not move “\(name(from))”") }
                invalidate(parent(from)); invalidate(parent(to)); invalidate(from)
            }
            guard name(from) != name(to) else { return }
            // Use libmtp's rename calls (not Set_Object_String) so libmtp's object cache is updated too.
            var r: Int32
            if node.isDir {
                guard let fo = LIBMTP_new_folder_t() else { throw PhoneError.failed("Out of memory") }
                defer { LIBMTP_destroy_folder_t(fo) }
                fo.pointee.folder_id = node.id
                fo.pointee.parent_id = try createParentId(parent(to))
                fo.pointee.storage_id = storageId
                fo.pointee.name = strdup(name(from))
                r = LIBMTP_Set_Folder_Name(d, fo, name(to))
            } else {
                guard let f = LIBMTP_Get_Filemetadata(d, node.id) else { throw error("Could not rename") }
                defer { LIBMTP_destroy_file_t(f) }
                r = LIBMTP_Set_File_Name(d, f, name(to))
            }
            if r != 0 { throw error("Could not rename") }
            invalidate(parent(to))
            invalidate(from)
        }
    }

    // MARK: Search (walks folders one by one; each folder is its own MTP call so other work can interleave)

    func search(in dir: String, query: String, cancel: CancelToken,
                onResults: @escaping ([RemoteFile]) -> Void) async throws {
        var queue = [dir]
        while !queue.isEmpty {
            if cancel.isCancelled { throw CocoaError(.userCancelled) }
            let folder = queue.removeFirst()
            guard let kids = try? await MTP.run({ [self] in try listSync(folder) }) else { continue }
            var found: [RemoteFile] = []
            for (n, node) in kids.sorted(by: { $0.key < $1.key }) {
                let p = (folder as NSString).appendingPathComponent(n)
                if node.isDir { queue.append(p) }
                if nameMatches(n, query) {
                    found.append(RemoteFile(path: p, name: n, isDirectory: node.isDir, size: node.size, modified: node.modified))
                }
            }
            if !found.isEmpty { onResults(found) }
        }
    }

    // MARK: Thumbnails

    func thumbnailData(_ f: RemoteFile) async -> Data? {
        guard f.isImage else { return nil }   // Android's MTP server has no video thumbnails
        return try? await MTP.run { [self] () -> Data? in
            guard let node = try lookup(f.path) else { return nil }
            let d = try device()
            var buf: UnsafeMutablePointer<UInt8>?
            var size: UInt32 = 0
            if LIBMTP_Get_Thumbnail(d, node.id, &buf, &size) == 0, let buf, size > 0 {
                defer { free(buf) }
                return Data(bytes: buf, count: Int(size))
            }
            LIBMTP_Clear_Errorstack(d)
            guard node.size <= 25_000_000 else { return nil }
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: tmp) }
            guard LIBMTP_Get_File_To_File(d, node.id, tmp.path, nil, nil) == 0 else { LIBMTP_Clear_Errorstack(d); return nil }
            return try? Data(contentsOf: tmp)
        }
    }

    func delete(_ path: String) async throws {
        try await MTP.run { [self] in
            guard let node = try lookup(path, fresh: true) else { return }
            defer { invalidate(parent(path)); invalidate(path) }
            try deleteSync(path, node)
        }
    }

    func uniquePath(in dir: String, name n: String) async -> String {
        let base = (dir as NSString).appendingPathComponent(n)
        return (try? await MTP.run { [self] in
            let kids = try listSync(dir)
            if kids[n] == nil, kids[n + ".part"] == nil { return base }
            let ext = (n as NSString).pathExtension
            let stem = (n as NSString).deletingPathExtension
            for i in 2..<1000 {
                let c = ext.isEmpty ? "\(stem) \(i)" : "\(stem) \(i).\(ext)"
                if kids[c] == nil, kids[c + ".part"] == nil { return (dir as NSString).appendingPathComponent(c) }
            }
            return base
        }) ?? base
    }

    // MARK: Transfers (progress comes from libmtp's callback)

    func download(_ remote: String, to local: URL, progress: ProgressCounter, cancel: CancelToken) async throws {
        try await MTP.run { [self] in
            guard let node = try lookup(remote, fresh: true) else { throw PhoneError.failed("“\(name(remote))” no longer exists.") }
            var done: Int64 = 0
            try pullSync(remote, node, to: local, done: &done, progress: progress, cancel: cancel)
        }
    }

    private func pullSync(_ path: String, _ node: Node, to local: URL, done: inout Int64,
                          progress: ProgressCounter, cancel: CancelToken) throws {
        if cancel.isCancelled { throw CocoaError(.userCancelled) }
        if node.isDir {
            try FileManager.default.createDirectory(at: local, withIntermediateDirectories: false)
            for (n, child) in try listSync(path).sorted(by: { $0.key < $1.key }) {
                try pullSync((path as NSString).appendingPathComponent(n), child,
                             to: local.appendingPathComponent(n), done: &done, progress: progress, cancel: cancel)
            }
            return
        }
        let d = try device()
        let box = ProgressBox(base: done, counter: progress, cancel: cancel)
        let ctx = Unmanaged.passRetained(box).toOpaque()
        defer { Unmanaged<ProgressBox>.fromOpaque(ctx).release() }
        let r = LIBMTP_Get_File_To_File(d, node.id, local.path, mtpProgressCallback, ctx)
        if cancel.isCancelled { throw CocoaError(.userCancelled) }
        if r != 0 { throw error("Could not copy “\(node.isDir ? "" : name(path))”") }
        done += node.size
        progress.value = done
    }

    func upload(_ local: URL, to remote: String, progress: ProgressCounter, cancel: CancelToken) async throws {
        try await MTP.run { [self] in
            var done: Int64 = 0
            defer { invalidate(parent(remote)) }
            try pushSync(local, to: remote, done: &done, progress: progress, cancel: cancel)
        }
    }

    private func pushSync(_ local: URL, to remote: String, done: inout Int64,
                          progress: ProgressCounter, cancel: CancelToken) throws {
        if cancel.isCancelled { throw CocoaError(.userCancelled) }
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: local.path, isDirectory: &isDir)
        if isDir.boolValue {
            _ = try createFolderSync(remote)
            let items = try FileManager.default.contentsOfDirectory(at: local, includingPropertiesForKeys: nil)
            for item in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                try pushSync(item, to: (remote as NSString).appendingPathComponent(item.lastPathComponent),
                             done: &done, progress: progress, cancel: cancel)
            }
            invalidate(remote)
            return
        }
        let d = try device()
        let size = localSize(local)
        guard let f = LIBMTP_new_file_t() else { throw PhoneError.failed("Out of memory") }
        defer { LIBMTP_destroy_file_t(f) }   // also frees filename
        f.pointee.filename = strdup(name(remote))
        f.pointee.filesize = UInt64(size)
        f.pointee.filetype = LIBMTP_FILETYPE_UNKNOWN
        f.pointee.parent_id = try createParentId(parent(remote))
        f.pointee.storage_id = storageId
        let box = ProgressBox(base: done, counter: progress, cancel: cancel)
        let ctx = Unmanaged.passRetained(box).toOpaque()
        defer { Unmanaged<ProgressBox>.fromOpaque(ctx).release() }
        let r = LIBMTP_Send_File_From_File(d, local.path, f, mtpProgressCallback, ctx)
        if cancel.isCancelled { throw CocoaError(.userCancelled) }
        if r != 0 { throw error("Could not copy “\(local.lastPathComponent)”") }
        done += size
        progress.value = done
    }
}
