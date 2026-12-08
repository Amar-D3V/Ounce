// Ounce's home screen: one game's build, from its files (NSP/XCI, picked in Files) to its app in LiveContainer.
// nxnative's build script reports its stages as lines ("[3/7] rewrite · main …", "✓ [3/7] rewrite (0:38): …");
// they become the steps the home screen shows. The game's host is downloaded as soon as the script names the game.
import Foundation
import SwiftUI

final class OunceGameBuild: ObservableObject, Identifiable {
    enum State: Equatable { case running, installing, failed(String), done }

    struct Stage: Identifiable, Equatable {
        let id: String          // nxnative's stage name ("rewrite")
        var detail = ""         // its current step, or its summary once done
        var done = false
        var failed = false
        var time = ""
    }

    let id = UUID()
    @Published var state = State.running
    @Published var stages: [Stage] = []
    @Published var titleID: String?
    @Published var name: String?
    @Published var log: [String] = []
    @Published var hostState: OunceHosts.Download.State?
    @Published var icon: UIImage?
    @Published var total = 0            // the script's number of stages, once it says it
    var installedBundleID: String?

    private var lastLines: [String] = []

    /// The stage names nxnative prints, as the home screen says them.
    static func title(of stage: String) -> String {
        let key = "stage." + stage.lowercased()
            .replacingOccurrences(of: " ", with: "_")
            .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_")).inverted).joined()
        let s = L(key)
        return s == key ? stage : s
    }

    // MARK: Lines

