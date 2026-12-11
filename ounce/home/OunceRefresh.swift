// Bringing installed games and Ounce itself up to date.
//
// A game's app is Ounce's host (DmIOS: nxnative's engine with every game profile, ounce/host) with the game added to it:
// its rewritten code (Frameworks/Game.framework), its tables (dm/*.tsv, launcher.json, control.nacp), its shaders
// (msl/b-<chain>) and its files (romfs.img). A newer Ounce carries a newer host, with nxnative's fixes and profile changes;
// a game built before keeps its old one until it is refreshed: the host's files are put in place of the old ones and
// the game's own stay. That needs no game files, as long as the game's shaders are of the chain the new host reads
// (Info.plist DMChain); after a chain change only a new build makes them, from the game's files.
//
// Ounce itself: once a day it asks GitHub for the latest release, and the home screen offers the download.
import Foundation
import SwiftUI
import UniformTypeIdentifiers

enum OunceRefresh {
    enum Status: Equatable { case current, refreshable, needsRebuild }

    /// The shader chain of this Ounce's nxnative (dm/gfx/nvn/dmsh_chain.h)
    static let chain: String = {
        let h = (Bundle.main.bundlePath as NSString).appendingPathComponent("nxnative/dm/gfx/nvn/dmsh_chain.h")
        guard let text = try? String(contentsOfFile: h, encoding: .utf8),
              let line = text.split(separator: "\n").first(where: { $0.hasPrefix("#define DMSH_CHAIN ") }) else { return "" }
        return line.split(separator: "\"").dropFirst().first.map(String.init) ?? ""
    }()

    private static func info(_ app: LCAppModel) -> [String: Any] {
        NSDictionary(contentsOfFile: (app.appInfo.bundlePath() as NSString).appendingPathComponent("Info.plist")) as? [String: Any] ?? [:]
    }

    static func isOunceGame(_ app: LCAppModel) -> Bool { OunceSaves.titleID(of: app) != nil }

    static func status(_ app: LCAppModel) -> Status {
        let i = info(app)
        if let key = i["OunceHostKey"] as? String, key == OunceHosts.key { return .current }
        if let c = i["DMChain"] as? String, !c.isEmpty, c != chain { return .needsRebuild }
        return .refreshable
    }

    /// The games whose host is older than this Ounce's
    static func outdated(_ games: [LCAppModel]) -> [LCAppModel] {
        games.filter { isOunceGame($0) && status($0) != .current }
    }

    private static var autoDone = false

    /// Once per start of Ounce: brings every game that can be refreshed (no shader change) to this Ounce's host, one
    /// after another, skipping one that runs. What fails stays outdated, for the home screen's banner.
    @MainActor
    static func refreshAll(_ library: OunceLibrary) async {
        if autoDone { return }
        autoDone = true
        for app in outdated(library.games) where status(app) == .refreshable && !app.isAppRunning {
            try? await refresh(app)
        }
        library.objectWillChange.send()
    }

    /// The keys of a game's Info.plist that are the game's own (ounce/python/app/ounce_ipa.py sets them); the host's
    /// new Info.plist gives the rest
    private static let gameKeys: Set<String> = ["CFBundleIdentifier", "CFBundleDisplayName", "CFBundleShortVersionString", "CFBundleVersion",
                                                "LSApplicationCategoryType", "DMShowFPS", "DMLanguage", "DMTitleID", "DMPrewarmUploadURL",
                                                "DMCommit", "DMChain", "CFBundleIcons", "CFBundleIcons~ipad"]

    enum Failure: LocalizedError {
        case rebuild, running, host(String)
        var errorDescription: String? {
            switch self {
            case .rebuild: return L("refresh.error.rebuild")
            case .running: return L("saves.error.running")
            case .host(let m): return m
            }
        }
    }

