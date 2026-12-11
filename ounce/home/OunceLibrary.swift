// Ounce's home screen: its games (LiveContainer's apps whose bundle ID is a game's, dev.ounce-nx.game.<title ID>),
// the builds in progress, and the install of a built game into LiveContainer.
import Foundation
import SwiftUI

final class OunceLibrary: NSObject, ObservableObject, LCAppModelDelegate {
    static let shared = OunceLibrary()
    static let gamePrefix = "dev.ounce-nx.game."

    @Published var builds: [OunceGameBuild] = []
    @Published var message: String?
    @Published var launching: String?
    @Published var needsCertificate = false   // the home screen shows how to get one

    var model: SharedModel { DataManager.shared.model }

    /// The games on the home screen: Ounce's built games first, then any other app installed in LiveContainer,
    /// the most recently played first.
    var games: [LCAppModel] {
        let all = model.apps
        func last(_ a: LCAppModel) -> Date { a.appInfo.lastLaunched ?? a.appInfo.installationDate ?? .distantPast }
        return all.sorted { a, b in
            let ga = a.appInfo.bundleIdentifier()?.hasPrefix(Self.gamePrefix) ?? false
            let gb = b.appInfo.bundleIdentifier()?.hasPrefix(Self.gamePrefix) ?? false
            if ga != gb { return ga }
            return last(a) > last(b)
        }
    }

    var hasCertificate: Bool { LCUtils.certificateData() != nil && LCSharedUtils.certificatePassword() != nil }
    var hasKeys: Bool { FileManager.default.fileExists(atPath: OuncePaths.prodKeys.path) }

    // MARK: Building

