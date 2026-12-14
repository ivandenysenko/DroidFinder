import AppKit
import CoreImage.CIFilterBuiltins

/// ADB over Wi-Fi: switch a USB-connected phone to Wi-Fi, pair with Android 11+ Wireless debugging
/// (QR code or pairing code), and reconnect saved phones.
@MainActor
final class WiFiManager: ObservableObject {
    unowned let devices: DeviceManager

    @Published var savedAddresses: [String] {
        didSet { UserDefaults.standard.set(savedAddresses, forKey: "wifiAddresses") }
    }
    @Published var autoReconnect: Bool {
        didSet { UserDefaults.standard.set(autoReconnect, forKey: "wifiAutoReconnect") }
    }
    @Published var busy = false
    @Published var message: String?
    @Published var messageIsError = false

    // QR pairing state
    @Published var qrImage: NSImage?
    @Published var qrStatus = ""
    private var qrTask: Task<Void, Never>?
    private var lastAutoReconnect = Date.distantPast

    init(devices: DeviceManager) {
        self.devices = devices
        savedAddresses = UserDefaults.standard.stringArray(forKey: "wifiAddresses") ?? []
        autoReconnect = UserDefaults.standard.object(forKey: "wifiAutoReconnect") as? Bool ?? true
    }

    private var adb: String? { devices.adbPath }

