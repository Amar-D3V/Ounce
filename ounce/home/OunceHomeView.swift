// Ounce's home screen: a row of tiles, the games and the builds in progress, the selected one named above it, and
// round buttons below (add a game, settings, LiveContainer). A tap selects a tile, a tap on the selected one starts it;
// a game controller moves the selection (A starts, X opens the options of a game).
import Combine
import GameController
import SwiftUI

enum OunceTheme {
    static let accent = Color(red: 0.0, green: 0.76, blue: 0.89)
    static let background = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.17, alpha: 1) : UIColor(white: 0.92, alpha: 1) })
    static let tile = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.24, alpha: 1) : UIColor(white: 1, alpha: 1) })
    static let button = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.30, alpha: 1) : UIColor(white: 1, alpha: 1) })
    static let line = Color.primary.opacity(0.18)
}

/// A tile of the home screen.
enum OunceHomeItem: Identifiable, Equatable {
    case build(OunceGameBuild)
    case game(LCAppModel)
    case add

    var id: String {
        switch self {
        case .build(let b): return "build." + b.id.uuidString
        case .game(let g): return "game." + (g.appInfo.relativeBundlePath ?? g.appInfo.bundlePath())
        case .add: return "add"
        }
    }

    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
}

struct OunceHomeView: View {
    @EnvironmentObject private var library: OunceLibrary
    @EnvironmentObject private var sharedModel: SharedModel
    @StateObject private var pad = OunceGamepad()

    @State private var selection = "add"
    @State private var sheet: Sheet?
    @State private var removing: LCAppModel?
    @State private var details: LCAppModel?
    @State private var refreshing = false
    @State private var isLandscape = false

    enum Sheet: Identifiable {
        case add, settings, build(OunceGameBuild)
        var id: String {
            switch self {
            case .add: return "add"
            case .settings: return "settings"
            case .build(let b): return b.id.uuidString
            }
        }
    }

    private var items: [OunceHomeItem] {
        let installing = Set(library.builds.compactMap { $0.state == .done ? nil : $0.installedBundleID })
        return library.builds.filter { $0.state != .done }.map(OunceHomeItem.build)
            + library.games.filter { !installing.contains($0.appInfo.bundleIdentifier() ?? "") }.map(OunceHomeItem.game)
            + [.add]
    }