    /// Puts this Ounce's host into the game's app in place of its old one, keeping the game's own files, and signs it again.
    @MainActor
    static func refresh(_ app: LCAppModel) async throws {
        if status(app) == .needsRebuild { throw Failure.rebuild }
        if app.isAppRunning { throw Failure.running }
        let state: OunceHosts.State = await withCheckedContinuation { c in
            var done = false
            OunceHosts.shared.ensure { s in
                if s == .unpacking || done { return }
                done = true
                c.resume(returning: s)
            }
        }
        if case .failed(let m) = state { throw Failure.host(m) }
        let host = OunceHosts.shared.hostApp
        let game = URL(fileURLWithPath: app.appInfo.bundlePath())
        try await Task.detached { try swapHost(from: host, into: game) }.value
        guard let fresh = LCAppInfo(bundlePath: game.path) else { throw L("install.error.info") }
        fresh.relativeBundlePath = app.appInfo.relativeBundlePath
        var signError: String?
        var signed = false
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            fresh.patchExecAndSignIfNeed(completionHandler: { ok, err in signed = ok; signError = err; c.resume() },
                                         progressHandler: { _ in }, forceSign: true)
        }
        if !signed, OunceLibrary.shared.hasCertificate { throw (signError ?? "lc.signer.noCertificateFoundErr").loc }
        app.appInfo = fresh
        app.objectWillChange.send()
    }

    private static func swapHost(from host: URL, into game: URL) throws {
        let fm = FileManager.default
        // The host's files, except its Info.plist: in place of the game's (the executable through a new file, as
        // LiveContainer does: the running system holds the old one's signature)
        for rel in OunceSaves.files(in: host) where rel != "Info.plist" && !rel.hasPrefix("_CodeSignature/") {
            let src = host.appendingPathComponent(rel), dst = game.appendingPathComponent(rel)
            try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
            let tmp = dst.deletingLastPathComponent().appendingPathComponent(".\(dst.lastPathComponent).new")
            try? fm.removeItem(at: tmp)
            try fm.copyItem(at: src, to: tmp)
            if fm.fileExists(atPath: dst.path) { try fm.removeItem(at: dst) }
            try fm.moveItem(at: tmp, to: dst)
        }
        // Info.plist: the game's own keys over the host's new ones
        let gp = game.appendingPathComponent("Info.plist")
        let old = NSDictionary(contentsOf: gp) as? [String: Any] ?? [:]
        var merged = NSDictionary(contentsOf: host.appendingPathComponent("Info.plist")) as? [String: Any] ?? [:]
        for (k, v) in old where gameKeys.contains(k) || merged[k] == nil { merged[k] = v }
        merged["OunceHostKey"] = OunceHosts.key
        let data = try PropertyListSerialization.data(fromPropertyList: merged, format: .binary, options: 0)
        try data.write(to: gp, options: .atomic)
        // LiveContainer patches the new executable again (its patch revision is the old one's)
        let lp = game.appendingPathComponent("LCAppInfo.plist")
        if let lc = NSMutableDictionary(contentsOf: lp) {
            lc.removeObject(forKey: "LCPatchRevision")
            lc.write(to: lp, atomically: true)
        }
    }
}

/// The latest Ounce release on GitHub, asked at most once a day
@MainActor
final class OunceUpdates: ObservableObject {
    static let shared = OunceUpdates()
    static let repository = "Amar-D3V/Ounce"

    @Published var available: (version: String, url: URL)?

    private let lastCheckKey = "OunceUpdateCheck", latestKey = "OunceUpdateLatest", latestURLKey = "OunceUpdateLatestURL"

    static var current: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    func check(force: Bool = false) {
        let d = UserDefaults.standard
        if let v = d.string(forKey: latestKey), let u = d.string(forKey: latestURLKey).flatMap(URL.init(string:)) { offer(v, u) }
        if !force, let last = d.object(forKey: lastCheckKey) as? Date, Date().timeIntervalSince(last) < 24 * 3600 { return }
        Task {
            guard let url = URL(string: "https://api.github.com/repos/\(Self.repository)/releases/latest") else { return }
            var r = URLRequest(url: url)
            r.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            guard let (data, resp) = try? await URLSession.shared.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200,
                  let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = o["tag_name"] as? String, let page = (o["html_url"] as? String).flatMap(URL.init(string:)) else { return }
            let v = Self.version(of: tag)
            d.set(Date(), forKey: lastCheckKey)
            d.set(v, forKey: latestKey)
            d.set(page.absoluteString, forKey: latestURLKey)
            offer(v, page)
        }
    }

