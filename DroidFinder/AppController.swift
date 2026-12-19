import AppKit
import IOKit
import IOKit.usb
import ServiceManagement

/// App lifecycle: background mode, auto-opening the window when a phone is plugged in, and the login item.
@MainActor
final class AppController: NSObject, NSApplicationDelegate, ObservableObject {
    static private(set) var shared: AppController!

    /// Started by macOS at login (or with `--background`): run without a window until a phone shows up.
    private(set) var launchedInBackground = CommandLine.arguments.contains("--background")

    @Published private(set) var autoOpen: Bool
    @Published private(set) var loginItemStatus: SMAppService.Status = .notRegistered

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

    private var loginItem: SMAppService { .mainApp }
    /// Version 1.0 started at login through this launch agent. macOS refuses to run it because the app has
    /// no Apple certificate. The plist stays in the bundle only so that updated apps can unregister it.
    private var oldAgent: SMAppService { .agent(plistName: "com.vidyatek.DroidFinder.agent.plist") }

    func applicationWillFinishLaunching(_ notification: Notification) {
        if launchedInBackground {
            // Started a second time while the user already has DroidFinder open: let that one handle it.
            let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
                .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
            if !others.isEmpty { exit(0) }
        }
        goToBackgroundIfLoginLaunch()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        goToBackgroundIfLoginLaunch()
        replaceOldAgent()
        loginItemStatus = loginItem.status
        devices.onDeviceAppeared = { [weak self] id in self?.deviceAppeared(id) }
        devices.start()
        usb.onChange = { [weak self] in self?.usbChanged() }
        usb.start()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { !autoOpen }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        hideInitialWindow = false
        if windows.allObjects.isEmpty {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            showWindow()
        }
        return true   // without a window, SwiftUI opens one
    }

    /// macOS marks the launch event of a login item; then stay hidden until a phone is connected.
    private func goToBackgroundIfLoginLaunch() {
        if let event = NSAppleEventManager.shared().currentAppleEvent,
           event.eventID == AEEventID(kAEOpenApplication),
           event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem) {
            launchedInBackground = true
        }
        guard launchedInBackground, NSApp.activationPolicy() != .accessory else { return }
        NSApp.setActivationPolicy(.accessory)
        // The first window may exist already; otherwise attach(window:) hides it.
        hideInitialWindow = windows.allObjects.isEmpty
        windows.allObjects.forEach { $0.orderOut(nil) }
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
        hideInitialWindow = false
        NSApp.setActivationPolicy(.regular)
        if let w = windows.allObjects.first {
            w.makeKeyAndOrderFront(nil)
        } else if let openWindow {
            openWindow(deviceID)
        } else {
            // Started at login: SwiftUI has made no window yet, so nothing can open one from code.
            // Opening ourselves again sends the same “reopen” event as a click in the Dock.
            NSWorkspace.shared.open(Bundle.main.bundleURL)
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

    // MARK: Login item

    func setAutoOpen(_ on: Bool) {
        do {
            if on {
                if loginItem.status == .notRegistered || loginItem.status == .notFound { try loginItem.register() }
            } else {
                try? loginItem.unregister()
            }
            autoOpen = on
            UserDefaults.standard.set(on, forKey: "autoOpenOnConnect")
        } catch {
            let alert = NSAlert()
            alert.messageText = "Could not set up automatic opening"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
        loginItemStatus = loginItem.status
    }

    /// Moves people who turned automatic opening on in version 1.0 to the login item. Runs once, so it
    /// never brings back a login item the user removed in System Settings.
    private func replaceOldAgent() {
        let key = "loginItemMigrated"
        guard !UserDefaults.standard.bool(forKey: key), Bundle.main.bundlePath.hasPrefix("/Applications/") else { return }
        try? oldAgent.unregister()
        if autoOpen { try? loginItem.register() }
        UserDefaults.standard.set(true, forKey: key)
    }

    func refreshLoginItemStatus() { loginItemStatus = loginItem.status }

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