    private var selected: OunceHomeItem { items.first { $0.id == selection } ?? .add }

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width > geo.size.height
            Group { if wide { landscape(geo.size) } else { portrait(geo.size) } }
                .onAppear { isLandscape = wide }
                .onChange(of: wide) { _, w in isLandscape = w }
        }
        .background(ambience)
        .statusBarHidden(isLandscape)   // the landscape home screen has its own clock
        .sheet(item: $sheet) { s in
            switch s {
            case .add: OunceAddGameView { sheet = nil }
            case .settings: OunceSettingsView()
            case .build(let b): OunceBuildDetailView(build: b) { sheet = nil }
            }
        }
        .sheet(item: $details) { app in OunceGameInfoView(app: app) }
        .sheet(isPresented: $library.needsCertificate) { OunceCertificateSetupView() }
        .sheet(isPresented: $refreshing) { OunceSignInView(refresh: true) }
        .confirmationDialog(removing.map { L("game.remove.title %@", $0.appInfo.displayName() ?? "") } ?? "",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible) {
            Button(L("game.remove"), role: .destructive) { if let r = removing { library.remove(r) }; removing = nil }
        } message: { Text(L("game.remove.message")) }
        .alert(L("home.error"), isPresented: Binding(get: { library.message != nil }, set: { if !$0 { library.message = nil } })) {
            Button(L("common.ok")) { library.message = nil }
        } message: { Text(library.message ?? "") }
        .onChange(of: items.map(\.id)) { _, ids in
            if !ids.contains(selection) { selection = ids.first ?? "add" }
        }
        .onAppear {
            selection = items.first?.id ?? "add"
            pad.handler = { press($0) }
        }
        .onChange(of: library.builds.count) {
            // A new build takes the selection
            if let b = library.builds.last, !b.isFinished { withAnimation { selection = OunceHomeItem.build(b).id } }
        }
    }

    // MARK: Layouts

    /// Landscape, the Switch's own: a row of tiles from the left, the selected one's name above it.
    private func landscape(_ size: CGSize) -> some View {
        // What the column holds besides the tiles: the top bar, the name, the tiles' padding, the buttons and the footer
        let side = max(110, min(size.width * 0.26, size.height - 236))
        return VStack(spacing: 0) {
            topBar
                .padding(.horizontal, 24).padding(.top, 8)
            Spacer(minLength: 8)
            name
                .font(.system(size: 22, weight: .medium))
                .lineLimit(1)
                .padding(.horizontal, 28)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 4)
            tiles(side: side)
                .frame(height: side + 24)
            emptyNote
            Spacer(minLength: 4)
            banners
            buttons(labels: false)
            Spacer(minLength: 4)
            footer
        }
    }

    /// Portrait, a library: the last played game to go on with, every game as a cover in two columns, and a floating
    /// bar with adding a game and the settings. A tap starts a game; holding it offers the rest.
    private func portrait(_ size: CGSize) -> some View {
        let column = (size.width - 20 * 2 - 16) / 2
        let last = library.games.first { $0.appInfo.lastLaunched != nil }
        let builds = library.builds.filter { $0.state != .done }
        let installing = Set(library.builds.compactMap { $0.state == .done ? nil : $0.installedBundleID })
        let games = library.games.filter { !installing.contains($0.appInfo.bundleIdentifier() ?? "") }
        return ZStack(alignment: .bottom) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Text(L("home.library"))
                        .font(.system(size: 34, weight: .bold))
                        .padding(.top, 12)
                    banners.padding(.horizontal, -24).padding(.bottom, -16)
                    if let last { continueCard(last) }
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)], alignment: .center, spacing: 22) {
                        ForEach(builds) { b in
                            cover(.build(b), side: column)
                        }
                        ForEach(games) { g in
                            cover(.game(g), side: column)
                        }
                        cover(.add, side: column)
                    }
                    emptyNote.frame(maxWidth: .infinity)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 120)
            }
            .scrollIndicators(.hidden)
            dock
                .padding(.horizontal, 20).padding(.bottom, 8)
        }
    }

    /// The last played game, to go on with in one tap.
    private func continueCard(_ app: LCAppModel) -> some View {
        Button { play(app) } label: {
            HStack(spacing: 16) {
                OunceGameTile(app: app)
                    .frame(width: 84, height: 84)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("home.continue")).font(.subheadline).foregroundStyle(.secondary)
                    Text(app.appInfo.displayName() ?? "")
                        .font(.system(size: 19, weight: .semibold)).foregroundStyle(.primary)
                        .lineLimit(2).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 8)
                Image(systemName: "play.fill")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(.black.opacity(0.75))
                    .frame(width: 50, height: 50)
                    .background(.white.opacity(0.9), in: Circle())
            }
            .padding(12)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(.white.opacity(0.1)))
        }
        .buttonStyle(OuncePressStyle())
        .contextMenu { menu(for: .game(app)) }
    }

    /// A cover in the library's grid with its name under it.
    private func cover(_ item: OunceHomeItem, side: CGFloat) -> some View {
        Button { start(item) } label: {
            VStack(spacing: 10) {
                OunceTile(item: item, side: side, selected: false, plain: true)
                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .overlay(alignment: .bottomTrailing) {
                        if case .game = item {
                            Image(systemName: "play.fill")
                                .font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                                .frame(width: 32, height: 32)
                                .background(.ultraThinMaterial, in: Circle())
                                .padding(10)
                        }
                    }
                    .shadow(color: .black.opacity(0.3), radius: 10, y: 6)
                Text(title(of: item))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .frame(maxWidth: side)
            }
        }
        .buttonStyle(OuncePressStyle())
        .contextMenu { menu(for: item) }
    }

    /// The floating bar at the bottom of the portrait library.
    private var dock: some View {
        HStack(spacing: 0) {
            dockButton("plus", L("home.add")) { sheet = .add }
            Divider().frame(height: 26).overlay(.white.opacity(0.15))
            dockButton("gearshape.fill", L("home.settings")) { sheet = .settings }
        }
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.1)))
        .shadow(color: .black.opacity(0.3), radius: 16, y: 8)
    }

    private func dockButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, minHeight: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(OuncePressStyle())
        .accessibilityLabel(label)
    }

    /// The selected tile's name, which changes with a short slide.
    private var name: some View {
        Text(title(of: selected))
            .foregroundStyle(OunceTheme.accent)
            .id(selection)
            .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 6)), removal: .opacity))
            .animation(.easeOut(duration: 0.25), value: selection)
    }

    /// Whose art is behind the home screen: the selected game in landscape, the last played one in portrait.
    private var ambientGame: LCAppModel? {
        if isLandscape { if case .game(let app) = selected { return app }; return nil }
        return library.games.first
    }

    /// Behind everything: the selected game's art, blurred and dimmed, fading from one game to the next, with a slow glow
    /// in Ounce's colour drifting over it.
    private var ambience: some View {
        ZStack {
            OunceTheme.background
            if let app = ambientGame, let art = OunceIcons.tile(for: app.appInfo) {
                Image(uiImage: art)
                    .resizable().scaledToFill()
                    .blur(radius: 50, opaque: true)
                    .saturation(1.4)
                    .opacity(0.5)
                    .id(app.id)
                    .transition(.opacity)
            }
            TimelineView(.animation(minimumInterval: 1 / 20)) { ctx in
                let t = ctx.date.timeIntervalSinceReferenceDate
                RadialGradient(colors: [OunceTheme.accent.opacity(0.22), .clear], center: UnitPoint(x: 0.5 + 0.35 * cos(t / 9), y: 0.35 + 0.2 * sin(t / 7)),
                               startRadius: 0, endRadius: 420)
                    .blendMode(.plusLighter)
            }
            LinearGradient(colors: [.clear, OunceTheme.background.opacity(0.85)], startPoint: .center, endPoint: .bottom)
        }
        .animation(.easeInOut(duration: 0.6), value: selection)
        .ignoresSafeArea()
    }

    @ViewBuilder private var emptyNote: some View {
        if library.games.isEmpty && library.builds.isEmpty {
            Text(L("home.empty"))
                .font(.footnote).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32).padding(.top, 4)
        }
    }

    @ViewBuilder private var banners: some View {
        if !library.hasCertificate {
            certificateBanner.padding(.horizontal, 24).padding(.bottom, 16)
        } else if OunceProfiles.expiresSoon {
            refreshBanner.padding(.horizontal, 24).padding(.bottom, 16)
        }
    }

    // MARK: Parts

    private var topBar: some View {
        HStack(spacing: 10) {
            OunceMark().frame(width: 30, height: 30)
            Text("Ounce").font(.system(size: 20, weight: .semibold, design: .rounded))
            Spacer()
            if pad.connected {
                Image(systemName: "gamecontroller.fill").foregroundStyle(.secondary)
            }
            TimelineView(.everyMinute) { ctx in
                Text(ctx.date, format: .dateTime.hour().minute())
                    .font(.system(size: 17, weight: .medium)).monospacedDigit()
            }
            OunceBattery()
        }
    }

    private func tiles(side: CGFloat) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 16) {
                    ForEach(items) { item in
                        OunceTile(item: item, side: side, selected: item.id == selection)
                            .id(item.id)
                            .onTapGesture { tap(item) }
                            .contextMenu { menu(for: item) }
                    }
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 12)
            }
            .onChange(of: selection) { _, id in
                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }

    private var certificateBanner: some View {
        banner(symbol: "signature", title: L("home.certificate.title"), text: L("home.certificate.text")) { library.needsCertificate = true }
    }

    /// A free account's profile lasts a week: before it ends, the home screen offers the refresh.
    private var refreshBanner: some View {
        let until = OunceProfiles.expires?.formatted(date: .abbreviated, time: .shortened) ?? ""
        return banner(symbol: "clock.arrow.circlepath", title: L("refresh.banner.title"), text: L("refresh.banner.text %@", until)) {
            refreshing = true
        }
    }

    private func banner(symbol: String, title: String, text: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.title3).foregroundStyle(OunceTheme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    Text(text).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            .padding(14)
            .background(OunceTheme.tile, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(OuncePressStyle())
    }

    private func buttons(labels: Bool) -> some View {
        HStack(spacing: labels ? 28 : 20) {
            OunceRoundButton(symbol: "plus", tint: .green, label: L("home.add"), showsLabel: labels) { sheet = .add }
            OunceRoundButton(symbol: "gearshape.fill", tint: .gray, label: L("home.settings"), showsLabel: labels) { sheet = .settings }
        }
    }

    private var footer: some View {
        VStack(spacing: 0) {
            Rectangle().fill(OunceTheme.line).frame(height: 1).padding(.horizontal, 20)
            HStack(spacing: 18) {
                Spacer()
                if pad.connected {
                    hint("a.circle.fill", L("hint.start"))
                    hint("x.circle.fill", L("hint.options"))
                } else {
                    Text(L("hint.touch")).font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 28).frame(height: 34)
        }
    }

    private func hint(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 4) { Image(systemName: symbol); Text(text) }.font(.caption.weight(.medium))
    }

    @ViewBuilder private func menu(for item: OunceHomeItem) -> some View {
        switch item {
        case .game(let app):
            Button { play(app) } label: { Label(L("game.play"), systemImage: "play.fill") }
            Button { details = app } label: { Label(L("game.info"), systemImage: "info.circle") }
            Button(role: .destructive) { removing = app } label: { Label(L("game.remove"), systemImage: "trash") }
        case .build(let b):
            Button { sheet = .build(b) } label: { Label(L("build.details"), systemImage: "list.bullet.rectangle") }
            if b.isFinished {
                Button(role: .destructive) { library.dismiss(b) } label: { Label(L("build.dismiss"), systemImage: "xmark") }
            }
        case .add:
            Button { sheet = .add } label: { Label(L("home.add"), systemImage: "plus") }
        }
    }

    // MARK: Actions

    private func title(of item: OunceHomeItem) -> String {
        switch item {
        case .game(let g): return g.appInfo.displayName() ?? ""
        case .build(let b): return b.name ?? L("build.untitled")
        case .add: return L("home.add")
        }
    }

    private func tap(_ item: OunceHomeItem) {
        guard item.id == selection else {
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { selection = item.id }
            return
        }
        start(item)
    }

    private func start(_ item: OunceHomeItem) {
        switch item {
        case .game(let app): play(app)
        case .build(let b): sheet = .build(b)
        case .add: sheet = .add
        }
    }

    private func play(_ app: LCAppModel) {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        Task { await library.play(app) }
    }

    private func press(_ button: OunceGamepad.Button) {
        guard sheet == nil, details == nil else {
            if button == .b { sheet = nil; details = nil }
            return
        }
        let ids = items.map(\.id)
        let i = ids.firstIndex(of: selection) ?? 0
        switch button {
        case .left where i > 0: withAnimation { selection = ids[i - 1] }
        case .right where i < ids.count - 1: withAnimation { selection = ids[i + 1] }
        case .a: start(selected)
        case .x: if case .game(let app) = selected { details = app } else if case .build(let b) = selected { sheet = .build(b) }
        case .plus: sheet = .settings
        default: break
        }
    }
}

