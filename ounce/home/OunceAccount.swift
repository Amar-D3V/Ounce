// Ounce's home screen: getting the signing certificate by signing in with the Apple ID Ounce was installed with, as
// SideStore does, together with a fresh provisioning profile for Ounce that lists it (installed by OunceDevice.swift).
// The same sign-in refreshes Ounce every week. The sign-in and Apple's developer services run in
// OunceAccount.framework (ounce/account); this file answers its questions (the two-factor code, which old
// certificates to revoke) through the sign-in sheet.
import Foundation
import Security
import SwiftUI

/// The account's log (Library/Application Support/Ounce/Logs/account.log): the sign-in's and the profile install's
/// steps, written by OunceAccount.framework and here, so a refresh that goes wrong can be read afterwards.
enum OunceAccountLog {
    static var path: String {
        let dir = OuncePaths.support.appendingPathComponent("Logs")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("account.log")
        // Keeps the last part only
        if let size = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int, size > 512 * 1024,
           let data = try? Data(contentsOf: file) {
            try? data.suffix(128 * 1024).write(to: file)
        }
        return file.path
    }

    static func write(_ line: String) {
        NSLog("[Ounce] %@", line)
        let entry = "\(Int(Date().timeIntervalSince1970)) \(line)\n"
        if let h = FileHandle(forWritingAtPath: path) {
            h.seekToEndOfFile(); h.write(Data(entry.utf8)); try? h.close()
        } else {
            try? Data(entry.utf8).write(to: URL(fileURLWithPath: path))
        }
    }
}

final class OunceSignIn: ObservableObject {
    struct TrustedNumber: Decodable, Identifiable, Equatable {
        let numberWithDialCode: String
        let lastTwoDigits: String
        let id: UInt32
    }

    struct TwoFactor: Decodable, Equatable {
        let lastError: String?
        let unknown: Bool
        let sms: Bool
        let numbers: [TrustedNumber]
        let selectedNumberId: UInt32?
    }

    struct Certificate: Decodable, Identifiable, Equatable {
        let serial: String?
        let name: String?
        let machine: String?
        /// Ounce is signed with it: revoking it would stop Ounce from starting, so it cannot be picked
        let own: Bool?
        var id: String { serial ?? UUID().uuidString }
        var isOwn: Bool { own ?? false }
    }

    enum State: Equatable {
        case idle, working, twoFactor(TwoFactor), tooManyCertificates([Certificate]), installing, done, failed(String)
    }

    @Published var state = State.idle
    /// After the sign-in: what became of the profile (installed until a date, or why not)
    @Published var note: String?
    /// The profile Apple made, when installing it failed (no VPN): it can be installed again without signing in
    @Published var uninstalledProfile: Data?
    private var answer: String?
    private let answered = DispatchSemaphore(value: 0)

