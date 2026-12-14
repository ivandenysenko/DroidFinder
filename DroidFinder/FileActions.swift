import AppKit
import Quartz
import UniformTypeIdentifiers

extension NSPasteboard.PasteboardType {
    /// "<device id>\n<phone path>" of an item dragged out of DroidFinder (moves within a phone, copies between phones).
    static let droidFinderPath = NSPasteboard.PasteboardType("com.vidyatek.droidfinder.path")
}

/// A file promise (for drags to Finder) that also carries the phone path (for moves inside the app).
final class RemotePromiseProvider: NSFilePromiseProvider {
    var remotePath = ""

    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        super.writableTypes(for: pasteboard) + [.droidFinderPath]
    }

    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        type == .droidFinderPath ? remotePath : super.pasteboardPropertyList(forType: type)
    }
}

/// Drag & drop, context menu and Edit-menu behaviour shared by the list and grid views.
@MainActor
final class FileActions: NSObject, NSFilePromiseProviderDelegate {
    var model: BrowserModel
    private let promiseQueue: OperationQueue = {
        let q = OperationQueue()
        q.qualityOfService = .userInitiated
        return q
    }()

    init(model: BrowserModel) { self.model = model }

    // MARK: Drag out

    func pasteboardWriter(for f: RemoteFile) -> NSPasteboardWriting {
        let p = RemotePromiseProvider(fileType: f.utType.identifier, delegate: self)
        p.userInfo = f
        p.remotePath = (model.selectedDeviceID ?? "") + "\n" + f.path
        return p
    }

