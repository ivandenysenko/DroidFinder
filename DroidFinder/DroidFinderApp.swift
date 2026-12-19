import SwiftUI

@main
struct DroidFinderApp: App {
    @NSApplicationDelegateAdaptor(AppController.self) private var app
    @StateObject private var devices = DeviceManager.shared

    var body: some Scene {
        // One window per phone; the value is the phone's id (nil = pick one).
        WindowGroup("DroidFinder", id: "main", for: String.self) { $deviceID in
            BrowserWindow(deviceID: $deviceID)
                .environmentObject(devices)
                .environmentObject(devices.wifi)
                .environmentObject(TransferManager.shared)
                .environmentObject(app)
                .environmentObject(QuickLookController.shared)
                .frame(minWidth: 760, minHeight: 440)
        }
        .defaultSize(width: 1000, height: 640)
        .commands {
            BrowserCommands(devices: devices)
            CreditsCommands()
        }

        Settings {
            SettingsView()
                .environmentObject(devices)
                .environmentObject(devices.wifi)
                .environmentObject(app)
        }
    }
}

/// One browser window with its own model.
struct BrowserWindow: View {
    @Binding var deviceID: String?
    @StateObject private var model: BrowserModel

    init(deviceID: Binding<String?>) {
        _deviceID = deviceID
        _model = StateObject(wrappedValue: BrowserModel(deviceID: deviceID.wrappedValue))
    }

    var body: some View {
        ContentView()
            .environmentObject(model)
            .focusedSceneObject(model)
            .onChange(of: model.selectedDeviceID) { _, id in
                if deviceID != id { deviceID = id }
            }
    }
}

/// Menu bar commands; they act on the window in front.
struct BrowserCommands: Commands {
    @FocusedObject private var model: BrowserModel?
    @ObservedObject var devices: DeviceManager

    var body: some Commands {
        CommandGroup(before: .sidebar) {
            if let model { ViewMenuItems(model: model) }
        }
        CommandGroup(after: .sidebar) {
            if let model {
                Toggle("Show Hidden Files", isOn: Binding(get: { model.showHidden }, set: { model.showHidden = $0 }))
                    .keyboardShortcut(".", modifiers: [.command, .shift])
            }
        }
        CommandMenu("Connection") {
            Picker("Connection", selection: $devices.preference) {
                ForEach(ConnectionPreference.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
            Divider()
            Button("Connect via Wi-Fi…") { model?.showWiFi = true }
                .keyboardShortcut("k", modifiers: [.command, .shift])
                .disabled(model == nil)
        }
        CommandMenu("Go") {
            if let model { GoMenuItems(model: model, devices: devices) }
        }
    }
}

struct ViewMenuItems: View {
    @ObservedObject var model: BrowserModel

    var body: some View {
        Picker("View", selection: $model.viewMode) {
            Text("as List").tag(ViewMode.list).keyboardShortcut("1", modifiers: .command)
            Text("as Icons").tag(ViewMode.grid).keyboardShortcut("2", modifiers: .command)
        }
        .pickerStyle(.inline)
        Divider()
        Menu("Sort By") {
            SortMenuContent(model: model, withShortcuts: true)
        }
        .disabled(model.status != .connected)
        Button("Use as Default View") { model.useFolderViewAsDefault() }
            .disabled(model.status != .connected || model.isRecursiveSearch)
        Button("Reset to Default View") { model.resetFolderView() }
            .disabled(model.status != .connected || model.isRecursiveSearch || !model.hasOwnFolderView)
        Divider()
    }
}

struct GoMenuItems: View {
    @ObservedObject var model: BrowserModel
    @ObservedObject var devices: DeviceManager

    var body: some View {
        Button("Back") { model.goBack() }.disabled(!model.canGoBack)
        Button("Forward") { model.goForward() }.disabled(!model.canGoForward)
        Button("Enclosing Folder") { model.goUp() }
            .keyboardShortcut(.upArrow, modifiers: .command)
            .disabled(!model.canGoUp)
        Divider()
        Button("Phone") { model.navigate(to: PhonePaths.root) }
            .keyboardShortcut("h", modifiers: [.command, .shift])
        Button("Camera") { model.navigate(to: PhonePaths.root + "/DCIM/Camera") }
        Button("Download") { model.navigate(to: PhonePaths.root + "/Download") }
            .keyboardShortcut("l", modifiers: [.command, .option])
        Divider()
        Button("Add Current Folder to Sidebar") { model.addFavorite(model.currentPath) }
            .keyboardShortcut("t", modifiers: [.command, .control])
            .disabled(model.status != .connected || model.favorites.contains(model.currentPath))
        if devices.devices.count > 1 {
            Divider()
            ForEach(devices.devices) { d in
                Button(devices.label(d)) { model.selectDevice(d.id) }
            }
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var devices: DeviceManager
    @EnvironmentObject var wifi: WiFiManager
    @EnvironmentObject var app: AppController

    var body: some View {
        Form {
            Section("When a phone is connected") {
                Toggle("Open DroidFinder automatically", isOn: Binding(get: { app.autoOpen }, set: { app.setAutoOpen($0) }))
                Text("DroidFinder starts at login without a window and opens when you plug in an Android phone. Closing the window keeps it running in the background; choose DroidFinder › Quit to stop it.")
                    .font(.caption).foregroundStyle(.secondary)
                if app.autoOpen, app.loginItemStatus != .enabled {
                    HStack {
                        Label(app.loginItemStatus == .requiresApproval
                              ? "Starting at login is turned off in System Settings."
                              : "DroidFinder isn’t set to start at login.", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                        if app.loginItemStatus == .requiresApproval {
                            Button("Open Login Items…") { app.openLoginItemsSettings() }
                        } else {
                            Button("Start at Login") { app.setAutoOpen(true) }
                        }
                    }
                }
            }
            Section("Connection") {
                Picker("Protocol", selection: $devices.preference) {
                    ForEach(ConnectionPreference.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Reconnect to saved Wi-Fi phones automatically", isOn: $wifi.autoReconnect)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .onAppear { app.refreshLoginItemStatus() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            app.refreshLoginItemStatus()   // back from System Settings
        }
    }
}
