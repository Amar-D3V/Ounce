// Ounce's home screen: getting the signing certificate by signing in with the Apple ID Ounce was installed with, as
// SideStore does. The sign-in and Apple's developer services run in OunceAccount.framework (ounce/account); this
// file answers its questions (the two-factor code, which old certificates to revoke) through the sign-in sheet.
import Foundation
import Security
import SwiftUI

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
        var id: String { serial ?? UUID().uuidString }
    }

    enum State: Equatable {
        case idle, working, twoFactor(TwoFactor), tooManyCertificates([Certificate]), done, failed(String)
    }

    @Published var state = State.idle
    private var answer: String?
    private let answered = DispatchSemaphore(value: 0)

    static var email: String {
        get { UserDefaults.standard.string(forKey: "OunceAppleID") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "OunceAppleID") }
    }

    // MARK: The framework

    private typealias Ask = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar>?
    private typealias Run = @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>,
                                            UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>,
                                            Ask, Ask, UnsafeMutableRawPointer?,
                                            UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>, UnsafeMutablePointer<Int>,
                                            UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Int32
    private typealias FreeData = @convention(c) (UnsafeMutablePointer<UInt8>?, Int) -> Void
    private typealias FreeString = @convention(c) (UnsafeMutablePointer<CChar>?) -> Void

    private static let library: UnsafeMutableRawPointer? = {
        guard let dir = Bundle.main.privateFrameworksPath else { return nil }
        let h = dlopen(dir + "/OunceAccount.framework/OunceAccount", RTLD_NOW)
        if h == nil { NSLog("[Ounce] OunceAccount.framework does not open: %s", dlerror().map { String(cString: $0) } ?? "?") }
        return h
    }()

    private static func symbol<T>(_ name: String, _ type: T.Type) -> T? {
        guard let library, let s = dlsym(library, name) else { return nil }
        return unsafeBitCast(s, to: type)
    }

    // MARK: Signing in

    /// Signs in and stores the certificate where LiveContainer signs with it.
    func start(email: String, password: String) {
        guard let run = Self.symbol("ounce_account_certificate", Run.self) else { state = .failed(L("signin.error.missing")); return }
        Self.email = email
        state = .working
        let team = LCSharedUtils.teamIdentifier() ?? ""
        let keep = (try? JSONSerialization.data(withJSONObject: Self.ownCertificateSerials())).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        let p12Password = UUID().uuidString
        let storage = OuncePaths.support.appendingPathComponent("Account").path
        let machine = "Ounce (\(UIDevice.current.name))"
        let me = Unmanaged.passRetained(self)
        Thread.detachNewThread { [self] in
            defer { me.release() }
            var out: UnsafeMutablePointer<UInt8>?
            var length = 0
            var error: UnsafeMutablePointer<CChar>?
            let code = run(email, password, team, machine, p12Password, storage, keep, "",
                           { ctx, json in OunceSignIn.ask(ctx, json, twoFactor: true) },
                           { ctx, json in OunceSignIn.ask(ctx, json, twoFactor: false) },
                           me.toOpaque(), &out, &length, &error)
            var result = State.failed(L("signin.error.generic"))
            if code == 0, let out {
                let p12 = Data(bytes: out, count: length)
                Self.symbol("ounce_account_free_data", FreeData.self)?(out, length)
                if let e = OunceCertificates.store(p12, password: p12Password) { result = .failed(e) } else { result = .done }
            } else if let error {
                result = .failed(Self.explain(String(cString: error)))
                Self.symbol("ounce_account_free_string", FreeString.self)?(error)
            }
            DispatchQueue.main.async { self.state = result }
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
    @StateObject private var signIn = OunceSignIn()
    @Environment(\.dismiss) private var dismiss
    @State private var email = OunceSignIn.email
    @State private var password = ""
    @State private var code = ""
    @State private var revoking: Set<String> = []

    var body: some View {
        NavigationStack {
            Form {
                switch signIn.state {
                case .idle, .failed:
                    credentials
                case .working:
                    Section { HStack(spacing: 12) { ProgressView(); Text(L("signin.working")) } }
                case .twoFactor(let q):
                    twoFactor(q)
                case .tooManyCertificates(let certs):
                    tooMany(certs)
                case .done:
                    Section {
                        Label(L("signin.done"), systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                    } footer: {
                        if !OunceCertificates.isKnownToIOS { Text(L("certificate.refresh")) }
                    }
                }
            }
            .navigationTitle(L("signin.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(signIn.state == .done ? L("common.done") : L("common.cancel")) { signIn.cancel(); dismiss() }
                }
            }
            .interactiveDismissDisabled(signIn.state == .working)
            .onChange(of: signIn.state) { _, s in
                if s == .done, OunceCertificates.isKnownToIOS { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { dismiss() } }
                if case .twoFactor = s { code = "" }
            }
        }
    }

    @ViewBuilder private var credentials: some View {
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
        } header: { Text(L("signin.revoke.title")) } footer: { Text(L("signin.revoke.footer")) }
        Section {
            Button(L("signin.revoke.go"), role: .destructive) { signIn.revoke(Array(revoking)); revoking = [] }
                .disabled(revoking.isEmpty)
        }
    }
}