    /// Builds a game from the files picked in Files (NSP / XCI; .keys files among them become the stored keys).
    /// Returns why it cannot start (too little storage), or nil once the build runs.
    @discardableResult
    func build(files: [URL], showFPS: Bool) -> String? {
        let fm = FileManager.default
        let folder = OuncePaths.imports.appendingPathComponent(UUID().uuidString)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try? fm.createDirectory(at: OuncePaths.keys, withIntermediateDirectories: true)
        var access: [URL] = []
        var gameFiles: [URL] = []
        for u in files {
            let scoped = u.startAccessingSecurityScopedResource()
            let name = u.lastPathComponent
            if name.lowercased().hasSuffix(".keys") {
                let dst = OuncePaths.keys.appendingPathComponent(name.lowercased() == "title.keys" ? "title.keys" : "prod.keys")
                try? fm.removeItem(at: dst)
                try? fm.copyItem(at: u, to: dst)
                if scoped { u.stopAccessingSecurityScopedResource() }
                continue
            }
            // The game files stay where they are: a link to each, read while the build holds access to it. A folder's
            // own files and folders are linked (a dump's base/, updates/, dlc/, or its NSPs), as if they had been picked;
            // a prod.keys in it is kept as one picked on its own
            if (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                for c in (try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [] {
                    if c.lastPathComponent.lowercased() == "prod.keys" {
                        let dst = OuncePaths.prodKeys
                        try? fm.removeItem(at: dst)
                        try? fm.copyItem(at: c, to: dst)
                        continue
                    }
                    let link = folder.appendingPathComponent(c.lastPathComponent)
                    if !fm.fileExists(atPath: link.path) { try? fm.createSymbolicLink(at: link, withDestinationURL: c) }
                }
            } else {
                try? fm.createSymbolicLink(at: folder.appendingPathComponent(name), withDestinationURL: u)
            }
            gameFiles.append(u)
            if scoped { access.append(u) }
        }
        // Too little storage for the game: said now, not after a long build that stops when the storage is full
        let needed = OunceStorage.needed(for: gameFiles), free = OunceStorage.free
        if needed > free {
            for u in access { u.stopAccessingSecurityScopedResource() }
            try? fm.removeItem(at: folder)
            return L("build.space.needed %@ %@", OunceStorage.text(needed), OunceStorage.text(free))
        }
        let b = OunceGameBuild()
        b.sources = OunceSources.bookmarks(gameFiles.filter { !$0.path.hasPrefix(OuncePaths.imports.path) })   // not a rebuild's own links
        b.gameBytes = max(0, needed - OunceStorage.margin)
        builds.append(b)
        b.start(folder: folder, keepAccess: access, showFPS: showFPS) { [weak self] app, build in
            try await self?.install(app, from: build)
        }
        return nil
    }

    func dismiss(_ b: OunceGameBuild) { builds.removeAll { $0 === b } }

    // MARK: Importing a built game

    /// Imports a game another device built: its .app (in Files under Ounce › Applications there), or that .app
    /// zipped (as Files compresses it) or in an IPA. LiveContainer signs it again with this device's certificate; the
    /// game's saves stay on the other device. Returns why it failed, or nil.
    func importGame(_ u: URL) async -> String? {
        let fm = FileManager.default
        let work = OuncePaths.imports.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: work) }
        let app: URL
        do {
            let scoped = u.startAccessingSecurityScopedResource()
            defer { if scoped { u.stopAccessingSecurityScopedResource() } }
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            if (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                guard u.pathExtension.lowercased() == "app" else { return L("import.error.noapp") }
                app = work.appendingPathComponent(u.lastPathComponent)
                try fm.copyItem(at: u, to: app)
            } else {
                let code = await Task.detached { extract(u.path, work.path, Progress.discreteProgress(totalUnitCount: 100)) }.value
                guard code == 0 else { return L("import.error.noapp") }
                // Payload/<name>.app in an IPA, <name>.app in a zip
                let found = [work.appendingPathComponent("Payload"), work].lazy
                    .compactMap { try? fm.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) }
                    .compactMap { $0.first { $0.pathExtension.lowercased() == "app" } }.first
                guard let found else { return L("import.error.noapp") }
                app = found
            }
        } catch { return error.localizedDescription }
        do { try await install(app, from: nil, forceSign: true) } catch { return error.localizedDescription }
        return nil
    }

    // MARK: Installing

    /// Moves a built app into LiveContainer (in place of an earlier build of the same game, keeping its data) and
    /// signs it with the imported certificate (again, for one signed on another device: forceSign).
    @MainActor
    func install(_ app: URL, from build: OunceGameBuild?, forceSign: Bool = false) async throws {
        let fm = FileManager.default
        guard let info = LCAppInfo(bundlePath: app.path), let bundleID = info.bundleIdentifier() else { throw L("install.error.info") }
        let relative = "\(bundleID).app"
        let dest = LCPath.bundlePath.appendingPathComponent(relative)
        try fm.createDirectory(at: LCPath.bundlePath, withIntermediateDirectories: true)
        let previous = (model.apps + model.hiddenApps).first { $0.appInfo.bundleIdentifier() == bundleID }
        if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
        try fm.moveItem(at: app, to: dest)
        guard let final = LCAppInfo(bundlePath: dest.path) else { throw L("install.error.info") }
        final.relativeBundlePath = relative

        var signError: String?
        var signed = false
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            final.patchExecAndSignIfNeed(completionHandler: { ok, err in
                signed = ok; signError = err; c.resume()
            }, progressHandler: { _ in }, forceSign: forceSign)
        }
        if let previous { LCAppModel.copy(fromApp: previous, toAppInfo: final) } else { final.spoofSDKVersion = true }
        final.installationDate = Date.now
        OunceIcons.forget()
        let m = LCAppModel(appInfo: final, delegate: self)
        model.apps.removeAll { $0.appInfo.bundleIdentifier() == bundleID }
        model.hiddenApps.removeAll { $0.appInfo.bundleIdentifier() == bundleID }
        model.apps.append(m)
        build?.installedBundleID = bundleID
        if let build, !build.sources.isEmpty { OunceSources.remember(build.sources, for: bundleID) }
        // Without a certificate LiveContainer leaves the game unsigned; it signs it at its first start once there is one
        if !hasCertificate { message = L("install.nocertificate"); return }
        if !signed { throw (signError ?? "lc.signer.noCertificateFoundErr").loc }
    }

    // MARK: Playing

    @MainActor
    func play(_ app: LCAppModel) async {
        guard hasCertificate else { needsCertificate = true; return }
        guard OunceCertificates.isKnownToIOS else { message = L("certificate.refresh"); return }
        launching = app.appInfo.bundleIdentifier()
        defer { launching = nil }
        do {
            try await app.runApp(multitask: false)
        } catch {
            message = error.localizedDescription
        }
    }

    @MainActor
    func remove(_ app: LCAppModel) {
        let fm = FileManager.default
        try? fm.removeItem(atPath: app.appInfo.bundlePath())
        for c in app.uiContainers {
            try? fm.removeItem(at: LCPath.dataPath.appendingPathComponent(c.folderName))
        }
        model.apps.removeAll { $0 == app }
    }

    // MARK: LCAppModelDelegate (Ounce runs games without JIT: LiveContainer signs them)

    func closeNavigationView() {}
    func changeAppVisibility(app: LCAppModel) {}
    func jitLaunch(appName: String, classicMode: UInt) async { await MainActor.run { message = L("play.error.jit") } }
    func jitLaunch(withScript script: String, appName: String, classicMode: UInt) async { await jitLaunch(appName: appName, classicMode: classicMode) }
    func jitLaunch(withPID pid: Int, withScript script: String?, appName: String) async { await jitLaunch(appName: appName, classicMode: 0) }
    func showRunWhenMultitaskAlert() async -> Bool? { true }

    /// Gives LiveContainer's app models this delegate (they are made before the home screen exists).
    func adopt() {
        for a in model.apps where a.delegate == nil { a.delegate = self }
    }

    // MARK: Cleaning up

    /// Removes what builds leave behind once none is running: their work folders (the extracted and rewritten game,
    /// shaders, the app before it moved into LiveContainer), the links to picked files, and the folders earlier Ounce
    /// versions built in. The games' own files, picked in Files, are never touched.
    func cleanUp() {
        guard builds.allSatisfy(\.isFinished) else { return }
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let leftovers = [OuncePaths.builds, OuncePaths.built, OuncePaths.imports,
                         docs.appendingPathComponent("build-work"), docs.appendingPathComponent("IPAs"), docs.appendingPathComponent("Hosts")]
        DispatchQueue.global(qos: .utility).async {
            for dir in leftovers where fm.fileExists(atPath: dir.path) { try? fm.removeItem(at: dir) }
        }
    }
}
