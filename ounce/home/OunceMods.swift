// A game's mods: folders of RomFS files that replace the game's own, in the game's Documents/mods/<mod>/. nxnative's host
// looks in the folders of DM_ROMFS_OVERLAY first (hle_fs.c); Ounce writes it to the game's Documents/env.txt with the mods
// that are switched on, as paths relative to Documents (the host's working folder, which stays valid when LiveContainer
// moves the data). The layouts a mod may come in follow NX2Apple's GameMods.swift (MIT, © seedds, jhaizhou, LNPANDY):
// <mod>/romfs, <mod>/atmosphere/contents/<title ID>/romfs, <mod>/contents/<title ID>/romfs or the folder itself. A mod
// with only exefs/ changes the game's code, which the rewritten game cannot take: it is listed, but cannot be switched on.
import Foundation
import SwiftUI
import UniformTypeIdentifiers

enum OunceMods {
    struct Mod: Identifiable, Hashable {
        let name: String
        let romfs: String?   // relative to Documents; nil for a code-only mod
        var id: String { name }
    }

    enum Failure: LocalizedError {
        case noData, running, unreadable, empty, exists(String)
        var errorDescription: String? {
            switch self {
            case .noData: return L("saves.error.none")
            case .running: return L("saves.error.running")
            case .unreadable: return L("saves.error.unreadable")
            case .empty: return L("mods.error.empty")
            case .exists(let n): return L("mods.error.exists %@", n)
            }
        }
    }

    static func folder(_ app: LCAppModel) -> URL? { OunceSaves.documents(of: app)?.appendingPathComponent("mods") }
    private static func offFile(_ app: LCAppModel) -> URL? { folder(app)?.appendingPathComponent(".off") }

    /// The mods, in name order (the first wins where two replace the same file)
    static func mods(_ app: LCAppModel) -> [Mod] {
        guard let dir = folder(app), let tid = OunceSaves.titleID(of: app) else { return [] }
        let fm = FileManager.default
        let names = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { !$0.hasPrefix(".") }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return names.compactMap { name in
            var isDir: ObjCBool = false
            let mod = dir.appendingPathComponent(name)
            guard fm.fileExists(atPath: mod.path, isDirectory: &isDir), isDir.boolValue else { return nil }
            let candidates = ["romfs", "atmosphere/contents/\(tid)/romfs", "contents/\(tid)/romfs",
                              "atmosphere/contents/\(tid.lowercased())/romfs", "contents/\(tid.lowercased())/romfs"]
            if let found = candidates.first(where: { fm.fileExists(atPath: mod.appendingPathComponent($0).path) }) {
                return Mod(name: name, romfs: "mods/\(name)/\(found)")
            }
            let top = ((try? fm.contentsOfDirectory(atPath: mod.path)) ?? []).filter { !$0.hasPrefix(".") }
            let codeOnly = top.isEmpty || top.allSatisfy { ["exefs", "atmosphere", "contents"].contains($0.lowercased()) }
            return Mod(name: name, romfs: codeOnly ? nil : "mods/\(name)")
        }
    }

    static func disabled(_ app: LCAppModel) -> Set<String> {
        guard let f = offFile(app), let s = try? String(contentsOf: f, encoding: .utf8) else { return [] }
        return Set(s.split(separator: "\n").map(String.init))
    }

    static func setOn(_ app: LCAppModel, _ mod: String, _ on: Bool) throws {
        guard let f = offFile(app) else { throw Failure.noData }
        var off = disabled(app)
        if on { off.remove(mod) } else { off.insert(mod) }
        try off.sorted().joined(separator: "\n").write(to: f, atomically: true, encoding: .utf8)
        try apply(app)
    }

    /// DM_ROMFS_OVERLAY in the game's env.txt: the mods that are on, or no line
    static func apply(_ app: LCAppModel) throws {
        guard let d = OunceSaves.documents(of: app) else { throw Failure.noData }
        let off = disabled(app)
        let paths = mods(app).filter { !off.contains($0.name) }.compactMap(\.romfs)
        try OunceCheats.setEnv(in: d, "DM_ROMFS_OVERLAY", paths.isEmpty ? nil : paths.joined(separator: ":"))
    }