    nonisolated func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        (filePromiseProvider.userInfo as? RemoteFile)?.name ?? "file"
    }

    nonisolated func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue {
        MainActor.assumeIsolated { promiseQueue }
    }

    nonisolated func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL,
                                         completionHandler: @escaping (Error?) -> Void) {
        guard let f = filePromiseProvider.userInfo as? RemoteFile else {
            completionHandler(CocoaError(.fileNoSuchFile)); return
        }
        // Runs on promiseQueue: wait for the copy so Finder knows when the file is ready.
        let sem = DispatchSemaphore(value: 0)
        let box = ErrorBox()
        DispatchQueue.main.async {
            self.model.pullForPromise(f, to: url) { err in
                box.error = err
                sem.signal()
            }
        }
        sem.wait()
        completionHandler(box.error)
    }

    // MARK: Drop in

    /// Phone items being dragged: the source phone and their paths.
    static func phoneItems(_ pb: NSPasteboard) -> (device: String, paths: [String])? {
        let items = (pb.pasteboardItems ?? []).compactMap { $0.string(forType: .droidFinderPath) }
            .compactMap { s -> (String, String)? in
                let parts = s.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
                return parts.count == 2 ? (String(parts[0]), String(parts[1])) : nil
            }
        guard let first = items.first else { return nil }
        return (first.0, items.filter { $0.0 == first.0 }.map(\.1))
    }

    /// `target` is the folder under the pointer, or nil for the current folder.
    func validateDrop(_ info: NSDraggingInfo, target: RemoteFile?) -> NSDragOperation {
        if let phone = Self.phoneItems(info.draggingPasteboard) {
            if phone.device == model.selectedDeviceID {
                guard let target, target.isDirectory, model.canMove(phone.paths, to: target.path) else { return [] }
                return .move
            }
            // From another phone's window: copy.
            guard model.backend != nil, target?.isDirectory ?? true else { return [] }
            return .copy
        }
        guard info.draggingPasteboard.canReadObject(forClasses: [NSURL.self],
                                                    options: [.urlReadingFileURLsOnly: true]) else { return [] }
        return .copy
    }

    func acceptDrop(_ info: NSDraggingInfo, target: RemoteFile?) -> Bool {
        if let phone = Self.phoneItems(info.draggingPasteboard) {
            if phone.device == model.selectedDeviceID {
                guard let target, target.isDirectory else { return false }
                model.move(phone.paths, to: target.path)
            } else {
                model.copyFromPhone(phone.device, phone.paths, to: target?.path ?? model.currentPath)
            }
            return true
        }
        guard let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                             options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty else { return false }
        let dir = (target?.isDirectory == true) ? target!.path : model.currentPath
        model.upload(urls, to: dir)
        return true
    }

    // MARK: Context menu

    /// Fills `menu` for a right-click; `clicked` is the item under the pointer (already selected).
    func buildMenu(_ menu: NSMenu, clicked: RemoteFile?) {
        menu.removeAllItems()
        let sel = clicked != nil ? model.selectedFiles : []
        func item(_ title: String, _ action: Selector, _ symbol: String, key: String = "",
                  mods: NSEvent.ModifierFlags = .command, represented: Any? = nil) {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            i.target = self
            i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            i.representedObject = represented
            menu.addItem(i)
        }
        if !sel.isEmpty {
            if sel.count == 1, sel[0].isDirectory {
                item("Open", #selector(menuOpen), "folder")
            } else {
                item("Quick Look", #selector(menuQuickLook), "eye", key: " ", mods: [])
            }
            if model.isRecursiveSearch, sel.count == 1 {
                item("Show in Enclosing Folder", #selector(menuReveal), "folder.badge.questionmark")
            }
            item(sel.count == 1 ? "Copy “\(sel[0].name)” to Mac…" : "Copy \(sel.count) Items to Mac…",
                 #selector(menuCopy), "square.and.arrow.down")
            menu.addItem(.separator())
            item(sel.count == 1 ? "Cut “\(sel[0].name)”" : "Cut \(sel.count) Items", #selector(menuCut), "scissors", key: "x")
            if sel.count == 1, sel[0].isDirectory, model.canPasteCut(into: sel[0].path) {
                item("Move \(model.cutDescription) Into “\(sel[0].name)”", #selector(menuPasteInto), "arrow.right.doc.on.clipboard",
                     represented: sel[0].path)
            }
            if sel.count == 1, sel[0].isDirectory, !model.favorites.contains(sel[0].path) {
                item("Add to Sidebar", #selector(menuAddFavorite), "sidebar.left", represented: sel[0].path)
            }
            if sel.count == 1 { item("Rename…", #selector(menuRename), "pencil") }
            item("Delete…", #selector(menuDelete), "trash", key: "\u{8}")
            menu.addItem(.separator())
        }
        if model.canPasteHere {
            item(model.pasteTitle, #selector(menuPaste), "doc.on.clipboard", key: "v")
        }
        item("New Folder", #selector(menuNewFolder), "folder.badge.plus", key: "n", mods: [.command, .shift])
        item("Upload from Mac…", #selector(menuUpload), "square.and.arrow.up", key: "u")
        item("Refresh", #selector(menuRefresh), "arrow.clockwise", key: "r")
    }

    @objc func menuOpen() { if let f = model.selectedFiles.first { model.open(f) } }
    @objc func menuQuickLook() { QuickLookController.shared.toggle(model) }
    @objc func menuReveal() { if let f = model.selectedFiles.first { model.reveal(f) } }
    @objc func menuCopy() { model.chooseCopyDestination() }
    @objc func menuCut() { model.cut() }
    @objc func menuPasteInto(_ sender: NSMenuItem) { if let p = sender.representedObject as? String { model.paste(into: p) } }
    @objc func menuPaste() { model.paste(into: nil) }
    @objc func menuAddFavorite(_ sender: NSMenuItem) { if let p = sender.representedObject as? String { model.addFavorite(p) } }
    @objc func menuRename() { model.beginRename() }
    @objc func menuDelete() { model.beginDelete() }
    @objc func menuNewFolder() { model.beginNewFolder() }
    @objc func menuUpload() { model.chooseUpload() }
    @objc func menuRefresh() { Task { await model.reload() } }

    // MARK: Keyboard (shared by both views). Returns true when handled.

    func handleKey(_ event: NSEvent) -> Bool {
        let cmd = event.modifierFlags.contains(.command)
        switch event.keyCode {
        case 49 where !cmd: // Space
            QuickLookController.shared.toggle(model); return true
        case 36, 76: // Return / Enter
            if let f = model.selectedFiles.first {
                if model.selectedFiles.count == 1, !cmd { model.beginRename(f) } else { model.open(f) }
            }
            return true
        case 125 where cmd: // Cmd-Down
            if let f = model.selectedFiles.first { model.open(f) }
            return true
        case 126 where cmd: // Cmd-Up
            model.goUp(); return true
        case 51 where cmd, 117: // Cmd-Backspace / Forward delete
            model.beginDelete(); return true
        case 53: // Escape cancels a pending cut
            if !model.cutPaths.isEmpty { model.cutPaths = []; return true }
            return false
        default:
            return false
        }
    }
}

final class ErrorBox: @unchecked Sendable { var error: Error? }

/// Responder-chain hooks (Edit menu Cut/Paste, Quick Look) shared by the list and grid views.
@MainActor
protocol FileViewResponder: NSView {
    var actions: FileActions? { get }
}

extension FileViewResponder {
    func validateEdit(_ item: NSValidatedUserInterfaceItem) -> Bool? {
        guard let model = actions?.model else { return nil }
        switch item.action {
        case #selector(NSText.cut(_:)): return !model.selection.isEmpty
        case #selector(NSText.paste(_:)): return model.canPasteHere
        case #selector(NSText.selectAll(_:)): return true
        default: return nil
        }
    }
}
