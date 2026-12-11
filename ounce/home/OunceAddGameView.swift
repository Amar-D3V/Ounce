// Ounce's home screen: adding a game. The person picks the game's files in Files (its NSP or XCI, with its updates
// and DLC; prod.keys among them, or once on its own), or a folder (Files opens one at a time): one holding those files,
// the game dumped as files (base/, updates/<version>/, dlc/: nxnative's pack_dump.py), or a .nup; Ounce builds its app
// and installs it. A dump or a NUP needs no prod.keys. A game another device built (its .app, zipped or not, or an
// IPA) is imported as it is.
import SwiftUI
import UniformTypeIdentifiers
import Metal

struct OunceAddGameView: View {
    let close: () -> Void
    @EnvironmentObject private var library: OunceLibrary
    @State private var files: [URL] = []
    @State private var picking: Picker?
    @State private var showFPS = OunceSettings.showFPS
    @State private var parallelTools = OunceSettings.parallelTools
    @State private var storageProblem: String?
    @State private var hasKeys = OunceLibrary.shared.hasKeys
    @State private var settingUpCertificate = false
    @State private var importing = false
    @State private var pickedApp = false   // the picker is open for a built game (picking is cleared as it closes)
    @State private var importProblem: String?

    enum Picker: Identifiable { case game, folder, keys, app; var id: Self { self } }

    private var gameFiles: [URL] { files.filter { !$0.pathExtension.lowercased().hasSuffix("keys") } }
    private var keysPicked: Bool { files.contains { $0.lastPathComponent.lowercased() == "prod.keys" } }
    private var needsKeys: Bool { gameFiles.contains { OunceGameInput($0).needsKeys } }
    private var canBuild: Bool { !gameFiles.isEmpty && (!needsKeys || hasKeys || keysPicked) }

    var body: some View {
        NavigationStack {
            Form {
                if let gpu = OunceGPU.withoutBC {
                    Section {
                        Label(L("add.gpu.convert %@", gpu), systemImage: "info.circle.fill")
                            .foregroundStyle(.orange)
                    }
                }
                Section {
                    ForEach(gameFiles, id: \.self) { u in
                        let input = OunceGameInput(u)
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(u.lastPathComponent).lineLimit(1).truncationMode(.middle)
                                Text(kind(of: u, input)).font(.caption)
                                    .foregroundStyle(input.isFolder && !input.isGame ? Color.orange : Color.secondary)
                            }
                        } icon: { Image(systemName: input.isFolder ? "folder.fill" : "shippingbox.fill").foregroundStyle(OunceTheme.accent) }
                    }
                    .onDelete { rows in
                        let gone = Set(rows.map { gameFiles[$0] })
                        files.removeAll { gone.contains($0) }
                    }
                    Button { picking = .game } label: {
                        Label(gameFiles.isEmpty ? L("add.pick") : L("add.pickMore"), systemImage: "doc.badge.plus")
                    }
                    Button { picking = .folder } label: {
                        Label(L("add.pickFolder"), systemImage: "folder.badge.plus")
                    }
                } header: { Text(L("add.files")) } footer: { Text(L("add.files.footer")) }

                Section {
                    if !gameFiles.isEmpty && !needsKeys && !keysPicked {
                        statusRow(ok: true, okText: L("add.keys.notneeded"), missingText: "")
                    } else {
                        statusRow(ok: hasKeys || keysPicked, okText: keysPicked ? L("add.keys.picked") : L("add.keys.stored"), missingText: L("add.keys.missing"))
                    }
                    if needsKeys && !(hasKeys || keysPicked) {
                        Button { picking = .keys } label: { Label(L("add.keys.pick"), systemImage: "key.fill") }
                    }
                } header: { Text(L("add.keys")) } footer: { Text(L("add.keys.footer")) }

                Section {
                    statusRow(ok: library.hasCertificate, okText: L("add.certificate.ok"), missingText: L("add.certificate.missing"))
                    if !library.hasCertificate {
                        Button { settingUpCertificate = true } label: { Label(L("certificate.setup.title"), systemImage: "signature") }
                    }
                } header: { Text(L("add.certificate")) } footer: { Text(L("add.certificate.footer")) }

                Section {
                    Toggle(L("add.fps"), isOn: $showFPS)
                }

                Section {
                    Toggle(L("add.parallel"), isOn: $parallelTools)
                } footer: { Text(L("add.parallel.footer")) }

                Section {
                    Button { pickedApp = true; picking = .app } label: {
                        HStack {
                            Label(L("add.importApp"), systemImage: "square.and.arrow.down.on.square")
                            if importing { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(importing)
                } footer: { Text(L("add.importApp.footer")) }
            }
            .sheet(isPresented: $settingUpCertificate) { OunceSetupView(step: .signature, fromHome: true).environmentObject(library) }
            .alert(L("build.space.title"), isPresented: Binding(get: { storageProblem != nil }, set: { if !$0 { storageProblem = nil } })) {
                Button(L("common.ok")) { storageProblem = nil }
            } message: { Text(storageProblem ?? "") }
            .alert(L("home.error"), isPresented: Binding(get: { importProblem != nil }, set: { if !$0 { importProblem = nil } })) {
                Button(L("common.ok")) { importProblem = nil }
            } message: { Text(importProblem ?? "") }
            .navigationTitle(L("add.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("common.cancel"), action: close) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("add.build")) {
                        OunceSettings.showFPS = showFPS
                        OunceSettings.parallelTools = parallelTools
                        if let e = library.build(files: files, showFPS: showFPS) { storageProblem = e } else { close() }
                    }
                    .bold()
                    .disabled(!canBuild)
                }
            }
            .fileImporter(isPresented: Binding(get: { picking != nil }, set: { if !$0 { picking = nil } }),
                          allowedContentTypes: types(for: picking), allowsMultipleSelection: picking == .game) { result in
                let forApp = pickedApp
                pickedApp = false
                guard case .success(let urls) = result else { return }
                if forApp, let u = urls.first {
                    importing = true
                    Task { @MainActor in
                        let problem = await library.importGame(u)
                        importing = false
                        if let problem { importProblem = problem } else { close() }
                    }
                    return
                }
                for u in urls where !files.contains(u) { files.append(u) }
            }
        }
    }