    /// Adds a mod from a .zip or a folder, named after it
    static func add(_ app: LCAppModel, from source: URL) async throws {
        if app.isAppRunning { throw Failure.running }
        guard let dir = folder(app) else { throw Failure.noData }
        let fm = FileManager.default
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let name = source.deletingPathExtension().lastPathComponent.replacingOccurrences(of: ":", with: "-")
        let dest = dir.appendingPathComponent(name)
        if fm.fileExists(atPath: dest.path) { throw Failure.exists(name) }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let work = dir.appendingPathComponent(".adding-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: work) }
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: source.path, isDirectory: &isDir) else { throw Failure.unreadable }
        if isDir.boolValue {
            try fm.copyItem(at: source, to: work)
        } else {
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            let code = await Task.detached { extract(source.path, work.path, Progress.discreteProgress(totalUnitCount: 100)) }.value
            guard code == 0 else { throw Failure.unreadable }
        }
        for junk in ["__MACOSX", ".DS_Store"] { try? fm.removeItem(at: work.appendingPathComponent(junk)) }
        // A zip of the mod's folder itself: its content (unless that folder is romfs/, atmosphere/ or contents/)
        var root = work
        let top = (try? fm.contentsOfDirectory(atPath: work.path).filter { !$0.hasPrefix(".") }) ?? []
        if top.count == 1, !["romfs", "atmosphere", "contents", "exefs"].contains(top[0].lowercased()),
           fm.fileExists(atPath: work.appendingPathComponent(top[0]).path, isDirectory: &isDir), isDir.boolValue {
            root = work.appendingPathComponent(top[0])
        }
        guard !OunceSaves.files(in: root).isEmpty else { throw Failure.empty }
        try fm.moveItem(at: root, to: dest)
        try apply(app)
    }

    static func remove(_ app: LCAppModel, _ mod: String) throws {
        if app.isAppRunning { throw Failure.running }
        guard let dir = folder(app) else { throw Failure.noData }
        try FileManager.default.removeItem(at: dir.appendingPathComponent(mod))
        try apply(app)
    }
}

/// The game's mods: add them from Files, switch them on and off, remove them. They take effect at the game's next start.
struct OunceModsView: View {
    @ObservedObject var app: LCAppModel
    @State private var list: [OunceMods.Mod] = []
    @State private var off: Set<String> = []
    @State private var importing = false
    @State private var busy = false
    @State private var problem: String?

    var body: some View {
        List {
            Section {
                Button { importing = true } label: {
                    HStack {
                        Label(L("mods.add"), systemImage: "plus.circle")
                        if busy { Spacer(); ProgressView() }
                    }
                }
                .disabled(busy || OunceMods.folder(app) == nil || app.isAppRunning)
            } footer: { Text(OunceMods.folder(app) == nil ? L("saves.error.none") : L("mods.footer")) }
            if !list.isEmpty {
                Section {
                    ForEach(list) { m in
                        if m.romfs != nil {
                            Toggle(m.name, isOn: Binding(get: { !off.contains(m.name) }, set: { v in
                                do { try OunceMods.setOn(app, m.name, v) } catch { problem = error.localizedDescription }
                                reload()
                            }))
                        } else {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(m.name)
                                Text(L("mods.codeonly")).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onDelete { idx in
                        for i in idx { do { try OunceMods.remove(app, list[i].name) } catch { problem = error.localizedDescription } }
                        reload()
                    }
                } header: { Text(L("mods.list")) } footer: { Text(L("mods.list.footer")) }
            }
        }
        .navigationTitle(L("mods.title"))
        .onAppear(perform: reload)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.zip, .folder]) { r in
            guard case .success(let u) = r else { return }
            busy = true
            Task { @MainActor in
                do { try await OunceMods.add(app, from: u) } catch { problem = error.localizedDescription }
                busy = false
                reload()
            }
        }
        .alert(problem ?? "", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) { Button(L("common.ok")) { problem = nil } }
    }

    private func reload() {
        list = OunceMods.mods(app)
        off = OunceMods.disabled(app)
    }
}
