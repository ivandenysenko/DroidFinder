import Foundation
import ImageIO

/// Result of running a command-line process.
struct ProcResult {
    var status: Int32
    var out: Data
    var err: String
    var outString: String { String(decoding: out, as: UTF8.self) }
    var ok: Bool { status == 0 }
}

/// Quote a string for the Android (mksh/toybox) shell.
func shq(_ s: String) -> String {
    "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

enum ADB {
    /// Finds the adb executable. Never downloads or bundles it.
    static func locate() -> String? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        var candidates = [
            "/opt/homebrew/bin/adb",
            "\(home)/Library/Android/sdk/platform-tools/adb",
            "/usr/local/bin/adb",
        ]
        let env = ProcessInfo.processInfo.environment
        for key in ["ANDROID_HOME", "ANDROID_SDK_ROOT"] {
            if let v = env[key] { candidates.append("\(v)/platform-tools/adb") }
        }
        if let path = env["PATH"] {
            candidates += path.split(separator: ":").map { "\($0)/adb" }
        }
        return candidates.first { fm.isExecutableFile(atPath: $0) }
    }

    /// Runs a process to completion off the main thread (optionally killed after `timeout` or on cancel).
    static func exec(_ exe: String, _ args: [String], timeout: Double? = nil,
                     cancel: CancelToken? = nil) async -> ProcResult {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: exe)
                p.arguments = args
                let o = Pipe(), e = Pipe()
                p.standardOutput = o
                p.standardError = e
                p.standardInput = FileHandle.nullDevice
                do { try p.run() } catch {
                    cont.resume(returning: ProcResult(status: -1, out: Data(), err: error.localizedDescription))
                    return
                }
                if let timeout {
                    DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { if p.isRunning { p.terminate() } }
                }
                cancel?.onCancel { if p.isRunning { p.terminate() } }
                var errData = Data()
                let g = DispatchGroup()
                g.enter()
                DispatchQueue.global().async {
                    errData = e.fileHandleForReading.readDataToEndOfFile()
                    g.leave()
                }
                let outData = o.fileHandleForReading.readDataToEndOfFile()
                g.wait()
                p.waitUntilExit()
                cont.resume(returning: ProcResult(status: p.terminationStatus, out: outData,
                                                  err: String(decoding: errData, as: UTF8.self)))
            }
        }
    }
}

// MARK: - Device list

struct AndroidDevice: Equatable, Hashable {
    enum State: String { case device, unauthorized, offline, noPermissions, other }
    var serial: String
    var state: State
    var model: String
    var isUSB = false

    var displayName: String { model.isEmpty ? serial : model }
    /// Connected over Wi-Fi (adb tcpip or Wireless debugging).
    var isNetwork: Bool { !isUSB && (serial.contains(":") || serial.contains("._adb-tls-connect")) }
}

func parseDevices(_ text: String) -> [AndroidDevice] {
    var result: [AndroidDevice] = []
    for line in text.split(separator: "\n") {
        let s = line.trimmingCharacters(in: .whitespaces)
        if s.isEmpty || s.hasPrefix("List of devices") || s.hasPrefix("*") { continue }
        let fields = s.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard fields.count >= 2 else { continue }
        let state: AndroidDevice.State
        switch fields[1] {
        case "device": state = .device
        case "unauthorized": state = .unauthorized
        case "offline": state = .offline
        case "no": state = .noPermissions
        default: state = .other
        }
        var model = ""
        var usb = false
        for f in fields.dropFirst(2) {
            if f.hasPrefix("model:") { model = String(f.dropFirst(6)).replacingOccurrences(of: "_", with: " ") }
            if f.hasPrefix("usb:") { usb = true }
        }
        result.append(AndroidDevice(serial: fields[0], state: state, model: model, isUSB: usb))
    }
    // USB connections first: they are faster than Wi-Fi.
    return result.sorted { $0.isUSB && !$1.isUSB }
}

// MARK: - ADB backend

final class ADBBackend: PhoneBackend {
    let adbPath: String
    let serial: String
    let deviceName: String
    let isWireless: Bool
    var kind: ConnectionKind { isWireless ? .adbWiFi : .adb }

    init(adbPath: String, device: AndroidDevice) {
        self.adbPath = adbPath
        self.serial = device.serial
        self.deviceName = device.displayName
        self.isWireless = device.isNetwork
    }

    /// Binary-safe output of a device command.
    func execOut(_ cmd: String, cancel: CancelToken? = nil) async -> Data {
        await ADB.exec(adbPath, ["-s", serial, "exec-out", cmd], cancel: cancel).out
    }

    func adb(_ args: [String]) async -> ProcResult {
        await ADB.exec(adbPath, ["-s", serial] + args)
    }

