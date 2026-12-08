// Ounce's home screen: provisioning profiles, installed by Ounce itself. iOS only runs code signed with a certificate
// that an installed profile lists, and a free account's profiles expire after a week. As SideStore does, Ounce gets a
// fresh profile from Apple (ounce/account) and installs it through the iPhone's own services, reached over a VPN to
// the device's address (LocalDevVPN) with a pairing file. From iOS 27 the iPhone pairs with Ounce itself (Settings ›
// Privacy & Security › Developer Mode, OuncePairingView); before, the pairing file is made once on a computer. So a
// new certificate works at once, and Ounce with its games is refreshed in place, without installing it again.
import BackgroundTasks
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
        let request: [String: Any] = ["pairing": pairing.base64EncodedString(), "host": host,
                                      "profiles": profiles.map { $0.base64EncodedString() }]
        guard let json = try? JSONSerialization.data(withJSONObject: request), let s = String(data: json, encoding: .utf8) else {
            return .failure(L("signin.error.generic"))
        }
        var out: UnsafeMutablePointer<CChar>?
        var error: UnsafeMutablePointer<CChar>?
        let code = run(s, &out, &error)
        defer { OunceSignIn.free(out); OunceSignIn.free(error) }
        if code == 0 { return .success(profiles.count) }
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
    @State private var pairingHere = false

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
                Button { pairingHere = true } label: { Label(L("pairing.start"), systemImage: "iphone.radiowaves.left.and.right") }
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
        .sheet(isPresented: $pairingHere) { OuncePairingView { hasPairing = OunceDevice.hasPairing; result = nil } }
    }
}

// MARK: - Pairing on the iPhone itself

/// Runs Ounce as a pairable host (ounce/account): it listens, advertises itself over Bonjour, and shows the PIN the
/// person types under Settings › Privacy & Security › Developer Mode.
final class OuncePairing: NSObject, ObservableObject, NetServiceDelegate {
    enum State: Equatable { case starting, waiting, pin(String), done, failed(String) }
    @Published var state = State.starting
    private var service: NetService?

