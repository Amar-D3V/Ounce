// Ounce's home screen: adding a game. The person picks the game's files in Files (its NSP or XCI, with its updates
// and DLC; prod.keys among them, or once on its own), and Ounce builds its app and installs it.
import SwiftUI
import UniformTypeIdentifiers

struct OunceAddGameView: View {
    let close: () -> Void
    @EnvironmentObject private var library: OunceLibrary
    @State private var files: [URL] = []
    @State private var picking: Picker?
    @State private var showFPS = OunceSettings.showFPS
    @State private var hasKeys = OunceLibrary.shared.hasKeys
    @State private var hasCertificate = OunceLibrary.shared.hasCertificate
    @State private var importingCertificate = false

    enum Picker: Identifiable { case game, keys; var id: Self { self } }

    private var gameFiles: [URL] { files.filter { !$0.pathExtension.lowercased().hasSuffix("keys") } }
    private var keysPicked: Bool { files.contains { $0.lastPathComponent.lowercased() == "prod.keys" } }
    private var canBuild: Bool { !gameFiles.isEmpty && (hasKeys || keysPicked) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(gameFiles, id: \.self) { u in
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(u.lastPathComponent).lineLimit(1).truncationMode(.middle)
                                Text(kind(of: u)).font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: { Image(systemName: "shippingbox.fill").foregroundStyle(OunceTheme.accent) }
                    }
                    .onDelete { rows in
                        let gone = Set(rows.map { gameFiles[$0] })
                        files.removeAll { gone.contains($0) }
                    }
                    Button { picking = .game } label: {
                        Label(gameFiles.isEmpty ? L("add.pick") : L("add.pickMore"), systemImage: "folder")
                    }
                } header: { Text(L("add.files")) } footer: { Text(L("add.files.footer")) }

                Section {
                    statusRow(ok: hasKeys || keysPicked, okText: keysPicked ? L("add.keys.picked") : L("add.keys.stored"), missingText: L("add.keys.missing"))
                    if !(hasKeys || keysPicked) {
                        Button { picking = .keys } label: { Label(L("add.keys.pick"), systemImage: "key.fill") }
                    }
                } header: { Text(L("add.keys")) } footer: { Text(L("add.keys.footer")) }

                Section {
                    // (its own file picker: a view takes one)
                    statusRow(ok: hasCertificate, okText: L("add.certificate.ok"), missingText: L("add.certificate.missing"))
                        .ounceCertificateImporter(isPresented: $importingCertificate) { hasCertificate = library.hasCertificate }
                    if !hasCertificate {
                        Button { importingCertificate = true } label: { Label(L("settings.certificate.import"), systemImage: "signature") }
                    }
                } header: { Text(L("add.certificate")) } footer: { Text(L("add.certificate.footer")) }

                Section {
                    Toggle(L("add.fps"), isOn: $showFPS)
                }
            }
            .navigationTitle(L("add.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("common.cancel"), action: close) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("add.build")) {
                        OunceSettings.showFPS = showFPS
                        library.build(files: files, showFPS: showFPS)
                        close()
                    }
                    .bold()
                    .disabled(!canBuild)
                }
            }
            .fileImporter(isPresented: Binding(get: { picking != nil }, set: { if !$0 { picking = nil } }),
                          allowedContentTypes: [.item], allowsMultipleSelection: picking == .game) { result in
                guard case .success(let urls) = result else { return }
                for u in urls where !files.contains(u) { files.append(u) }
            }
        }
    }

    private func statusRow(ok: Bool, okText: String, missingText: String) -> some View {
        Label {
            Text(ok ? okText : missingText)
        } icon: {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(ok ? .green : .orange)
        }
    }

    private func kind(of u: URL) -> String {
        let size = (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
        let ext = u.pathExtension.uppercased()
        return [ext.isEmpty ? nil : ext, size].compactMap { $0 }.joined(separator: " · ")
    }
}

// MARK: - The signing certificate

extension View {
    /// Imports the certificate LiveContainer signs games with: a .p12 file (the person's Apple Development
    /// certificate, exported with a password of their own) and its password, typed by the person.
    func ounceCertificateImporter(isPresented: Binding<Bool>, done: @escaping () -> Void) -> some View {
        modifier(OunceCertificateImporter(isPresented: isPresented, done: done))
    }
}

private struct OunceCertificateImporter: ViewModifier {
    @Binding var isPresented: Bool
    let done: () -> Void
    @State private var data: Data?
    @State private var password = ""
    @State private var asksPassword = false
    @State private var error: String?

    func body(content: Content) -> some View {
        content
            .fileImporter(isPresented: $isPresented, allowedContentTypes: [.p12]) { result in
                guard case .success(let url) = result else { return }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                guard let d = try? Data(contentsOf: url) else { error = L("settings.certificate.unreadable"); return }
                data = d; password = ""; asksPassword = true
            }
            .alert(L("settings.certificate.password"), isPresented: $asksPassword) {
                SecureField(L("settings.certificate.password.field"), text: $password)
                Button(L("common.cancel"), role: .cancel) { data = nil; password = "" }
                Button(L("common.ok")) { store() }
            } message: { Text(L("settings.certificate.password.message")) }
            .alert(L("home.error"), isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button(L("common.ok")) { error = nil }
            } message: { Text(error ?? "") }
    }

    private func store() {
        defer { password = ""; data = nil }
        guard let data else { return }
        guard let team = LCUtils.getCertTeamId(withKeyData: data, password: password) else {
            error = L("settings.certificate.wrong"); return
        }
        guard team == LCSharedUtils.teamIdentifier() else {
            error = L("settings.certificate.team %@ %@", team, LCSharedUtils.teamIdentifier() ?? "?"); return
        }
        LCUtils.appGroupUserDefault.set(data, forKey: "LCCertificateData")
        LCUtils.appGroupUserDefault.set(password, forKey: "LCCertificatePassword")
        LCUtils.appGroupUserDefault.set(NSDate.now, forKey: "LCCertificateUpdateDate")
        UserDefaults.standard.set(LCSharedUtils.appGroupID(), forKey: "LCAppGroupID")
        done()
    }
}
