// A game's cheats: Atmosphère-format .txt files that nxnative's host applies (dm/host/hle_cheats.c), loaded from the
// cheats folder by the main module's build ID. Ounce fetches them from the switch-cheats-db collection (the cheat sites'
// files gathered per title ID: {build ID: {"[Name]": "[Name]\ncode…"}}), points the game to the folder with DM_CHEATS in
// its Documents/env.txt (nxnative's iOS app reads it at launch; the game runs in Documents, so the path is relative), and
// turns cheats on and off through <build>.enabled, one name per line, which the host also follows while the game runs.
// Cheats that write the game's code (rather than its data) are not applied on the iPhone, as with nxnative's own iOS app.
import Foundation
import SwiftUI

enum OunceCheats {
    static let folder = "cheats"
    static let sources = [
        "https://raw.githubusercontent.com/HamletDuFromage/switch-cheats-db/master/cheats/%@.json",
        "https://raw.githubusercontent.com/HamletDuFromage/switch-cheats-db/master/cheats_gbatemp/%@.json",
        "https://raw.githubusercontent.com/HamletDuFromage/switch-cheats-db/master/cheats_gfx/%@.json",
    ]

    enum Failure: LocalizedError {
        case noData, noBuild, noneOnline, network(String)
        var errorDescription: String? {
            switch self {
            case .noData: return L("saves.error.none")
            case .noBuild: return L("cheats.error.build")
            case .noneOnline: return L("cheats.error.none")
            case .network(let m): return L("cheats.error.network %@", m)
            }
        }
    }

    struct Cheat: Identifiable, Equatable {
        let key: String      // its key in <build>.enabled: the name, "Name #2" for a second entry of that name
        let master: Bool     // {Master} entries always run
        var id: String { key }
    }

    /// The first 16 hex digits of the main module's build ID, from the game's dm/main.fixups.tsv ("# BUILD_ID <hex>")
    static func buildID(of app: LCAppModel) -> String? {
        let f = URL(fileURLWithPath: app.appInfo.bundlePath()).appendingPathComponent("dm/main.fixups.tsv")
        guard let text = try? String(contentsOf: f, encoding: .utf8) else { return nil }
        for line in text.split(separator: "\n") where line.hasPrefix("# BUILD_ID") {
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            if parts.count >= 3, parts[2].count >= 16 { return String(parts[2].prefix(16)).uppercased() }
        }
        return nil
    }

    static func cheatFile(_ app: LCAppModel) -> URL? {
        guard let d = OunceSaves.documents(of: app), let b = buildID(of: app) else { return nil }
        return d.appendingPathComponent(folder).appendingPathComponent(b + ".txt")
    }

