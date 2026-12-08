// Ounce's home screen: the host, the part of a game's app that is built ahead of time (ounce/host, GitHub Actions:
// .github/workflows/ounce-hosts.yml). One host serves every game: it carries every nxnative game profile and picks the
// game's own when it starts (ounce/host/universal_profile.py). It is downloaded once, in the background when Ounce opens.
// A host fits the nxnative sources it was built from: the release is named after their key (ounce-hosts-<key>), which
// the app carries in its copy of nxnative (.ounce-host-key, written by ounce/python/install_in_app.sh); a new Ounce with
// other sources downloads its host again.
// Source: the releases of the public repository Amar-D3V/Ounce-Hosts (no game data in them).
import Foundation

final class OunceHosts {
    static let shared = OunceHosts()

    /// The public repository whose releases hold the hosts: no sign-in or token needed to download them.
    static let repository = "Amar-D3V/Ounce-Hosts"

    final class Download {
        enum State: Equatable { case downloading(Double), unpacking, ready, failed(String) }
    }

    static var key: String {
        let p = (Bundle.main.bundlePath as NSString).appendingPathComponent("nxnative/.ounce-host-key")
        return ((try? String(contentsOfFile: p, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static let asset = "host.zip"
    private var dir: URL { OuncePaths.hosts.appendingPathComponent("Universal") }
    var hostApp: URL { dir.appendingPathComponent("DmIOS.app") }
    private var marker: URL { OuncePaths.hosts.appendingPathComponent("host.downloading") }   // ounce_ipa.py waits while it exists
    private var keyFile: URL { dir.appendingPathComponent(".key") }
    private var waiters: [(Download.State) -> Void] = []   // on the main queue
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

    /// Makes sure the host is there, downloading it unless it is; `update` hears how that goes. A build waits for it.
    func ensure(titleID: String? = nil, update: @escaping (Download.State) -> Void = { _ in }) {
        DispatchQueue.main.async { [self] in
            let report = { (s: Download.State) in
                if s == .ready, let titleID, !self.supports(titleID) { update(.failed(L("host.error.unsupported %@", titleID))) } else { update(s) }
            }
            if isReady { report(.ready); return }
            waiters.append(report)
            if running { return }
            running = true
            download()
        }
    }

    private func download() {
        let fm = FileManager.default
        try? fm.createDirectory(at: OuncePaths.hosts, withIntermediateDirectories: true)
        fm.createFile(atPath: marker.path, contents: nil)
        let tell = { (s: Download.State) in
            DispatchQueue.main.async { [self] in
                waiters.forEach { $0(s) }
                if case .downloading = s { return }
                if s == .unpacking { return }
                waiters = []; running = false
            }
        }
        Task.detached { [self] in
            defer { try? fm.removeItem(at: marker) }
            do {
                tell(.downloading(0))
                let zip = try await fetch { tell(.downloading($0)) }
                tell(.unpacking)
                // The hosts of earlier Ounce versions (one per game, or an older universal one) go
                for old in (try? fm.contentsOfDirectory(at: OuncePaths.hosts, includingPropertiesForKeys: nil)) ?? []
                where old.lastPathComponent != Self.asset && old.lastPathComponent != marker.lastPathComponent {
                    try? fm.removeItem(at: old)
                }
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                // LiveContainer's libarchive (not Python's zipfile: a build may hold the interpreter, waiting for this host)
                let code = extract(zip.path, dir.path, Progress.discreteProgress(totalUnitCount: 100))
                try? fm.removeItem(at: zip)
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

    private final class ProgressDelegate: NSObject, URLSessionDownloadDelegate {
        let progress: (Double) -> Void
        init(_ p: @escaping (Double) -> Void) { progress = p }
        func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
        func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten w: Int64, totalBytesExpectedToWrite t: Int64) {
            if t > 0 { progress(Double(w) / Double(t)) }
        }
    }

    private func fetch(progress: @escaping (Double) -> Void) async throws -> URL {
        let tag = "ounce-hosts-\(Self.key)", asset = Self.asset
        guard !Self.key.isEmpty else { throw L("host.error.nokey") }
        let request = URLRequest(url: URL(string: "https://github.com/\(Self.repository)/releases/download/\(tag)/\(asset)")!)
        let session = URLSession(configuration: .default, delegate: ProgressDelegate(progress), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (file, resp) = try await session.download(for: request)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            try? FileManager.default.removeItem(at: file)
            throw L("host.error.missing")
        }
        let dst = OuncePaths.hosts.appendingPathComponent(asset)
        try? FileManager.default.removeItem(at: dst)
        try FileManager.default.moveItem(at: file, to: dst)
        return dst
    }
}
