import Foundation
import Combine

/// One phone, however it is connected. `id` is the phone's hardware serial, so the same phone
/// over USB (ADB), Wi-Fi (ADB) or MTP keeps the same identity.
struct PhoneDevice: Identifiable, Equatable {
    enum State: Equatable {
        case ready
        case connecting
        case unauthorized
        case offline
        case error(String)
    }

    let id: String
    var name: String
    var state: State
    var backend: PhoneBackend?

    var kind: ConnectionKind? { state == .ready ? backend?.kind : nil }

    static func == (a: PhoneDevice, b: PhoneDevice) -> Bool {
        a.id == b.id && a.name == b.name && a.state == b.state && a.backend === b.backend
    }
}

/// Watches USB/ADB for phones and keeps one open backend per phone, shared by all windows.
@MainActor
final class DeviceManager: ObservableObject {
    static let shared = DeviceManager()

    @Published private(set) var devices: [PhoneDevice] = []
    @Published var preference: ConnectionPreference {
        didSet {
            UserDefaults.standard.set(preference.rawValue, forKey: "connectionPreference")
            mtpRetry = [:]
            Task { await poll() }
        }
    }
    /// Items cut with ⌘X, waiting to be pasted (possibly on another phone).
    @Published var cut: (deviceID: String, paths: Set<String>)?

    let adbPath: String?
    lazy var wifi = WiFiManager(devices: self)
    /// Called with the id of a phone that just appeared.
    var onDeviceAppeared: ((String) -> Void)?
    /// Serials of ADB devices connected over the network (for the Wi-Fi sheet).
    private(set) var adbNetworkSerials: Set<String> = []
    /// The ones that are ready to use: adb serial -> phone id and name.
    private(set) var adbNetworkReady: [String: (id: String, name: String)] = [:]

    private var timer: Timer?
    private var polling = false
    private var adbBackends: [String: ADBBackend] = [:]        // adb serial -> backend
    private var mtpBackends: [String: MTPBackend] = [:]        // MTP bus key -> backend
    private var mtpRetry: [String: Date] = [:]                 // MTP bus key -> last failed attempt
    private var mtpErrors: [String: String] = [:]
    private var mtpOpening: Set<String> = []
    private var lastMTPScan: [MTP.DetectedDevice] = []
    private var networkSerialNo: [String: String] = [:]       // adb network serial -> ro.serialno
    private var knownIDs: Set<String> = []
    private var started = false

    init() {
        adbPath = ADB.locate()
        preference = ConnectionPreference(rawValue: UserDefaults.standard.string(forKey: "connectionPreference") ?? "") ?? .automatic
    }

