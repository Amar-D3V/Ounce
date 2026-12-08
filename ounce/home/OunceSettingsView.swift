// Ounce's settings: the signing certificate, the keys, where hosts come from, the build's defaults, a self-check of
// the build tools, LiveContainer's own settings, and the licences.
import SwiftUI

struct OunceSettingsView: View {
    let openLiveContainer: () -> Void
    @EnvironmentObject private var library: OunceLibrary
    @Environment(\.dismiss) private var dismiss

    @State private var hasCertificate = OunceLibrary.shared.hasCertificate
    @State private var hasKeys = OunceLibrary.shared.hasKeys
    @State private var importingCertificate = false
    @State private var importingKeys = false
    @State private var repository = OunceHosts.Source.repository
    @State private var token = ""
    @State private var hasToken = OunceHosts.Source.token != nil
    @State private var showFPS = OunceSettings.showFPS
    @State private var storage = ""
    @State private var checking = false
    @State private var checkOutput: [String] = []
    @State private var checkCode: Int32?
    @State private var refreshing = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    status(hasCertificate, L("add.certificate.ok"), L("add.certificate.missing"))
                        .ounceCertificateImporter(isPresented: $importingCertificate) { hasCertificate = library.hasCertificate }
                    Button(hasCertificate ? L("settings.certificate.replace") : L("settings.certificate.import")) { importingCertificate = true }
                    ForEach(OunceCertificates.stores) { store in
                        Button(L("certificate.setup.store %@", store.name)) { OunceCertificates.request(from: store) }
                    }
                } header: { Text(L("add.certificate")) } footer: { Text(L("settings.certificate.footer")) }

                OunceDeviceSection(refreshing: $refreshing)

                Section {
                    status(hasKeys, L("add.keys.stored"), L("add.keys.missing"))
                        .fileImporter(isPresented: $importingKeys, allowedContentTypes: [.item]) { result in
                            guard case .success(let u) = result else { return }
                            library.storeKeys(u)
                            hasKeys = library.hasKeys
                        }
                    Button(hasKeys ? L("settings.keys.replace") : L("add.keys.pick")) { importingKeys = true }
                    if hasKeys {
                        Button(L("settings.keys.remove"), role: .destructive) {
                            try? FileManager.default.removeItem(at: OuncePaths.keys)
                            hasKeys = library.hasKeys
                        }
                    }
                } header: { Text(L("add.keys")) } footer: { Text(L("add.keys.footer")) }

                Section {
                    TextField(L("settings.hosts.repository"), text: $repository)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .onSubmit { OunceHosts.Source.repository = repository.trimmingCharacters(in: .whitespaces) }
                    if hasToken {
                        HStack {
                            Label(L("settings.hosts.token.stored"), systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                            Spacer()
                            Button(L("settings.hosts.token.remove"), role: .destructive) { OunceHosts.Source.token = nil; hasToken = false }
                        }
                    } else {
                        SecureField(L("settings.hosts.token"), text: $token)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .onSubmit { OunceHosts.Source.token = token; token = ""; hasToken = OunceHosts.Source.token != nil }
                    }
                } header: { Text(L("settings.hosts")) } footer: { Text(L("settings.hosts.footer")) }

                Section {
                    Toggle(L("add.fps"), isOn: $showFPS).onChange(of: showFPS) { OunceSettings.showFPS = $1 }
                    LabeledContent(L("settings.storage"), value: storage)
                    Button(L("settings.storage.clear"), role: .destructive) {
                        library.clearBuildData()
                        storage = library.buildDataSize()
                    }
                    .disabled(library.builds.contains { !$0.isFinished })
                } header: { Text(L("settings.build")) } footer: { Text(L("settings.storage.footer")) }

                Section {
                    Button {
                        runCheck()
                    } label: {
                        HStack {
                            Text(L("settings.check"))
                            Spacer()
                            if checking { ProgressView() }
                            else if let c = checkCode { Image(systemName: c == 0 ? "checkmark.circle.fill" : "xmark.circle.fill").foregroundStyle(c == 0 ? .green : .red) }
                        }
                    }
                    .disabled(checking)
                    if !checkOutput.isEmpty {
                        Text(checkOutput.joined(separator: "\n"))
                            .font(.system(size: 10, design: .monospaced))
                            .textSelection(.enabled)
                    }
                } footer: { Text(L("settings.check.footer")) }

                Section {
                    Button { dismiss(); openLiveContainer() } label: {
                        Label(L("settings.livecontainer"), systemImage: "square.stack.3d.up.fill")
                    }
                } footer: { Text(L("settings.livecontainer.footer")) }

                Section(L("settings.about")) {
                    LabeledContent(L("settings.version"), value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
                    Link(destination: URL(string: "https://github.com/LiveContainer/LiveContainer")!) {
                        LabeledContent("LiveContainer", value: "AGPL-3.0")
                    }
                    Link(destination: URL(string: "https://github.com/seedds/nxnative")!) {
                        LabeledContent("nxnative", value: L("settings.about.source"))
                    }
                    Text(L("settings.about.licence")).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .sheet(isPresented: $refreshing) { OunceSignInView(refresh: true) }
            .navigationTitle(L("home.settings"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("common.done")) { save(); dismiss() } } }
            .onAppear { storage = library.buildDataSize() }
            .onReceive(library.objectWillChange) { DispatchQueue.main.async { hasCertificate = library.hasCertificate } }
            .onDisappear(perform: save)
        }
    }

    private func save() {
        let r = repository.trimmingCharacters(in: .whitespaces)
        if !r.isEmpty { OunceHosts.Source.repository = r }
        if !token.isEmpty { OunceHosts.Source.token = token; token = "" }
    }

    private func status(_ ok: Bool, _ okText: String, _ missing: String) -> some View {
        Label { Text(ok ? okText : missing) } icon: {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill").foregroundStyle(ok ? .green : .orange)
        }
    }

    private func runCheck() {
        checking = true; checkOutput = []; checkCode = nil
        OunceNative.onBuildThread {
            let code = OunceNative.runModule("ounce_selfcheck", []) { line in
                DispatchQueue.main.async { checkOutput.append(line) }
            }
            DispatchQueue.main.async { checkCode = code; checking = false }
        }
    }
}

extension OunceLibrary {
    /// Stores a prod.keys (or title.keys) picked in Files.
    func storeKeys(_ u: URL) {
        let fm = FileManager.default
        let scoped = u.startAccessingSecurityScopedResource()
        defer { if scoped { u.stopAccessingSecurityScopedResource() } }
        try? fm.createDirectory(at: OuncePaths.keys, withIntermediateDirectories: true)
        let dst = u.lastPathComponent.lowercased() == "title.keys" ? OuncePaths.titleKeys : OuncePaths.prodKeys
        try? fm.removeItem(at: dst)
        try? fm.copyItem(at: u, to: dst)
    }

    /// The space builds leave behind (their work folders and the downloaded hosts).
    func buildDataSize() -> String {
        var total: Int64 = 0
        for dir in [OuncePaths.builds, OuncePaths.built, OuncePaths.hosts, OuncePaths.imports] {
            let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.totalFileAllocatedSizeKey])
            while let u = e?.nextObject() as? URL {
                total += Int64((try? u.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0)
            }
        }
        return ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
    }

    func clearBuildData() {
        for dir in [OuncePaths.builds, OuncePaths.built, OuncePaths.hosts, OuncePaths.imports] {
            try? FileManager.default.removeItem(at: dir)
        }
        builds.removeAll { $0.isFinished }
    }
}
