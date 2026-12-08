// Ounce's setup: what a game needs before it can start, in one place. The signature (the certificate LiveContainer
// signs games with, OunceCertificates.swift) and the pairing of this iPhone with Ounce (OunceDevice.swift), with which
// Ounce installs the profile for that certificate itself and refreshes itself and the games every week. It opens on
// the first start; what was skipped there, the home screen's banner opens again, at the step still to do.
import SwiftUI

struct OunceSetupView: View {
    enum Step: Int, CaseIterable { case welcome, signature, pairing, done }

    /// The setup on the first start: until it has been gone through or skipped once.
    static var isDue: Bool {
        !UserDefaults.standard.bool(forKey: "OunceSetupSeen") && (!OunceLibrary.shared.hasCertificate || !OunceDevice.hasPairing)
    }

    static func markSeen() { UserDefaults.standard.set(true, forKey: "OunceSetupSeen") }

    /// What is left to set up, as the home screen's banner offers it (nil: nothing).
    static var nextStep: Step? {
        if !OunceLibrary.shared.hasCertificate { return .signature }
        if !OunceDevice.hasPairing { return .pairing }
        return nil
    }

    @State var step: Step
    /// Opened from the home screen for what is left: no welcome, and it closes when that is done.
    var fromHome = false
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: OunceLibrary

    var body: some View {
        ZStack {
            OunceTheme.ground.ignoresSafeArea()
            VStack(spacing: 0) {
                header
                Group {
                    switch step {
                    case .welcome: OunceSetupWelcome()
                    case .signature: OunceSetupSignature()
                    case .pairing: OunceSetupPairing()
                    case .done: OunceSetupDone()
                    }
                }
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                        removal: .move(edge: .leading).combined(with: .opacity)))
                .id(step)
                footer
            }
        }
        .animation(.spring(response: 0.45, dampingFraction: 0.88), value: step)
        .onChange(of: library.hasCertificate) { _, has in
            if has, step == .signature { DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { next() } }
        }
        .onReceive(OuncePairing.shared.$state) { s in
            if s == .done, step == .pairing { DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { next() } }
        }
        .interactiveDismissDisabled(step != .done && !fromHome)
    }

    // MARK: Frame

    private var shownSteps: [Step] { [.signature, .pairing] }

    private var header: some View {
        HStack {
            if step != .welcome && step != .done {
                HStack(spacing: 6) {
                    ForEach(shownSteps, id: \.self) { s in
                        Capsule()
                            .fill(s.rawValue <= step.rawValue ? OunceTheme.accent : Color.primary.opacity(0.15))
                            .frame(width: s == step ? 26 : 8, height: 8)
                    }
                }
            }
            Spacer()
            if fromHome {
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.body.weight(.semibold)).padding(10)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel(L("common.cancel"))
            }
        }
        .padding(.horizontal, 22).padding(.top, 14).frame(height: 52)
    }

    private var footer: some View {
        VStack(spacing: 10) {
            if let title = primaryTitle {
                Button(action: primary) {
                    Text(title).font(.headline).frame(maxWidth: .infinity).padding(.vertical, 16)
                        .background(Capsule().fill(OunceTheme.accent))
                        .foregroundStyle(.white)
                }
                .buttonStyle(OuncePressStyle())
            } else {
                Button(L("setup.later")) { next() }
                    .font(.body.weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 14)
            }
        }
        .frame(maxWidth: 560)
        .padding(.horizontal, 24).padding(.bottom, 18)
    }

    /// The big button: on a step still to do there is none, only "Later" (the page has its own buttons).
    private var primaryTitle: String? {
        switch step {
        case .welcome: return L("setup.start")
        case .signature, .pairing: return isComplete(step) ? L("setup.next") : nil
        case .done: return L("setup.done.go")
        }
    }

    private func isComplete(_ s: Step) -> Bool {
        switch s {
        case .signature: return library.hasCertificate
        case .pairing: return OunceDevice.hasPairing
        default: return true
        }
    }

    private func primary() {
        if step == .done { finish() } else { next() }
    }

    private func next() {
        if fromHome {
            // From the banner: on to what is still missing, else back to the library
            if step == .signature, !OunceDevice.hasPairing { step = .pairing } else { finish() }
            return
        }
        guard let n = Step(rawValue: step.rawValue + 1) else { finish(); return }
        step = n
    }

    private func finish() {
        Self.markSeen()
        dismiss()
    }
}

extension OunceSetupView.Step: Identifiable { var id: Int { rawValue } }

// MARK: - Pages

