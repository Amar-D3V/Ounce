// Ounce's home screen: provisioning profiles, installed by Ounce itself. iOS only runs code signed with a certificate
// that an installed profile lists, and a free account's profiles expire after a week. As SideStore does, Ounce gets a
// fresh profile from Apple (ounce/account) and installs it through the iPhone's own services, reached over a VPN to
// the device's address (LocalDevVPN) with a pairing file made once on a computer. So a new certificate works at once,
// and Ounce with its games is refreshed in place, without installing it again.
import Foundation
import Security
import SwiftUI

enum OunceDevice {
    static let folder: URL = {
        let u = OuncePaths.support.appendingPathComponent("Device")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    static var pairingFile: URL { folder.appendingPathComponent("pairing.plist") }
    static var hasPairing: Bool { FileManager.default.fileExists(atPath: pairingFile.path) }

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
              plist["HostCertificate"] != nil, plist["HostPrivateKey"] != nil else { return L("device.pairing.wrong") }
        try? data.write(to: pairingFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return nil
    }

    static func removePairing() { try? FileManager.default.removeItem(at: pairingFile) }

    private typealias Install = @convention(c) (UnsafePointer<CChar>, UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>,
                                                UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Int32

    /// Installs profiles on this iPhone (none: only connects). Blocks; call it off the main thread.
    static func install(_ profiles: [Data]) -> Result<Int, String> {
        guard let pairing = try? Data(contentsOf: pairingFile) else { return .failure(L("device.pairing.missing")) }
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
        if ["no connection", "refused", "unreachable", "socket", "timed out"].contains(where: r.contains) {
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
        } header: { Text(L("device.title")) } footer: { Text(L("device.footer")) }
        .onDisappear { OunceDevice.host = host }
    }
}
