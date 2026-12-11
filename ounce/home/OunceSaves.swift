// A game's saves, exported and imported as JKSV .zip archives (the format of the Switch's save manager JKSV, also read by
// NX2Apple): the save's files at the archive's root and a .nx_save_meta.bin (86 bytes: "JKSV", version 1, the title ID
// little endian at 5, the save type at 37). nxnative's host keeps a game's saves in the game's Documents: save/ (user 1's
// account save), save_device/ (the device save of games that mount one) and save_user<N>/ (users 2 to 8; dm/host/hle_fs.c).
import Foundation

enum OunceSaves {
    static let metaName = ".nx_save_meta.bin"
    private static let accountType: UInt8 = 1   // FsSaveDataType: 1 account, 3 device
    private static let deviceType: UInt8 = 3

    enum Failure: LocalizedError {
        case noData, running, unreadable, titleMismatch(String), nothingInside
        var errorDescription: String? {
            switch self {
            case .noData: return L("saves.error.none")
            case .running: return L("saves.error.running")
            case .unreadable: return L("saves.error.unreadable")
            case .titleMismatch(let t): return L("saves.error.title %@", t)
            case .nothingInside: return L("saves.error.empty")
            }
        }
    }

    /// The game's Documents folder in its LiveContainer data container; nil before its first start.
    static func documents(of app: LCAppModel) -> URL? {
        let folder = app.uiDefaultDataFolder ?? app.appInfo.dataUUID
        guard let c = app.uiContainers.first(where: { $0.folderName == folder }) ?? app.uiContainers.first else { return nil }
        let d = c.containerURL.appendingPathComponent("Documents")
        return FileManager.default.fileExists(atPath: d.path) ? d : nil
    }

    static func titleID(of app: LCAppModel) -> String? {
        guard let id = app.appInfo.bundleIdentifier(), id.hasPrefix(OunceLibrary.gamePrefix) else { return nil }
        return String(id.dropFirst(OunceLibrary.gamePrefix.count)).uppercased()
    }

    /// Whether the game has a save to export.
    static func hasSave(_ app: LCAppModel) -> Bool {
        guard let d = documents(of: app) else { return false }
        return ["save", "save_device"].contains { !files(in: d.appendingPathComponent($0)).isEmpty }
    }

    // MARK: Export

    /// The game's account save (and its device save, if it has one) as JKSV archives in a temporary folder.
    static func export(_ app: LCAppModel) throws -> [URL] {
        guard let d = documents(of: app) else { throw Failure.noData }
        let tid = titleID(of: app) ?? "0000000000000000"
        let name = (app.appInfo.displayName() ?? tid).replacingOccurrences(of: "/", with: "-")
        let stamp = { () -> String in let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH-mm"; return f.string(from: Date()) }()
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("Saves-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        var made: [URL] = []
        for (folder, type, suffix) in [("save", accountType, ""), ("save_device", deviceType, " (device)")] {
            let src = d.appendingPathComponent(folder)
            let entries = files(in: src)
            guard !entries.isEmpty else { continue }
            let zip = out.appendingPathComponent("\(name)\(suffix) \(stamp).zip")
            var w = ZipWriter()
            for rel in entries { w.add(rel, try Data(contentsOf: src.appendingPathComponent(rel))) }
            w.add(metaName, meta(titleID: UInt64(tid, radix: 16) ?? 0, type: type))
            try w.finish().write(to: zip)
            made.append(zip)
        }
        if made.isEmpty { throw Failure.noData }
        return made
    }

    // MARK: Import

    /// Replaces the game's save with a JKSV .zip, a plain .zip of the save's files or a folder of them. The save it
    /// replaces stays beside it as save.before-import (the last one only).
    static func importSave(_ app: LCAppModel, from source: URL) async throws {
        if app.isAppRunning { throw Failure.running }
        guard let d = documents(of: app) else { throw Failure.noData }
        let fm = FileManager.default
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let work = fm.temporaryDirectory.appendingPathComponent("SaveImport-\(UUID().uuidString)")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        var root = work.appendingPathComponent("in")
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: source.path, isDirectory: &isDir) else { throw Failure.unreadable }
        if isDir.boolValue {
            try fm.copyItem(at: source, to: root)
        } else {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            let code = await Task.detached { extract(source.path, root.path, Progress.discreteProgress(totalUnitCount: 100)) }.value
            guard code == 0 else { throw Failure.unreadable }
        }
        // An archive or folder that holds one folder and nothing else (a zip of the save folder itself): its content
        let top = (try? fm.contentsOfDirectory(atPath: root.path).filter { $0 != "__MACOSX" && $0 != ".DS_Store" }) ?? []
        if top.count == 1, fm.fileExists(atPath: root.appendingPathComponent(top[0]).path, isDirectory: &isDir), isDir.boolValue {
            root = root.appendingPathComponent(top[0])
        }
        var target = "save"
        if let m = try? Data(contentsOf: root.appendingPathComponent(metaName)), m.count >= 38, m.prefix(4) == Data("JKSV".utf8) {
            let tid = (0..<8).reduce(UInt64(0)) { $0 | UInt64(m[5 + $1]) << (8 * $1) }
            if tid != 0, let mine = titleID(of: app), let own = UInt64(mine, radix: 16), tid != own {
                throw Failure.titleMismatch(String(format: "%016llX", tid))
            }
            if m[37] == deviceType { target = "save_device" }
            try? fm.removeItem(at: root.appendingPathComponent(metaName))
        }
        for junk in ["__MACOSX", ".DS_Store"] { try? fm.removeItem(at: root.appendingPathComponent(junk)) }
        guard !files(in: root).isEmpty else { throw Failure.nothingInside }
        let dest = d.appendingPathComponent(target)
        let backup = d.appendingPathComponent(target + ".before-import")
        try? fm.removeItem(at: backup)
        if fm.fileExists(atPath: dest.path) { try fm.moveItem(at: dest, to: backup) }
        do {
            try fm.copyItem(at: root, to: dest)
        } catch {
            try? fm.removeItem(at: dest)
            if fm.fileExists(atPath: backup.path) { try? fm.moveItem(at: backup, to: dest) }
            throw error
        }
    }

    // MARK: Helpers

    /// The regular files under a folder, as paths relative to it (none for a missing folder)
    static func files(in dir: URL) -> [String] {
        guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey], options: []) else { return [] }
        let base = dir.standardizedFileURL.path + "/"
        return e.compactMap { item -> String? in
            guard let u = item as? URL, (try? u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
            let p = u.standardizedFileURL.path
            return p.hasPrefix(base) ? String(p.dropFirst(base.count)) : nil
        }.sorted()
    }