    static var email: String {
        get { UserDefaults.standard.string(forKey: "OunceAppleID") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "OunceAppleID") }
    }

    /// The Apple ID's password, kept on this iPhone only (the keychain) so that the weekly refresh needs no typing.
    static var password: String? {
        get {
            var out: CFTypeRef?
            let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "dev.ounce-nx.account",
                                    kSecAttrAccount as String: email, kSecReturnData as String: true]
            guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
            return String(data: d, encoding: .utf8)
        }
        set {
            let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "dev.ounce-nx.account"]
            SecItemDelete(q as CFDictionary)
            guard let newValue, !email.isEmpty else { return }
            var add = q
            add[kSecAttrAccount as String] = email
            add[kSecValueData as String] = Data(newValue.utf8)
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    // MARK: The framework

    private typealias Ask = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar>?
    private typealias Run = @convention(c) (UnsafePointer<CChar>, Ask, Ask, UnsafeMutableRawPointer?,
                                            UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>,
                                            UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Int32
    private typealias FreeString = @convention(c) (UnsafeMutablePointer<CChar>?) -> Void

    private static let library: UnsafeMutableRawPointer? = {
        guard let dir = Bundle.main.privateFrameworksPath else { return nil }
        let h = dlopen(dir + "/OunceAccount.framework/OunceAccount", RTLD_NOW)
        if h == nil { NSLog("[Ounce] OunceAccount.framework does not open: %s", dlerror().map { String(cString: $0) } ?? "?") }
        return h
    }()

    static func symbol<T>(_ name: String, _ type: T.Type) -> T? {
        guard let library, let s = dlsym(library, name) else { return nil }
        return unsafeBitCast(s, to: type)
    }

    /// Frees a string the framework returned.
    static func free(_ p: UnsafeMutablePointer<CChar>?) {
        if let p { symbol("ounce_account_free_string", FreeString.self)?(p) }
    }

    private struct Answer: Decodable {
        struct Profile: Decodable { let bundle_id: String; let profile: String }
        let p12: String?
        let profiles: [Profile]?
    }

    // MARK: Signing in

    /// Signs in, stores the certificate where LiveContainer signs with it, and installs a fresh profile for Ounce
    /// that lists it (when a pairing file is set up). Run again, it finds the same certificate and only refreshes.
    func start(email: String, password: String) {
        guard let run = Self.symbol("ounce_account_run", Run.self) else { state = .failed(L("signin.error.missing")); return }
        Self.email = email
        state = .working
        note = nil
        let p12Password = UUID().uuidString
        let bundleID = Bundle.main.bundleIdentifier ?? "dev.ounce-nx.app"
        let request: [String: Any] = [
            "email": email, "password": password, "team": LCSharedUtils.teamIdentifier() ?? "",
            "machine": "Ounce (\(UIDevice.current.name))", "storage": OuncePaths.support.appendingPathComponent("Account").path,
            "keep": Self.ownCertificateSerials(), "p12_password": p12Password, "profiles": [bundleID],
            "log": OunceAccountLog.path,
        ]
        let json = (try? JSONSerialization.data(withJSONObject: request)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        let me = Unmanaged.passRetained(self)
        Thread.detachNewThread { [self] in
            defer { me.release() }
            var out: UnsafeMutablePointer<CChar>?
            var error: UnsafeMutablePointer<CChar>?
            let code = run(json,
                           { ctx, json in OunceSignIn.ask(ctx, json, twoFactor: true) },
                           { ctx, json in OunceSignIn.ask(ctx, json, twoFactor: false) },
                           me.toOpaque(), &out, &error)
            let answer = out.flatMap { try? JSONDecoder().decode(Answer.self, from: Data(String(cString: $0).utf8)) }
            let failure = error.map { Self.explain(String(cString: $0)) }
            Self.free(out); Self.free(error)
            guard code == 0, let answer, let p12 = answer.p12.flatMap({ Data(base64Encoded: $0) }) else {
                DispatchQueue.main.async { self.state = .failed(failure ?? L("signin.error.generic")) }
                return
            }
            if let e = OunceCertificates.store(p12, password: p12Password) {
                DispatchQueue.main.async { self.state = .failed(e) }
                return
            }
            Self.password = password
            var note: String?
            var failed: Data?
            if let profile = answer.profiles?.first.flatMap({ Data(base64Encoded: $0.profile) }) {
                if OunceDevice.hasPairing {
                    DispatchQueue.main.async { self.state = .installing }
                    switch Self.install(profile) {
                    case .success(let n): note = n
                    case .failure(let e): note = e; failed = profile
                    }
                } else if !OunceCertificates.isKnownToIOS {
                    note = L("certificate.refresh")
                }
            }
            DispatchQueue.main.async {
                self.note = note
                self.uninstalledProfile = failed
                self.state = .done
                OunceLibrary.shared.objectWillChange.send()
            }
        }
    }

    /// Installs a profile Apple made; returns what to say either way.
    private static func install(_ profile: Data) -> Result<String, String> {
        let result = OunceDevice.install([profile])
        OunceAccountLog.write("profile install: \(result)")
        switch result {
        case .success:
            try? profile.write(to: OunceProfiles.installedFile, options: .atomic)
            let until = OunceProfiles.info(profile)?.expires.formatted(date: .abbreviated, time: .shortened) ?? ""
            return .success(L("refresh.done %@", until))
        case .failure(let e):
            return .failure(e)
        }
    }

    /// Tries the profile again (after turning the VPN on), without signing in again.
    func retryInstall() {
        guard let profile = uninstalledProfile else { return }
        state = .installing
        Thread.detachNewThread { [self] in
            let r: Result<String, String> = OunceDevice.vpnIsOn() ? Self.install(profile) : .failure(L("vpn.off.footer"))
            DispatchQueue.main.async {
                switch r {
                case .success(let n): self.note = n; self.uninstalledProfile = nil
                case .failure(let e): self.note = e
                }
                self.state = .done
                OunceLibrary.shared.objectWillChange.send()
            }
        }
    }

    /// The framework's questions, on its thread: shows them and waits for the person's answer.
    private static func ask(_ ctx: UnsafeMutableRawPointer?, _ json: UnsafePointer<CChar>?, twoFactor: Bool) -> UnsafeMutablePointer<CChar>? {
        guard let ctx, let json else { return nil }
        let me = Unmanaged<OunceSignIn>.fromOpaque(ctx).takeUnretainedValue()
        let data = Data(String(cString: json).utf8)
        let next: State
        if twoFactor, let q = try? JSONDecoder().decode(TwoFactor.self, from: data) {
            next = .twoFactor(q)
        } else if !twoFactor, let certs = try? JSONDecoder().decode([Certificate].self, from: data), !certs.isEmpty {
            next = .tooManyCertificates(certs)
        } else {
            return nil
        }
        DispatchQueue.main.async { me.answer = nil; me.state = next }
        me.answered.wait()
        DispatchQueue.main.async { if me.state == next { me.state = .working } }
        return me.answer.flatMap { strdup($0) }
    }

    private func reply(_ json: String?) {
        answer = json
        state = .working
        answered.signal()
    }

    func submit(code: String) { reply(Self.json(["SubmitCode": code.filter(\.isNumber)])) }
    func sendSMS(_ number: TrustedNumber) { reply(Self.json(["SendSms": number.id])) }
    func sendToDevices() { reply("\"SendToDevices\"") }
    func revoke(_ serials: [String]) { reply(Self.json(serials)) }
    func cancel() {
        if case .twoFactor = state { reply("\"Abort\""); return }
        if case .tooManyCertificates = state { reply(nil); return }
    }

    private static func json(_ value: Any) -> String? {
        (try? JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed)).flatMap { String(data: $0, encoding: .utf8) }
    }

    /// Apple's answers, as the person can act on them.
    private static func explain(_ reason: String) -> String {
        if reason.contains("-20970") || reason.contains("-22406") { return L("signin.error.password") }
        if reason.lowercased().contains("no team") { return L("signin.error.team %@", LCSharedUtils.teamIdentifier() ?? "?") }
        if reason.contains("7460") { return L("signin.error.maxcerts") }
        return reason
    }

    /// The serial number of the certificate Ounce itself is signed with: revoking it would stop Ounce from starting,
    /// so it is never offered. Its provisioning profile lists the team's certificates; the one that signed the app is
    /// the one whose bytes are in the executable's signature. (If none is found there, all of the profile's.)
    static func ownCertificateSerials() -> [String] {
        guard let profile = try? Data(contentsOf: Bundle.main.bundleURL.appendingPathComponent("embedded.mobileprovision")),
              let start = profile.range(of: Data("<?xml".utf8)), let end = profile.range(of: Data("</plist>".utf8)),
              let plist = try? PropertyListSerialization.propertyList(from: profile[start.lowerBound..<end.upperBound], format: nil) as? [String: Any],
              let certs = plist["DeveloperCertificates"] as? [Data] else { return [] }
        let executable = Bundle.main.executableURL.flatMap { try? Data(contentsOf: $0, options: .alwaysMapped) } ?? Data()
        let signing = certs.filter { executable.range(of: $0) != nil }
        return (signing.isEmpty ? certs : signing).compactMap { d in
            guard let c = SecCertificateCreateWithData(nil, d as CFData),
                  let serial = SecCertificateCopySerialNumberData(c, nil) as Data? else { return nil }
            return serial.map { String(format: "%02X", $0) }.joined()
        }
    }
}

