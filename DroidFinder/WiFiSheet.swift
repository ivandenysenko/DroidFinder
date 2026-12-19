import SwiftUI

/// “Connect via Wi-Fi…” sheet.
struct WiFiSheet: View {
    @EnvironmentObject var model: BrowserModel
    @EnvironmentObject var wifi: WiFiManager
    @Environment(\.dismiss) private var dismiss

    enum Tab: String { case usb, qr, code, address }
    @State private var tab: Tab = .usb
    @State private var pairAddress = ""
    @State private var pairCode = ""
    @State private var connectAddress = ""
    @State private var address = ""
    @State private var restarting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "wifi").font(.title2).foregroundStyle(.blue)
                Text("Connect via Wi-Fi").font(.title2.weight(.semibold))
                Spacer()
                if let k = model.connectionKind { ProtocolBadge(kind: k) }
            }
            Text("Wi-Fi uses ADB (USB debugging / Wireless debugging). The phone and this Mac must be on the same network. Wi-Fi is usually slower than a cable.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if model.adbPath == nil {
                Label("Install Android platform-tools first: brew install android-platform-tools", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }

            Picker("", selection: $tab) {
                Text("From USB").tag(Tab.usb)
                Text("QR Code").tag(Tab.qr)
                Text("Pairing Code").tag(Tab.code)
                Text("Address").tag(Tab.address)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Group {
                switch tab {
                case .usb: usbTab
                case .qr: qrTab
                case .code: codeTab
                case .address: addressTab
                }
            }
            .frame(maxWidth: .infinity, minHeight: 230, alignment: .topLeading)

            if let m = wifi.message {
                Label(m, systemImage: wifi.messageIsError ? "exclamationmark.triangle" : "info.circle")
                    .foregroundStyle(wifi.messageIsError ? .orange : .secondary)
                    .font(.callout)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if wifi.offerRestart, model.adbPath != nil {
                HStack(spacing: 10) {
                    Button("Restart adb") {
                        Task {
                            restarting = true
                            await wifi.restartADB()
                            restarting = false
                            wifi.message = nil
                            wifi.offerRestart = false
                            if tab == .qr { wifi.startQRPairing() }
                        }
                    }
                    .disabled(restarting || wifi.busy)
                    Text("Often helps after changing networks. Other apps using adb, such as Android Studio, will reconnect.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Divider()
            savedList
            HStack {
                if model.connectionKind == .adbWiFi {
                    Button("Disconnect Wi-Fi") { Task { await wifi.disconnect(model.backend) } }
                }
                Spacer()
                if wifi.busy { ProgressView().controlSize(.small) }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear {
            wifi.message = nil
            wifi.offerRestart = false
            if !wifi.canSwitch(model.backend) { tab = model.connectionKind == nil ? .qr : .address }
        }
        .onChange(of: tab) { _, t in
            if t == .qr { wifi.startQRPairing() } else { wifi.stopQRPairing() }
        }
        .onDisappear { wifi.stopQRPairing() }
    }

    private var usbTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Fastest way: the phone is plugged in with USB debugging on. DroidFinder switches it to Wi-Fi mode, after which you can unplug the cable.")
                .fixedSize(horizontal: false, vertical: true)
            Text("Works on any Android version. The Wi-Fi mode stays on until the phone restarts.")
                .font(.caption).foregroundStyle(.secondary)
            Button {
                Task { await wifi.switchToWiFi(model.backend) }
            } label: {
                Label("Switch \(model.deviceName ?? "Phone") to Wi-Fi", systemImage: "wifi")
            }
            .disabled(!wifi.canSwitch(model.backend) || wifi.busy)
            if !wifi.canSwitch(model.backend) {
                Text(model.connectionKind == .adbWiFi ? "Already connected over Wi-Fi."
                     : "Connect the phone by USB with USB debugging turned on (not MTP).")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var qrTab: some View {
        HStack(alignment: .top, spacing: 16) {
            Group {
                if let img = wifi.qrImage {
                    Image(nsImage: img).interpolation(.none).resizable()
                        .background(Color.white)
                } else {
                    RoundedRectangle(cornerRadius: 6).fill(.quaternary)
                        .overlay(Button("New QR Code") { wifi.startQRPairing() })
                }
            }
            .frame(width: 180, height: 180)
            VStack(alignment: .leading, spacing: 8) {
                Text("Android 11 or later, no cable needed:").font(.callout.weight(.semibold))
                Text("1. On the phone open Settings › System › Developer options › Wireless debugging and turn it on.\n2. Tap “Pair device with QR code”.\n3. Scan this code with the scanner that opens there. The Camera app won’t work: it reports a wrong Wi-Fi password.")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                Text(wifi.qrStatus).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let hint = wifi.qrHint {
                    Text(hint).font(.caption).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var codeTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("On the phone: Wireless debugging › “Pair device with pairing code”. Enter the IP address & port and the 6-digit code it shows.")
                .fixedSize(horizontal: false, vertical: true)
            Form {
                TextField("Pairing address", text: $pairAddress, prompt: Text("192.168.1.20:37099"))
                TextField("Pairing code", text: $pairCode, prompt: Text("123456"))
                TextField("Connect address (optional)", text: $connectAddress, prompt: Text("IP address & port under “Wireless debugging”"))
            }
            Button("Pair and Connect") {
                Task { await wifi.pair(address: pairAddress, code: pairCode, connectAddress: connectAddress) }
            }
            .disabled(pairAddress.isEmpty || pairCode.isEmpty || wifi.busy)
        }
    }

    private var addressTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Connect to a phone that is already paired or in Wi-Fi mode. Use the “IP address & port” shown under Wireless debugging, or IP:5555 after switching from USB.")
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                TextField("Address", text: $address, prompt: Text("192.168.1.20:5555"))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { Task { await wifi.connect(address) } }
                Button("Connect") { Task { await wifi.connect(address) } }
                    .disabled(address.isEmpty || wifi.busy)
            }
        }
    }

    @ViewBuilder private var savedList: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Reconnect to saved phones automatically", isOn: $wifi.autoReconnect)
            if !wifi.savedAddresses.isEmpty {
                ForEach(wifi.savedAddresses, id: \.self) { a in
                    HStack {
                        Image(systemName: "wifi").foregroundStyle(.secondary)
                        Text(a).monospacedDigit()
                        Spacer()
                        if wifi.isConnected(a) {
                            Label("Connected", systemImage: "checkmark.circle.fill")
                                .font(.caption).foregroundStyle(.green)
                        } else {
                            Button("Connect") { Task { await wifi.connect(a) } }.controlSize(.small)
                                .disabled(wifi.busy)
                        }
                        Button { wifi.forget(a) } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.borderless).foregroundStyle(.secondary).help("Forget")
                    }
                }
            }
        }
    }
}