    private func types(for p: Picker?) -> [UTType] {
        switch p {
        case .folder: return [.folder]
        case .app: return [.applicationBundle, .directory, .zip] + [UTType(filenameExtension: "ipa")].compactMap { $0 }
        default: return [.item]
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

    private func kind(of u: URL, _ input: OunceGameInput) -> String {
        if input.isFolder {
            if input.isDump { return [L("add.folder"), L("add.folder.dump")].joined(separator: " · ") }
            if input.packages > 0 { return [L("add.folder"), L("add.folder.files %lld", input.packages)].joined(separator: " · ") }
            return L("add.folder.unknown")
        }
        let size = (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
        let ext = u.pathExtension.uppercased()
        return [ext.isEmpty ? nil : ext, size].compactMap { $0 }.joined(separator: " · ")
    }
}

/// nxnative's games need a GPU that reads BC-compressed textures (A17 Pro and later, M1 iPads and later): the game
/// refuses to start on any other (dm/ios/Sources/main.m, front_ios_device_check), so Ounce says so before a build.
enum OunceGPU {
    /// The GPU's name when it has no BC textures (before the A17 Pro and M1), nil when it has them. The engine
    /// (NX2Apple's patches) then turns the games' BC textures into ASTC on the GPU, or decodes them on the CPU.
    static let withoutBC: String? = {
        guard let gpu = MTLCreateSystemDefaultDevice() else { return "?" }
        return gpu.supportsBCTextureCompression ? nil : gpu.name
    }()
}

/// What a picked file or folder holds, as nxnative's build script reads it (scripts/build_ipa_from_nsp.py).
struct OunceGameInput {
    /// The game packages the script reads; their contents are encrypted, so they need prod.keys (a .nup does not)
    static let packageSuffixes: Set<String> = ["nsp", "xci", "nsz", "xcz"]

    let isFolder: Bool
    /// The game dumped as files (pack_dump.py's layout): base/, updates/<version>/, or a version's exefs/ and romfs/
    let isDump: Bool
    /// The game packages (and NUPs) at the folder's top
    let packages: Int
    let holdsEncrypted: Bool
    private let suffix: String

    init(_ u: URL) {
        let fm = FileManager.default
        suffix = u.pathExtension.lowercased()
        isFolder = (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        guard isFolder else { isDump = false; packages = 0; holdsEncrypted = false; return }
        let scoped = u.startAccessingSecurityScopedResource()
        defer { if scoped { u.stopAccessingSecurityScopedResource() } }
        let names = Set(((try? fm.contentsOfDirectory(atPath: u.path)) ?? []).map { $0.lowercased() })
        let exts = names.map { ($0 as NSString).pathExtension }
        packages = exts.filter { Self.packageSuffixes.contains($0) || $0 == "nup" }.count
        holdsEncrypted = exts.contains { Self.packageSuffixes.contains($0) }
        isDump = !holdsEncrypted && (names.contains("base") || names.contains("updates") || (names.contains("exefs") && names.contains("romfs")))
    }

    var isGame: Bool { !isFolder || isDump || packages > 0 }
    /// Whether the build needs prod.keys for this input: a package does; a dump or a NUP does not
    var needsKeys: Bool { isFolder ? holdsEncrypted : Self.packageSuffixes.contains(suffix) }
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
        if let e = OunceCertificates.store(data, password: password) { error = e } else { done() }
    }
}