    /// Runs a shell command on the device, passed as one argument so the remote shell gets it verbatim.
    func shell(_ cmd: String, cancel: CancelToken? = nil) async -> ProcResult {
        var r = await ADB.exec(adbPath, ["-s", serial, "shell", cmd], cancel: cancel)
        // Before Android 7 the output goes through a terminal, which ends lines with CR LF.
        if r.out.contains(0x0D) {
            r.out = Data(r.outString.replacingOccurrences(of: "\r\n", with: "\n").utf8)
        }
        return r
    }

    /// Like `shell`, but with the command's own exit status: before Android 7 adb always reports success.
    private func checkedShell(_ cmd: String) async -> ProcResult {
        let marker = "DROIDFINDER_STATUS="
        var r = await shell("\(cmd); echo \"\(marker)$?\"")
        let text = r.outString
        guard let m = text.range(of: marker, options: .backwards),
              let status = Int32(text[m.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)) else {
            if r.ok { r.status = -1 }   // the connection was lost halfway
            return r
        }
        r.status = status
        r.out = Data(text[..<m.lowerBound].utf8)
        return r
    }

    /// Prints “size|mtime|type|name” for each argument. Android 6 has no `stat -L` (follow links).
    private func statCommand(_ args: String) -> String {
        "L=-L; stat -L -c %s /system >/dev/null 2>&1 || L=; stat $L -c '%s|%Y|%F|%n' -- \(args) 2>/dev/null; true"
    }