    func take(_ raw: String) {
        let line = raw.replacingOccurrences(of: #"^\[\d\d:\d\d:\d\d\] "#, with: "", options: .regularExpression)
        DispatchQueue.main.async { [self] in
            log.append(raw)
            if log.count > 4000 { log.removeFirst(1000) }
            lastLines.append(line)
            if lastLines.count > 40 { lastLines.removeFirst() }
            parse(line)
        }
    }

    private func parse(_ line: String) {
        if let m = line.firstMatch(#"^game profile: ([0-9A-Fa-f]{16})"#) {
            titleID = m[1].uppercased()
            OunceHosts.shared.ensure(titleID: titleID) { [weak self] s in self?.hostState = s }
            return
        }
        if let m = line.firstMatch(#"^app name: (.*?); version:"#) { name = m[1]; return }
        if let m = line.firstMatch(#"^app icon: (.+)$"#), icon == nil { icon = UIImage(contentsOfFile: m[1]); return }
        guard let m = line.firstMatch(#"^(✓ |✗ )?\[(\d+)/(\d+)\] (.+)$"#) else { return }
        let mark = m[1], rest = m[4]
        total = max(total, Int(m[3]) ?? 0)
        var stageName = rest, detail = "", time = ""
        if mark.isEmpty, let p = rest.firstMatch(#"^([^:(·]+?): (.+)$"#) {
            // a progress line ("extract v1114112: 39%, 5.6/~14.4 GB, … · ETA 0:45"): the stage, and how far it is
            stageName = p[1]; detail = p[2]
        } else if let t = rest.firstMatch(#"^(.+?) \((\d+:\d\d(?::\d\d)?)\)(?::\s*(.*))?$"#) {
            stageName = t[1]; time = t[2]; detail = t[3]
        } else if let r = rest.range(of: " · ") {
            stageName = String(rest[..<r.lowerBound]); detail = String(rest[r.upperBound...])
        }
        stageName = stageName.replacingOccurrences(of: " …", with: "").trimmingCharacters(in: .whitespaces)
        detail = detail.replacingOccurrences(of: " …", with: "").trimmingCharacters(in: .whitespaces)
        // "extract v458752", "check v458752 files": the stage, without the version
        let key = stageName.replacingOccurrences(of: #" v\d+\b"#, with: "", options: .regularExpression)
        var s = stages.first(where: { $0.id == key }) ?? Stage(id: key)
        if !detail.isEmpty { s.detail = detail }
        if mark == "✓ " { s.done = true; s.time = time }
        if mark == "✗ " { s.failed = true }
        if let i = stages.firstIndex(where: { $0.id == key }) { stages[i] = s } else { stages.append(s) }
    }

    /// How far the build is, 0...1 (the stages done; the app's install is the last bit).
    var fraction: Double {
        switch state {
        case .done: return 1
        case .installing: return 0.97
        default:
            guard total > 0 else { return 0.02 }
            return min(0.95, 0.95 * Double(stages.filter(\.done).count) / Double(total))
        }
    }

    /// What the build does now, in a few words.
    var currentStep: String {
        switch state {
        case .installing: return L("build.installing")
        case .done: return L("build.done")
        case .failed: return L("build.failed")
        case .running:
            if case .downloading(let p)? = hostState, stages.allSatisfy(\.done) { return L("host.downloading %lld", Int(p * 100)) }
            guard let s = stages.last(where: { !$0.done }) ?? stages.last else { return L("build.starting") }
            return Self.title(of: s.id)
        }
    }

    var isFinished: Bool { if case .running = state { return false }; if case .installing = state { return false }; return true }

    /// The storage ran full: the build stops, and the home screen says so at once (not only in the build's details).
    private func ranFull() {
        state = .failed(L("build.space.full"))
        OunceLibrary.shared.message = L("build.space.full")
    }

    /// The reason the script stopped: its last [RED] or FAIL lines.
    var failureReason: String {
        let red = lastLines.filter { $0.contains("[RED]") || $0.hasPrefix("FAIL") || $0.contains("Error") }
        return (red.suffix(3).joined(separator: "\n")).replacingOccurrences(of: "[RED] ", with: "")
    }

    // MARK: Run

    /// Builds the game whose files are in `folder` (links to the files picked in Files), then installs it.
    func start(folder: URL, keepAccess: [URL], showFPS: Bool, installer: @escaping (URL, OunceGameBuild) async throws -> Void) {
        let fm = FileManager.default
        for d in [OuncePaths.builds, OuncePaths.built, OuncePaths.hosts] { try? fm.createDirectory(at: d, withIntermediateDirectories: true) }
        try? fm.removeItem(at: OuncePaths.built)
        try? fm.createDirectory(at: OuncePaths.built, withIntermediateDirectories: true)
        var args = [folder.path, "-k", OuncePaths.prodKeys.path, "--build-root", OuncePaths.builds.path,
                    "-o", OuncePaths.builds.path + "/", "--no-keep-extracted", "--progress", "lines",
                    "-l", OunceLanguage.preferred]
        args.append(showFPS ? "--show-fps" : "--no-show-fps")
        setenv("OUNCE_APP_OUT", OuncePaths.built.path, 1)
        setenv("OUNCE_HOSTS", OuncePaths.hosts.path, 1)
        take("ounce_build " + args.joined(separator: " "))
        OunceNative.onBuildThread { [self] in
            let code = OunceNative.runModule("ounce_build", args) { [weak self] in self?.take($0) }
            for u in keepAccess { u.stopAccessingSecurityScopedResource() }
            try? fm.removeItem(at: folder)
            DispatchQueue.main.async { [self] in
                guard code == 0 else {
                    if OunceStorage.ranFull(log) { ranFull() } else {
                        state = .failed(failureReason.isEmpty ? L("build.failed.generic") : failureReason)
                    }
                    OunceLibrary.shared.cleanUp()
                    return
                }
                let app = (try? fm.contentsOfDirectory(at: OuncePaths.built, includingPropertiesForKeys: nil))?.first { $0.pathExtension == "app" }
                guard let app else { state = .failed(L("build.failed.noapp")); return }
                state = .installing
                Task { @MainActor in
                    do {
                        try await installer(app, self)
                        self.state = .done
                    } catch {
                        if OunceStorage.ranFull(error) { self.ranFull() } else { self.state = .failed(error.localizedDescription) }
                    }
                    OunceLibrary.shared.cleanUp()
                }
            }
        }
    }
}

/// The storage a build needs, and what to say when there is too little.
enum OunceStorage {
    /// What the build needs besides the unpacked game: its shader cache and some slack (nxnative's own check, 6 GB).
    static let margin: Int64 = 6 << 30

    /// What iOS can give Ounce now, counting what it would clear from caches to make room.
    static var free: Int64 {
        let v = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return v?.volumeAvailableCapacityForImportantUsage ?? .max
    }

    /// What building these game files takes, as nxnative's script checks it when it starts: the game unpacked once
    /// (about the size of its files; the app's files are clones of it, no second copy) and the margin. NSZ and XCZ are
    /// compressed and unpack to about twice their size.
    static func needed(for files: [URL]) -> Int64 {
        let content = files.reduce(Int64(0)) { sum, u in
            let size = Int64((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            return sum + (["nsz", "xcz"].contains(u.pathExtension.lowercased()) ? size * 2 : size)
        }
        return content + margin
    }

    static func text(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }

    /// Whether the build's log says a write failed because the storage was full.
    static func ranFull(_ log: [String]) -> Bool {
        log.contains { $0.contains("No space left on device") || $0.contains("[Errno 28]") || $0.contains("ENOSPC") || $0.contains("GB free on the volume") }
    }

    static func ranFull(_ error: Error) -> Bool {
        let e = error as NSError
        if e.domain == NSCocoaErrorDomain && e.code == NSFileWriteOutOfSpaceError { return true }
        if e.domain == NSPOSIXErrorDomain && e.code == Int(ENOSPC) { return true }
        return (e.userInfo[NSUnderlyingErrorKey] as? Error).map(ranFull) ?? false
    }
}

extension String {
    /// The groups of the first match of `pattern` (0: the whole match; an unmatched group is "").
    func firstMatch(_ pattern: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: self, range: NSRange(startIndex..., in: self)) else { return nil }
        return (0..<m.numberOfRanges).map { i in
            Range(m.range(at: i), in: self).map { String(self[$0]) } ?? ""
        }
    }
}
