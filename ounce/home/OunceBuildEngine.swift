// Ounce's home screen: the build of a game's app on the device. The work is nxnative's own build script, run by the
// Python in OunceBuild.framework (ounce/app/Build), which this file opens only when a game is built.
import Foundation

private final class OunceBundleToken {}

/// Ounce's text, from its string catalog (Ounce.xcstrings, beside this file).
func L(_ key: String) -> String {
    NSLocalizedString(key, tableName: "Ounce", bundle: Bundle(for: OunceBundleToken.self), comment: "")
}

func L(_ key: String, _ args: CVarArg...) -> String {
    String(format: L(key), arguments: args)
}

/// Where Ounce keeps its own files (not shown in Files: the games' apps and data are LiveContainer's, in Documents).
enum OuncePaths {
    static let support: URL = {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Ounce")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    static var hosts: URL { support.appendingPathComponent("Hosts") }
    static var builds: URL { support.appendingPathComponent("Builds") }
    static var built: URL { support.appendingPathComponent("Built") }
    static var keys: URL { support.appendingPathComponent("Keys") }
    static var imports: URL { support.appendingPathComponent("Imports") }
    static var prodKeys: URL { keys.appendingPathComponent("prod.keys") }
    static var titleKeys: URL { keys.appendingPathComponent("title.keys") }
}

/// OunceBuild.framework's C entry point (OunceBuild.m).
enum OunceNative {
    typealias LineFn = @convention(c) (UnsafePointer<CChar>?, UnsafeMutableRawPointer?) -> Void
    typealias RunFn = @convention(c) (UnsafePointer<CChar>, UnsafePointer<UnsafePointer<CChar>?>, Int32, LineFn?, UnsafeMutableRawPointer?) -> Int32

    private static let run: RunFn? = {
        guard let dir = Bundle.main.privateFrameworksPath,
              let h = dlopen(dir + "/OunceBuild.framework/OunceBuild", RTLD_NOW | RTLD_GLOBAL),
              let s = dlsym(h, "ounce_build_run_module") else {
            NSLog("[Ounce] OunceBuild.framework does not open: %s", dlerror().map { String(cString: $0) } ?? "?")
            return nil
        }
        return unsafeBitCast(s, to: RunFn.self)
    }()

    private final class Sink {
        let line: (String) -> Void
        init(_ line: @escaping (String) -> Void) { self.line = line }
    }

    /// Runs one of the app's Python modules (`python -m module args`) on the calling thread; its output, line by line.
    static func runModule(_ module: String, _ args: [String], line: @escaping (String) -> Void) -> Int32 {
        guard let run else { line("[RED] OunceBuild.framework is missing"); return 70 }
        let sink = Unmanaged.passRetained(Sink(line))
        defer { sink.release() }
        let cArgs = args.map { strdup($0) }
        defer { cArgs.forEach { free($0) } }
        let ptrs: [UnsafePointer<CChar>?] = cArgs.map { UnsafePointer($0) }
        return ptrs.withUnsafeBufferPointer { buf in
            module.withCString { m in
                run(m, buf.baseAddress!, Int32(args.count), { text, ctx in
                    guard let text, let ctx else { return }
                    Unmanaged<Sink>.fromOpaque(ctx).takeUnretainedValue().line(String(cString: text))
                }, sink.toOpaque())
            }
        }
    }

    /// Runs `body` on a thread of its own with a large stack (Python's recursion needs more than a queue's 512 KB).
    static func onBuildThread(_ body: @escaping () -> Void) {
        let t = Thread(block: body)
        t.stackSize = 16 << 20
        t.qualityOfService = .userInitiated
        t.start()
    }
}

/// nxnative's language codes (build_ipa_from_nsp.py --language): the device's language, where a game may have it.
enum OunceLanguage {
    static let supported = ["ja", "fr", "de", "es", "it", "nl", "pt", "ru", "ko", "zh-Hans", "zh-Hant", "en-GB", "fr-CA", "es-419", "pt-BR", "pl", "th", "en-US"]

    static var preferred: String {
        for id in Locale.preferredLanguages {
            let l = Locale(identifier: id)
            let lang = l.language.languageCode?.identifier ?? ""
            let region = l.region?.identifier ?? ""
            let script = l.language.script?.identifier ?? ""
            let candidates: [String]
            switch lang {
            case "zh": candidates = [script == "Hant" || ["TW", "HK", "MO"].contains(region) ? "zh-Hant" : "zh-Hans"]
            case "en": candidates = [region == "US" || region.isEmpty ? "en-US" : "en-GB"]
            case "fr": candidates = [region == "CA" ? "fr-CA" : "fr"]
            case "es": candidates = [region == "ES" || region.isEmpty ? "es" : "es-419"]
            case "pt": candidates = [region == "BR" ? "pt-BR" : "pt"]
            default: candidates = [lang]
            }
            if let c = candidates.first(where: supported.contains) { return c }
        }
        return "en-US"
    }
}
