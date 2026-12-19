import AppKit
import Combine
import SwiftUI

enum SortKey: String, CaseIterable, Identifiable {
    case name, date, size, kind
    var id: String { rawValue }
    var title: String {
        switch self {
        case .name: return "Name"
        case .date: return "Date Modified"
        case .size: return "Size"
        case .kind: return "Kind"
        }
    }
    /// Like Finder: names A→Z, newest and largest first.
    var defaultAscending: Bool { self == .name || self == .kind }
}
enum ViewMode: String { case list, grid }
enum SearchScope: String { case folder, subfolders }

/// State of one browser window: which phone it shows, where, and how.
@MainActor
final class BrowserModel: ObservableObject {
    enum Status: Equatable {
        case noDevice
        case unauthorized(String)
        case offline(String)
        case mtpError(String)
        case connecting(String)
        case connected
    }

    @Published private(set) var status: Status = .noDevice
    @Published private(set) var backend: PhoneBackend?
    /// The phone this window shows (kept while it is briefly disconnected).
    @Published private(set) var selectedDeviceID: String?
    @Published private(set) var storage: StorageInfo?
    @Published var currentPath: String = PhonePaths.root
    @Published private(set) var entries: [RemoteFile] = []
    @Published var selection: Set<String> = []
    @Published var loading = false
    @Published var errorMessage: String?   // shown as an alert
    @Published var listError: String?      // shown in place of the folder contents
    @Published var showHidden = false { didSet { applySort() } }
    @Published var sortKey: SortKey = .name
    @Published var sortAscending = true
    @Published var viewMode: ViewMode {
        didSet {
            guard viewMode != oldValue, !applyingFolderView else { return }
            rememberFolderView { $0.view = viewMode.rawValue }
        }
    }
    private var applyingFolderView = false

    // Sidebar (shared by all windows)
    @Published var favorites: [String] {
        didSet {
            UserDefaults.standard.set(favorites, forKey: "sidebarFolders")
            if !syncingFavorites { NotificationCenter.default.post(name: Self.favoritesChanged, object: self) }
        }
    }
    private static let favoritesChanged = Notification.Name("DroidFinder.favoritesChanged")
    private var syncingFavorites = false

    // Search
    @Published var searchText = "" { didSet { if searchText != oldValue { searchChanged() } } }
    @Published var searchScope: SearchScope = .folder { didSet { if searchScope != oldValue { searchChanged() } } }
    @Published private(set) var searchResults: [RemoteFile]? {
        didSet { if searchResults == nil, oldValue != nil { applyFolderView() } }
    }
    @Published private(set) var searching = false
    @Published var searchPresented = false
    private var searchToken: CancelToken?

    // Dialog state
    @Published var renameTarget: RemoteFile?
    @Published var renameText = ""
    @Published var deleteTargets: [RemoteFile] = []
    @Published var showDeleteConfirm = false
    @Published var showNewFolder = false
    @Published var newFolderName = "untitled folder"
    @Published var showWiFi = false

    private var backStack: [String] = []
    private var forwardStack: [String] = []
    private var raw: [RemoteFile] = []
    private var bag: Set<AnyCancellable> = []
    private var missingSince: Date?
    let devices: DeviceManager
    let transfers: TransferManager
    var wifi: WiFiManager { devices.wifi }
    var adbPath: String? { devices.adbPath }

    /// All open browser windows' models (to spread new windows over different phones).
    private static var all: [WeakModel] = []
    private struct WeakModel { weak var model: BrowserModel? }

    var connectionKind: ConnectionKind? { status == .connected ? backend?.kind : nil }
    var device: PhoneDevice? { devices.device(selectedDeviceID) }
    var deviceName: String? { backend?.deviceName ?? device?.name }
    var isRecursiveSearch: Bool { searchResults != nil }
    var trimmedQuery: String { searchText.trimmingCharacters(in: .whitespaces) }

    var canGoBack: Bool { !backStack.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }
    var canGoUp: Bool { currentPath != PhonePaths.root && currentPath != "/" }

    static let defaultFavorites = ["DCIM/Camera", "Download", "Pictures", "Movies", "Documents", "Music"]
        .map { PhonePaths.root + "/" + $0 }

