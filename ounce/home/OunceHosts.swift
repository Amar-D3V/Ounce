// Ounce's home screen: a game's host, the part of its app that is built ahead of time per game (ounce/host, GitHub
// Actions: .github/workflows/ounce-hosts.yml), downloaded when the game is first built on this device.
// A host fits the nxnative sources it was built from: the release is named after their key (ounce-hosts-<key>), which
// the app carries in its copy of nxnative (.ounce-host-key, written by ounce/python/install_in_app.sh).
// Source: a GitHub repository's releases, public, or private with a token (Settings).
import Foundation

final class OunceHosts {
    static let shared = OunceHosts()

    enum Source {
        static var repository: String {
            get { UserDefaults.standard.string(forKey: "OunceHostRepository") ?? "Amar-D3V/Ounce" }
            set { UserDefaults.standard.set(newValue, forKey: "OunceHostRepository") }
        }
        /// A GitHub token that can read the repository's releases (a private repository), in the keychain.
        static var token: String? {
            get {
                var item: CFTypeRef?
                let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "dev.ounce-nx.hosts",
                                        kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
                guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let d = item as? Data else { return nil }
                return String(data: d, encoding: .utf8)
            }
            set {
                let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "dev.ounce-nx.hosts"]
                SecItemDelete(q as CFDictionary)
                if let newValue, !newValue.isEmpty {
                    var a = q; a[kSecValueData as String] = Data(newValue.utf8)
                    SecItemAdd(a as CFDictionary, nil)
                }
            }
        }
    }

    final class Download {
        enum State: Equatable { case downloading(Double), unpacking, ready, failed(String) }
    }

    static var key: String {
        let p = (Bundle.main.bundlePath as NSString).appendingPathComponent("nxnative/.ounce-host-key")
        return ((try? String(contentsOfFile: p, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func hostApp(_ titleID: String) -> URL { OuncePaths.hosts.appendingPathComponent(titleID).appendingPathComponent("DmIOS.app") }
    private func marker(_ titleID: String) -> URL { OuncePaths.hosts.appendingPathComponent("\(titleID).downloading") }
    private func keyFile(_ titleID: String) -> URL { OuncePaths.hosts.appendingPathComponent(titleID).appendingPathComponent(".key") }

    func isReady(_ titleID: String) -> Bool {
        FileManager.default.fileExists(atPath: hostApp(titleID).appendingPathComponent("Info.plist").path)
            && (try? String(contentsOf: keyFile(titleID), encoding: .utf8)) == Self.key
    }

    /// Makes sure the host of `titleID` is there: downloads it unless it is. The build waits for it
    /// (ounce_ipa.py waits while <title ID>.downloading exists).
    func ensure(titleID: String, update: @escaping (Download.State) -> Void) {
        if isReady(titleID) { DispatchQueue.main.async { update(.ready) }; return }
        let fm = FileManager.default
        try? fm.createDirectory(at: OuncePaths.hosts, withIntermediateDirectories: true)
        fm.createFile(atPath: marker(titleID).path, contents: nil)
        let main = { (s: Download.State) in DispatchQueue.main.async { update(s) } }
        Task.detached { [self] in
            defer { try? fm.removeItem(at: marker(titleID)) }
            do {
                main(.downloading(0))
                let zip = try await fetch(titleID: titleID) { main(.downloading($0)) }
                main(.unpacking)
                let dir = OuncePaths.hosts.appendingPathComponent(titleID)
                try? fm.removeItem(at: dir)
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                // LiveContainer's libarchive (not Python's zipfile: a build may hold the interpreter, waiting for this host)
                let code = extract(zip.path, dir.path, Progress.discreteProgress(totalUnitCount: 100))
                try? fm.removeItem(at: zip)
                guard code == 0, fm.fileExists(atPath: hostApp(titleID).appendingPathComponent("Info.plist").path) else {
                    throw L("host.error.unpack")
                }
                try Self.key.write(to: keyFile(titleID), atomically: true, encoding: .utf8)
                main(.ready)
            } catch {
                main(.failed(error.localizedDescription))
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

    private func fetch(titleID: String, progress: @escaping (Double) -> Void) async throws -> URL {
        let tag = "ounce-hosts-\(Self.key)", asset = "host-\(titleID).zip"
        guard !Self.key.isEmpty else { throw L("host.error.nokey") }
        var request: URLRequest
        if let token = Source.token {
            // A private repository: the asset through the API
            var r = URLRequest(url: URL(string: "https://api.github.com/repos/\(Source.repository)/releases/tags/\(tag)")!)
            r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            r.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let (data, resp) = try await URLSession.shared.data(for: r)
            guard (resp as? HTTPURLResponse)?.statusCode == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let assets = json["assets"] as? [[String: Any]],
                  let a = assets.first(where: { $0["name"] as? String == asset }), let url = a["url"] as? String else {
                throw L("host.error.missing", titleID)
            }
            request = URLRequest(url: URL(string: url)!)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        } else {
            request = URLRequest(url: URL(string: "https://github.com/\(Source.repository)/releases/download/\(tag)/\(asset)")!)
        }
        let session = URLSession(configuration: .default, delegate: ProgressDelegate(progress), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (file, resp) = try await session.download(for: request)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            try? FileManager.default.removeItem(at: file)
            throw L("host.error.missing", titleID)
        }
        let dst = OuncePaths.hosts.appendingPathComponent(asset)
        try? FileManager.default.removeItem(at: dst)
        try FileManager.default.moveItem(at: file, to: dst)
        return dst
    }
}