    private func offer(_ v: String, _ u: URL) {
        available = Self.newer(v, than: Self.current) ? (v, u) : nil
    }

    /// "v0.3-alpha" → "0.3"
    static func version(of tag: String) -> String {
        let t = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        return String(t.prefix { $0.isNumber || $0 == "." })
    }

    static func newer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }
}

/// The games built with an older host: refresh them one by one or all at once; those whose shaders are of another
/// chain need a new build.
struct OunceRefreshView: View {
    @EnvironmentObject var library: OunceLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var working: Set<String> = []
    @State private var failed: [String: String] = [:]
    @State private var tick = 0   // the list again, after a refresh
    @State private var picking: LCAppModel?   // a game to build again, whose files Ounce does not know yet
    @State private var problem: String?

    private var outdated: [LCAppModel] { _ = tick; return OunceRefresh.outdated(library.games) }

    var body: some View {
        NavigationStack {
            List {
                let refreshable = outdated.filter { OunceRefresh.status($0) == .refreshable }
                let rebuild = outdated.filter { OunceRefresh.status($0) == .needsRebuild }
                if refreshable.isEmpty && rebuild.isEmpty {
                    Section { Text(L("update.games.none")).foregroundStyle(.secondary) }
                }
                if !refreshable.isEmpty {
                    Section {
                        ForEach(refreshable) { app in row(app, action: true) }
                        if refreshable.count > 1 {
                            Button(L("update.games.all")) { Task { for a in refreshable { await run(a) } } }
                                .disabled(!working.isEmpty)
                        }
                    } header: { Text(L("update.games.refreshable")) } footer: { Text(L("update.games.refreshable.footer")) }
                }
                if !rebuild.isEmpty {
                    Section {
                        ForEach(rebuild) { app in rebuildRow(app) }
                        if rebuild.filter({ OunceSources.canRebuild($0) }).count > 1 {
                            Button(L("rebuild.all")) { start(rebuild.filter { OunceSources.canRebuild($0) }) }
                        }
                    } header: { Text(L("update.games.rebuild")) } footer: { Text(L("rebuild.footer")) }
                }
            }
            .fileImporter(isPresented: Binding(get: { picking != nil }, set: { if !$0 { picking = nil } }),
                          allowedContentTypes: [.data, .folder], allowsMultipleSelection: true) { r in
                if case .success(let urls) = r, !urls.isEmpty {
                    if let e = library.build(files: urls, showFPS: OunceSettings.showFPS) { problem = e } else { dismiss() }
                }
                picking = nil
            }
            .alert(problem ?? "", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) { Button(L("common.ok")) { problem = nil } }
            .navigationTitle(L("update.games.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("common.done")) { dismiss() } } }
        }
    }

    private func row(_ app: LCAppModel, action: Bool) -> some View {
        let id = app.appInfo.bundleIdentifier() ?? ""
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(app.appInfo.displayName() ?? id)
                if let e = failed[id] { Text(e).font(.caption).foregroundStyle(.red) }
            }
            Spacer()
            if working.contains(id) { ProgressView() }
            else if action { Button(L("update.games.one")) { Task { await run(app) } }.buttonStyle(.bordered).disabled(!working.isEmpty) }
        }
    }

    private func rebuildRow(_ app: LCAppModel) -> some View {
        let known = OunceSources.canRebuild(app)
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(app.appInfo.displayName() ?? "")
                if !known { Text(L("rebuild.pick.hint")).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            if known { Button(L("rebuild.one")) { start([app]) }.buttonStyle(.bordered) }
            else { Button(L("rebuild.pick")) { picking = app }.buttonStyle(.bordered) }
        }
    }

    /// Builds the games again from their remembered files, one build each; the home screen shows them
    private func start(_ apps: [LCAppModel]) {
        for a in apps { if let e = OunceSources.rebuild(a, in: library) { problem = e; return } }
        dismiss()
    }

    @MainActor private func run(_ app: LCAppModel) async {
        let id = app.appInfo.bundleIdentifier() ?? ""
        working.insert(id)
        failed[id] = nil
        do { try await OunceRefresh.refresh(app) } catch { failed[id] = error.localizedDescription }
        working.remove(id)
        tick += 1
    }
}