    func list(_ dir: String) async throws -> [RemoteFile] {
        let cmd = "cd \(shq(dir)) 2>/dev/null || { echo 'ERR_NOT_ACCESSIBLE'; exit 3; }; " + statCommand(".* *")
        let r = await shell(cmd)
        let text = r.outString
        if text.hasPrefix("ERR_NOT_ACCESSIBLE") {
            throw PhoneError.failed("Cannot open this folder (it may be protected by Android).")
        }
        if !r.ok {
            throw PhoneError.failed(r.err.isEmpty ? "adb failed (\(r.status))" : r.err.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        var files: [RemoteFile] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let parts = line.split(separator: "|", maxSplits: 3, omittingEmptySubsequences: false)
            guard parts.count == 4 else { continue }
            let name = String(parts[3])
            if name == "." || name == ".." || name == "*" || name == ".*" || name.isEmpty { continue }
            let isDir = parts[2] == "directory"
            files.append(RemoteFile(path: (dir as NSString).appendingPathComponent(name),
                                    name: name, isDirectory: isDir,
                                    size: isDir ? 0 : (Int64(parts[0]) ?? 0),
                                    modified: Date(timeIntervalSince1970: TimeInterval(parts[1]) ?? 0)))
        }
        if files.isEmpty {
            // Never show a folder as empty just because its contents could not be read.
            let names = await shell("ls -a \(shq(dir)) 2>/dev/null").outString.split(separator: "\n")
            if names.contains(where: { $0 != "." && $0 != ".." }) {
                throw PhoneError.failed("This folder has items, but their details could not be read. " +
                                        "The Android version may be too old for adb browsing (Android 6 or later is needed).")
            }
        }
        return files
    }

    // MARK: Search

    /// Path lists from `find`, cached briefly so typing a longer query doesn't re-scan the phone.
    private var findCache: [String: (date: Date, paths: [String])] = [:]
    private let findLock = NSLock()

    func search(in dir: String, query: String, cancel: CancelToken,
                onResults: @escaping ([RemoteFile]) -> Void) async throws {
        var paths: [String]
        findLock.lock()
        let cached = findCache[dir]
        findLock.unlock()
        if let cached, Date().timeIntervalSince(cached.date) < 60 {
            paths = cached.paths
        } else {
            let r = await ADB.exec(adbPath, ["-s", serial, "exec-out", "find \(shq(dir)) -mindepth 1 2>/dev/null"], cancel: cancel)
            if cancel.isCancelled { throw CocoaError(.userCancelled) }
            paths = r.outString.split(separator: "\n").map(String.init)
            findLock.lock(); findCache[dir] = (Date(), paths); findLock.unlock()
        }
        // Match on the Mac: the phone's tools can't case-fold Cyrillic.
        let matches = paths.filter { nameMatches(($0 as NSString).lastPathComponent, query) }.prefix(3000)
        var batch: [String] = []
        for p in matches {
            batch.append(p)
            if batch.count == 200 { try await statBatch(batch, cancel, onResults); batch = [] }
        }
        if !batch.isEmpty { try await statBatch(batch, cancel, onResults) }
    }

    private func statBatch(_ paths: [String], _ cancel: CancelToken,
                           _ onResults: @escaping ([RemoteFile]) -> Void) async throws {
        if cancel.isCancelled { throw CocoaError(.userCancelled) }
        let r = await shell(statCommand(paths.map(shq).joined(separator: " ")), cancel: cancel)
        if cancel.isCancelled { throw CocoaError(.userCancelled) }
        var files: [RemoteFile] = []
        for line in r.outString.split(separator: "\n") {
            let parts = line.split(separator: "|", maxSplits: 3, omittingEmptySubsequences: false)
            guard parts.count == 4 else { continue }
            let path = String(parts[3])
            let isDir = parts[2] == "directory"
            files.append(RemoteFile(path: path, name: (path as NSString).lastPathComponent, isDirectory: isDir,
                                    size: isDir ? 0 : (Int64(parts[0]) ?? 0),
                                    modified: Date(timeIntervalSince1970: TimeInterval(parts[1]) ?? 0)))
        }
        onResults(files)
    }

    func invalidateSearchCache() {
        findLock.lock(); findCache = [:]; findLock.unlock()
    }

    // MARK: Thumbnails

    /// path -> (MediaStore id, media_type) for each folder, so video/still thumbnails can be read from MediaStore.
    private var mediaIds: [String: [String: (Int, Int)]] = [:]
    private let mediaLock = NSLock()

    func thumbnailData(_ f: RemoteFile) async -> Data? {
        if f.isImage {
            // JPEGs carry a small thumbnail in their first few KB.
            let head = await execOut("head -c 131072 \(shq(f.path))")
            if hasEmbeddedThumbnail(head) { return head }
            if f.size <= 25_000_000 { return await execOut("cat \(shq(f.path))") }
            return await mediaStoreThumbnail(f)
        }
        if f.isVideo { return await mediaStoreThumbnail(f) }
        return nil
    }

    private func mediaStoreThumbnail(_ f: RemoteFile) async -> Data? {
        let dir = (f.path as NSString).deletingLastPathComponent
        mediaLock.lock()
        var ids = mediaIds[dir]
        mediaLock.unlock()
        if ids == nil {
            // _data >= 'dir/' AND _data < 'dir0' selects everything inside dir ('0' follows '/').
            let sqlDir = dir.replacingOccurrences(of: "'", with: "''")
            let whereClause = "_data >= '\(sqlDir)/' AND _data < '\(sqlDir)0'"
            let r = await shell("content query --uri content://media/external/file --projection _id:_data:media_type --where \(shq(whereClause))")
            var map: [String: (Int, Int)] = [:]
            for line in r.outString.split(separator: "\n") {
                guard let idR = line.range(of: "_id="), let dataR = line.range(of: ", _data="),
                      let typeR = line.range(of: ", media_type=", options: .backwards) else { continue }
                let id = Int(line[idR.upperBound..<dataR.lowerBound]) ?? 0
                let path = String(line[dataR.upperBound..<typeR.lowerBound])
                let type = Int(line[typeR.upperBound...].trimmingCharacters(in: .whitespaces)) ?? 0
                map[path] = (id, type)
            }
            mediaLock.lock(); mediaIds[dir] = map; mediaLock.unlock()
            ids = map
        }
        guard let (id, type) = ids?[f.path], id > 0 else { return nil }
        let kind = type == 3 ? "video" : "images"
        let data = await execOut("content read --uri content://media/external/\(kind)/media/\(id)/thumbnail")
        return data.count > 100 && data.starts(with: [0xFF, 0xD8]) ? data : nil
    }

    func exists(_ path: String) async -> Bool {
        await shell("[ -e \(shq(path)) ] && echo Y || echo N").outString.hasPrefix("Y")
    }

    func isDirectory(_ path: String) async -> Bool {
        await shell("[ -d \(shq(path)) ] && echo Y || echo N").outString.hasPrefix("Y")
    }

    func totalSize(_ path: String) async -> Int64 {
        let p = shq(path)
        // Android 6 has no awk and its `find … {} +` runs nothing: there the sizes are added up here.
        let r = await shell("if [ ! -d \(p) ]; then stat -c %s \(p) 2>/dev/null || echo 0; " +
                            "elif echo | awk 1 >/dev/null 2>&1; then find \(p) -type f -exec stat -c %s {} + 2>/dev/null | awk '{s+=$1} END {printf \"%.0f\\n\", s}'; " +
                            "else find \(p) -type f -print0 2>/dev/null | xargs -0 stat -c %s 2>/dev/null; fi")
        return r.outString.split(separator: "\n").reduce(0) { $0 + (Int64($1) ?? 0) }
    }

    func mkdir(_ path: String) async throws {
        let r = await checkedShell("mkdir \(shq(path))")
        if !r.ok { throw PhoneError.failed(cleanErr(r, "Could not create folder")) }
        invalidateSearchCache()
    }

    func move(_ from: String, to: String) async throws {
        if await exists(to) { throw PhoneError.failed("An item named “\((to as NSString).lastPathComponent)” already exists.") }
        let r = await checkedShell("mv -n \(shq(from)) \(shq(to))")
        if !r.ok { throw PhoneError.failed(cleanErr(r, "Could not move")) }
        invalidateSearchCache()
    }

    func delete(_ path: String) async throws {
        let r = await checkedShell("rm -rf \(shq(path))")
        if !r.ok { throw PhoneError.failed(cleanErr(r, "Could not delete")) }
        invalidateSearchCache()
    }

    func uniquePath(in dir: String, name: String) async -> String {
        let base = (dir as NSString).appendingPathComponent(name)
        if !(await exists(base)) { return base }
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        for i in 2..<1000 {
            let n = ext.isEmpty ? "\(stem) \(i)" : "\(stem) \(i).\(ext)"
            let p = (dir as NSString).appendingPathComponent(n)
            if !(await exists(p)) { return p }
        }
        return base
    }

    func storageInfo() async -> StorageInfo? {
        // df -k columns: Filesystem 1K-blocks Used Available Use% Mounted-on
        let r = await shell("df -k \(shq(PhonePaths.root)) | tail -1")
        let f = r.outString.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" })
        if f.count >= 4, let total = Int64(f[1]), let avail = Int64(f[3]) {
            return StorageInfo(total: total * 1024, free: avail * 1024)
        }
        // Android 6: `df` has no -k and prints rounded sizes.
        let n = await shell("stat -f -c '%b %a %S' \(shq(PhonePaths.root))").outString
            .split(whereSeparator: { $0 == " " || $0 == "\n" }).compactMap { Int64($0) }
        guard n.count == 3 else { return nil }
        return StorageInfo(total: n[0] * n[2], free: n[1] * n[2])
    }

    /// Asks Android's media scanner to index a new file so it shows in Photos etc.
    func didFinishUpload(_ path: String) async {
        invalidateSearchCache()
        guard !(await isDirectory(path)) else { return }
        let uri = "file://" + (path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path)
        _ = await shell("am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d \(shq(uri)) >/dev/null 2>&1")
    }

    // MARK: Transfers (progress = polling the size of the destination)

    func download(_ remote: String, to local: URL, progress: ProgressCounter, cancel: CancelToken) async throws {
        try await runTransfer(["pull", remote, local.path], progress: progress, cancel: cancel,
                              interval: 0.4) { localSize(local) }
    }

    func upload(_ local: URL, to remote: String, progress: ProgressCounter, cancel: CancelToken) async throws {
        try await runTransfer(["push", local.path, remote], progress: progress, cancel: cancel,
                              interval: 0.8) { [self] in await totalSize(remote) }
    }

    private func runTransfer(_ args: [String], progress: ProgressCounter, cancel: CancelToken,
                             interval: Double, measure: @escaping () async -> Int64) async throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: adbPath)
        p.arguments = ["-s", serial] + args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        let output = OutputBuffer()
        pipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if !d.isEmpty { output.append(d) }
        }
        let exited = ExitFlag()
        p.terminationHandler = { _ in exited.set() }
        try p.run()
        cancel.onCancel { if p.isRunning { p.terminate() } }

        while !exited.isSet {
            try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            if exited.isSet { break }
            progress.value = await measure()
        }
        p.waitUntilExit()
        pipe.fileHandleForReading.readabilityHandler = nil
        if cancel.isCancelled { throw CocoaError(.userCancelled) }
        if p.terminationStatus != 0 {
            let msg = output.text.split(separator: "\n")
                .filter { $0.contains("error") || $0.contains("failed") || $0.contains("No such") || $0.contains("Permission") }
                .joined(separator: "\n")
            throw PhoneError.failed(msg.isEmpty ? "adb \(args[0]) failed (\(p.terminationStatus))" : msg)
        }
    }

    private func cleanErr(_ r: ProcResult, _ prefix: String) -> String {
        let msg = (r.err + r.outString).trimmingCharacters(in: .whitespacesAndNewlines)
        return msg.isEmpty ? prefix : "\(prefix): \(msg)"
    }
}

final class OutputBuffer: @unchecked Sendable {
    private var data = Data()
    private let lock = NSLock()
    func append(_ d: Data) { lock.lock(); data.append(d); lock.unlock() }
    var text: String { lock.lock(); defer { lock.unlock() }; return String(decoding: data, as: UTF8.self) }
}

final class ExitFlag: @unchecked Sendable {
    private var v = false
    private let lock = NSLock()
    func set() { lock.lock(); v = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return v }
}

/// True when the image data contains an embedded (EXIF) thumbnail.
func hasEmbeddedThumbnail(_ data: Data) -> Bool {
    guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
    // Without an EXIF thumbnail ImageIO hands back the (truncated) main image, so only accept small ones.
    let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageIfAbsent: false]
    guard let t = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return false }
    return max(t.width, t.height) <= 640
}
