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
    /// Show the “Restart adb” button: something failed that a fresh adb server may fix.
    @Published var offerRestart = false

    // QR pairing state
    @Published var qrImage: NSImage?
    @Published var qrStatus = ""
    @Published var qrHint: String?
    private var qrTask: Task<Void, Never>?
    private var qrPairing = false
    /// IP addresses of the phones connected over Wi-Fi now.
    @Published private(set) var connectedIPs: Set<String> = []
    private var connectedPhones: Set<String> = []
    private var wifiIPs: [String: String] = [:]   // adb serial -> address the phone itself reported ("" = none)
    private var lastAutoReconnect = Date.distantPast
    private var lastPairedReconnect = Date.distantPast
    private let finder = PhoneFinder()
    /// Bonjour names of paired phones. The address and port change, the name doesn't.
    private var pairedNames: [String] {
        didSet { UserDefaults.standard.set(pairedNames, forKey: "wifiPairedNames") }
    }

    init(devices: DeviceManager) {
        self.devices = devices
        savedAddresses = UserDefaults.standard.stringArray(forKey: "wifiAddresses") ?? []
        pairedNames = UserDefaults.standard.stringArray(forKey: "wifiPairedNames") ?? []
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
            text += "\n\nmacOS may be blocking local network access: open System Settings › Privacy & Security › Local Network and turn on DroidFinder (and Terminal, if you started adb from there). If it is already on, restart adb and try again."
        }
        message = text
        messageIsError = error
        offerRestart = error
    }

    private static func ip(_ address: String) -> String {
        address.split(separator: ":").first.map(String.init) ?? address
    }

    /// Saves an address. Wireless debugging picks a new port every time it is turned on, so this
    /// replaces the same phone's old port; 5555 (switched from USB) is fixed and stays.
    private func remember(_ address: String) {
        var list = savedAddresses
        let old = list.firstIndex { $0 != address && Self.ip($0) == Self.ip(address) && !$0.hasSuffix(":5555") }
        if let old, !address.hasSuffix(":5555") { list[old] = address } else { list.append(address) }
        var seen = Set<String>()
        list = list.filter { seen.insert($0).inserted }
        if list != savedAddresses { savedAddresses = list }
    }

    /// Asks a connected phone for its Wi-Fi address (once), when macOS can't tell us.
    private func wifiIP(_ serial: String) async -> String? {
        if wifiIPs[serial] == nil {
            wifiIPs[serial] = Self.parseWiFiIP(await run(["-s", serial, "shell", "ip -f inet addr show wlan0"], timeout: 5)) ?? ""
        }
        return wifiIPs[serial].flatMap { $0.isEmpty ? nil : $0 }
    }

    private static func parseWiFiIP(_ text: String) -> String? {
        text.split(separator: "\n").compactMap { line -> String? in
            let parts = line.trimmingCharacters(in: .whitespaces).split(separator: " ")
            guard parts.count > 1, parts[0] == "inet" else { return nil }
            return parts[1].split(separator: "/").first.map(String.init)
        }.first
    }

    /// Called after every device poll: follows phones that connect by themselves (adb does that for
    /// paired phones) and takes back errors that are no longer true.
    private func connectionsChanged() async {
        let ready = devices.adbNetworkReady
        var ips: Set<String> = []
        for serial in ready.keys {
            if let r = serial.range(of: "._adb-tls-connect") {   // connected by name: look the address up
                let name = String(serial[..<r.lowerBound])
                if !pairedNames.contains(name) { pairedNames.append(name) }
                finder.start()
                guard let phone = finder.found(.connect).first(where: { $0.name == name }) else {
                    if let ip = await wifiIP(serial) { ips.insert(ip) }
                    continue
                }
                ips.insert(Self.ip(phone.address))
                // Only refresh an entry the user already has.
                if savedAddresses.contains(where: { Self.ip($0) == Self.ip(phone.address) && !$0.hasSuffix(":5555") }) {
                    remember(phone.address)
                }
            } else {
                ips.insert(Self.ip(serial))
            }
        }
        wifiIPs = wifiIPs.filter { ready[$0.key] != nil }
        if ips != connectedIPs { connectedIPs = ips }

        let phones = Set(ready.values.map(\.id))
        let new = phones.subtracting(connectedPhones)
        connectedPhones = phones
        // While pairing or connecting, that code reports the result itself.
        guard !new.isEmpty, !busy, !qrPairing else { return }
        let name = ready.values.first { new.contains($0.id) }?.name ?? "The phone"
        endQRWaiting()
        report("\(name) is connected over Wi-Fi.")
    }

    /// A phone got connected another way: stop waiting for the QR code to be scanned.
    private func endQRWaiting() {
        guard qrTask != nil, !qrPairing else { return }
        stopQRPairing()
        qrImage = nil
        qrStatus = "The phone is connected. To add another one, click “New QR Code”."
    }

    // MARK: Phones on the network

    /// Phones found by macOS, then any that only adb sees (say, if DroidFinder has no Local Network access).
    private func discover(_ kind: PhoneFinder.Kind) async -> [PhoneFinder.Found] {
        finder.start()
        var result = finder.found(kind)
        let type = kind.rawValue.dropLast()   // adb may print the type without the final dot
        for line in await run(["mdns", "services"], timeout: 5).split(separator: "\n") where line.contains(type) {
            let fields = line.split(whereSeparator: { $0 == "\t" || $0 == " " }).map(String.init)
            guard fields.count >= 3, let address = fields.last, address.contains(":"),
                  !result.contains(where: { $0.address == address }) else { continue }
            result.append(.init(name: fields[0], address: address))
        }
        return result
    }

    // MARK: Restarting adb

    /// Starts a fresh adb server. This drops every adb connection, including other apps' ones.
    func restartADB() async {
        _ = await run(["kill-server"], timeout: 5)
        _ = await run(["start-server"], timeout: 20)
        await devices.poll()
    }

    /// Restarts adb only when no phone or emulator is using it, so nobody's work is interrupted.
    private func restartADBIfIdle() async -> Bool {
        guard let adb else { return false }
        let list = await ADB.exec(adb, ["devices"], timeout: 5)
        // A server that doesn't answer is stuck; one that answers must have nothing but dead entries.
        if list.ok, parseDevices(list.outString).contains(where: { $0.state != .offline }) { return false }
        await restartADB()
        return true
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
        guard let ip = Self.parseWiFiIP(ipOut) else {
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
        var out = await run(["connect", a], timeout: 10)
        if out.contains("No route to host"), await restartADBIfIdle() {
            out = await run(["connect", a], timeout: 10)
        }
        if out.contains("connected to") {
            remember(a)
            endQRWaiting()
            report("Connected to \(a).")
            await devices.poll()
            return
        }
        // Wireless debugging may have moved to another port, or adb has connected the phone already.
        await devices.poll()
        if connectedIPs.contains(Self.ip(a)) {
            endQRWaiting()
            report("This phone is already connected over Wi-Fi.")
            return
        }
        for phone in await discover(.connect) where Self.ip(phone.address) == Self.ip(a) && phone.address != a {
            if await run(["connect", phone.address], timeout: 10).contains("connected to") {
                remember(phone.address)
                endQRWaiting()
                report("Connected to \(phone.address).")
                await devices.poll()
                return
            }
        }
        report("Could not connect: \(out)\n\nCheck that Wireless debugging is on and compare the port with the one on the phone: it changes every time Wireless debugging is turned on.", error: true)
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

    /// After pairing, the phone advertises its connect port; adb often connects by itself, otherwise we do it.
    private func connectViaMDNS(ip: String?) async {
        var restarted = false
        for attempt in 0..<10 {
            if Task.isCancelled { return }
            await devices.poll()
            let phones = await discover(.connect).filter { ip == nil || $0.address.hasPrefix(ip! + ":") }
            for phone in phones {
                let out = await run(["connect", phone.address], timeout: 10)
                if out.contains("connected to") {
                    remember(phone.address)
                    if !pairedNames.contains(phone.name) { pairedNames.append(phone.name) }
                    report("Connected over Wi-Fi at \(phone.address).")
                    await devices.poll()
                    return
                }
            }
            if let ip, devices.adbNetworkSerials.contains(where: { $0.hasPrefix(ip + ":") }) {
                report("Connected over Wi-Fi."); return
            }
            if attempt >= 4, !restarted {
                restarted = true
                _ = await restartADBIfIdle()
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
        qrStatus = "Waiting for the phone…"
        finder.start()
        let started = Date()
        qrTask = Task { [weak self] in
            var restarted = false
            while Date().timeIntervalSince(started) < 120 {
                guard let self, !Task.isCancelled else { return }
                let phone = await self.discover(.pairing).first { $0.name == name }
                if Task.isCancelled { return }
                if let phone {
                    await self.finishQRPairing(phone.address, password: password)
                    return
                }
                if Date().timeIntervalSince(started) > 20, self.qrHint == nil, self.connectedIPs.isEmpty {
                    self.qrHint = "Phone not found yet. Check that:\n• you scan from “Pair device with QR code”, not the Camera app;\n• the phone and this Mac are on the same Wi-Fi (not a guest network, no VPN);\n• DroidFinder is on in System Settings › Privacy & Security › Local Network."
                    self.offerRestart = true
                }
                // Neither macOS nor adb sees the phone: a fresh adb server may.
                if Date().timeIntervalSince(started) > 25, !restarted {
                    restarted = true
                    _ = await self.restartADBIfIdle()
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            guard let self, !Task.isCancelled else { return }
            self.qrStatus = "Timed out. Click “New QR Code” to try again."
            self.qrImage = nil
        }
    }

    private func finishQRPairing(_ address: String, password: String) async {
        qrPairing = true
        defer { qrPairing = false }
        qrHint = nil
        offerRestart = false
        qrStatus = "Phone found, pairing…"
        var out = await run(["pair", address, password], timeout: 20)
        if !out.contains("Successfully paired"), !Task.isCancelled, await restartADBIfIdle() {
            out = await run(["pair", address, password], timeout: 20)
        }
        if Task.isCancelled { return }
        qrImage = nil
        guard out.contains("Successfully paired") else {
            qrStatus = "Pairing failed: \(out.isEmpty ? "adb did not answer." : out)"
            offerRestart = true
            return
        }
        qrStatus = "Paired. Connecting…"
        await connectViaMDNS(ip: address.split(separator: ":").first.map(String.init))
        if !Task.isCancelled { qrStatus = messageIsError ? "Paired, not connected." : "Done." }
    }

    func stopQRPairing() {
        qrTask?.cancel()
        qrTask = nil
        qrHint = nil
        offerRestart = false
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

    func isConnected(_ address: String) -> Bool { connectedIPs.contains(Self.ip(address)) }

    func forget(_ address: String) {
        savedAddresses.removeAll { $0 == address }
    }

    /// Quietly reconnects paired and saved Wi-Fi phones that aren't connected, at most every 15 s.
    func autoReconnectIfNeeded() async {
        await connectionsChanged()
        guard autoReconnect, devices.preference != .mtpOnly, !busy else { return }
        let connected = devices.adbNetworkSerials

        // Paired phones: macOS knows their current address even after it changed.
        if !pairedNames.isEmpty {
            finder.start()
            if Date().timeIntervalSince(lastPairedReconnect) > 15 {
                for phone in finder.found(.connect) where pairedNames.contains(phone.name)
                    && !connected.contains(where: { $0 == phone.address || $0.hasPrefix(phone.name + ".") }) {
                    lastPairedReconnect = Date()
                    _ = await run(["connect", phone.address], timeout: 5)
                }
            }
        }

        let missing = savedAddresses.filter { !connected.contains($0) && !connectedIPs.contains(Self.ip($0)) }
        guard !missing.isEmpty, Date().timeIntervalSince(lastAutoReconnect) > 15 else { return }
        lastAutoReconnect = Date()
        for a in missing { _ = await run(["connect", a], timeout: 3) }
    }
}