/// The game files a game was built from (the picked NSP, XCI, update, DLC or folder), as bookmarks, so a game can be
/// built again with one tap while the files are still where they were in Files. prod.keys stay stored on their own.
enum OunceSources {
    private static func key(_ bundleID: String) -> String { "OunceSources.\(bundleID)" }

    static func bookmarks(_ urls: [URL]) -> [Data] {
        urls.compactMap { try? $0.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) }
    }

    static func remember(_ data: [Data], for bundleID: String) { UserDefaults.standard.set(data, forKey: key(bundleID)) }

    /// The files again, when every one of them is still there
    static func files(of app: LCAppModel) -> [URL]? {
        guard let id = app.appInfo.bundleIdentifier(), let data = UserDefaults.standard.array(forKey: key(id)) as? [Data], !data.isEmpty else { return nil }
        var urls: [URL] = []
        for d in data {
            var stale = false
            guard let u = try? URL(resolvingBookmarkData: d, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
            let scoped = u.startAccessingSecurityScopedResource()
            defer { if scoped { u.stopAccessingSecurityScopedResource() } }
            guard FileManager.default.fileExists(atPath: u.path) else { return nil }
            urls.append(u)
        }
        return urls
    }

    /// The game's own code and control data, which ounce_ipa.py keeps in apps it builds (ounce-source/)
    private static func kept(_ app: LCAppModel) -> URL? {
        let d = URL(fileURLWithPath: app.appInfo.bundlePath()).appendingPathComponent("ounce-source")
        let fm = FileManager.default
        return fm.fileExists(atPath: d.appendingPathComponent("exefs/main.npdm").path)
            && fm.fileExists(atPath: URL(fileURLWithPath: app.appInfo.bundlePath()).appendingPathComponent("romfs.img").path) ? d : nil
    }

    /// Whether Ounce can build the game again without asking for its files
    static func canRebuild(_ app: LCAppModel) -> Bool { kept(app) != nil || files(of: app) != nil }

    /// A dump folder made of the installed app's own files (links, no copies): its code, romfs.img and DLC images as the
    /// version it was built from, as ounce_build.py's rebuild_from_app takes them
    private static func dump(of app: LCAppModel, source: URL) throws -> URL {
        let fm = FileManager.default
        let bundle = URL(fileURLWithPath: app.appInfo.bundlePath())
        let d = OuncePaths.imports.appendingPathComponent("rebuild-\(UUID().uuidString)")
        let version = (try? String(contentsOf: source.appendingPathComponent("version"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "0"
        let v = version == "0" || version.isEmpty ? d : d.appendingPathComponent("updates/\(version)")
        try fm.createDirectory(at: v, withIntermediateDirectories: true)
        var links = [("exefs", source.appendingPathComponent("exefs")), ("romfs.img", bundle.appendingPathComponent("romfs.img"))]
        for n in ["control.nacp", "icon.jpg"] where fm.fileExists(atPath: source.appendingPathComponent(n).path) { links.append((n, source.appendingPathComponent(n))) }
        for n in ["aoc", "html", "jit", "romfs_programs"] where fm.fileExists(atPath: bundle.appendingPathComponent(n).path) {
            links.append((n, bundle.appendingPathComponent(n)))
        }
        for (n, target) in links { try fm.createSymbolicLink(at: v.appendingPathComponent(n), withDestinationURL: target) }
        return d
    }

    /// Builds the game again, from the installed app's own files or else from the files it was built from, with the
    /// frame-rate counter as it had it. Why it cannot start, or nil.
    @MainActor
    static func rebuild(_ app: LCAppModel, in library: OunceLibrary) -> String? {
        let urls: [URL]
        if let source = kept(app) {
            do { urls = [try dump(of: app, source: source)] } catch { return error.localizedDescription }
        } else if let f = files(of: app) { urls = f } else { return L("rebuild.error.nofiles") }
        let info = NSDictionary(contentsOfFile: (app.appInfo.bundlePath() as NSString).appendingPathComponent("Info.plist"))
        return library.build(files: urls, showFPS: (info?["DMShowFPS"] as? String) == "YES")
    }
}
