// Ounce's home screen: provisioning profiles, installed by Ounce itself. iOS only runs code signed with a certificate
// that an installed profile lists, and a free account's profiles expire after a week. As SideStore does, Ounce gets a
// fresh profile from Apple (ounce/account) and installs it through the iPhone's own services, reached over a VPN to
// the device's address (LocalDevVPN) with a pairing file. From iOS 27 the iPhone pairs with Ounce itself (Settings ›
// Privacy & Security › Developer Mode, OuncePairingView); before, the pairing file is made once on a computer. So a
// new certificate works at once, and Ounce with its games is refreshed in place, without installing it again.
import AVFoundation
import Foundation
import Security
import SwiftUI
import UserNotifications

enum OunceDevice {
    static let folder: URL = {
        let u = OuncePaths.support.appendingPathComponent("Device")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    static var pairingFile: URL { folder.appendingPathComponent("pairing.plist") }
    /// A pairing file this iOS can use: from iOS 26.4 lockdownd no longer answers over the VPN, so only a
    /// RemotePairing one works there (a computer-made lockdown record is set aside).
    static var hasPairing: Bool {
        guard let data = try? Data(contentsOf: pairingFile),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return false }
        if plist["private_key"] != nil { return true }
        return !ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion: 26, minorVersion: 4, patchVersion: 0))
    }

    /// The device's own address through the VPN (LocalDevVPN's).
    static let defaultHost = "10.7.0.1"
    static var host: String {
        get { UserDefaults.standard.string(forKey: "OunceDeviceHost").flatMap { $0.isEmpty ? nil : $0 } ?? defaultHost }
        set { UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespaces), forKey: "OunceDeviceHost") }
    }

    /// Stores a pairing file picked in Files. Returns an error to show, or nil.
    static func importPairing(_ u: URL) -> String? {
        let scoped = u.startAccessingSecurityScopedResource()
        defer { if scoped { u.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: u),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              (plist["HostCertificate"] != nil && plist["HostPrivateKey"] != nil)       // lockdown (a computer's)
                || (plist["private_key"] != nil && plist["identifier"] != nil)        // RemotePairing (iOS 17+)
        else { return L("device.pairing.wrong") }
        store(data)
        return nil
    }

    static func store(_ data: Data) {
        try? data.write(to: pairingFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// iOS 27 pairs with a "pairable host" on the device itself.
    static var canPairHere: Bool { ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 0)) }

    static func removePairing() { try? FileManager.default.removeItem(at: pairingFile) }

    private typealias Install = @convention(c) (UnsafePointer<CChar>, UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>,
                                                UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Int32

    /// Installs profiles on this iPhone (none: only connects). Blocks; call it off the main thread.
    static func install(_ profiles: [Data]) -> Result<Int, String> {
        guard hasPairing, let pairing = try? Data(contentsOf: pairingFile) else { return .failure(L("device.pairing.missing")) }
        guard let run = OunceSignIn.symbol("ounce_device_install_profiles", Install.self) else { return .failure(L("signin.error.missing")) }
        // remotepairingd's port as found last time (it moves only when the iPhone restarts)
        let port = UserDefaults.standard.integer(forKey: "OunceDevicePort")
        let request: [String: Any] = ["pairing": pairing.base64EncodedString(), "host": host, "ports": port > 0 ? [port] : [],
                                      "profiles": profiles.map { $0.base64EncodedString() }]
        guard let json = try? JSONSerialization.data(withJSONObject: request), let s = String(data: json, encoding: .utf8) else {
            return .failure(L("signin.error.generic"))
        }
        var out: UnsafeMutablePointer<CChar>?
        var error: UnsafeMutablePointer<CChar>?
        let code = run(s, &out, &error)
        defer { OunceSignIn.free(out); OunceSignIn.free(error) }
        if code == 0 {
            if let o = out.flatMap({ try? JSONSerialization.jsonObject(with: Data(String(cString: $0).utf8)) as? [String: Any] }),
               let p = o["port"] as? Int { UserDefaults.standard.set(p, forKey: "OunceDevicePort") }
            return .success(profiles.count)
        }
        let reason = error.map { String(cString: $0) } ?? ""
        NSLog("[Ounce] installing profiles: %@", reason)
        let r = reason.lowercased()
        if r.contains("pair-verify") && !r.contains("timed out") { return .failure(L("device.error.paired")) }
        if ["no connection", "refused", "unreachable", "socket", "timed out", "connect"].contains(where: r.contains) {
            return .failure(L("device.error.connect"))
        }
        return .failure(reason)
    }
}

/// The provisioning profiles Ounce runs with: the one it was installed with, and the last one it installed itself.
enum OunceProfiles {
    struct Info {
        let certificates: [Data]
        let expires: Date
    }

    static func info(_ data: Data) -> Info? {
        guard let start = data.range(of: Data("<?xml".utf8)), let end = data.range(of: Data("</plist>".utf8), options: .backwards),
              let plist = try? PropertyListSerialization.propertyList(from: data[start.lowerBound..<end.upperBound], format: nil) as? [String: Any],
              let certs = plist["DeveloperCertificates"] as? [Data], let expires = plist["ExpirationDate"] as? Date else { return nil }
        return Info(certificates: certs, expires: expires)
    }

    static var embedded: Info? {
        Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision").flatMap { try? Data(contentsOf: $0) }.flatMap(info)
    }

    static var installedFile: URL { OunceDevice.folder.appendingPathComponent("installed.mobileprovision") }
    static var installed: Info? { (try? Data(contentsOf: installedFile)).flatMap(info) }

    /// The profiles iOS still holds for Ounce.
    static var current: [Info] { [embedded, installed].compactMap { $0 }.filter { $0.expires > .now } }

    /// Until when Ounce and its games start.
    static var expires: Date? { current.map(\.expires).max() }

    /// Whether Ounce should be refreshed soon (a free account's profile lasts a week).
    static var expiresSoon: Bool { expires.map { $0.timeIntervalSinceNow < 2 * 86400 } ?? false }
}

// MARK: - Settings

/// The settings' section for installing profiles: the pairing file, the device's address, a connection check and
/// the refresh.
struct OunceDeviceSection: View {
    @Binding var refreshing: Bool
    @State private var hasPairing = OunceDevice.hasPairing
    @State private var importing = false
    @State private var host = OunceDevice.host
    @State private var checking = false
    @State private var result: Result<Int, String>?

    var body: some View {
        Section {
            if let e = OunceProfiles.expires {
                LabeledContent(L("refresh.expires"), value: e.formatted(date: .abbreviated, time: .shortened))
            }
            Button { refreshing = true } label: { Label(L("refresh.go"), systemImage: "arrow.clockwise.circle.fill") }
                .bold()
            Label { Text(hasPairing ? L("device.pairing.ok") : L("device.pairing.missing")) } icon: {
                Image(systemName: hasPairing ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .foregroundStyle(hasPairing ? .green : .orange)
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.item]) { r in
                guard case .success(let u) = r else { return }
                if let e = OunceDevice.importPairing(u) { result = .failure(e) } else { result = nil }
                hasPairing = OunceDevice.hasPairing
            }
            if OunceDevice.canPairHere {
                OuncePairingRows { hasPairing = OunceDevice.hasPairing; result = nil }
            }
            Button(hasPairing ? L("device.pairing.replace") : L("device.pairing.import")) { importing = true }
            if hasPairing {
                HStack {
                    Text(L("device.host"))
                    TextField(OunceDevice.defaultHost, text: $host)
                        .multilineTextAlignment(.trailing).keyboardType(.numbersAndPunctuation)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .onSubmit { OunceDevice.host = host }
                }
                Button {
                    OunceDevice.host = host
                    checking = true; result = nil
                    DispatchQueue.global(qos: .userInitiated).async {
                        let r = OunceDevice.install([])
                        DispatchQueue.main.async { result = r; checking = false }
                    }
                } label: {
                    HStack {
                        Text(L("device.check"))
                        Spacer()
                        if checking { ProgressView() }
                    }
                }
                .disabled(checking)
                Button(L("device.pairing.remove"), role: .destructive) {
                    OunceDevice.removePairing(); hasPairing = false; result = nil
                }
            }
            switch result {
            case .success: Label(L("device.check.ok"), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            case .failure(let e): Text(e).foregroundStyle(.red)
            case nil: EmptyView()
            }
        } header: { Text(L("device.title")) } footer: { Text(OunceDevice.canPairHere ? L("device.footer.here") : L("device.footer")) }
        .onDisappear { OunceDevice.host = host }
    }
}

// MARK: - Pairing on the iPhone itself

/// Runs Ounce as a pairable host (ounce/account): it listens, advertises itself over Bonjour, and the person pairs
/// under Settings › Privacy & Security › Developer Mode, typing the PIN Ounce posts as a notification. One pairing
/// for the whole app, shown in the settings; it keeps running while the person is in Settings.
final class OuncePairing: NSObject, ObservableObject, NetServiceDelegate {
    static let shared = OuncePairing()

    enum State: Equatable { case idle, waiting, pin(String), done, failed(String) }
    @Published private(set) var state = State.idle
    var isActive: Bool { if case .waiting = state { return true }; if case .pin = state { return true }; return false }

    private var service: NetService?
    private let keepAlive = OunceKeepAlive()
    private var run = 0

    private typealias Ready = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?) -> Void
    private typealias Host = @convention(c) (UnsafePointer<CChar>, Bool, Ready, Ready, UnsafeMutableRawPointer?,
                                             UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>,
                                             UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Int32
    private typealias Cancel = @convention(c) () -> Void

    func start() {
        guard !isActive else { return }
        guard let host = OunceSignIn.symbol("ounce_pair_host", Host.self) else { state = .failed(L("signin.error.missing")); return }
        run += 1
        state = .waiting
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        keepAlive.start()
        let me = Unmanaged.passRetained(self)
        Thread.detachNewThread {
            defer { me.release() }
            var out: UnsafeMutablePointer<CChar>?
            var error: UnsafeMutablePointer<CChar>?
            let code = host("Ounce", false,
                            { ctx, json in
                                guard let ctx, let json else { return }
                                let me = Unmanaged<OuncePairing>.fromOpaque(ctx).takeUnretainedValue()
                                let data = Data(String(cString: json).utf8)
                                DispatchQueue.main.async { me.advertise(data) }
                            },
                            { ctx, pin in
                                guard let ctx, let pin else { return }
                                let me = Unmanaged<OuncePairing>.fromOpaque(ctx).takeUnretainedValue()
                                let p = String(cString: pin)
                                DispatchQueue.main.async {
                                    me.state = .pin(p)
                                    OuncePairing.notify(L("pairing.notification %@", p))
                                }
                            },
                            me.toOpaque(), &out, &error)
            let answer = out.flatMap { try? JSONSerialization.jsonObject(with: Data(String(cString: $0).utf8)) as? [String: Any] }
            let reason = error.map { String(cString: $0) }
            OunceSignIn.free(out); OunceSignIn.free(error)
            let me = me.takeUnretainedValue()
            DispatchQueue.main.async { me.finish(answer?["pairing"] as? String, reason) }
        }
    }

    private func finish(_ file: String?, _ reason: String?) {
        service?.stop(); service = nil
        keepAlive.stop()
        if let file, let data = Data(base64Encoded: file) {
            OunceDevice.store(data)
            state = .done
            Self.notify(L("pairing.done"))
        } else if reason == "canceled" {
            state = .idle
        } else {
            NSLog("[Ounce] pairing: %@", reason ?? "?")
            state = .failed(L("pairing.failed"))
            Self.notify(L("pairing.failed"))
        }
    }

    /// Advertises the listening host as `_remotepairing-pairable-host._tcp` with the TXT record iOS checks.
    private func advertise(_ json: Data) {
        guard isActive, let o = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let port = o["port"] as? Int, let identifier = o["identifier"] as? String,
              let txt = o["txt"] as? [String: String] else { return }
        let s = NetService(domain: "local.", type: "_remotepairing-pairable-host._tcp.", name: identifier, port: Int32(port))
        s.setTXTRecord(NetService.data(fromTXTRecord: txt.mapValues { Data($0.utf8) }))
        s.delegate = self
        s.publish()
        service = s
        NSLog("[Ounce] pairing: listening on port %d", port)
    }

    func netService(_ sender: NetService, didNotPublish errorDict: [String: NSNumber]) {
        NSLog("[Ounce] pairing advert: %@", errorDict)
        cancel()
        state = .failed(L("pairing.network"))
    }

    func cancel() {
        guard isActive else { return }
        service?.stop(); service = nil
        OunceSignIn.symbol("ounce_pair_cancel", Cancel.self)?()
    }

    private static func notify(_ body: String) {
        let c = UNMutableNotificationContent()
        c.title = L("pairing.title")
        c.body = body
        c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "dev.ounce-nx.pairing", content: c, trigger: nil))
    }
}

