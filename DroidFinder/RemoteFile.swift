import AppKit
import UniformTypeIdentifiers

struct RemoteFile: Identifiable, Hashable {
    var id: String { path }
    let path: String
    let name: String
    let isDirectory: Bool
    let size: Int64
    let modified: Date

    var isHidden: Bool { name.hasPrefix(".") }

    var utType: UTType {
        if isDirectory { return .folder }
        let ext = (name as NSString).pathExtension
        return UTType(filenameExtension: ext) ?? .data
    }

    var kind: String { FileKindCache.shared.kind(for: self) }
    var icon: NSImage { FileKindCache.shared.icon(for: self) }
}

final class FileKindCache {
    static let shared = FileKindCache()
    private var icons: [String: NSImage] = [:]
    private var kinds: [String: String] = [:]

    private func key(_ f: RemoteFile) -> String {
        f.isDirectory ? "/dir" : (f.name as NSString).pathExtension.lowercased()
    }

    func icon(for f: RemoteFile) -> NSImage {
        let k = key(f)
        if let i = icons[k] { return i }
        let i = NSWorkspace.shared.icon(for: f.utType)
        icons[k] = i
        return i
    }

    func kind(for f: RemoteFile) -> String {
        let k = key(f)
        if let s = kinds[k] { return s }
        let s: String
        if f.isDirectory { s = "Folder" }
        else if let d = f.utType.localizedDescription, f.utType != .data { s = d }
        else {
            let ext = (f.name as NSString).pathExtension
            s = ext.isEmpty ? "Document" : "\(ext.uppercased()) file"
        }
        kinds[k] = s
        return s
    }
}

enum Fmt {
    static let bytes: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f
    }()

    static func size(_ n: Int64) -> String { bytes.string(fromByteCount: n) }

    static let date: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        return f
    }()

    static func eta(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "—" }
        let s = Int(seconds.rounded())
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m \(s % 60)s" }
        return "\(s / 3600)h \((s % 3600) / 60)m"
    }
}
