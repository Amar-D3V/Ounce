// Ounce's home screen: the host, the part of a game's app that is built ahead of time (ounce/host). One host serves
// every game: it carries every nxnative game profile and picks the game's own when it starts
// (ounce/host/universal_profile.py). It comes inside Ounce as host.zip (built by ounce/app/prepare.sh) and is unpacked
// once, in the background when Ounce opens, to Application Support/Ounce/Hosts/Universal, where the build finishes
// games' apps from it. The unpacked host carries the key of the sources it was built from (ounce/host/host_key.sh,
// .ounce-host-key in the app's copy of nxnative): a new Ounce with other sources unpacks its own again.
import Foundation

final class OunceHosts {
    static let shared = OunceHosts()

    enum State: Equatable { case unpacking, ready, failed(String) }

    static var key: String {
        let p = (Bundle.main.bundlePath as NSString).appendingPathComponent("nxnative/.ounce-host-key")
        return ((try? String(contentsOfFile: p, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The host as it comes inside the app
    private static var bundled: URL? { Bundle.main.url(forResource: "host", withExtension: "zip") }

    private var dir: URL { OuncePaths.hosts.appendingPathComponent("Universal") }
    var hostApp: URL { dir.appendingPathComponent("DmIOS.app") }
    private var marker: URL { OuncePaths.hosts.appendingPathComponent("host.unpacking") }   // ounce_ipa.py waits while it exists
    private var keyFile: URL { dir.appendingPathComponent(".key") }
    private var waiters: [(State) -> Void] = []   // on the main queue
    private var running = false

    var isReady: Bool {
        FileManager.default.fileExists(atPath: hostApp.appendingPathComponent("Info.plist").path)
            && (try? String(contentsOf: keyFile, encoding: .utf8)) == Self.key
    }

    /// Whether the host has a profile for the game (its list of title IDs, ounce-titles.txt).
    func supports(_ titleID: String) -> Bool {
        guard let list = try? String(contentsOf: hostApp.appendingPathComponent("ounce-titles.txt"), encoding: .utf8) else { return true }
        return list.split(whereSeparator: \.isNewline).contains { $0.caseInsensitiveCompare(titleID) == .orderedSame }
    }

    /// Makes sure the host is unpacked, unpacking it unless it is; `update` hears how that goes. A build waits for it.
    func ensure(titleID: String? = nil, update: @escaping (State) -> Void = { _ in }) {
        DispatchQueue.main.async { [self] in
            let report = { (s: State) in
                if s == .ready, let titleID, !self.supports(titleID) { update(.failed(L("host.error.unsupported %@", titleID))) } else { update(s) }
            }
            if isReady { report(.ready); return }
            waiters.append(report)
            if running { return }
            running = true
            unpack()
        }
    }

    private func unpack() {
        let fm = FileManager.default
        try? fm.createDirectory(at: OuncePaths.hosts, withIntermediateDirectories: true)
        fm.createFile(atPath: marker.path, contents: nil)
        let tell = { (s: State) in
            DispatchQueue.main.async { [self] in
                waiters.forEach { $0(s) }
                if s == .unpacking { return }
                waiters = []; running = false
            }
        }
        Task.detached { [self] in
            defer { try? fm.removeItem(at: marker) }
            do {
                tell(.unpacking)
                guard let zip = Self.bundled else { throw L("host.error.unpack") }
                // The hosts of earlier Ounce versions (downloaded ones, one per game, or an older universal one) go
                for old in (try? fm.contentsOfDirectory(at: OuncePaths.hosts, includingPropertiesForKeys: nil)) ?? []
                where old.lastPathComponent != marker.lastPathComponent {
                    try? fm.removeItem(at: old)
                }
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                // LiveContainer's libarchive (not Python's zipfile: a build may hold the interpreter, waiting for this host)
                let code = extract(zip.path, dir.path, Progress.discreteProgress(totalUnitCount: 100))
                guard code == 0, fm.fileExists(atPath: hostApp.appendingPathComponent("Info.plist").path) else {
                    throw L("host.error.unpack")
                }
                try Self.key.write(to: keyFile, atomically: true, encoding: .utf8)
                tell(.ready)
            } catch {
                tell(.failed(error.localizedDescription))
            }
        }
    }
}