extension LCAppModel: Identifiable {
    var id: String { appInfo.relativeBundlePath ?? appInfo.bundlePath() }
}

// MARK: - Tiles

struct OunceTile: View {
    let item: OunceHomeItem
    let side: CGFloat
    let selected: Bool
    var plain = false   // the portrait library's cover: no selection frame
    @State private var glow = false

    var body: some View {
        if plain {
            content.frame(width: side, height: side)
        } else {
            framed
        }
    }

    private var framed: some View {
        content
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .shadow(color: .black.opacity(0.18), radius: selected ? 10 : 3, y: selected ? 6 : 2)
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(OunceTheme.accent.opacity(glow ? 1 : 0.55), lineWidth: 4)
                        .padding(-7)
                        .shadow(color: OunceTheme.accent.opacity(glow ? 0.8 : 0.2), radius: glow ? 8 : 2)
                }
            }
            .scaleEffect(selected ? 1 : 0.94)
            .onAppear { animateGlow() }
            .onChange(of: selected) { animateGlow() }
    }

    private func animateGlow() {
        glow = false
        guard selected else { return }
        withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { glow = true }
    }

    @ViewBuilder private var content: some View {
        switch item {
        case .game(let app): OunceGameTile(app: app)
        case .build(let b): OunceBuildTile(build: b, side: side)
        case .add:
            ZStack {
                OunceTheme.tile
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.secondary.opacity(0.4), style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                    .padding(10)
                Image(systemName: "plus").font(.system(size: side * 0.22, weight: .light)).foregroundStyle(.secondary)
            }
        }
    }
}