private struct OunceSetupPage<Content: View>: View {
    let symbol: String
    let title: String
    let text: String
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Image(systemName: symbol)
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(OunceTheme.accent)
                    .frame(width: 68, height: 68)
                    .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(OunceTheme.accent.opacity(0.14)))
                Text(title).font(.system(size: 30, weight: .bold, design: .rounded))
                Text(text).font(.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                content
            }
            .padding(.horizontal, 24).padding(.top, 8).padding(.bottom, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

/// A card of the setup: a group of choices or of steps.
private struct OunceSetupCard<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
    }
}

private struct OunceSetupChoice: View {
    let symbol: String
    let title: String
    let text: String
    var prominent = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: symbol).font(.title3).frame(width: 30)
                    .foregroundStyle(prominent ? OunceTheme.accent : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body.weight(prominent ? .semibold : .regular)).foregroundStyle(.primary)
                    Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A done step: a green check and what it says.
private struct OunceSetupStatus: View {
    let ok: Bool
    let text: String
    var body: some View {
        Label {
            Text(text).font(.subheadline.weight(.medium))
        } icon: {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(ok ? .green : .orange)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill((ok ? Color.green : Color.orange).opacity(0.12)))
    }
}

private struct OunceSetupWelcome: View {
    var body: some View {
        VStack(spacing: 22) {
            Spacer()
            OunceMark().frame(width: 110, height: 110)
            Text("Ounce").font(.system(size: 44, weight: .heavy, design: .rounded))
            Text(L("setup.welcome.text"))
                .font(.title3).multilineTextAlignment(.center).foregroundStyle(.secondary)
                .padding(.horizontal, 32)
            VStack(alignment: .leading, spacing: 14) {
                point("signature", L("setup.welcome.signature"))
                point("iphone.radiowaves.left.and.right", L("setup.welcome.pairing"))
            }
            .padding(.top, 10).padding(.horizontal, 36)
            Spacer()
        }
    }

    private func point(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol).font(.title3).foregroundStyle(OunceTheme.accent).frame(width: 30)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct OunceSetupSignature: View {
    @EnvironmentObject private var library: OunceLibrary
    @State private var importing = false
    @State private var signingIn = false

    var body: some View {
        OunceSetupPage(symbol: "signature", title: L("certificate.setup.title"), text: L("setup.signature.text")) {
            if library.hasCertificate {
                OunceSetupStatus(ok: true, text: L("add.certificate.ok"))
            } else {
                OunceSetupCard {
                    OunceSetupChoice(symbol: "person.badge.key.fill", title: L("certificate.setup.signin"),
                                     text: L("certificate.setup.signin.footer"), prominent: true) { signingIn = true }
                    ForEach(OunceCertificates.stores) { s in
                        Divider().padding(.leading, 60)
                        OunceSetupChoice(symbol: "arrow.down.app.fill", title: L("certificate.setup.store %@", s.name),
                                         text: L("certificate.setup.store.footer")) { OunceCertificates.request(from: s) }
                    }
                    Divider().padding(.leading, 60)
                    OunceSetupChoice(symbol: "doc.badge.plus", title: L("settings.certificate.import"),
                                     text: L("settings.certificate.footer")) { importing = true }
                }
                .ounceCertificateImporter(isPresented: $importing) {}
            }
        }
        .sheet(isPresented: $signingIn) { OunceSignInView() }
    }
}

private struct OunceSetupPairing: View {
    @ObservedObject private var pairing = OuncePairing.shared
    @State private var importing = false
    @State private var problem: String?
    @State private var paired = OunceDevice.hasPairing

