// Ounce's home screen: one game's build, from its files (NSP/XCI, picked in Files) to its app in LiveContainer.
// nxnative's build script reports its stages as JSON events (--progress json: a stage, its step, how far it is, its end);
// they become the steps and the progress bar the home screen shows. Its messages ("game profile: …", "[RED] …") are
// read as lines. The game's host is downloaded as soon as the script names the game.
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
        var fraction: Double?   // how far the stage is, when its work can be counted
        var count = ""          // what it has done of what ("5.6 GB of 14.4 GB")
        var eta: Double?        // seconds left in the stage, by the script's estimate
        var started = Date()
    }

    let id = UUID()
    @Published var state = State.running {
        didSet {
            guard isFinished, finished == nil else { return }
            finished = Date()
            saveLog()
            DispatchQueue.main.async { Self.keepAwake() }
        }
    }
    @Published var stages: [Stage] = []
    @Published var titleID: String?
    @Published var name: String?
    @Published var log: [String] = []
    @Published var hostState: OunceHosts.Download.State?
    @Published var icon: UIImage?
    @Published var total = 0            // the script's number of stages, once it says it
    let started = Date()
    @Published var finished: Date?
    var installedBundleID: String?
    private var shown = 0.0             // the fraction shown last: the bar never goes back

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
        if raw.hasPrefix("{"), let data = raw.data(using: .utf8),
           let ev = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let kind = ev["ev"] as? String {
            DispatchQueue.main.async { [self] in event(kind, ev) }
            return
        }
        let line = raw.replacingOccurrences(of: #"^\[\d\d:\d\d:\d\d\] "#, with: "", options: .regularExpression)
        DispatchQueue.main.async { [self] in
            log.append(raw)
            if log.count > 4000 { log.removeFirst(1000) }
            lastLines.append(line)
            if lastLines.count > 40 { lastLines.removeFirst() }
            parse(line)
        }
    }

    /// One of the script's JSON events (build_ipa_from_nsp.py, class Progress).
    private func event(_ kind: String, _ ev: [String: Any]) {
        let name = ev["name"] as? String ?? ""
        let key = name.replacingOccurrences(of: #" v\d+\b"#, with: "", options: .regularExpression)   // "extract v458752": the stage, without the version
        func update(_ change: (inout Stage) -> Void) {
            guard let i = stages.lastIndex(where: { $0.id == key }) else { return }
            change(&stages[i])
        }
        switch kind {
        case "stage":
            total = max(total, ev["n"] as? Int ?? 0)
            let step = ev["step"] as? String ?? ""
            appendLog("[\(ev["k"] as? Int ?? 0)/\(total)] \(name)" + (step.isEmpty ? "" : " · \(step)") + " …")
            if let i = stages.firstIndex(where: { $0.id == key }) {   // a stage that comes again (a second version's extraction)
                var s = stages.remove(at: i)
                s.done = false; s.failed = false; s.fraction = nil; s.count = ""; s.eta = nil; s.detail = step; s.started = Date()
                stages.append(s)
            } else {
                stages.append(Stage(id: key, detail: step))
            }
        case "step":
            let step = ev["step"] as? String ?? ""
            update { $0.detail = step; $0.fraction = nil; $0.count = ""; $0.eta = nil }
        case "progress":
            let frac = ev["frac"] as? Double, eta = ev["eta"] as? Double
            let text = Self.count(done: ev["done"] as? Double, total: ev["total"] as? Double, unit: ev["unit"] as? String ?? "", estimate: ev["est"] as? Bool ?? false)
            let step = ev["step"] as? String ?? ""
            update { s in
                s.fraction = frac; s.eta = eta; s.count = text
                if !step.isEmpty { s.detail = step }
            }
        case "stage_end":
            let ok = ev["ok"] as? Bool ?? true, summary = ev["summary"] as? String ?? ""
            let time = Self.clock(ev["elapsed"] as? Double ?? 0)
            appendLog("\(ok ? "✓" : "✗") [\(ev["k"] as? Int ?? 0)/\(total)] \(name) (\(time))" + (summary.isEmpty ? "" : ": \(summary)"))
            update { s in
                s.done = ok; s.failed = !ok; s.time = time; s.fraction = ok ? 1 : s.fraction; s.eta = nil; s.count = ""
                if !summary.isEmpty { s.detail = summary }
            }
        case "say":
            for raw in (ev["msg"] as? String ?? "").components(separatedBy: "\n") where !raw.isEmpty {
                appendLog(raw)
                let line = raw.replacingOccurrences(of: #"^\[\d\d:\d\d:\d\d\] "#, with: "", options: .regularExpression)
                lastLines.append(line)
                if lastLines.count > 40 { lastLines.removeFirst() }
                parse(line)
            }
        case "game":
            if let n = ev["name"] as? String, !n.isEmpty { self.name = n }
            if icon == nil, let path = ev["icon"] as? String { icon = UIImage(contentsOfFile: path) }
        default:
            break
        }
    }

    private func appendLog(_ line: String) {
        log.append(line)
        if log.count > 4000 { log.removeFirst(1000) }
    }

    static func count(done: Double?, total: Double?, unit: String, estimate: Bool) -> String {
        guard let done else { return "" }
        if unit == "‰" { return "" }   // an estimate per mille (the rewrite): the bar alone says it
        let approx = estimate ? "~" : ""
        if unit == "B" {
            let d = ByteCountFormatter.string(fromByteCount: Int64(done), countStyle: .file)
            guard let total else { return d }
            return L("build.count %@ %@", d, approx + ByteCountFormatter.string(fromByteCount: Int64(total), countStyle: .file))
        }
        let d = Int(done).formatted()
        let t = total.map { approx + Int($0).formatted() }
        return [t.map { L("build.count %@ %@", d, $0) } ?? d, unit].filter { !$0.isEmpty }.joined(separator: " ")
    }

    static func clock(_ seconds: Double) -> String {
        let s = max(0, Int(seconds)), h = s / 3600, m = s / 60 % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s % 60) : String(format: "%d:%02d", m, s % 60)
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

    /// About how long a stage takes, relative to the others (BotW on an iPhone 15 Pro): the share of the bar it gets.
    static func weight(of stage: String) -> Double {
        let s = stage.lowercased()
        if s.hasPrefix("extract") { return 8 }
        if s.hasPrefix("check") { return 2 }
        if s.hasPrefix("rewrite") { return 20 }
        if s.hasPrefix("shader split") { return 20 }
        if s.contains("shaders") { return 30 }
        if s.contains("app build") || s.contains("ipa") { return 4 }
        return 5
    }

    /// How far a stage is: the script's count where it has one, else a share that grows with its time and slows down
    /// (it never stands still, and never reaches the end before the stage does).
    private func progress(of s: Stage, at now: Date) -> Double {
        if s.done { return 1 }
        if let f = s.fraction { return min(max(f, 0), 0.99) }
        let expected = Self.weight(of: s.id) * 20   // seconds
        return 0.85 * (1 - exp(-now.timeIntervalSince(s.started) / expected))
    }

    /// How far the build is, 0...1: the stages by their weights (the ones the script has not started yet at the usual
    /// weight), the install the last bit. It only goes forward.
    func fraction(at now: Date = Date()) -> Double {
        switch state {
        case .done: return 1
        case .installing: shown = max(shown, 0.97); return shown
        case .failed: return shown
        case .running: break
        }
        let seen = stages.reduce(0.0) { $0 + Self.weight(of: $1.id) }
        let all = seen + Double(max(0, total - stages.count)) * 8
        guard all > 0 else { return 0.01 }
        let done = stages.reduce(0.0) { $0 + Self.weight(of: $1.id) * progress(of: $1, at: now) }
        shown = max(shown, min(0.96, 0.96 * done / all))
        return shown
    }

    var fraction: Double { fraction() }

    /// About how long the build has left, from how fast it went so far (nil at the start, when that says nothing yet).
    func remaining(at now: Date = Date()) -> Double? {
        let f = fraction(at: now), t = now.timeIntervalSince(started)
        guard case .running = state, f > 0.05, t > 60 else { return nil }
        return t * (1 - f) / f
    }

    /// The stage at work now.
    var currentStage: Stage? { stages.last(where: { !$0.done && !$0.failed }) }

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

    /// The build's log, kept after it (Application Support/Ounce/Logs, the last 10 builds): where its time went.
    private func saveLog() {
        let fm = FileManager.default, dir = OuncePaths.support.appendingPathComponent("Logs")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter().string(from: started).replacingOccurrences(of: ":", with: "-")
        let text = log.joined(separator: "\n") + "\n"
        try? text.write(to: dir.appendingPathComponent("\(stamp)-\(titleID ?? "build").log"), atomically: true, encoding: .utf8)
        let old = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []).sorted { $0.lastPathComponent > $1.lastPathComponent }
        for u in old.dropFirst(10) { try? fm.removeItem(at: u) }
    }

    /// Keeps the screen on while a build runs: iOS stops an app it puts away, and with it the build.
    static func keepAwake() {
        UIApplication.shared.isIdleTimerDisabled = OunceLibrary.shared.builds.contains { !$0.isFinished }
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
                    "-o", OuncePaths.builds.path + "/", "--no-keep-extracted", "--progress", "json",
                    "-l", OunceLanguage.preferred]
        args.append(showFPS ? "--show-fps" : "--no-show-fps")
        setenv("OUNCE_APP_OUT", OuncePaths.built.path, 1)
        setenv("OUNCE_HOSTS", OuncePaths.hosts.path, 1)
        take("ounce_build " + args.joined(separator: " "))
        DispatchQueue.main.async { Self.keepAwake() }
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