private struct OunceGameTile: View {
    @ObservedObject var app: LCAppModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            OunceTheme.tile
            if let icon = OunceIcons.tile(for: app.appInfo) ?? app.appInfo.iconIsDarkIcon(scheme == .dark) {
                Image(uiImage: icon).resizable().scaledToFill()
            }
            if app.isAppRunning || app.isSigningInProgress {
                Color.black.opacity(0.45)
                if app.isSigningInProgress {
                    OunceRing(fraction: app.signProgress).frame(width: 54, height: 54)
                } else {
                    ProgressView().tint(.white).scaleEffect(1.4)
                }
            }
        }
    }
}

private struct OunceBuildTile: View {
    @ObservedObject var build: OunceGameBuild
    let side: CGFloat

    var body: some View {
        ZStack {
            if let icon = build.icon {
                Image(uiImage: icon).resizable().scaledToFill()
                    .saturation(build.isFinished ? 1 : 0.2)
                Color.black.opacity(0.5)
            } else {
                LinearGradient(colors: [Color(white: 0.22), Color(white: 0.12)], startPoint: .top, endPoint: .bottom)
            }
            VStack(spacing: 10) {
                Spacer()
                if case .failed = build.state {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: side * 0.2)).foregroundStyle(.red)
                } else {
                    OunceRing(fraction: build.fraction)
                        .frame(width: side * 0.32, height: side * 0.32)
                        .overlay(Text("\(Int(build.fraction * 100))%").font(.system(size: side * 0.07, weight: .semibold)).monospacedDigit().foregroundStyle(.white))
                }
                Spacer()
                Text(build.currentStep)
                    .font(.system(size: max(11, side * 0.055), weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .padding(.horizontal, 10).padding(.bottom, 12)
            }
        }
    }
}