    var body: some View {
        OunceSetupPage(symbol: "iphone.radiowaves.left.and.right", title: L("setup.pairing.title"), text: L("setup.pairing.text")) {
            if paired {
                OunceSetupStatus(ok: true, text: L("pairing.done"))
            } else if OunceDevice.canPairHere {
                OuncePairingPanel()
            } else {
                OunceSetupCard {
                    OunceSetupChoice(symbol: "doc.badge.plus", title: L("device.pairing.import"), text: L("device.footer"), prominent: true) { importing = true }
                }
                .fileImporter(isPresented: $importing, allowedContentTypes: [.item]) { r in
                    guard case .success(let u) = r else { return }
                    problem = OunceDevice.importPairing(u)
                    paired = OunceDevice.hasPairing
                }
                if let problem { Text(problem).font(.footnote).foregroundStyle(.red) }
            }
            Label(L("setup.pairing.vpn"), systemImage: "network.badge.shield.half.filled")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .onChange(of: pairing.state) { _, s in if s == .done { paired = OunceDevice.hasPairing } }
    }
}

private struct OunceSetupDone: View {
    @EnvironmentObject private var library: OunceLibrary

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: library.hasCertificate ? "checkmark.seal.fill" : "hand.thumbsup.fill")
                .font(.system(size: 72)).foregroundStyle(OunceTheme.accent)
                .symbolEffect(.bounce, value: true)
            Text(L("setup.done.title")).font(.system(size: 30, weight: .bold, design: .rounded))
            VStack(spacing: 10) {
                OunceSetupStatus(ok: library.hasCertificate, text: library.hasCertificate ? L("add.certificate.ok") : L("setup.done.nosignature"))
                OunceSetupStatus(ok: OunceDevice.hasPairing, text: OunceDevice.hasPairing ? L("pairing.done") : L("setup.done.nopairing"))
            }
            .padding(.horizontal, 24)
            Text(L("setup.done.text")).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 32)
            Spacer()
        }
    }
}

// MARK: - Pairing

/// Pairing this iPhone with Ounce, step by step: Ounce waits as a pairable host, the person opens Settings › Privacy &
/// Security › Developer Mode, taps Ounce there and types the code Ounce shows (and posts as a notification).
struct OuncePairingPanel: View {
    @ObservedObject private var pairing = OuncePairing.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch pairing.state {
            case .idle, .failed:
                Button { pairing.start() } label: {
                    Label(L("pairing.start"), systemImage: "iphone.radiowaves.left.and.right")
                        .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 14)
                        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(OunceTheme.accent.opacity(0.16)))
                        .foregroundStyle(OunceTheme.accent)
                }
                .buttonStyle(OuncePressStyle())
                if case .failed(let e) = pairing.state { Text(e).font(.footnote).foregroundStyle(.red) }
                steps(active: nil)
            case .waiting:
                HStack(spacing: 10) {
                    ProgressView()
                    Text(L("pairing.task")).font(.subheadline.weight(.semibold))
                }
                steps(active: 1)
                settingsButton
                cancelButton
            case .pin(let pin):
                Text(L("pairing.pin")).font(.subheadline.weight(.semibold))
                OuncePinView(pin: pin)
                steps(active: 4)
                cancelButton
            case .done:
                OunceSetupStatus(ok: true, text: L("pairing.done"))
            }
        }
        .animation(.snappy, value: pairing.state)
    }

    private func steps(active: Int?) -> some View {
        OunceSetupCard {
            ForEach(Array(["setup.pairing.step1", "setup.pairing.step2", "setup.pairing.step3", "setup.pairing.step4"].enumerated()), id: \.offset) { i, key in
                if i > 0 { Divider().padding(.leading, 56) }
                let n = i + 1, on = active.map { n <= $0 } ?? false
                HStack(alignment: .top, spacing: 14) {
                    Text("\(n)").font(.subheadline.weight(.bold)).frame(width: 28, height: 28)
                        .background(Circle().fill(on ? OunceTheme.accent : Color.primary.opacity(0.1)))
                        .foregroundStyle(on ? .white : .secondary)
                    Text(L(key)).font(.callout).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(14)
            }
        }
    }

    private var settingsButton: some View {
        Button {
            // Settings' privacy page where it opens, else Ounce's own page in Settings
            UIApplication.shared.open(URL(string: "App-prefs:Privacy")!) { ok in
                if !ok, let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
            }
        } label: {
            Label(L("pairing.settings"), systemImage: "gear")
                .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 14)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(OunceTheme.accent))
                .foregroundStyle(.white)
        }
        .buttonStyle(OuncePressStyle())
    }

    private var cancelButton: some View {
        Button(L("common.cancel"), role: .destructive) { pairing.cancel() }
            .font(.subheadline).frame(maxWidth: .infinity)
    }
}

/// The pairing code, a box for each digit, as Settings asks for it.
struct OuncePinView: View {
    let pin: String
    var body: some View {
        HStack(spacing: 8) {
            ForEach(Array(pin.enumerated()), id: \.offset) { _, c in
                Text(String(c))
                    .font(.system(size: 30, weight: .bold, design: .rounded)).monospacedDigit()
                    .frame(maxWidth: 52, minHeight: 60)
                    .frame(maxWidth: .infinity)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(OunceTheme.accent.opacity(0.5), lineWidth: 1.5))
            }
        }
        .contextMenu { Button(L("setup.pairing.copy"), systemImage: "doc.on.doc") { UIPasteboard.general.string = pin } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(pin)
    }
}
