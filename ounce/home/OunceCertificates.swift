// Ounce's home screen: the certificate LiveContainer signs games with. Every sideloaded app was signed with one made
// for the person's Apple ID; where its private key is on the iPhone (SideStore, AltStore), Ounce takes it over from
// there. Otherwise the person imports it as a .p12 file (OunceAddGameView.swift).
import SwiftUI

enum OunceCertificates {
    struct Store: Identifiable {
        let name: String
        let scheme: String
        var id: String { scheme }
    }

    /// The installed stores that can hand over the certificate they sign with.
    static var stores: [Store] {
        [Store(name: "SideStore", scheme: "sidestore"), Store(name: "AltStore", scheme: "altstore-classic")]
            .filter { URL(string: "\($0.scheme)://").map(UIApplication.shared.canOpenURL) ?? false }
    }

    /// Asks a store for its certificate: it answers by opening ounce-nx://certificate?cert=…&password=….
    static func request(from store: Store) {
        let callback = "ounce-nx://certificate?cert=$(BASE64_CERT)&password=$(PASSWORD)"
        var c = URLComponents()
        c.scheme = store.scheme
        c.host = "certificate"
        c.queryItems = [URLQueryItem(name: "callback_template", value: callback)]
        if let url = c.url { UIApplication.shared.open(url) }
    }

    /// The store's answer. Returns an error to show, or nil once the certificate is stored.
    static func handle(_ url: URL) -> String? {
        guard url.scheme?.lowercased() == "ounce-nx", url.host == "certificate",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        let q = items.reduce(into: [String: String]()) { $0[$1.name.lowercased()] = $1.value }
        guard let cert = q["cert"]?.removingPercentEncoding, let data = Data(base64Encoded: cert) else {
            return L("settings.certificate.unreadable")
        }
        return store(data, password: q["password"] ?? "")
    }

    /// A certificate SideStore built into this app keeps in the keychain (LiveContainer's own builds with SideStore).
    static func takeFromKeychain() -> Bool {
        func item(_ account: String) -> Data? {
            var out: CFTypeRef?
            let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: account,
                                    kSecAttrService as String: "com.kdt.livecontainer", kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne, kSecAttrSynchronizable as String: kSecAttrSynchronizableAny]
            return SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess ? out as? Data : nil
        }
        guard let data = item("signingCertificate") else { return false }
        let password = item("signingCertificatePassword").flatMap { String(data: $0, encoding: .utf8) } ?? ""
        return store(data, password: password) == nil
    }

    /// Checks a certificate (its password, and that it is the team this app is signed by) and stores it where
    /// LiveContainer reads it. Returns an error to show, or nil.
    @discardableResult
    static func store(_ data: Data, password: String) -> String? {
        guard let team = LCUtils.getCertTeamId(withKeyData: data, password: password) else { return L("settings.certificate.wrong") }
        guard team == LCSharedUtils.teamIdentifier() else {
            return L("settings.certificate.team %@ %@", team, LCSharedUtils.teamIdentifier() ?? "?")
        }
        LCUtils.appGroupUserDefault.set(data, forKey: "LCCertificateData")
        LCUtils.appGroupUserDefault.set(password, forKey: "LCCertificatePassword")
        LCUtils.appGroupUserDefault.set(NSDate.now, forKey: "LCCertificateUpdateDate")
        UserDefaults.standard.set(LCSharedUtils.appGroupID(), forKey: "LCAppGroupID")
        DispatchQueue.main.async { OunceLibrary.shared.objectWillChange.send() }
        return nil
    }

    /// Whether iOS accepts code signed with the stored certificate: it has to be one of the certificates in the
    /// profile Ounce was installed with. A certificate made after that (signing in here) needs Ounce refreshed once.
    static var isKnownToIOS: Bool {
        guard let data = LCUtils.certificateData(), let password = LCSharedUtils.certificatePassword() else { return false }
        var items: CFArray?
        guard SecPKCS12Import(data as CFData, [kSecImportExportPassphrase as String: password] as CFDictionary, &items) == errSecSuccess,
              let first = (items as? [[String: Any]])?.first, let any = first[kSecImportItemIdentity as String] else { return true }
        var cert: SecCertificate?
        guard SecIdentityCopyCertificate(any as! SecIdentity, &cert) == errSecSuccess, let cert else { return true }
        let der = SecCertificateCopyData(cert) as Data
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let cms = try? Data(contentsOf: url),
              let start = cms.range(of: Data("<?xml".utf8)), let end = cms.range(of: Data("</plist>".utf8)),
              let plist = try? PropertyListSerialization.propertyList(from: cms[start.lowerBound..<end.upperBound], format: nil) as? [String: Any],
              let certs = plist["DeveloperCertificates"] as? [Data] else { return true }
        return certs.contains(der)
    }
}

/// The ways to get the certificate, as the home screen offers them when there is none yet.
struct OunceCertificateSetupView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: OunceLibrary
    @State private var importing = false
    @State private var signingIn = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(L("certificate.setup.text"))
                        .font(.callout).foregroundStyle(.secondary)
                }
                Section {
                    Button { signingIn = true } label: {
                        Label(L("certificate.setup.signin"), systemImage: "person.badge.key.fill")
                    }
                    .bold()
                } footer: { Text(L("certificate.setup.signin.footer")) }
                let stores = OunceCertificates.stores
                if !stores.isEmpty {
                    Section {
                        ForEach(stores) { s in
                            Button { OunceCertificates.request(from: s) } label: {
                                Label(L("certificate.setup.store %@", s.name), systemImage: "arrow.down.app.fill")
                            }
                        }
                    } footer: { Text(L("certificate.setup.store.footer")) }
                }
                Section {
                    Button { importing = true } label: { Label(L("settings.certificate.import"), systemImage: "doc.badge.plus") }
                        .ounceCertificateImporter(isPresented: $importing) { if library.hasCertificate { dismiss() } }
                } footer: { Text(L("settings.certificate.footer")) }
            }
            .sheet(isPresented: $signingIn) { OunceSignInView() }
            .navigationTitle(L("certificate.setup.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L("common.cancel")) { dismiss() } } }
            .onChange(of: library.hasCertificate) { _, has in if has, OunceCertificates.isKnownToIOS { dismiss() } }
        }
    }
}
