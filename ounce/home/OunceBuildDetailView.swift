// Ounce's home screen: a build's steps, its host's download, and the build script's output.
import SwiftUI

struct OunceBuildDetailView: View {
    @ObservedObject var build: OunceGameBuild
    let close: () -> Void
    @EnvironmentObject private var library: OunceLibrary
    @State private var showsLog = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 14) {
                        Group {
                            if let icon = build.icon {
                                Image(uiImage: icon).resizable().scaledToFill()
                            } else {
                                OunceTheme.tile.overlay(OunceMark().padding(14))
                            }
                        }
                        .frame(width: 64, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        VStack(alignment: .leading, spacing: 4) {
                            Text(build.name ?? L("build.untitled")).font(.headline)
                            if let id = build.titleID { Text(id).font(.caption.monospaced()).foregroundStyle(.secondary) }
                            ProgressView(value: build.fraction).tint(OunceTheme.accent)
                        }
                    }
                    .padding(.vertical, 4)
                }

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

    private func stageRow(_ s: OunceGameBuild.Stage) -> some View {
        row(done: s.done, failed: s.failed, title: OunceGameBuild.title(of: s.id), detail: s.detail, time: s.time)
    }

    private func hostRow(_ state: OunceHosts.Download.State) -> some View {
        switch state {
        case .downloading(let p): return row(done: false, failed: false, title: L("host.title"), detail: L("host.downloading %lld", Int(p * 100)), time: "")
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

/// A game's details: its name, version, title ID and data; LiveContainer's own settings for it.
struct OunceGameInfoView: View {
    @ObservedObject var app: LCAppModel
    @Environment(\.dismiss) private var dismiss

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
                Section {
                    NavigationLink(L("game.lcSettings")) {
                        LCAppSettingsView(model: app)
                    }
                }
            }
            .navigationTitle(L("game.info"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("common.done")) { dismiss() } } }
        }
    }
}
