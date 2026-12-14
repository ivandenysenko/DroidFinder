import AppKit
import Quartz

/// Space-bar preview: downloads the selected files to a cache, then shows them in the system Quick Look panel.
@MainActor
final class QuickLookController: NSObject, ObservableObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    static let shared = QuickLookController()

    @Published var loadingName: String?
    @Published var loadingFraction: Double = 0

    weak var model: BrowserModel?
    /// The file view that currently controls the panel (arrow keys are forwarded to it).
    weak var fileView: NSView?
    private var items: [URL] = []
    private var token: CancelToken?

    var isVisible: Bool { QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible }

    func toggle(_ model: BrowserModel) {
        if isVisible && self.model === model {
            QLPreviewPanel.shared().orderOut(nil)
            cancelLoading()
        } else {
            self.model = model
            show(open: true)
        }
    }

    /// Selection moved while the panel is open: preview the new selection.
    func selectionChanged(_ model: BrowserModel) {
        if isVisible, self.model === model { show(open: false) }
    }

    func cancelLoading() {
        token?.cancel()
        token = nil
        loadingName = nil
    }

    private func show(open: Bool) {
        guard let model, let backend = model.backend else { return }
        let files = Array(model.selectedFiles.filter { !$0.isDirectory }.prefix(20))
        guard !files.isEmpty else { return }
        token?.cancel()
        let tok = CancelToken()
        token = tok
        Task {
            var urls: [URL] = []
            for f in files {
                if tok.isCancelled { return }
                if let u = await fetch(f, backend, tok) { urls.append(u) }
            }
            guard !tok.isCancelled else { return }
            loadingName = nil
            items = urls
            guard !urls.isEmpty, let panel = QLPreviewPanel.shared() else { return }
            if open {
                panel.makeKeyAndOrderFront(nil)
                if panel.dataSource == nil { panel.dataSource = self; panel.delegate = self }
            }
            panel.reloadData()
        }
    }

    /// Downloads a file into the preview cache (reused while the file is unchanged).
    private func fetch(_ f: RemoteFile, _ backend: PhoneBackend, _ tok: CancelToken) async -> URL? {
        let fm = FileManager.default
        let dir = CacheDirs.previews.appendingPathComponent(cacheKey(f))
        let url = dir.appendingPathComponent(f.name)
        if fm.fileExists(atPath: url.path) {
            try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: dir.path)
            return url
        }
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let part = dir.appendingPathComponent(f.name + ".part")
        try? fm.removeItem(at: part)
        loadingName = f.name
        loadingFraction = 0
        let counter = ProgressCounter()
        let poll = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 150_000_000)
                if f.size > 0 { self.loadingFraction = min(1, Double(counter.value) / Double(f.size)) }
            }
        }
        defer { poll.cancel() }
        do {
            try await backend.download(f.path, to: part, progress: counter, cancel: tok)
            try fm.moveItem(at: part, to: url)
            return url
        } catch {
            try? fm.removeItem(at: part)
            return nil
        }
    }

    // MARK: QLPreviewPanelDataSource / Delegate

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { items.count }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        MainActor.assumeIsolated { items[index] as NSURL }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        // Arrow keys move the selection in the file list, like Finder.
        guard event.type == .keyDown, [123, 124, 125, 126].contains(event.keyCode) else { return false }
        return MainActor.assumeIsolated {
            guard let v = fileView else { return false }
            v.keyDown(with: event)
            return true
        }
    }

    /// Called by the file views' responder-chain hooks.
    func beginControl(_ panel: QLPreviewPanel, from view: NSView) {
        fileView = view
        if let m = (view as? FileViewResponder)?.actions?.model { model = m }
        panel.dataSource = self
        panel.delegate = self
    }

    func endControl(_ panel: QLPreviewPanel) {
        panel.dataSource = nil
        panel.delegate = nil
        cancelLoading()
    }
}