/// A game's icon as a tile shows it: its largest picture, square and full (LiveContainer's own is rounded, with a margin).
enum OunceIcons {
    private static var cache: [String: UIImage] = [:]

    static func forget() { cache = [:] }

    static func tile(for info: LCAppInfo) -> UIImage? {
        guard let path = info.bundlePath() else { return nil }
        if let i = cache[path] { return i }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
        let best = files.filter { $0.hasPrefix("AppIcon") && $0.hasSuffix(".png") }
            .compactMap { UIImage(contentsOfFile: (path as NSString).appendingPathComponent($0)) }
            .max { $0.size.width * $0.scale < $1.size.width * $1.scale }
        if let best { cache[path] = best }
        return best
    }
}

/// A progress ring in the accent colour.
struct OunceRing: View {
    var fraction: Double
    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.18), lineWidth: 5)
            Circle().trim(from: 0, to: max(0.02, fraction))
                .stroke(OunceTheme.accent, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.4), value: fraction)
        }
    }
}

/// Ounce's mark (its icon's ring): blue on the left, red on the right, a dot in the middle.
struct OunceMark: View {
    var body: some View {
        GeometryReader { g in
            let w = min(g.size.width, g.size.height), line = w * 0.16
            ZStack {
                Circle().trim(from: 0.25, to: 0.75).stroke(Color(red: 0.0, green: 0.62, blue: 0.94), lineWidth: line)
                Circle().trim(from: 0.75, to: 1.25).stroke(Color(red: 0.98, green: 0.27, blue: 0.24), lineWidth: line)
                Circle().fill(Color.primary).frame(width: w * 0.22, height: w * 0.22)
            }
            .padding(line / 2)
            .frame(width: w, height: w)
        }
    }
}