// MARK: - The sheet

struct OunceSignInView: View {
    /// Refreshing (Ounce's profile) rather than setting up: starts without asking when the password is kept
    var refresh = false
    @StateObject private var signIn = OunceSignIn()
    @Environment(\.dismiss) private var dismiss
    @State private var email = OunceSignIn.email
    @State private var password = ""
    @State private var code = ""
    @State private var revoking: Set<String> = []
    /// Before a refresh: whether LocalDevVPN is on (nil while checking). Without it the profile cannot be installed.
    @State private var vpn: Bool?

    var body: some View {
        NavigationStack {
            Form {
                if needsVPN && vpn != true {
                    vpnCheck
                } else {
                switch signIn.state {
                case .idle, .failed:
                    credentials
                case .working:
                    Section { HStack(spacing: 12) { ProgressView(); Text(L("signin.working")) } }
                case .installing:
                    Section { HStack(spacing: 12) { ProgressView(); Text(L("signin.installing")) } }
                case .twoFactor(let q):
                    twoFactor(q)
                case .tooManyCertificates(let certs):
                    tooMany(certs)
                case .done:
                    if signIn.uninstalledProfile != nil {
                        Section {
                            Label(L("signin.done.noprofile"), systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            Button(L("signin.retry")) { signIn.retryInstall() }.bold()
                        } footer: {
                            if let n = signIn.note { Text(n) }
                        }
                    } else {
                        Section {
                            Label(L("signin.done"), systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                        } footer: {
                            if let n = signIn.note { Text(n) }
                        }
                    }
                }
                }
            }
            .navigationTitle(refresh ? L("refresh.title") : L("signin.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(signIn.state == .done ? L("common.done") : L("common.cancel")) { signIn.cancel(); dismiss() }
                }
            }
            .interactiveDismissDisabled(signIn.state == .working || signIn.state == .installing)
            .onChange(of: signIn.state) { _, s in
                if case .twoFactor = s { code = "" }
            }
            .onAppear { checkVPN() }
        }
    }

    /// A refresh installs a profile through LocalDevVPN: it only starts with the VPN on.
    private var needsVPN: Bool { refresh && OunceDevice.hasPairing && signIn.state == .idle }

    private func checkVPN() {
        guard needsVPN else { startRefresh(); return }
        vpn = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let on = OunceDevice.vpnIsOn()
            DispatchQueue.main.async {
                vpn = on
                if on { startRefresh() }
            }
        }
    }

    /// The refresh: with the password kept from the last sign-in, it starts at once
    private func startRefresh() {
        if refresh, signIn.state == .idle, !email.isEmpty, let p = OunceSignIn.password {
            signIn.start(email: email, password: p)
        }
    }

    @ViewBuilder private var vpnCheck: some View {
        if vpn == nil {
            Section { HStack(spacing: 12) { ProgressView(); Text(L("vpn.checking")) } }
        } else {
            Section {
                Label(L("vpn.off"), systemImage: "network.slash").foregroundStyle(.orange)
                Button(L("vpn.again")) { checkVPN() }.bold()
            } footer: { Text(L("vpn.off.footer")) }
        }
    }

    @ViewBuilder private var credentials: some View {
        if !refresh {
            Section { OunceAppleIDWhy() }
                .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
        }
        Section {
            TextField(L("signin.email"), text: $email)
                .textContentType(.username).keyboardType(.emailAddress)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            SecureField(L("signin.password"), text: $password)
                .textContentType(.password)
        } header: { Text(L("signin.account")) } footer: { Text(L("signin.footer")) }
        if case .failed(let e) = signIn.state {
            Section { Text(e).foregroundStyle(.red) }
        }
        Section {
            Button(L("signin.go")) {
                let p = password
                password = ""
                signIn.start(email: email.trimmingCharacters(in: .whitespaces), password: p)
            }
            .bold()
            .disabled(email.isEmpty || password.isEmpty)
        } footer: { Text(L("signin.privacy")) }
    }

    @ViewBuilder private func twoFactor(_ q: OunceSignIn.TwoFactor) -> some View {
        Section {
            TextField(L("signin.code"), text: $code)
                .keyboardType(.numberPad).textContentType(.oneTimeCode)
                .font(.title2.monospacedDigit())
            Button(L("signin.code.submit")) { signIn.submit(code: code) }
                .bold().disabled(code.filter(\.isNumber).count < 6)
        } header: { Text(L("signin.code.title")) } footer: {
            Text(q.sms ? L("signin.code.sms") : L("signin.code.device"))
        }
        if let e = q.lastError, !e.isEmpty {
            Section { Text(e).foregroundStyle(.red) }
        }
        Section {
            if !q.sms || q.unknown {
                ForEach(q.numbers) { n in
                    Button(L("signin.code.smsTo %@", n.numberWithDialCode)) { signIn.sendSMS(n) }
                }
            }
            if q.sms || q.unknown {
                Button(L("signin.code.toDevices")) { signIn.sendToDevices() }
            }
        }
    }

    @ViewBuilder private func tooMany(_ certs: [OunceSignIn.Certificate]) -> some View {
        Section {
            ForEach(certs) { c in
                if c.isOwn {
                    VStack(alignment: .leading) {
                        Text(c.machine ?? c.name ?? "?")
                        Text(L("signin.revoke.own")).font(.caption).foregroundStyle(.secondary)
                    }
                    .foregroundStyle(.secondary)
                } else {
                Button {
                    if revoking.contains(c.id) { revoking.remove(c.id) } else { revoking.insert(c.id) }
                } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(c.machine ?? c.name ?? "?").foregroundStyle(.primary)
                            Text(c.serial ?? "").font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: revoking.contains(c.id) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(revoking.contains(c.id) ? OunceTheme.accent : .secondary)
                    }
                }
                }
            }
        } header: { Text(L("signin.revoke.title")) } footer: { Text(L("signin.revoke.footer")) }
        if certs.allSatisfy(\.isOwn) {
            // Nothing Ounce may revoke: the certificate Ounce is signed with can be taken over instead
            Section {
                ForEach(OunceCertificates.stores) { store in
                    Button { signIn.cancel(); OunceCertificates.request(from: store) } label: {
                        Label(L("certificate.setup.store %@", store.name), systemImage: "arrow.down.app.fill")
                    }
                }
            } footer: { Text(L("signin.revoke.allown")) }
        } else {
            Section {
                Button(L("signin.revoke.go"), role: .destructive) { signIn.revoke(Array(revoking)); revoking = [] }
                    .disabled(revoking.isEmpty)
            }
        }
    }
}
