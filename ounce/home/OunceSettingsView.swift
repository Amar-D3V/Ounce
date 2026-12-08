// Ounce's settings: an overview of what is set up (the signature, the pairing, the keys), each with its own page,
// the setup to start again, the build's defaults, a self-check of the build tools, and the licences.
import SwiftUI

struct OunceSettingsView: View {
    @EnvironmentObject private var library: OunceLibrary
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var pairing = OuncePairing.shared

    @State private var showFPS = OunceSettings.showFPS
    @State private var storage = ""
    @State private var setupAgain = false
    /// Bumped whenever the overview may have changed (back from a page, a new certificate, a pairing)
    @State private var tick = 0

    var body: some View {
        NavigationStack {
            Form {
                let _ = tick
                Section {
                    NavigationLink { OunceSignatureSettings() } label: {
                        OunceStatusRow(symbol: "signature", tint: .blue, title: L("add.certificate"), item: OunceCheck.signature)
                    }
                    NavigationLink { Form { OunceDeviceSection() }.navigationTitle(L("pairing.title")) } label: {
                        OunceStatusRow(symbol: "iphone.radiowaves.left.and.right", tint: .green, title: L("pairing.title"), item: OunceCheck.pairing)
                    }
                    NavigationLink { OunceKeysSettings() } label: {
                        OunceStatusRow(symbol: "key.fill", tint: .orange, title: L("add.keys"), item: OunceCheck.keys)
                    }
                    Button { setupAgain = true } label: {
                        Label(L("settings.setup.again"), systemImage: "arrow.counterclockwise")
                    }
                } header: { Text(L("settings.setup")) } footer: { Text(L("settings.setup.again.footer")) }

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
                    NavigationLink(L("settings.check")) { OunceSelfCheckView() }
                }

                Section(L("settings.about")) {
                    LabeledContent(L("settings.version"), value: Self.version)
                    Link(destination: URL(string: "https://github.com/LiveContainer/LiveContainer")!) {
                        LabeledContent("LiveContainer", value: "AGPL-3.0")
                    }
                    Link(destination: URL(string: "https://github.com/seedds/nxnative")!) {
                        LabeledContent("nxnative", value: L("settings.about.source"))
                    }
                    Text(L("settings.about.licence")).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .fullScreenCover(isPresented: $setupAgain, onDismiss: { tick += 1 }) {
                OunceSetupView(step: .welcome, again: true).environmentObject(library)
            }
            .navigationTitle(L("home.settings"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("common.done")) { dismiss() } } }
            .onAppear { storage = library.buildDataSize(); tick += 1 }
            .onReceive(library.objectWillChange) { DispatchQueue.main.async { tick += 1 } }
            .onChange(of: pairing.state) { tick += 1 }
        }
    }
}

extension OunceSettingsView {
    /// The app's version and build, as the IPA was made ("0.2 (14)": the 14th run of the ounce-ipa workflow).
    static var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let v = info["CFBundleShortVersionString"] as? String ?? "?"
        guard let b = info["CFBundleVersion"] as? String, !b.isEmpty else { return v }
        return "\(v) (\(b))"
    }
}

/// The signature's page: what is set up, the weekly refresh, and the ways to set up another certificate.
struct OunceSignatureSettings: View {
    @EnvironmentObject private var library: OunceLibrary
    @State private var importing = false
    @State private var signingIn = false
    @State private var refreshing = false
    @State private var tick = 0

    var body: some View {
        Form {
            let _ = tick
            let check = OunceCheck.signature
            Section {
                OunceStatusRow(symbol: "signature", tint: .blue, title: library.hasCertificate ? L("add.certificate.ok") : L("add.certificate.missing"), item: check)
                if let d = OunceCertificates.validUntil {
                    LabeledContent(L("settings.certificate.valid"), value: d.formatted(date: .abbreviated, time: .omitted))
                }
                if let e = OunceProfiles.expires {
                    LabeledContent(L("refresh.expires"), value: e.formatted(date: .abbreviated, time: .shortened))
                }
                if library.hasCertificate {
                    Button { refreshing = true } label: { Label(L("refresh.go"), systemImage: "arrow.clockwise.circle.fill") }.bold()
                }
            }
            Section {
                Button { signingIn = true } label: { Label(L("certificate.setup.signin"), systemImage: "person.badge.key.fill") }
                ForEach(OunceCertificates.stores) { store in
                    Button { OunceCertificates.request(from: store) } label: {
                        Label(L("certificate.setup.store %@", store.name), systemImage: "arrow.down.app.fill")
                    }
                }
                Button { importing = true } label: {
                    Label(library.hasCertificate ? L("settings.certificate.replace") : L("settings.certificate.import"), systemImage: "doc.badge.plus")
                }
                .ounceCertificateImporter(isPresented: $importing) { tick += 1 }
            } header: { Text(library.hasCertificate ? L("setup.replace") : L("certificate.setup.title")) } footer: { Text(L("settings.certificate.footer")) }
            Section { OunceAppleIDWhy() }
                .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
        }
        .navigationTitle(L("add.certificate"))
        .sheet(isPresented: $signingIn, onDismiss: { tick += 1 }) { OunceSignInView() }
        .sheet(isPresented: $refreshing, onDismiss: { tick += 1 }) { OunceSignInView(refresh: true) }
        .onReceive(library.objectWillChange) { DispatchQueue.main.async { tick += 1 } }
    }
}

/// The keys' page: the prod.keys Ounce keeps for the next games.
struct OunceKeysSettings: View {
    @EnvironmentObject private var library: OunceLibrary
    @State private var importing = false
    @State private var tick = 0

    var body: some View {
        Form {
            let _ = tick
            Section {
                OunceStatusRow(symbol: "key.fill", tint: .orange, title: L("add.keys"), item: OunceCheck.keys)
                    .fileImporter(isPresented: $importing, allowedContentTypes: [.item]) { result in
                        guard case .success(let u) = result else { return }
                        library.storeKeys(u)
                        tick += 1
                    }
                Button(library.hasKeys ? L("settings.keys.replace") : L("add.keys.pick")) { importing = true }
                if library.hasKeys {
                    Button(L("settings.keys.remove"), role: .destructive) {
                        try? FileManager.default.removeItem(at: OuncePaths.keys)
                        tick += 1
                    }
                }
            } footer: { Text(L("add.keys.footer")) }
        }
        .navigationTitle(L("add.keys"))
    }
}

/// The self-check of Python and the build tools, with its output.
struct OunceSelfCheckView: View {
    @State private var checking = false
    @State private var output: [String] = []
    @State private var code: Int32?

    var body: some View {
        Form {
            Section {
                Button(action: run) {
                    HStack {
                        Text(L("settings.check"))
                        Spacer()
                        if checking { ProgressView() }
                        else if let c = code { Image(systemName: c == 0 ? "checkmark.circle.fill" : "xmark.circle.fill").foregroundStyle(c == 0 ? .green : .red) }
                    }
                }
                .disabled(checking)
            } footer: { Text(L("settings.check.footer")) }
            if !output.isEmpty {
                Section {
                    Text(output.joined(separator: "\n"))
                        .font(.system(size: 10, design: .monospaced))
                        .textSelection(.enabled)
                }
            }
        }
        .navigationTitle(L("settings.check"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func run() {
        checking = true; output = []; code = nil
        OunceNative.onBuildThread {
            let c = OunceNative.runModule("ounce_selfcheck", []) { line in
                DispatchQueue.main.async { output.append(line) }
            }
            DispatchQueue.main.async { code = c; checking = false }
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