/// The battery's charge, as the home screen's top bar shows it (the status bar is hidden there).
struct OunceBattery: View {
    @State private var level = OunceBattery.read()
    private let timer = Timer.publish(every: 60, on: .main, in: .common).autoconnect()

    var body: some View {
        HStack(spacing: 4) {
            Text("\(Int(level.0 * 100))%").font(.system(size: 13, weight: .medium)).monospacedDigit()
            Image(systemName: level.1 ? "battery.100percent.bolt" : level.0 > 0.6 ? "battery.75percent" : level.0 > 0.3 ? "battery.50percent" : "battery.25percent")
        }
        .foregroundStyle(.secondary)
        .opacity(level.0 < 0 ? 0 : 1)
        .onReceive(timer) { _ in level = Self.read() }
    }

    static func read() -> (Float, Bool) {
        UIDevice.current.isBatteryMonitoringEnabled = true
        let s = UIDevice.current.batteryState
        return (UIDevice.current.batteryLevel, s == .charging || s == .full)
    }
}

struct OunceRoundButton: View {
    let symbol: String
    let tint: Color
    let label: String
    var showsLabel = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: showsLabel ? 22 : 20, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: showsLabel ? 58 : 50, height: showsLabel ? 58 : 50)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().strokeBorder(.white.opacity(0.08)))
                    .shadow(color: .black.opacity(0.2), radius: 6, y: 3)
                if showsLabel {
                    Text(label).font(.caption2).foregroundStyle(.secondary)
                        .lineLimit(2).multilineTextAlignment(.center).minimumScaleFactor(0.8)
                        .frame(height: 28, alignment: .top)
                }
            }
            .frame(width: showsLabel ? 92 : 56)
        }
        .buttonStyle(OuncePressStyle())
        .accessibilityLabel(label)
    }
}

struct OuncePressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

// MARK: - Game controller

/// The home screen's buttons on a game controller.
final class OunceGamepad: ObservableObject {
    enum Button { case left, right, a, b, x, plus }

    @Published var connected = !GCController.controllers().isEmpty
    var handler: ((Button) -> Void)?
    private var observers: [NSObjectProtocol] = []

    init() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] n in
            self?.connected = true
            if let c = n.object as? GCController { self?.attach(c) }
        })
        observers.append(nc.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: .main) { [weak self] _ in
            self?.connected = !GCController.controllers().isEmpty
        })
        GCController.controllers().forEach(attach)
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    private func attach(_ c: GCController) {
        guard let pad = c.extendedGamepad else { return }
        let send: (Button) -> (GCControllerButtonInput, Float, Bool) -> Void = { [weak self] b in
            { _, _, pressed in if pressed { DispatchQueue.main.async { self?.handler?(b) } } }
        }
        pad.dpad.left.pressedChangedHandler = send(.left)
        pad.dpad.right.pressedChangedHandler = send(.right)
        pad.leftThumbstick.left.pressedChangedHandler = send(.left)
        pad.leftThumbstick.right.pressedChangedHandler = send(.right)
        // The controller's layout: A is the right face button on Nintendo's, the bottom one elsewhere
        pad.buttonA.pressedChangedHandler = send(.a)
        pad.buttonB.pressedChangedHandler = send(.b)
        pad.buttonX.pressedChangedHandler = send(.x)
        pad.buttonMenu.pressedChangedHandler = send(.plus)
    }
}
