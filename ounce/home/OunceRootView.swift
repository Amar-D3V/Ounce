// Ounce's home screen over LiveContainer: LiveContainer's own views stay underneath, out of sight (they keep doing their
// checks, open its links and show its alerts); Ounce shows only its own screens.
import SwiftUI

struct OunceRootView: View {
    @StateObject private var library = OunceLibrary.shared
    @State private var showsSetup = OunceSetupView.isDue

    var body: some View {
        ZStack {
            LCTabView()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            OunceHomeView()
                .zIndex(1)
        }
        .environmentObject(library)
        .fullScreenCover(isPresented: $showsSetup) { OunceSetupView(step: .welcome).environmentObject(library) }
        .task {
            library.adopt()
            library.cleanUp()   // what earlier builds left behind
            if !library.hasCertificate { _ = OunceCertificates.takeFromKeychain() }
            OunceHosts.shared.ensure()   // the host for every game unpacked, in the background, so the first build need not wait
            library.runAutomation()
        }
        .onOpenURL { url in
            // A store handing over its certificate (OunceCertificates.request)
            if url.scheme?.lowercased() == "ounce-nx", let e = OunceCertificates.handle(url) { library.message = e }
        }
    }
}

extension OunceLibrary {
    /// For tests on a device: `--ounce-build <file> …` (paths in the app's container) builds and installs a game
    /// as the home screen's Add button would.
    func runAutomation() {
        let args = ProcessInfo.processInfo.arguments
        // `--ounce-pair`: starts pairing this iPhone with Ounce, as the settings' button does
        if args.contains("--ounce-pair") { OuncePairing.shared.start() }
        // `--ounce-check-device [address]`: connects to the iPhone's services as the refresh does, and logs the result
        if let i = args.firstIndex(of: "--ounce-check-device") {
            if i + 1 < args.count, !args[i + 1].hasPrefix("--") { OunceDevice.host = args[i + 1] }
            DispatchQueue.global().async { NSLog("[Ounce] device check %@: %@", OunceDevice.host, String(describing: OunceDevice.install([]))) }
        }
        guard let i = args.firstIndex(of: "--ounce-build"), !OunceLibrary.automationRan else { return }
        OunceLibrary.automationRan = true
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        var files: [URL] = []
        for a in args[(i + 1)...] {
            if a.hasPrefix("--") { break }
            let u = a.hasPrefix("/") ? URL(fileURLWithPath: a) : docs.appendingPathComponent(a)
            var dir: ObjCBool = false
            if FileManager.default.fileExists(atPath: u.path, isDirectory: &dir), dir.boolValue {
                files += (try? FileManager.default.contentsOfDirectory(at: u, includingPropertiesForKeys: nil)) ?? []
            } else {
                files.append(u)
            }
        }
        build(files: files, showFPS: OunceSettings.showFPS)
    }
    static var automationRan = false
}

/// Ounce's own settings.
enum OunceSettings {
    static var showFPS: Bool {
        get { UserDefaults.standard.object(forKey: "OunceShowFPS") as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: "OunceShowFPS") }
    }
    /// Experimental: the shader translator and SPIRV-Cross run on every core at once instead of one shader after another
    static var parallelTools: Bool {
        get { UserDefaults.standard.bool(forKey: "OunceParallelTools") }
        set { UserDefaults.standard.set(newValue, forKey: "OunceParallelTools") }
    }
}