    /// The cheats of the game's file, in file order
    static func cheats(_ app: LCAppModel) -> [Cheat] {
        guard let f = cheatFile(app), let text = try? String(contentsOf: f, encoding: .utf8) else { return [] }
        var seen: [String: Int] = [:]
        var out: [Cheat] = []
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            let master = line.hasPrefix("{") && line.hasSuffix("}")
            guard master || (line.hasPrefix("[") && line.hasSuffix("]")) else { continue }
            let name = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
            if name.hasPrefix("--Section") { continue }   // EdiZon's section markers are labels
            let n = (seen[name] ?? 0) + 1
            seen[name] = n
            out.append(Cheat(key: n == 1 ? name : "\(name) #\(n)", master: master))
        }
        return out
    }

    static func enabled(_ app: LCAppModel) -> Set<String> {
        guard let f = cheatFile(app)?.deletingPathExtension().appendingPathExtension("enabled"),
              let text = try? String(contentsOf: f, encoding: .utf8) else { return [] }
        return Set(text.split(separator: "\n").map { String($0) }.filter { !$0.isEmpty })
    }

    static func setEnabled(_ app: LCAppModel, _ keys: Set<String>, order: [Cheat]) {
        guard let f = cheatFile(app)?.deletingPathExtension().appendingPathExtension("enabled") else { return }
        let lines = order.filter { keys.contains($0.key) && !$0.master }.map(\.key)
        try? (lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")).write(to: f, atomically: true, encoding: .utf8)
    }

    /// Fetches the game's cheats for its build from every source, merges them (the first source's entry of a name wins)
    /// and writes the cheats file; turns the folder on in the game's env.txt. Returns how many cheats it has.
    static func fetch(_ app: LCAppModel) async throws -> Int {
        guard let d = OunceSaves.documents(of: app) else { throw Failure.noData }
        guard let tid = OunceSaves.titleID(of: app), let bid = buildID(of: app) else { throw Failure.noBuild }
        var names = Set<String>()
        var text = ""
        var lastError: String?
        for src in sources {
            guard let url = URL(string: String(format: src, tid)) else { continue }
            do {
                let (data, resp) = try await URLSession.shared.data(from: url)
                guard (resp as? HTTPURLResponse)?.statusCode == 200,
                      let doc = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let build = doc.first(where: { $0.key.uppercased() == bid })?.value as? [String: String] else { continue }
                for (name, body) in build.sorted(by: { $0.key < $1.key }) where names.insert(name).inserted {
                    text += body.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n"
                }
            } catch {
                lastError = error.localizedDescription
            }
        }
        if text.isEmpty { throw lastError.map { Failure.network($0) } ?? Failure.noneOnline }
        let dir = d.appendingPathComponent(folder)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try text.write(to: dir.appendingPathComponent(bid + ".txt"), atomically: true, encoding: .utf8)
        try setEnv(in: d, "DM_CHEATS", folder)
        return cheats(app).filter { !$0.master }.count
    }

    /// Sets KEY=value in Documents/env.txt, keeping its other lines
    static func setEnv(in documents: URL, _ key: String, _ value: String?) throws {
        let f = documents.appendingPathComponent("env.txt")
        var lines = ((try? String(contentsOf: f, encoding: .utf8)) ?? "").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        lines.removeAll { $0.trimmingCharacters(in: .whitespaces).hasPrefix(key + "=") }
        while lines.last == "" { lines.removeLast() }
        if let value { lines.append("\(key)=\(value)") }
        try (lines.joined(separator: "\n") + "\n").write(to: f, atomically: true, encoding: .utf8)
    }
}

/// The game's cheats: load them from the internet, switch them on and off (also while the game runs).
struct OunceCheatsView: View {
    @ObservedObject var app: LCAppModel
    @State private var list: [OunceCheats.Cheat] = []
    @State private var on: Set<String> = []
    @State private var busy = false
    @State private var problem: String?

    var body: some View {
        List {
            Section {
                Button {
                    busy = true
                    Task { @MainActor in
                        do { _ = try await OunceCheats.fetch(app) } catch { problem = error.localizedDescription }
                        reload()
                        busy = false
                    }
                } label: {
                    HStack {
                        Label(L(list.isEmpty ? "cheats.fetch" : "cheats.refetch"), systemImage: "arrow.down.circle")
                        if busy { Spacer(); ProgressView() }
                    }
                }
                .disabled(busy || OunceSaves.documents(of: app) == nil)
            } footer: {
                Text(OunceSaves.documents(of: app) == nil ? L("saves.error.none") : L("cheats.footer %@", OunceCheats.buildID(of: app) ?? "?"))
            }
            if !list.isEmpty {
                Section {
                    ForEach(list.filter { !$0.master }) { c in
                        Toggle(c.key, isOn: Binding(get: { on.contains(c.key) }, set: { v in
                            if v { on.insert(c.key) } else { on.remove(c.key) }
                            OunceCheats.setEnabled(app, on, order: list)
                        }))
                    }
                } header: { Text(L("cheats.list")) } footer: { Text(L("cheats.list.footer")) }
            }
        }
        .navigationTitle(L("cheats.title"))
        .onAppear(perform: reload)
        .alert(problem ?? "", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) { Button(L("common.ok")) { problem = nil } }
    }

    private func reload() {
        list = OunceCheats.cheats(app)
        on = OunceCheats.enabled(app)
    }
}
