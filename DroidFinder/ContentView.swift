import SwiftUI

struct ProtocolBadge: View {
    let kind: ConnectionKind
    var body: some View {
        Text(kind.shortName)
            .font(.system(size: 9, weight: .bold, design: .rounded))
            .padding(.horizontal, 5).padding(.vertical, 1.5)
            .foregroundStyle(.white)
            .background(Capsule().fill(kind.color))
            .help("Connected via \(kind.longName)")
    }
}

extension ConnectionKind {
    var color: Color {
        switch self {
        case .adb: return .green
        case .adbWiFi: return .blue
        case .mtp: return .orange
        }
    }
}

/// A phone in the sidebar: name plus protocol badge or what it is waiting for.
struct DeviceRow: View {
    let device: PhoneDevice
    let title: String

    var body: some View {
        HStack {
            Label {
                Text(title).lineLimit(1)
            } icon: {
                Image(systemName: "iphone.gen3")
            }
            Spacer()
            switch device.state {
            case .ready:
                if let k = device.kind { ProtocolBadge(kind: k) }
            case .connecting:
                ProgressView().controlSize(.mini)
            case .unauthorized:
                Image(systemName: "lock.fill").foregroundStyle(.orange).help("Tap “Allow” on the phone")
            case .offline:
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).help("Not responding")
            case .error(let e):
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).help(e)
            }
        }
    }
}

/// Gives AppKit access to the SwiftUI window (to hide it in background mode and re-show it).
struct WindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async { if let w = v.window { onWindow(w) } }
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { if let w = nsView.window { onWindow(w) } }
    }
}

/// Sidebar footer: used / total space on the phone.
struct StoragePanel: View {
    let info: StorageInfo

    private var tint: Color {
        info.fraction >= 0.95 ? .red : info.fraction >= 0.9 ? .orange : .accentColor
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: "internaldrive")
                Text("Phone Storage").font(.caption.weight(.semibold))
                Spacer()
                Text("\(Int((info.fraction * 100).rounded()))%")
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            ProgressView(value: info.fraction)
                .progressViewStyle(.linear)
                .tint(tint)
            Text("\(Fmt.size(info.used)) of \(Fmt.size(info.total)) used")
                .font(.caption2).monospacedDigit()
            Text("\(Fmt.size(info.free)) available")
                .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.5)))
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
        .help("Usable space on the phone’s internal storage (Android’s Settings also counts the system partition, so it shows a larger total).")
    }
}

/// "Sort By" items shared by the toolbar button and the View menu.
struct SortMenuContent: View {
    @ObservedObject var model: BrowserModel
    var withShortcuts = false