    init(deviceID: String? = nil, devices: DeviceManager = .shared, transfers: TransferManager = .shared) {
        self.devices = devices
        self.transfers = transfers
        selectedDeviceID = deviceID
        (sortKey, sortAscending) = FolderViews.defaultSort
        viewMode = FolderViews.defaultView
        favorites = UserDefaults.standard.stringArray(forKey: "sidebarFolders") ?? Self.defaultFavorites
        Self.all = Self.all.filter { $0.model != nil } + [WeakModel(model: self)]

        NotificationCenter.default.publisher(for: TransferManager.phoneChanged)
            .sink { [weak self] n in
                guard let self, let b = n.object as AnyObject?, b === self.backend else { return }
                self.refreshStorage()
                if (n.userInfo?["dir"] as? String) == self.currentPath { Task { await self.reload() } }
            }
            .store(in: &bag)
        NotificationCenter.default.publisher(for: Self.favoritesChanged)
            .sink { [weak self] n in
                guard let self, let other = n.object as? BrowserModel, other !== self else { return }
                self.syncingFavorites = true
                self.favorites = other.favorites
                self.syncingFavorites = false
            }
            .store(in: &bag)
        devices.$devices
            .sink { [weak self] list in
                // Runs before `devices` is updated: work with the new list on the next turn.
                DispatchQueue.main.async { self?.devicesChanged(list) }
            }
            .store(in: &bag)
        devices.$cut.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
        CacheDirs.prune()
    }

    func start() { devices.start() }

    // MARK: Devices

    /// Shows another phone in this window.
    func selectDevice(_ id: String) {
        guard id != selectedDeviceID else {
            if status == .connected { navigate(to: PhonePaths.root) }
            return
        }
        selectedDeviceID = id
        missingSince = nil
        Task { await attach(devices.device(id)) }
    }