    static func meta(titleID: UInt64, type: UInt8) -> Data {
        var b = [UInt8](repeating: 0, count: 86)
        for (i, c) in "JKSV".utf8.enumerated() { b[i] = c }
        b[4] = 1
        for i in 0..<8 { b[5 + i] = UInt8((titleID >> (8 * UInt64(i))) & 0xff) }
        b[37] = type
        return Data(b)
    }
}

/// A zip archive of stored (uncompressed) files: saves are small, and every unzip tool reads stored entries.
struct ZipWriter {
    private var body = Data()
    private var central = Data()
    private var count = 0

    mutating func add(_ name: String, _ data: Data) {
        let n = Data(name.utf8), crc = Self.crc32(data), offset = UInt32(body.count)
        var h = Data()
        h.u32(0x04034b50); h.u16(20); h.u16(0x0800); h.u16(0); h.u16(0); h.u16(0x21)   // version, UTF-8 names, stored, 1980-01-01
        h.u32(crc); h.u32(UInt32(data.count)); h.u32(UInt32(data.count)); h.u16(UInt16(n.count)); h.u16(0)
        body.append(h); body.append(n); body.append(data)
        var c = Data()
        c.u32(0x02014b50); c.u16(20); c.u16(20); c.u16(0x0800); c.u16(0); c.u16(0); c.u16(0x21)
        c.u32(crc); c.u32(UInt32(data.count)); c.u32(UInt32(data.count)); c.u16(UInt16(n.count)); c.u16(0); c.u16(0)
        c.u16(0); c.u16(0); c.u32(0o100644 << 16); c.u32(offset)
        central.append(c); central.append(n)
        count += 1
    }

    func finish() -> Data {
        var out = body
        out.append(central)
        var e = Data()
        e.u32(0x06054b50); e.u16(0); e.u16(0); e.u16(UInt16(count)); e.u16(UInt16(count))
        e.u32(UInt32(central.count)); e.u32(UInt32(body.count)); e.u16(0)
        out.append(e)
        return out
    }

    private static let table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func crc32(_ d: Data) -> UInt32 {
        var c: UInt32 = 0xffffffff
        d.withUnsafeBytes { for b in $0 { c = table[Int((c ^ UInt32(b)) & 0xff)] ^ (c >> 8) } }
        return c ^ 0xffffffff
    }
}

private extension Data {
    mutating func u16(_ v: UInt16) { Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) } }
    mutating func u32(_ v: UInt32) { Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) } }
}
