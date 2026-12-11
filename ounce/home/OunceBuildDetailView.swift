// Ounce's home screen: a build's steps, its host, and the build script's output.
import SwiftUI
import UniformTypeIdentifiers

struct OunceBuildDetailView: View {
    @ObservedObject var build: OunceGameBuild
    let close: () -> Void
    @EnvironmentObject private var library: OunceLibrary
    @State private var showsLog = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    OunceBuildProgressCard(build: build)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())

                if case .failed(let reason) = build.state {
                    Section(L("build.failed")) {
                        Text(reason).font(.callout.monospaced()).foregroundStyle(.red).textSelection(.enabled)
                    }
                }

                Section(L("build.steps")) {
                    ForEach(build.stages) { s in stageRow(s) }
                    if let host = build.hostState { hostRow(host) }
                    if build.state == .installing || build.state == .done {
                        row(done: build.state == .done, failed: false, title: L("build.install"), detail: "", time: "")
                    }
                    if build.stages.isEmpty && build.state == .running {
                        HStack { ProgressView(); Text(L("build.starting")).foregroundStyle(.secondary) }
                    }
                }

                Section {
                    DisclosureGroup(L("build.log"), isExpanded: $showsLog) {
                        Text(build.log.suffix(300).joined(separator: "\n"))
                            .font(.system(size: 10, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .navigationTitle(L("build.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(L("common.done"), action: close) }
                if build.isFinished {
                    ToolbarItem(placement: .bottomBar) {
                        HStack {
                            if case .failed = build.state {
                                Button(role: .destructive) { library.dismiss(build); close() } label: { Text(L("build.dismiss")) }
                            }
                            Spacer()
                            ShareLink(item: build.log.joined(separator: "\n")) { Label(L("build.shareLog"), systemImage: "square.and.arrow.up") }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func stageRow(_ s: OunceGameBuild.Stage) -> some View {
        let active = !s.done && !s.failed && !build.isFinished
        VStack(alignment: .leading, spacing: 6) {
            row(done: s.done, failed: s.failed, title: OunceGameBuild.title(of: s.id), detail: s.detail, time: s.time)
            if active {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    VStack(alignment: .leading, spacing: 4) {
                        if let f = s.fraction { ProgressView(value: f).tint(OunceTheme.accent) }
                        HStack {
                            Text(s.count.isEmpty ? L("build.elapsed %@", OunceGameBuild.clock(context.date.timeIntervalSince(s.started))) : s.count)
                            Spacer()
                            if let eta = s.eta { Text(L("build.stage.remaining %@", OunceGameBuild.clock(eta))) }
                        }
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .padding(.leading, 34)
                }
            }
        }
    }

    private func hostRow(_ state: OunceHosts.State) -> some View {
        switch state {
        case .unpacking: return row(done: false, failed: false, title: L("host.title"), detail: L("host.unpacking"), time: "")
        case .ready: return row(done: true, failed: false, title: L("host.title"), detail: L("host.ready"), time: "")
        case .failed(let e): return row(done: false, failed: true, title: L("host.title"), detail: e, time: "")
        }
    }

    private func row(done: Bool, failed: Bool, title: String, detail: String, time: String) -> some View {
        let active = !done && !failed && !build.isFinished
        return HStack(alignment: .top, spacing: 12) {
            Group {
                if failed { Image(systemName: "xmark.circle.fill").foregroundStyle(.red) }
                else if done { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                else if active { ProgressView() }
                else { Image(systemName: "circle").foregroundStyle(.secondary) }
            }
            .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(3) }
            }
            Spacer()
            if !time.isEmpty { Text(time).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
        }
    }
}

/// The top of a build's page, like a download: the game, a big bar with its percent to a tenth, what the build does
/// now, the time it has run and about how long it has left. Redrawn every half second, so a long step visibly goes on.
struct OunceBuildProgressCard: View {
    @ObservedObject var build: OunceGameBuild

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let now = build.finished ?? context.date
            let f = build.fraction(at: now)
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    Group {
                        if let icon = build.icon {
                            Image(uiImage: icon).resizable().scaledToFill()
                        } else {
                            OunceTheme.tile.overlay(OunceMark().padding(14))
                        }
                    }
                    .frame(width: 64, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(build.name ?? L("build.untitled")).font(.headline).lineLimit(2)
                        Text(build.currentStep).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                Text(f.formatted(.percent.precision(.fractionLength(1))))
                    .font(.system(size: 44, weight: .bold, design: .rounded)).monospacedDigit()
                    .contentTransition(.numericText(value: f))
                    .animation(.smooth(duration: 0.4), value: f)
                OunceBar(fraction: f, failed: { if case .failed = build.state { return true }; return false }(),
                         running: !build.isFinished)
                    .frame(height: 14)
                HStack {
                    Text(L("build.elapsed %@", OunceGameBuild.clock(now.timeIntervalSince(build.started))))
                    Spacer()
                    if !build.isFinished {
                        if let left = build.remaining(at: now) {
                            Text(L("build.remaining %@", Self.minutes(left)))
                        } else {
                            Text(L("build.estimating"))
                        }
                    }
                }
                .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                if !build.isFinished {
                    Label(L("build.keepOpen"), systemImage: "iphone.gen3")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(18)
            .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
        }
    }

    static func minutes(_ seconds: Double) -> String {
        let f = DateComponentsFormatter()
        f.allowedUnits = seconds >= 3600 ? [.hour, .minute] : [.minute]
        f.unitsStyle = .short
        f.maximumUnitCount = 2
        return f.string(from: max(60, (seconds / 60).rounded(.up) * 60)) ?? ""
    }
}

/// A thick progress bar with a light that runs along it while the work goes on.
struct OunceBar: View {
    let fraction: Double
    var failed = false
    var running = true

    var body: some View {
        GeometryReader { g in
            let w = max(g.size.height, g.size.width * fraction)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.1))
                Capsule().fill(failed ? AnyShapeStyle(Color.red) : AnyShapeStyle(LinearGradient(
                        colors: [OunceTheme.accent.opacity(0.75), OunceTheme.accent], startPoint: .leading, endPoint: .trailing)))
                    .frame(width: w)
                    .overlay {
                        if running && !failed {
                            TimelineView(.animation) { t in
                                let phase = t.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.6) / 1.6
                                LinearGradient(colors: [.clear, .white.opacity(0.35), .clear], startPoint: .leading, endPoint: .trailing)
                                    .frame(width: 60)
                                    .offset(x: -60 + (w + 60) * phase)
                            }
                            .frame(width: w, alignment: .leading)
                            .clipShape(Capsule())
                        }
                    }
                    .animation(.smooth(duration: 0.5), value: fraction)
            }
        }
    }
}

/// A game's details: its name, version, title ID and data; LiveContainer's own settings for it.
struct OunceGameInfoView: View {
    @ObservedObject var app: LCAppModel
    @Environment(\.dismiss) private var dismiss
    @State private var exported: [URL] = []
    @State private var sharing = false
    @State private var importing = false
    @State private var confirmImport: URL?
    @State private var problem: String?
    @State private var done: String?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 14) {
                        if let icon = OunceIcons.tile(for: app.appInfo) ?? app.appInfo.iconIsDarkIcon(false) {
                            Image(uiImage: icon).resizable().frame(width: 64, height: 64)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(app.appInfo.displayName() ?? "").font(.headline)
                            Text(app.appInfo.version() ?? "").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Section {
                    LabeledContent(L("game.bundle"), value: app.appInfo.bundleIdentifier() ?? "")
                    if let id = app.appInfo.bundleIdentifier(), id.hasPrefix(OunceLibrary.gamePrefix) {
                        LabeledContent(L("game.titleID"), value: String(id.dropFirst(OunceLibrary.gamePrefix.count)).uppercased())
                    }
                    if let d = app.appInfo.installationDate {
                        LabeledContent(L("game.installed"), value: d.formatted(date: .abbreviated, time: .shortened))
                    }
                    if let d = app.appInfo.lastLaunched {
                        LabeledContent(L("game.lastPlayed"), value: d.formatted(date: .abbreviated, time: .shortened))
                    }
                }
                if OunceSaves.titleID(of: app) != nil {
                    Section {
                        Button {
                            do { exported = try OunceSaves.export(app); sharing = true } catch { problem = error.localizedDescription }
                        } label: { Label(L("saves.export"), systemImage: "square.and.arrow.up") }
                        .disabled(!OunceSaves.hasSave(app))
                        Button { importing = true } label: {
                            HStack {
                                Label(L("saves.import"), systemImage: "square.and.arrow.down")
                                if busy { Spacer(); ProgressView() }
                            }
                        }
                        .disabled(busy || app.isAppRunning)
                    } header: { Text(L("saves.title")) } footer: { Text(L("saves.footer")) }
                }
                if OunceRefresh.isOunceGame(app), OunceRefresh.status(app) != .current {
                    Section {
                        if OunceRefresh.status(app) == .refreshable {
                            Button {
                                busy = true
                                Task { @MainActor in
                                    do { try await OunceRefresh.refresh(app); done = L("update.games.done") } catch { problem = error.localizedDescription }
                                    busy = false
                                }
                            } label: { Label(L("update.games.one.long"), systemImage: "arrow.triangle.2.circlepath") }
                            .disabled(busy || app.isAppRunning)
                        } else if OunceSources.files(of: app) != nil {
                            Button {
                                if let e = OunceSources.rebuild(app, in: OunceLibrary.shared) { problem = e } else { done = L("rebuild.started") }
                            } label: { Label(L("rebuild.one"), systemImage: "hammer") }
                        }
                    } footer: { Text(OunceRefresh.status(app) == .refreshable ? L("update.games.refreshable.footer") : L("refresh.error.rebuild")) }
                }
                if OunceSaves.titleID(of: app) != nil {
                    Section {
                        NavigationLink { OunceCheatsView(app: app) } label: { Label(L("cheats.title"), systemImage: "wand.and.stars") }
                        NavigationLink { OunceModsView(app: app) } label: { Label(L("mods.title"), systemImage: "puzzlepiece.extension") }
                    }
                }
            }
            .sheet(isPresented: $sharing) { OunceShareSheet(items: exported) }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.zip, .folder]) { r in
                if case .success(let u) = r { confirmImport = u }
            }
            .alert(L("saves.import.confirm"), isPresented: Binding(get: { confirmImport != nil }, set: { if !$0 { confirmImport = nil } })) {
                Button(L("common.cancel"), role: .cancel) { confirmImport = nil }
                Button(L("saves.import.replace"), role: .destructive) {
                    guard let u = confirmImport else { return }
                    confirmImport = nil
                    busy = true
                    Task { @MainActor in
                        do { try await OunceSaves.importSave(app, from: u); done = L("saves.import.done") } catch { problem = error.localizedDescription }
                        busy = false
                    }
                }
            } message: { Text(L("saves.import.confirm.message")) }
            .alert(problem ?? "", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) { Button(L("common.ok")) { problem = nil } }
            .alert(done ?? "", isPresented: Binding(get: { done != nil }, set: { if !$0 { done = nil } })) { Button(L("common.ok")) { done = nil } }
            .navigationTitle(L("game.info"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("common.done")) { dismiss() } } }
        }
    }
}

/// The system share sheet, for exported files (save them in Files, AirDrop them, ...).
struct OunceShareSheet: UIViewControllerRepresentable {
    let items: [URL]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: items, applicationActivities: nil) }
    func updateUIViewController(_ c: UIActivityViewController, context: Context) {}
}