    private typealias Ready = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?) -> Void
    private typealias Host = @convention(c) (UnsafePointer<CChar>, Bool, Ready, Ready, UnsafeMutableRawPointer?,
                                             UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>,
                                             UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Int32
    private typealias Cancel = @convention(c) () -> Void

    /// First without a PIN (the person only confirms in Settings); after a failure, with one.
    private var pinless = true

    func start() {
        guard let run = OunceSignIn.symbol("ounce_pair_host", Host.self) else { state = .failed(L("signin.error.missing")); return }
        state = .starting
        keepRunning()
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        let me = Unmanaged.passRetained(self)
        let pinless = self.pinless
        Thread.detachNewThread {
            defer { me.release() }
            var out: UnsafeMutablePointer<CChar>?
            var error: UnsafeMutablePointer<CChar>?
            let code = run("Ounce", pinless,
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
                               DispatchQueue.main.async { me.state = .pin(p); me.notify(pin: p) }
                           },
                           me.toOpaque(), &out, &error)
            let answer = out.flatMap { try? JSONSerialization.jsonObject(with: Data(String(cString: $0).utf8)) as? [String: Any] }
            let reason = error.map { String(cString: $0) }
            OunceSignIn.free(out); OunceSignIn.free(error)
            let me = me.takeUnretainedValue()
            DispatchQueue.main.async {
                me.service?.stop(); me.service = nil
                me.stopRunning(success: code == 0)
                if code == 0, let b = answer?["pairing"] as? String, let file = Data(base64Encoded: b) {
                    OunceDevice.store(file)
                    me.state = .done
                    me.notify(pin: nil)
                } else if reason != "canceled" {
                    NSLog("[Ounce] pairing: %@", reason ?? "?")
                    me.pinless = false
                    me.state = .failed(L("pairing.failed"))
                }
            }
        }
    }

    /// Advertises the listening host as `_remotepairing-pairable-host._tcp` with the TXT record iOS checks.
    private func advertise(_ json: Data) {
        guard let o = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let port = o["port"] as? Int, let identifier = o["identifier"] as? String,
              let txt = o["txt"] as? [String: String] else { return }
        let s = NetService(domain: "local.", type: "_remotepairing-pairable-host._tcp.", name: identifier, port: Int32(port))
        s.setTXTRecord(NetService.data(fromTXTRecord: txt.mapValues { Data($0.utf8) }))
        s.delegate = self
        s.publish()
        service = s
        state = .waiting
    }

    func netService(_ sender: NetService, didNotPublish errorDict: [String: NSNumber]) {
        NSLog("[Ounce] pairing advert: %@", errorDict)
        state = .failed(L("pairing.network"))
    }

    func cancel() {
        service?.stop(); service = nil
        OunceSignIn.symbol("ounce_pair_cancel", Cancel.self)?()
        stopRunning(success: false)
    }

    /// The person is in Settings meanwhile: the pairing runs on as a continued task the system shows (and, where
    /// that is not offered, as long as a background task lasts).
    private static let taskID = (Bundle.main.bundleIdentifier ?? "dev.ounce-nx.app") + ".pairing"
    private static var registered = false
    private static var task: AnyObject?   // BGContinuedProcessingTask (iOS 26)
    private var background = UIBackgroundTaskIdentifier.invalid

    private func keepRunning() {
        background = UIApplication.shared.beginBackgroundTask(withName: "Ounce pairing") { [weak self] in self?.stopRunning(success: false) }
        guard #available(iOS 26, *) else { return }
        if !Self.registered {
            Self.registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.taskID, using: .main) { t in
                guard let t = t as? BGContinuedProcessingTask else { t.setTaskCompleted(success: false); return }
                t.progress.totalUnitCount = 1
                t.expirationHandler = { OuncePairing.task = nil }
                OuncePairing.task = t
            }
        }
        let request = BGContinuedProcessingTaskRequest(identifier: Self.taskID, title: L("pairing.title"), subtitle: L("pairing.task"))
        request.strategy = .fail
        do { try BGTaskScheduler.shared.submit(request) } catch { NSLog("[Ounce] pairing task: %@", "\(error)") }
    }

    private func stopRunning(success: Bool) {
        if #available(iOS 26, *), let t = Self.task as? BGContinuedProcessingTask {
            t.progress.completedUnitCount = 1; t.setTaskCompleted(success: success); Self.task = nil
        }
        if background != .invalid { UIApplication.shared.endBackgroundTask(background); background = .invalid }
    }

    /// The PIN, over Settings (where the person types it); nil: pairing done.
    private func notify(pin: String?) {
        let c = UNMutableNotificationContent()
        c.title = L("pairing.title")
        c.body = pin.map { L("pairing.notification %@", $0) } ?? L("pairing.done")
        c.sound = pin == nil ? nil : .default
        let r = UNNotificationRequest(identifier: "dev.ounce-nx.pairing", content: c, trigger: nil)
        UNUserNotificationCenter.current().add(r)
    }
}

struct OuncePairingView: View {
    var onDone: () -> Void = {}
    @StateObject private var pairing = OuncePairing()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Spacer()
                switch pairing.state {
                case .starting:
                    ProgressView()
                case .waiting:
                    Image(systemName: "iphone.radiowaves.left.and.right").font(.system(size: 56)).foregroundStyle(OunceTheme.accent)
                    Text(L("pairing.steps")).multilineTextAlignment(.center)
                    Button(L("pairing.settings")) {
                        if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
                    }
                    .buttonStyle(.borderedProminent)
                case .pin(let pin):
                    Text(L("pairing.pin")).multilineTextAlignment(.center)
                    Text(pin).font(.system(size: 52, weight: .bold, design: .monospaced)).textSelection(.enabled)
                    ProgressView()
                case .done:
                    Image(systemName: "checkmark.seal.fill").font(.system(size: 56)).foregroundStyle(.green)
                    Text(L("pairing.done")).multilineTextAlignment(.center)
                case .failed(let e):
                    Image(systemName: "xmark.octagon.fill").font(.system(size: 56)).foregroundStyle(.red)
                    Text(e).multilineTextAlignment(.center)
                    Button(L("pairing.again")) { pairing.start() }.buttonStyle(.borderedProminent)
                }
                Spacer()
                Text(L("pairing.footer")).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .padding(24)
            .navigationTitle(L("pairing.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(pairing.state == .done ? L("common.done") : L("common.cancel")) {
                        if pairing.state != .done { pairing.cancel() } else { onDone() }
                        dismiss()
                    }
                }
            }
            .onAppear { if pairing.state == .starting { pairing.start() } }
            .onDisappear { if pairing.state != .done { pairing.cancel() } else { onDone() } }
        }
    }
}
