import AppKit
import IOKit
import IOKit.usb
import ServiceManagement

/// App lifecycle: background mode, auto-opening the window when a phone is plugged in, and the login agent.
@MainActor
final class AppController: NSObject, NSApplicationDelegate, ObservableObject {
    static private(set) var shared: AppController!

    static let agentPlist = "com.vidyatek.DroidFinder.agent.plist"
    /// Started by the login agent: run without a window until a phone shows up.
    let launchedInBackground = CommandLine.arguments.contains("--background")

    @Published private(set) var autoOpen: Bool
    @Published private(set) var agentStatus: SMAppService.Status = .notRegistered

    let devices = DeviceManager.shared
    /// Browser windows (weak).
    private let windows = NSHashTable<NSWindow>.weakObjects()
    /// Opens a browser window, optionally for a given phone (set by the first window).
    var openWindow: ((String?) -> Void)?
    private var hideInitialWindow: Bool
    private let usb = USBWatcher()

    override init() {
        autoOpen = UserDefaults.standard.bool(forKey: "autoOpenOnConnect")
        hideInitialWindow = CommandLine.arguments.contains("--background")
        super.init()
        AppController.shared = self
    }

    private var agent: SMAppService { SMAppService.agent(plistName: Self.agentPlist) }

    func applicationWillFinishLaunching(_ notification: Notification) {
        if launchedInBackground {
            // The agent can start us while the user already has DroidFinder open: let that one handle it.
            let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
                .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
            if !others.isEmpty { exit(0) }
            NSApp.setActivationPolicy(.accessory)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if autoOpen && !launchedInBackground && Bundle.main.bundlePath.hasPrefix("/Applications/") {
            // launchd pins the agent to this build's code signature (ad-hoc signing changes it on
            // every build): re-register so an updated app can still start at login.
            try? agent.unregister()
            try? agent.register()
        }
        agentStatus = agent.status
        devices.onDeviceAppeared = { [weak self] id in self?.deviceAppeared(id) }
        devices.start()
        usb.onChange = { [weak self] in self?.usbChanged() }
        usb.start()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { !autoOpen }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return true
    }

    // MARK: Window

    /// Called from each browser window once it exists.
    func attach(window: NSWindow) {
        guard !windows.contains(window) else { return }
        windows.add(window)
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] n in
            MainActor.assumeIsolated { self?.windowWillClose(n.object as? NSWindow) }
        }
        if hideInitialWindow {
            hideInitialWindow = false
            window.orderOut(nil)
        }
    }

    private func windowWillClose(_ w: NSWindow?) {
        if let w { windows.remove(w) }
        // Keep running without a Dock icon so we can pop up when a phone is connected.
        if autoOpen, !windowVisible { NSApp.setActivationPolicy(.accessory) }
    }

    var windowVisible: Bool { windows.allObjects.contains { $0.isVisible } }

    func showWindow(for deviceID: String? = nil) {
        NSApp.setActivationPolicy(.regular)
        if let w = windows.allObjects.first {
            w.makeKeyAndOrderFront(nil)
        } else {
            openWindow?(deviceID)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// A phone appeared (USB or Wi-Fi).
    func deviceAppeared(_ id: String) {
        guard autoOpen, !windowVisible else { return }
        showWindow(for: id)
    }

    private func usbChanged() {
        // Phones take a moment to enumerate (and to start adb/MTP): check a few times.
        for delay in [0.8, 2.0, 4.0, 7.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                Task { await self?.devices.poll() }
            }
        }
    }

    // MARK: Login agent

    func setAutoOpen(_ on: Bool) {
        do {
            if on {
                if agent.status != .enabled { try agent.register() }
            } else {
                try? agent.unregister()
            }
            autoOpen = on
            UserDefaults.standard.set(on, forKey: "autoOpenOnConnect")
        } catch {
            let alert = NSAlert()
            alert.messageText = "Could not set up automatic opening"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
        agentStatus = agent.status
    }

    func refreshAgentStatus() { agentStatus = agent.status }

    func openLoginItemsSettings() { SMAppService.openSystemSettingsLoginItems() }
}

/// Notifies when any USB device is attached or removed (IOKit), so phones are noticed right away.
final class USBWatcher {
    var onChange: (() -> Void)?
    private var port: IONotificationPortRef?
    private var iterators: [io_iterator_t] = []

    func start() {
        guard port == nil, let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        self.port = port
        CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(port).takeUnretainedValue(), .defaultMode)
        let me = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOServiceMatchingCallback = { refcon, iterator in
            guard let refcon else { return }
            let w = Unmanaged<USBWatcher>.fromOpaque(refcon).takeUnretainedValue()
            w.drain(iterator)
            w.onChange?()
        }
        for type in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            var it: io_iterator_t = 0
            if IOServiceAddMatchingNotification(port, type, IOServiceMatching("IOUSBHostDevice"), callback, me, &it) == KERN_SUCCESS {
                drain(it)   // arms the notification
                iterators.append(it)
            }
        }
    }

    private func drain(_ it: io_iterator_t) {
        while case let obj = IOIteratorNext(it), obj != 0 { IOObjectRelease(obj) }
    }
}