    private func run(_ args: [String], timeout: Double = 15) async -> String {
        guard let adb else { return "adb not found" }
        let r = await ADB.exec(adb, args, timeout: timeout)
        return (r.outString + r.err).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func report(_ text: String, error: Bool = false) {
        var text = text
        if error, text.contains("No route to host") {
            text += "\n\nmacOS may be blocking local network access: open System Settings › Privacy & Security › Local Network and turn on DroidFinder (and Terminal, if you started adb from there). If it is already on, run “adb kill-server” and try again."
        }
        message = text
        messageIsError = error
    }

    private func remember(_ address: String) {
        if !savedAddresses.contains(address) { savedAddresses.append(address) }
    }

    // MARK: USB → Wi-Fi (adb tcpip)

    func canSwitch(_ backend: PhoneBackend?) -> Bool {
        (backend as? ADBBackend)?.isWireless == false
    }

    /// Restarts adbd on the USB-connected phone in TCP mode and connects to it over Wi-Fi.
    func switchToWiFi(_ backend: PhoneBackend?) async {
        guard let b = backend as? ADBBackend, !b.isWireless else {
            report("Connect the phone by USB with USB debugging on first.", error: true); return
        }
        busy = true
        defer { busy = false }
        report("Finding the phone’s Wi-Fi address…")
        let ipOut = await b.shell("ip -f inet addr show wlan0").outString
        guard let ip = ipOut.split(separator: "\n").compactMap({ line -> String? in
            let parts = line.trimmingCharacters(in: .whitespaces).split(separator: " ")
            guard parts.count > 1, parts[0] == "inet" else { return nil }
            return parts[1].split(separator: "/").first.map(String.init)
        }).first else {
            report("The phone isn’t on Wi-Fi. Connect it to the same network as this Mac.", error: true); return
        }
        report("Switching \(b.deviceName) to Wi-Fi mode…")
        _ = await run(["-s", b.serial, "tcpip", "5555"])
        try? await Task.sleep(nanoseconds: 2_500_000_000)
        let address = "\(ip):5555"
        var out = ""
        for _ in 0..<4 {
            out = await run(["connect", address], timeout: 8)
            if out.contains("connected to") { break }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
        }
        if out.contains("connected to") {
            remember(address)
            report("Connected over Wi-Fi at \(address). You can unplug the cable now.")
        } else {
            report("Could not connect to \(address): \(out)", error: true)
        }
        await devices.poll()
    }

    // MARK: Connect / pair by address

    func connect(_ address: String) async {
        let a = address.trimmingCharacters(in: .whitespaces)
        guard !a.isEmpty else { return }
        busy = true
        defer { busy = false }
        report("Connecting to \(a)…")
        let out = await run(["connect", a], timeout: 10)
        if out.contains("connected to") {
            remember(a)
            report("Connected to \(a).")
            await devices.poll()
        } else {
            report("Could not connect: \(out)", error: true)
        }
    }

    /// Android 11+: Settings › Developer options › Wireless debugging › “Pair device with pairing code”.
    func pair(address: String, code: String, connectAddress: String) async {
        let a = address.trimmingCharacters(in: .whitespaces)
        let c = code.trimmingCharacters(in: .whitespaces)
        guard !a.isEmpty, !c.isEmpty else { return }
        busy = true
        report("Pairing with \(a)…")
        let out = await run(["pair", a, c], timeout: 20)
        busy = false
        guard out.contains("Successfully paired") else {
            report("Pairing failed: \(out)", error: true); return
        }
        report("Paired.")
        let ca = connectAddress.trimmingCharacters(in: .whitespaces)
        if !ca.isEmpty { await connect(ca) } else { await connectViaMDNS(ip: a.split(separator: ":").first.map(String.init)) }
    }

    /// After pairing, the phone advertises its connect port over mDNS; adb usually connects by itself.
    private func connectViaMDNS(ip: String?) async {
        for _ in 0..<10 {
            await devices.poll()
            if let ip, devices.adbNetworkSerials.contains(where: { $0.hasPrefix(ip + ":") }) {
                report("Connected over Wi-Fi."); return
            }
            let services = await run(["mdns", "services"], timeout: 5)
            for line in services.split(separator: "\n") where line.contains("_adb-tls-connect") {
                let fields = line.split(whereSeparator: { $0 == "\t" || $0 == " " })
                if let addr = fields.last.map(String.init), ip == nil || addr.hasPrefix(ip! + ":") {
                    let out = await run(["connect", addr], timeout: 10)
                    if out.contains("connected to") {
                        remember(addr)
                        report("Connected over Wi-Fi at \(addr).")
                        await devices.poll()
                        return
                    }
                }
            }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        report("Paired, but couldn’t connect yet. Enter the address shown under “Wireless debugging” (IP address & port) and press Connect.", error: true)
    }

    // MARK: QR pairing (same protocol Android Studio uses)

    func startQRPairing() {
        stopQRPairing()
        let name = "DroidFinder-" + String(UUID().uuidString.prefix(6))
        let password = String((0..<10).map { _ in "abcdefghjkmnpqrstuvwxyz23456789".randomElement()! })
        qrImage = makeQR("WIFI:T:ADB;S:\(name);P:\(password);;")
        qrStatus = "On the phone: Settings › System › Developer options › Wireless debugging › Pair device with QR code, then scan this code."
        qrTask = Task { [weak self] in
            for _ in 0..<120 {   // ~2 minutes
                guard let self, !Task.isCancelled else { return }
                let services = await self.run(["mdns", "services"], timeout: 5)
                for line in services.split(separator: "\n") where line.contains(name) && line.contains("_adb-tls-pairing") {
                    let fields = line.split(whereSeparator: { $0 == "\t" || $0 == " " })
                    guard let addr = fields.last.map(String.init) else { continue }
                    self.qrStatus = "Phone found — pairing…"
                    let out = await self.run(["pair", addr, password], timeout: 20)
                    if out.contains("Successfully paired") {
                        self.qrStatus = "Paired. Connecting…"
                        self.qrImage = nil
                        await self.connectViaMDNS(ip: addr.split(separator: ":").first.map(String.init))
                        self.qrStatus = self.message ?? ""
                    } else {
                        self.qrStatus = "Pairing failed: \(out)"
                    }
                    return
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            self?.qrStatus = "Timed out. Click “New QR Code” to try again."
            self?.qrImage = nil
        }
    }

    func stopQRPairing() {
        qrTask?.cancel()
        qrTask = nil
    }

    private func makeQR(_ text: String) -> NSImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
        let rep = NSCIImageRep(ciImage: out)
        let img = NSImage(size: rep.size)
        img.addRepresentation(rep)
        return img
    }

    // MARK: Disconnect / auto-reconnect

    func disconnect(_ backend: PhoneBackend?) async {
        guard let b = backend as? ADBBackend, b.isWireless else { return }
        _ = await run(["disconnect", b.serial])
        report("Disconnected \(b.deviceName).")
        await devices.poll()
    }

    func forget(_ address: String) {
        savedAddresses.removeAll { $0 == address }
    }

    /// When nothing is connected, quietly retry saved Wi-Fi phones every 15 s.
    /// Quietly retries saved Wi-Fi phones that aren't connected, every 15 s.
    func autoReconnectIfNeeded() async {
        let missing = savedAddresses.filter { !devices.adbNetworkSerials.contains($0) }
        guard autoReconnect, devices.preference != .mtpOnly, !missing.isEmpty, !busy,
              Date().timeIntervalSince(lastAutoReconnect) > 15 else { return }
        lastAutoReconnect = Date()
        for a in missing { _ = await run(["connect", a], timeout: 3) }
    }
}