    private func devicesChanged(_ list: [PhoneDevice]) {
        if let id = selectedDeviceID, let d = list.first(where: { $0.id == id }) {
            missingSince = nil
            if d.backend !== backend || statusFor(d) != status { Task { await attach(d) } }
            return
        }
        // Our phone is gone. Wait a moment (it may come back over another transport),
        // then show another phone if there is one.
        if selectedDeviceID != nil {
            if backend != nil { Task { await attach(nil) } }
            if missingSince == nil { missingSince = Date() }
            guard Date().timeIntervalSince(missingSince!) > 6 || list.isEmpty else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 6.5) { [weak self] in
                    guard let self else { return }
                    self.devicesChanged(self.devices.devices)
                }
                return
            }
        }
        let others = Set(Self.all.compactMap { $0.model }.filter { $0 !== self }.compactMap { $0.selectedDeviceID })
        let pick = list.first { $0.state == .ready && !others.contains($0.id) }
            ?? list.first { $0.state == .ready } ?? list.first
        if let pick {
            selectedDeviceID = pick.id
            missingSince = nil
            Task { await attach(pick) }
        } else if selectedDeviceID == nil || Date().timeIntervalSince(missingSince ?? .distantPast) > 6 {
            Task { await attach(nil) }
        }
    }

    private func statusFor(_ d: PhoneDevice?) -> Status {
        guard let d else { return .noDevice }
        switch d.state {
        case .ready: return d.backend == nil ? .connecting(d.name) : .connected
        case .connecting: return .connecting(d.name)
        case .unauthorized: return .unauthorized(d.name)
        case .offline: return .offline(d.name)
        case .error(let e): return .mtpError(e)
        }
    }

    private func attach(_ d: PhoneDevice?) async {
        let b = d?.state == .ready ? d?.backend : nil
        let newStatus = statusFor(d)
        guard b !== backend || newStatus != status else { return }
        // Same phone over another transport (e.g. cable unplugged, Wi-Fi still on): keep the place.
        // A disconnect keeps the place too, so reconnecting returns to the same folder.
        let samePhone = d == nil || d?.id == lastDeviceID
        backend = b
        status = newStatus
        storage = nil
        clearSearch()
        if !samePhone {
            backStack = []; forwardStack = []
            currentPath = PhonePaths.root
            selection = []; raw = []; entries = []; listError = nil
        }
        if let d { lastDeviceID = d.id; applyFolderView() }
        if b != nil { await reload() } else { raw = []; entries = []; loading = false }
    }
    private var lastDeviceID: String?

    // MARK: Navigation

    func navigate(to path: String, select: String? = nil) {
        guard path != currentPath else {
            if let select { selection = [select] }
            if isRecursiveSearch || !searchText.isEmpty { clearSearch(); applySort() }
            return
        }
        backStack.append(currentPath)
        forwardStack = []
        currentPath = path
        showLoading(select: select)
    }

    func goBack() {
        guard let p = backStack.popLast() else { return }
        forwardStack.append(currentPath)
        currentPath = p
        showLoading()
    }

    func goForward() {
        guard let p = forwardStack.popLast() else { return }
        backStack.append(currentPath)
        currentPath = p
        showLoading()
    }

    /// Clears the old folder's contents right away (MTP listings can take a second).
    private func showLoading(select: String? = nil) {
        clearSearch()
        selection = []; raw = []; entries = []; listError = nil
        applyFolderView()
        loading = true
        Task {
            await reload()
            if let select { selection = [select] }
        }
    }

    func goUp() {
        guard canGoUp else { return }
        navigate(to: (currentPath as NSString).deletingLastPathComponent)
    }

    func open(_ f: RemoteFile) {
        if f.isDirectory { navigate(to: f.path) }
        else { QuickLookController.shared.toggle(self) }
    }

    /// Search result → show it in its folder.
    func reveal(_ f: RemoteFile) {
        navigate(to: (f.path as NSString).deletingLastPathComponent, select: f.path)
    }

    /// Re-reads total/free space (runs alongside folder loading).
    func refreshStorage() {
        guard let b = backend else { storage = nil; return }
        Task {
            let info = await b.storageInfo()
            if b === self.backend { self.storage = info }
        }
    }

    func reload() async {
        guard let conn = backend else { return }
        refreshStorage()
        loading = true
        let path = currentPath
        do {
            let list = try await conn.list(path)
            guard path == currentPath else { return }
            raw = list
            listError = nil
        } catch {
            guard path == currentPath else { return }
            raw = []
            listError = error.localizedDescription
        }
        loading = false
        if isRecursiveSearch { runSearch() } else { applySort() }
        let paths = Set(entries.map(\.path))
        selection = selection.intersection(paths)
    }

    /// Path components for the path bar: (title, full path).
    var pathComponents: [(String, String)] {
        let root = PhonePaths.root
        var result: [(String, String)] = [(deviceName ?? "Phone", root)]
        guard currentPath.hasPrefix(root), currentPath != root else {
            if !currentPath.hasPrefix(root) { return [(currentPath, currentPath)] }
            return result
        }
        var p = root
        for comp in currentPath.dropFirst(root.count).split(separator: "/") {
            p += "/" + comp
            result.append((String(comp), p))
        }
        return result
    }

    var title: String {
        currentPath == PhonePaths.root ? (deviceName ?? "Phone")
            : (currentPath as NSString).lastPathComponent
    }

    // MARK: View settings of the folder

    /// Shows the current folder the way it was left, or with the defaults.
    private func applyFolderView() {
        let saved = lastDeviceID.flatMap { FolderViews.get($0, currentPath) }
        let sort = saved?.sort.flatMap { s in SortKey(rawValue: s.key).map { (key: $0, ascending: s.ascending) } }
            ?? FolderViews.defaultSort
        let view = saved?.view.flatMap(ViewMode.init) ?? FolderViews.defaultView
        applyingFolderView = true
        if viewMode != view { viewMode = view }
        applyingFolderView = false
        if sortKey != sort.key { sortKey = sort.key }
        if sortAscending != sort.ascending { sortAscending = sort.ascending }
    }

    /// Results of a search in subfolders aren't a folder: changes there last until the search ends.
    private func rememberFolderView(_ change: (inout FolderView) -> Void) {
        guard let id = lastDeviceID, !isRecursiveSearch else { return }
        FolderViews.update(id, currentPath, change)
    }

    var hasOwnFolderView: Bool { lastDeviceID.flatMap { FolderViews.get($0, currentPath) } != nil }

    /// Folders without their own settings will look like this one.
    func useFolderViewAsDefault() {
        FolderViews.defaultView = viewMode
        FolderViews.defaultSort = (sortKey, sortAscending)
        resetFolderView()
    }

    func resetFolderView() {
        if let id = lastDeviceID { FolderViews.remove(id, currentPath) }
        objectWillChange.send()
        applyFolderView()
        applySort()
    }

    // MARK: Sorting

    func setSort(_ key: SortKey, ascending: Bool) {
        guard key != sortKey || ascending != sortAscending else { return }
        sortKey = key; sortAscending = ascending
        rememberFolderView { $0.sort = .init(key: key.rawValue, ascending: ascending) }
        applySort()
    }

    /// Picking a column from a menu: use its natural direction (clicking the current one keeps it).
    func sortBy(_ key: SortKey) {
        guard key != sortKey else { return }
        setSort(key, ascending: key.defaultAscending)
    }

    var sortKeyBinding: Binding<SortKey> {
        Binding(get: { self.sortKey }, set: { self.sortBy($0) })
    }

    var sortAscendingBinding: Binding<Bool> {
        Binding(get: { self.sortAscending }, set: { self.setSort(self.sortKey, ascending: $0) })
    }

    private func applySort() {
        var source = searchResults ?? raw
        let q = trimmedQuery
        if searchResults == nil, !q.isEmpty { source = source.filter { nameMatches($0.name, q) } }
        let visible = showHidden ? source : source.filter { !$0.isHidden }
        let key = sortKey, asc = sortAscending
        entries = visible.sorted { a, b in
            if a.isDirectory != b.isDirectory, key == .name || key == .kind { return a.isDirectory }
            let r: ComparisonResult
            switch key {
            case .name: r = a.name.localizedStandardCompare(b.name)
            case .date: r = a.modified == b.modified ? .orderedSame : (a.modified < b.modified ? .orderedAscending : .orderedDescending)
            case .size: r = a.size == b.size ? .orderedSame : (a.size < b.size ? .orderedAscending : .orderedDescending)
            case .kind: r = a.kind.localizedStandardCompare(b.kind)
            }
            if r == .orderedSame { return a.name.localizedStandardCompare(b.name) == .orderedAscending }
            return asc ? r == .orderedAscending : r == .orderedDescending
        }
    }

    var selectedFiles: [RemoteFile] { entries.filter { selection.contains($0.path) } }

    // MARK: Search

    private func clearSearch() {
        searchToken?.cancel()
        searchToken = nil
        searching = false
        searchResults = nil
        if !searchText.isEmpty { searchText = "" }
        searchPresented = false
        focusFiles?()
    }

    /// Moves keyboard focus back to the file list/grid (set by the views).
    var focusFiles: (() -> Void)?

    private func searchChanged() {
        searchToken?.cancel()
        searchToken = nil
        searching = false
        let q = trimmedQuery
        if q.isEmpty || searchScope == .folder {
            searchResults = nil
            applySort()
            return
        }
        runSearch()
    }

    /// Recursive search below the current folder; results stream in.
    private func runSearch() {
        guard let backend else { return }
        let q = trimmedQuery
        guard !q.isEmpty else { return }
        searchToken?.cancel()
        let tok = CancelToken()
        searchToken = tok
        searchResults = []
        searching = true
        applySort()
        let dir = currentPath
        Task {
            try? await Task.sleep(nanoseconds: 350_000_000)   // debounce typing
            guard !tok.isCancelled else { return }
            do {
                try await backend.search(in: dir, query: q, cancel: tok) { batch in
                    DispatchQueue.main.async {
                        guard !tok.isCancelled else { return }
                        self.searchResults = (self.searchResults ?? []) + batch
                        self.applySort()
                    }
                }
            } catch {}
            DispatchQueue.main.async {
                if !tok.isCancelled { self.searching = false }
            }
        }
    }

    // MARK: Favorites (sidebar)

    func addFavorite(_ path: String) {
        guard !favorites.contains(path) else { return }
        favorites.append(path)
    }

    func removeFavorite(_ path: String) { favorites.removeAll { $0 == path } }

    func moveFavorites(from: IndexSet, to: Int) { favorites.move(fromOffsets: from, toOffset: to) }

    // MARK: Moving inside the phone

    func canMove(_ paths: [String], to dir: String) -> Bool {
        !paths.isEmpty && paths.allSatisfy { p in
            p != dir && !dir.hasPrefix(p + "/") && (p as NSString).deletingLastPathComponent != dir
        }
    }

    func move(_ paths: [String], to dir: String) {
        guard let backend, canMove(paths, to: dir) else {
            NSSound.beep(); return
        }
        if var c = devices.cut, c.deviceID == selectedDeviceID {
            c.paths.subtract(paths)
            devices.cut = c.paths.isEmpty ? nil : c
        }
        Task {
            var moved: [String] = []
            for p in paths {
                let name = (p as NSString).lastPathComponent
                let dest = await backend.uniquePath(in: dir, name: name)
                do { try await backend.move(p, to: dest); moved.append(dest) }
                catch { errorMessage = error.localizedDescription }
            }
            await reload()
            if dir == currentPath { selection = Set(moved) }
        }
    }

    /// Items of this phone waiting to be pasted (dimmed in the views).
    var cutPaths: Set<String> {
        get { devices.cut?.deviceID == selectedDeviceID ? devices.cut?.paths ?? [] : [] }
        set { devices.cut = newValue.isEmpty ? nil : (selectedDeviceID ?? "", newValue) }
    }

    /// Cut items from any phone (shown in the bottom bar).
    var pendingCutCount: Int { devices.cut?.paths.count ?? 0 }

    var cutSourceName: String? {
        guard let c = devices.cut, c.deviceID != selectedDeviceID else { return nil }
        return devices.device(c.deviceID)?.name
    }

    func cut() {
        guard let id = selectedDeviceID, !selection.isEmpty else { return }
        devices.cut = (id, selection)
    }

    var cutDescription: String {
        guard let c = devices.cut else { return "" }
        return c.paths.count == 1 ? "“\((c.paths.first! as NSString).lastPathComponent)”" : "\(c.paths.count) Items"
    }

    func canPasteCut(into dir: String) -> Bool {
        guard let c = devices.cut, backend != nil else { return false }
        if c.deviceID != selectedDeviceID { return devices.device(c.deviceID)?.backend != nil }
        return canMove(Array(c.paths), to: dir)
    }

    /// Mac files copied in Finder (⌘C) can be pasted here to upload them.
    private var clipboardFileURLs: [URL] {
        (NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    var canPasteHere: Bool {
        guard backend != nil else { return false }
        return canPasteCut(into: currentPath) || !clipboardFileURLs.isEmpty
    }

    var pasteTitle: String {
        if canPasteCut(into: currentPath) {
            if let from = cutSourceName { return "Move \(cutDescription) from \(from) Here" }
            return "Move \(cutDescription) Here"
        }
        let n = clipboardFileURLs.count
        return n == 1 ? "Paste “\(clipboardFileURLs[0].lastPathComponent)” from Mac" : "Paste \(n) Items from Mac"
    }

    func paste(into dir: String?) {
        let target = dir ?? currentPath
        if canPasteCut(into: target), let c = devices.cut {
            devices.cut = nil
            if c.deviceID == selectedDeviceID {
                move(Array(c.paths), to: target)
            } else {
                // Between phones: copy, then remove the original once the copy succeeded.
                copyFromPhone(c.deviceID, Array(c.paths), to: target, deleteSource: true)
            }
        } else if dir == nil, !clipboardFileURLs.isEmpty {
            upload(clipboardFileURLs, to: target)
        } else {
            NSSound.beep()
        }
    }

    /// Copies items from another phone into `dir` on this phone.
    func copyFromPhone(_ sourceID: String, _ paths: [String], to dir: String, deleteSource: Bool = false) {
        guard let target = backend, let source = devices.device(sourceID)?.backend else {
            errorMessage = "The other phone is no longer connected."
            return
        }
        for p in paths {
            let t = Transfer(direction: .phoneToPhone, backend: source, target: target,
                             name: (p as NSString).lastPathComponent, source: p, destination: dir) { err in
                guard err == nil, deleteSource else { return }
                Task {
                    try? await source.delete(p)
                    let parent = (p as NSString).deletingLastPathComponent
                    NotificationCenter.default.post(name: TransferManager.phoneChanged, object: source, userInfo: ["dir": parent])
                }
            }
            transfers.enqueue(t)
        }
    }

    // MARK: Transfers

    func copyToMac(_ files: [RemoteFile], to dir: URL, reveal: Bool = false) {
        for f in files {
            guard let backend else { return }
            let t = Transfer(direction: .toMac, backend: backend, name: f.name, source: f.path, destination: dir.path) { [weak self] err in
                guard err == nil, reveal, let self else { return }
                if let t = self.transfers.transfers.first(where: { $0.source == f.path && $0.state == .done }) {
                    NSWorkspace.shared.open(URL(fileURLWithPath: t.finalPath))
                }
            }
            transfers.enqueue(t)
        }
    }

    /// Used by drag-to-Finder file promises: writes exactly to `url`.
    func pullForPromise(_ f: RemoteFile, to url: URL, completion: @escaping (Error?) -> Void) {
        guard let backend else { completion(PhoneError.failed("The phone was disconnected.")); return }
        let t = Transfer(direction: .toMac, backend: backend, name: f.name, source: f.path, destination: url.path,
                         exactDestination: true, completion: completion)
        transfers.enqueue(t)
    }

    func upload(_ urls: [URL], to dir: String? = nil) {
        let target = dir ?? currentPath
        guard let backend else { return }
        for u in urls {
            transfers.enqueue(Transfer(direction: .toPhone, backend: backend, name: u.lastPathComponent,
                                       source: u.path, destination: target))
        }
    }

    func chooseCopyDestination() {
        let files = selectedFiles
        guard !files.isEmpty else { return }
        #if DEBUG
        // Demo recording: no panel, so the Mac's own folders stay out of the video.
        if Demo.enabled { copyToMac(files, to: Demo.root.appendingPathComponent("mac/Downloads")); return }
        #endif
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Copy Here"
        panel.message = "Choose where to copy \(files.count == 1 ? "“\(files[0].name)”" : "\(files.count) items")"
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        if panel.runModal() == .OK, let url = panel.url { copyToMac(files, to: url) }
    }

    func chooseUpload() {
        guard backend != nil else { return }
        #if DEBUG
        if Demo.enabled {
            let dir = Demo.root.appendingPathComponent("mac/Upload")
            upload(((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.lastPathComponent != ".DS_Store" }.sorted { $0.lastPathComponent < $1.lastPathComponent })
            return
        }
        #endif
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Upload"
        panel.message = "Choose files or folders to copy to \(title)"
        if panel.runModal() == .OK { upload(panel.urls) }
    }

    // MARK: File operations

    func beginRename(_ f: RemoteFile? = nil) {
        guard let f = f ?? selectedFiles.first else { return }
        renameTarget = f
        renameText = f.name
    }

    func commitRename() {
        guard let f = renameTarget, let conn = backend else { return }
        let newName = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        renameTarget = nil
        guard !newName.isEmpty, newName != f.name, !newName.contains("/") else { return }
        let dest = ((f.path as NSString).deletingLastPathComponent as NSString).appendingPathComponent(newName)
        Task {
            if await conn.exists(dest) {
                errorMessage = "An item named “\(newName)” already exists."
                return
            }
            do {
                try await conn.move(f.path, to: dest)
                selection = [dest]
                if let i = favorites.firstIndex(of: f.path) { favorites[i] = dest }
            } catch { errorMessage = error.localizedDescription }
            await reload()
        }
    }

    func beginDelete(_ files: [RemoteFile]? = nil) {
        let fs = files ?? selectedFiles
        guard !fs.isEmpty else { return }
        deleteTargets = fs
        showDeleteConfirm = true
    }

    func commitDelete() {
        guard let conn = backend else { return }
        let targets = deleteTargets
        deleteTargets = []
        Task {
            for f in targets {
                do { try await conn.delete(f.path) } catch { errorMessage = error.localizedDescription }
            }
            selection = []
            await reload()
        }
    }

    func beginNewFolder() {
        guard backend != nil else { return }
        var name = "untitled folder"
        var i = 2
        while raw.contains(where: { $0.name == name }) { name = "untitled folder \(i)"; i += 1 }
        newFolderName = name
        showNewFolder = true
    }

    func commitNewFolder() {
        guard let conn = backend else { return }
        let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.contains("/") else { return }
        let path = (currentPath as NSString).appendingPathComponent(name)
        Task {
            do { try await conn.mkdir(path); selection = [path] }
            catch { errorMessage = error.localizedDescription }
            await reload()
        }
    }
}