    var body: some View {
        Picker("Sort By", selection: model.sortKeyBinding) {
            ForEach(Array(SortKey.allCases.enumerated()), id: \.element) { i, key in
                if withShortcuts {
                    Text(key.title).tag(key)
                        .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: [.command, .option, .control])
                } else {
                    Text(key.title).tag(key)
                }
            }
        }
        .pickerStyle(.inline)
        Picker("Order", selection: model.sortAscendingBinding) {
            Text(ascendingTitle).tag(true)
            Text(descendingTitle).tag(false)
        }
        .pickerStyle(.inline)
    }

    private var ascendingTitle: String {
        switch model.sortKey {
        case .name, .kind: return "A to Z"
        case .date: return "Oldest First"
        case .size: return "Smallest First"
        }
    }

    private var descendingTitle: String {
        switch model.sortKey {
        case .name, .kind: return "Z to A"
        case .date: return "Newest First"
        case .size: return "Largest First"
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var model: BrowserModel
    @EnvironmentObject var devices: DeviceManager
    @EnvironmentObject var transfers: TransferManager
    @EnvironmentObject var app: AppController
    @EnvironmentObject var quickLook: QuickLookController
    @Environment(\.openWindow) private var openWindow

    private static let knownIcons: [String: String] = [
        "DCIM/Camera": "camera", "DCIM": "camera", "Download": "arrow.down.circle", "Pictures": "photo",
        "Movies": "film", "Documents": "doc", "Music": "music.note", "Pictures/Screenshots": "camera.viewfinder",
        "DCIM/Screenshots": "camera.viewfinder", "Recordings": "waveform", "Podcasts": "mic", "Audiobooks": "book",
    ]

    private func favoriteTitle(_ path: String) -> String {
        path == PhonePaths.root + "/DCIM/Camera" ? "Camera" : (path as NSString).lastPathComponent
    }

    private func favoriteIcon(_ path: String) -> String {
        let rel = path.hasPrefix(PhonePaths.root + "/") ? String(path.dropFirst(PhonePaths.root.count + 1)) : path
        return Self.knownIcons[rel] ?? "folder"
    }

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 170, ideal: 200)
        } detail: {
            VStack(spacing: 0) {
                detail
                if model.status == .connected { pathBar }
                if transfers.panelVisible && !transfers.transfers.isEmpty {
                    Divider()
                    TransfersPanel()
                }
            }
            .navigationTitle(model.status == .connected ? model.title : "DroidFinder")
            .navigationSubtitle(model.status == .connected
                                ? "\(model.entries.count) items · \(model.deviceName ?? "") · \(model.connectionKind?.shortName ?? "")"
                                : (model.deviceName ?? ""))
            .toolbar { toolbar }
            .searchable(text: $model.searchText, isPresented: $model.searchPresented, placement: .toolbar, prompt: searchPrompt)
            .searchScopes($model.searchScope, activation: .onSearchPresentation) {
                Text("“\(model.title)”").tag(SearchScope.folder)
                Text("Including Subfolders").tag(SearchScope.subfolders)
            }
        }
        .background(WindowAccessor { app.attach(window: $0) })
        .onAppear {
            app.openWindow = { id in
                if let id { openWindow(id: "main", value: id) } else { openWindow(id: "main") }
            }
            model.start()
        }
        .sheet(isPresented: $model.showWiFi) { WiFiSheet() }
        .overlay(alignment: .bottom) {
            if let name = quickLook.loadingName, quickLook.model === model {
                HStack(spacing: 10) {
                    ProgressView(value: quickLook.loadingFraction).frame(width: 120)
                    Text("Loading “\(name)” for preview…").font(.callout).lineLimit(1)
                    Button("Cancel") { quickLook.cancelLoading() }
                }
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(.regularMaterial, in: Capsule())
                .shadow(radius: 4)
                .padding(.bottom, 40)
            }
        }
        .alert("Rename", isPresented: Binding(get: { model.renameTarget != nil },
                                              set: { if !$0 { model.renameTarget = nil } })) {
            TextField("Name", text: $model.renameText)
            Button("Rename") { model.commitRename() }
            Button("Cancel", role: .cancel) { model.renameTarget = nil }
        } message: {
            Text("Enter a new name for “\(model.renameTarget?.name ?? "")”.")
        }
        .alert("New Folder", isPresented: $model.showNewFolder) {
            TextField("Name", text: $model.newFolderName)
            Button("Create") { model.commitNewFolder() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Create a folder in “\(model.title)”.")
        }
        .alert(deleteTitle, isPresented: $model.showDeleteConfirm) {
            Button("Delete", role: .destructive) { model.commitDelete() }
            Button("Cancel", role: .cancel) { model.deleteTargets = [] }
        } message: {
            Text("This deletes the items from the phone immediately. It can’t be undone.")
        }
        .alert("Something went wrong", isPresented: Binding(get: { model.errorMessage != nil },
                                                            set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    private var noDeviceHelp: String {
        var lines: [String] = ["Connect your Android phone with a USB cable, then either:"]
        if devices.preference != .adbOnly {
            lines.append("• choose “File transfer” in the phone’s USB notification (MTP, works on any phone), or")
        }
        if devices.preference != .mtpOnly {
            lines.append(model.adbPath == nil
                ? "• install Android platform-tools (brew install android-platform-tools) and turn on USB debugging (ADB, faster)."
                : "• turn on USB debugging in Settings › System › Developer options (ADB, faster).")
        }
        lines.append("\nConnection mode: \(devices.preference.title)")
        return lines.joined(separator: "\n")
    }

    private var searchPrompt: String {
        model.status == .connected ? "Search" : "Search"
    }

    private var deleteTitle: String {
        let t = model.deleteTargets
        return t.count == 1 ? "Delete “\(t[0].name)”?" : "Delete \(t.count) items?"
    }

    // MARK: Sidebar

    private var sidebar: some View {
        List(selection: Binding<String?>(
            get: { model.currentPath == PhonePaths.root || model.status != .connected
                   ? "device:" + (model.selectedDeviceID ?? "") : model.currentPath },
            set: { tag in
                guard let tag else { return }
                if tag.hasPrefix("device:") { model.selectDevice(String(tag.dropFirst(7))) }
                else { model.navigate(to: tag) }
            })) {
            Section(devices.devices.count > 1 ? "Phones" : "Phone") {
                if devices.devices.isEmpty {
                    Label("No Phone", systemImage: "iphone.gen3.slash")
                        .foregroundStyle(.secondary)
                        .selectionDisabled()
                }
                ForEach(devices.devices) { d in
                    DeviceRow(device: d, title: d.name)
                        .tag("device:" + d.id)
                        .contextMenu {
                            Button("Open in New Window") { openWindow(id: "main", value: d.id) }
                            Divider()
                            Button("Connect via Wi-Fi…") {
                                model.selectDevice(d.id)
                                model.showWiFi = true
                            }
                        }
                }
                // This window's phone while it is disconnected.
                if let id = model.selectedDeviceID, devices.device(id) == nil, let name = model.deviceName {
                    Label(name, systemImage: "iphone.gen3.slash")
                        .foregroundStyle(.secondary)
                        .tag("device:" + id)
                        .help("Disconnected")
                }
            }
            if model.status == .connected {
                Section("Folders") {
                    ForEach(model.favorites, id: \.self) { path in
                        Label(favoriteTitle(path), systemImage: favoriteIcon(path))
                            .tag(path)
                            .help(relativeFolder(path + "/x"))
                            .contextMenu {
                                Button("Open") { model.navigate(to: path) }
                                Button("Remove from Sidebar") { model.removeFavorite(path) }
                            }
                    }
                    .onMove { model.moveFavorites(from: $0, to: $1) }
                    .onInsert(of: [NSPasteboard.PasteboardType.droidFinderPath.rawValue]) { index, providers in
                        // Folders dragged from the file list.
                        for p in providers {
                            _ = p.loadDataRepresentation(forTypeIdentifier: NSPasteboard.PasteboardType.droidFinderPath.rawValue) { data, _ in
                                guard let data, let item = String(data: data, encoding: .utf8),
                                      let path = item.split(separator: "\n", maxSplits: 1).last.map(String.init) else { return }
                                DispatchQueue.main.async {
                                    guard model.entries.contains(where: { $0.path == path && $0.isDirectory }),
                                          !model.favorites.contains(path) else { return }
                                    model.favorites.insert(path, at: min(index, model.favorites.count))
                                }
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            if model.status == .connected, let info = model.storage {
                StoragePanel(info: info)
            }
        }
    }

    // MARK: Detail

    @ViewBuilder private var detail: some View {
        switch model.status {
        case .noDevice:
            if let id = model.selectedDeviceID, devices.device(id) == nil, let name = model.deviceName, !devices.devices.isEmpty {
                message("iphone.gen3.slash", "\(name) is disconnected",
                        "Reconnect it, or choose another phone in the sidebar.")
            } else {
                message("cable.connector", "No phone connected", noDeviceHelp)
            }
        case .unauthorized(let name):
            message("lock.shield", "Allow USB debugging on \(name)",
                    "Unlock the phone and tap “Allow” in the “Allow USB debugging?” prompt. Tick “Always allow from this computer” so you aren’t asked again." +
                    (devices.preference == .automatic ? "\n\nOr, to connect without debugging, choose “File transfer” in the phone’s USB notification." : ""))
        case .offline(let name):
            message("exclamationmark.triangle", "\(name) is not responding",
                    "Try unplugging and reconnecting the cable, or toggle USB debugging off and on.")
        case .connecting(let name):
            VStack(spacing: 10) {
                ProgressView()
                Text("Connecting to \(name)…").foregroundStyle(.secondary)
                Text("If this takes long, unlock the phone and choose “File transfer” in its USB notification.")
                    .font(.caption).foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .mtpError(let err):
            message("exclamationmark.triangle", "Can’t open the phone over MTP", err)
        case .connected:
            ZStack {
                switch model.viewMode {
                case .list: FileTableView(model: model)
                case .grid: FileGridView(model: model)
                }
                if let err = model.listError, !model.isRecursiveSearch {
                    message("folder.badge.questionmark", "Can’t show this folder", err)
                        .background(.background)
                } else if model.entries.isEmpty && !model.loading && !model.searching {
                    Text(model.trimmedQuery.isEmpty ? "Folder is empty" : "No items match “\(model.trimmedQuery)”")
                        .foregroundStyle(.secondary)
                        .allowsHitTesting(false)
                }
                if model.loading && model.entries.isEmpty {
                    ProgressView().controlSize(.small)
                }
            }
        }
    }

    private func message(_ icon: String, _ title: String, _ text: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 44)).foregroundStyle(.secondary)
            Text(title).font(.title2.weight(.semibold))
            Text(text).multilineTextAlignment(.leading).foregroundStyle(.secondary)
                .frame(maxWidth: 420)
                .textSelection(.enabled)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var pathBar: some View {
        HStack(spacing: 2) {
            ForEach(Array(model.pathComponents.enumerated()), id: \.offset) { idx, comp in
                if idx > 0 {
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                }
                Button {
                    model.navigate(to: comp.1)
                } label: {
                    Label(comp.0, systemImage: idx == 0 ? "iphone.gen3" : "folder.fill")
                        .labelStyle(.titleAndIcon)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                .font(.caption)
            }
            Spacer()
            if model.searching {
                ProgressView().controlSize(.mini)
                Text("Searching…").font(.caption).foregroundStyle(.secondary)
            } else if model.isRecursiveSearch {
                Text("\(model.entries.count) found").font(.caption).foregroundStyle(.secondary)
            }
            if model.pendingCutCount > 0 {
                Button {
                    devices.cut = nil
                } label: {
                    Label("\(model.pendingCutCount) to move\(model.cutSourceName.map { " from \($0)" } ?? "") — ⌘V to paste",
                          systemImage: "scissors")
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Open the destination folder and press ⌘V (Edit › Paste). Click to cancel.")
            }
            if model.loading { ProgressView().controlSize(.mini) }
            if let kind = model.connectionKind {
                Menu {
                    connectionPicker
                } label: {
                    Label("Connected via \(kind.longName)", systemImage: kind.symbol)
                        .font(.caption)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Protocol used to talk to the phone. Click to change.")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 24)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    @ViewBuilder var connectionPicker: some View {
        Picker("Connection", selection: $devices.preference) {
            ForEach(ConnectionPreference.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.inline)
        Divider()
        Button("Connect via Wi-Fi…") { model.showWiFi = true }
    }

    @ViewBuilder var sortMenu: some View {
        SortMenuContent(model: model)
    }

    // MARK: Toolbar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button { model.goBack() } label: { Image(systemName: "chevron.left") }
                .disabled(!model.canGoBack).help("Back")
                .keyboardShortcut("[", modifiers: .command)
            Button { model.goForward() } label: { Image(systemName: "chevron.right") }
                .disabled(!model.canGoForward).help("Forward")
                .keyboardShortcut("]", modifiers: .command)
        }
        ToolbarItem(placement: .primaryAction) {
            Picker("View", selection: $model.viewMode) {
                Label("List", systemImage: "list.bullet").tag(ViewMode.list)
                Label("Icons", systemImage: "square.grid.2x2").tag(ViewMode.grid)
            }
            .pickerStyle(.segmented)
            .help("Show items as a list or as icons with thumbnails (⌘1 / ⌘2)")
        }
        ToolbarItem(placement: .primaryAction) {
            Menu {
                sortMenu
            } label: {
                Label("Sort By", systemImage: "arrow.up.arrow.down")
            }
            .disabled(model.status != .connected)
            .help("Sort by \(model.sortKey.title.lowercased()), \(model.sortAscending ? "ascending" : "descending")")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            let connected = model.status == .connected
            Button { model.beginNewFolder() } label: { Label("New Folder", systemImage: "folder.badge.plus") }
                .disabled(!connected).help("New Folder (⇧⌘N)")
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button { model.chooseUpload() } label: { Label("Upload", systemImage: "square.and.arrow.up") }
                .disabled(!connected).help("Upload files from Mac to this folder (⌘U)")
                .keyboardShortcut("u", modifiers: .command)
            Button { model.chooseCopyDestination() } label: { Label("Copy to Mac", systemImage: "square.and.arrow.down") }
                .disabled(!connected || model.selection.isEmpty).help("Copy selected items to Mac… (⇧⌘C)")
                .keyboardShortcut("c", modifiers: [.command, .shift])
            Button { model.beginDelete() } label: { Label("Delete", systemImage: "trash") }
                .disabled(!connected || model.selection.isEmpty).help("Delete (⌘⌫)")
            Button { quickLook.toggle(model) } label: { Label("Quick Look", systemImage: "eye") }
                .disabled(!connected || model.selectedFiles.allSatisfy(\.isDirectory)).help("Quick Look (Space)")
            Button { Task { await model.reload() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                .disabled(!connected).help("Refresh (⌘R)")
                .keyboardShortcut("r", modifiers: .command)
            Button { transfers.panelVisible.toggle() } label: {
                Label("Transfers", systemImage: transfers.hasActive ? "arrow.up.arrow.down.circle.fill" : "arrow.up.arrow.down.circle")
            }
            .disabled(transfers.transfers.isEmpty).help("Show or hide transfers")
        }
    }
}