    func start() {
        guard !started else { return }
        started = true
        #if DEBUG
        if Demo.enabled { Demo.start(self) }
        #endif
        Task { await poll() }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { await self?.poll() }
        }
    }

    func device(_ id: String?) -> PhoneDevice? {
        guard let id else { return nil }
        return devices.first { $0.id == id }
    }

    /// Name for menus and the sidebar; adds the connection when two phones share a name.
    func label(_ d: PhoneDevice) -> String {
        guard devices.filter({ $0.name == d.name }).count > 1 else { return d.name }
        let suffix = d.kind?.shortName ?? String(d.id.suffix(4))
        return "\(d.name) (\(suffix))"
    }

    /// The device a backend belongs to.
    func deviceID(of backend: PhoneBackend) -> String? {
        devices.first { $0.backend === backend }?.id
    }

    // MARK: Polling

    func poll() async {
        guard !polling else { return }
        polling = true
        defer { polling = false }
        #if DEBUG
        if Demo.enabled {
            let r = Demo.devices()
            if r != devices { devices = r }
            return
        }
        #endif

        var result: [PhoneDevice] = []
        var adbIDs: Set<String> = []   // phones that ADB already serves (skip them over MTP)

        // ADB (USB first, then Wi-Fi; same phone on both shows once).
        var liveADB: Set<String> = []
        var network: Set<String> = []
        var networkReady: [String: (id: String, name: String)] = [:]
        if preference != .mtpOnly, let adbPath {
            let list = parseDevices(await ADB.exec(adbPath, ["devices", "-l"], timeout: 10).outString)
            for d in list {
                liveADB.insert(d.serial)
                var id = d.serial
                if d.isNetwork {
                    network.insert(d.serial)
                    guard d.state == .device else { continue }
                    // Debug: `defaults write com.vidyatek.DroidFinder debugSeparateTransports -bool YES`
                    // lists a phone's Wi-Fi connection as a separate phone (to test several phones with one).
                    if UserDefaults.standard.bool(forKey: "debugSeparateTransports") {
                        networkSerialNo[d.serial] = d.serial
                    } else if networkSerialNo[d.serial] == nil {
                        let r = await ADB.exec(adbPath, ["-s", d.serial, "shell", "getprop ro.serialno"], timeout: 5)
                        let sn = r.outString.trimmingCharacters(in: .whitespacesAndNewlines)
                        networkSerialNo[d.serial] = sn.isEmpty ? d.serial : sn
                    }
                    id = networkSerialNo[d.serial] ?? d.serial
                    networkReady[d.serial] = (id, d.displayName)
                }
                if result.contains(where: { $0.id == id }) { continue }   // USB copy already listed
                switch d.state {
                case .device:
                    let b = adbBackends[d.serial] ?? ADBBackend(adbPath: adbPath, device: d)
                    adbBackends[d.serial] = b
                    result.append(PhoneDevice(id: id, name: d.displayName, state: .ready, backend: b))
                    adbIDs.insert(id)
                case .unauthorized:
                    result.append(PhoneDevice(id: id, name: d.displayName, state: .unauthorized))
                default:
                    result.append(PhoneDevice(id: id, name: d.displayName, state: .offline))
                }
            }
        }
        adbNetworkSerials = network
        adbNetworkReady = networkReady
        for (serial, b) in adbBackends where !liveADB.contains(serial) || result.first(where: { $0.backend === b }) == nil {
            b.close()
            adbBackends[serial] = nil
        }
        networkSerialNo = networkSerialNo.filter { liveADB.contains($0.key) }

        // MTP for phones ADB doesn't serve.
        if preference != .adbOnly {
            if MTP.isBusy && mtpOpening.isEmpty {
                // A long MTP copy is running: don't probe USB, keep what we have.
                for d in devices where d.backend is MTPBackend && !result.contains(where: { $0.id == d.id }) {
                    result.append(d)
                }
            } else {
                // The MTP queue is serial: while a phone is still opening, reuse the last scan.
                let raw = mtpOpening.isEmpty ? await MTP.detect() : lastMTPScan
                lastMTPScan = raw
                var liveKeys: Set<String> = []
                for r in raw {
                    liveKeys.insert(r.key)
                    if adbIDs.contains(r.id) { continue }
                    if let i = result.firstIndex(where: { $0.id == r.id }) {
                        // Listed by ADB but not usable (unauthorized/offline): MTP still works.
                        if preference == .automatic { result.remove(at: i) } else { continue }
                    }
                    if let b = mtpBackends[r.key] {
                        result.append(PhoneDevice(id: r.id, name: b.deviceName, state: .ready, backend: b))
                        continue
                    }
                    if let t = mtpRetry[r.key], Date().timeIntervalSince(t) < 5 {
                        result.append(PhoneDevice(id: r.id, name: r.name, state: mtpErrors[r.key].map { .error($0) } ?? .connecting))
                        continue
                    }
                    // Opening can take long (locked phone): do it on the side and show "connecting".
                    result.append(PhoneDevice(id: r.id, name: r.name, state: .connecting))
                    if !mtpOpening.contains(r.key) {
                        mtpOpening.insert(r.key)
                        Task {
                            do {
                                let b = try await MTPBackend.open(r)
                                self.mtpBackends[r.key] = b
                                self.mtpErrors[r.key] = nil
                                self.mtpRetry[r.key] = nil
                            } catch {
                                self.mtpRetry[r.key] = Date()
                                self.mtpErrors[r.key] = error.localizedDescription
                            }
                            self.mtpOpening.remove(r.key)
                            await self.poll()
                        }
                    }
                }
                for (key, b) in mtpBackends where !liveKeys.contains(key) || !result.contains(where: { $0.backend === b }) {
                    b.close()
                    mtpBackends[key] = nil
                }
                mtpRetry = mtpRetry.filter { liveKeys.contains($0.key) }
                mtpErrors = mtpErrors.filter { liveKeys.contains($0.key) }
            }
        } else {
            mtpBackends.values.forEach { $0.close() }
            mtpBackends = [:]
        }

        if result != devices { devices = result }
        if let cut, device(cut.deviceID)?.state != .ready { self.cut = nil }

        let ids = Set(result.map(\.id))
        let appeared = ids.subtracting(knownIDs)
        knownIDs = ids
        appeared.forEach { onDeviceAppeared?($0) }

        await wifi.autoReconnectIfNeeded()
    }
}