/// Keeps Ounce running in the background while the person pairs in Settings: silent audio, mixed with what plays.
final class OunceKeepAlive {
    private var player: AVAudioPlayer?

    func start() {
        guard player == nil else { return }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? session.setActive(true)
        guard let p = try? AVAudioPlayer(data: Self.silence) else { return }
        p.numberOfLoops = -1
        p.play()
        player = p
    }

    func stop() {
        player?.stop()
        player = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// One second of silence, as a WAVE file.
    private static let silence: Data = {
        let rate: UInt32 = 8000
        let samples = Data(count: Int(rate) * 2)
        var d = Data()
        func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); put(UInt32(36 + samples.count)); d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); put(UInt32(16)); put(UInt16(1)); put(UInt16(1))
        put(rate); put(rate * 2); put(UInt16(2)); put(UInt16(16))
        d.append(contentsOf: Array("data".utf8)); put(UInt32(samples.count)); d.append(samples)
        return d
    }()
}

/// The pairing, inline in the settings' Refresh section.
struct OuncePairingRows: View {
    var onPaired: () -> Void
    @ObservedObject private var pairing = OuncePairing.shared

    var body: some View {
        Group { rows }
            .onChange(of: pairing.state) { _, s in if s == .done { onPaired() } }
    }

    @ViewBuilder private var rows: some View {
        switch pairing.state {
        case .idle, .done, .failed:
            Button { pairing.start() } label: { Label(L("pairing.start"), systemImage: "iphone.radiowaves.left.and.right") }
            if case .failed(let e) = pairing.state { Text(e).font(.footnote).foregroundStyle(.red) }
        case .waiting:
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) { ProgressView(); Text(L("pairing.task")).bold() }
                Text(L("pairing.steps")).font(.callout)
                Text(L("pairing.footer")).font(.footnote).foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
            Button(L("pairing.settings")) {
                // Settings' privacy page where it opens, else Ounce's own page in Settings
                UIApplication.shared.open(URL(string: "App-prefs:Privacy")!) { ok in
                    if !ok, let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
                }
            }
            Button(L("common.cancel"), role: .destructive) { pairing.cancel() }
        case .pin(let pin):
            VStack(alignment: .leading, spacing: 6) {
                Text(L("pairing.pin"))
                Text(pin).font(.system(size: 40, weight: .bold, design: .monospaced)).textSelection(.enabled)
            }
            Button(L("common.cancel"), role: .destructive) { pairing.cancel() }
        }
    }
}
