// SPDX-License-Identifier: MPL-2.0
//
// Ounce's home screen, a library: a large title (Library or Favourites), the games as covers, and a floating glass bar
// at the bottom (add a game, favourites, search, settings). Upright on a phone the covers are a two-column grid under a
// card to go on with the last played game; across, they are a carousel with the centred game's name and its buttons
// under it. Behind everything lies the selected game's cover, blurred. A tap selects a game, a second tap starts it;
// holding one, or its ellipsis button, opens its options. Builds in progress sit among the games until they finish.
// A game controller moves the selection (A starts, B goes back, X opens the options, Y marks a favourite).
import SwiftUI
import UIKit

/// The games marked as favourites, by bundle ID.
final class OunceFavorites: ObservableObject {
    static let shared = OunceFavorites()
    private static let key = "OunceFavorites"
    @Published private(set) var ids: Set<String>

    private init() { ids = Set(UserDefaults.standard.stringArray(forKey: Self.key) ?? []) }

    func contains(_ app: LCAppModel) -> Bool { ids.contains(app.appInfo.bundleIdentifier() ?? "") }

    func toggle(_ app: LCAppModel) {
        guard let id = app.appInfo.bundleIdentifier() else { return }
        if ids.contains(id) { ids.remove(id) } else { ids.insert(id) }
        UserDefaults.standard.set(Array(ids), forKey: Self.key)
    }
}

struct OunceHomeView: View {
    @EnvironmentObject private var library: OunceLibrary
    @EnvironmentObject private var sharedModel: SharedModel
    @ObservedObject private var favorites = OunceFavorites.shared
    @StateObject private var pad = OunceGamepad()
    @Environment(\.colorScheme) private var colorScheme

    @State private var selectedId: String?
    @State private var centerId: String?
    @State private var showingFavorites = false
    @State private var showingSearch = false
    @State private var searchText = ""
    @State private var sheet: Sheet?
    @State private var setup: OunceSetupView.Step?   // what is left to set up, opened from its banner
    @State private var details: LCAppModel?
    @State private var optionsId: String?
    @State private var optionsArmed: String?
    @State private var refreshing = false
    @State private var updatingGames = false
    @ObservedObject private var updates = OunceUpdates.shared
    @State private var gridAppeared = false
    @State private var gridAtTop = true
    @State private var keyboardUp = false
    @State private var carouselDrag: CGFloat = 0
    @State private var wide = false
    @State private var backdrop: [UIImage?] = [nil, nil]
    @State private var backdropOpacity: [Double] = [0, 0]
    @State private var backdropTop = 0
    @State private var backdropShown: String?
    @State private var backdropWork: DispatchWorkItem?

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

    // MARK: What it shows

    /// The builds in progress, then the games (the favourites only, or those matching the search, when asked).
    private var items: [OunceHomeItem] {
        let installing = Set(library.builds.compactMap { $0.state == .done ? nil : $0.installedBundleID })
        var games = library.games.filter { !installing.contains($0.appInfo.bundleIdentifier() ?? "") }
        if showingFavorites { games = games.filter { favorites.contains($0) } }
        let query = searchText.trimmingCharacters(in: .whitespaces)
        if !query.isEmpty { games = games.filter { ($0.appInfo.displayName() ?? "").localizedCaseInsensitiveContains(query) } }
        let builds = showingFavorites || !query.isEmpty ? [] : library.builds.filter { $0.state != .done }
        return builds.map(OunceHomeItem.build) + games.map(OunceHomeItem.game)
    }

    /// The last game played, to go on with.
    private var resume: LCAppModel? {
        library.games.filter { $0.appInfo.lastLaunched != nil }.max { ($0.appInfo.lastLaunched ?? .distantPast) < ($1.appInfo.lastLaunched ?? .distantPast) }
    }

    private var centerIndex: Int {
        let list = items
        if let id = selectedId ?? centerId, let i = list.firstIndex(where: { $0.id == id }) { return i }
        return 0
    }

    private var selectedItem: OunceHomeItem? { selectedId.flatMap { id in items.first { $0.id == id } } }

    /// Whose cover lies behind the screen: the selected game, or across the centred one, else the last played.
    private var backdropGame: LCAppModel? {
        let list = items
        let item = selectedItem ?? (wide && list.indices.contains(centerIndex) ? list[centerIndex] : nil)
        if case .game(let app) = item { return app }
        return selectedItem == nil ? resume : nil
    }

    var body: some View {
        GeometryReader { geo in
            let isWide = geo.size.width > geo.size.height
            ZStack(alignment: .bottom) {
                OunceTheme.ground.ignoresSafeArea()
                ambientBackdrop

                VStack(spacing: 0) {
                    topBar
                    if showingSearch {
                        searchBar
                            .padding(.horizontal, isWide ? 40 : 16)
                            .padding(.top, 8).padding(.bottom, 18)
                            .transition(.opacity.combined(with: .offset(y: -22)).combined(with: .scale(scale: 0.96, anchor: .top)))
                    }
                    banners
                    if items.isEmpty {
                        Spacer()
                    } else if isWide {
                        GeometryReader { g in carousel(in: g.size) }
                    } else {
                        grid
                    }
                }

                if items.isEmpty {
                    emptyState
                        .padding(.horizontal, 32)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                OunceMenuBar(items: barItems(wide: isWide), compact: !isWide)
                    .overlay { if searchTapCatcher { Color.clear.contentShape(Rectangle()).onTapGesture { tapAwayFromSearch() } } }
                    .padding(.horizontal, isWide ? 40 : 16)
                    .padding(.bottom, 8)

                if let item = optionsItem {
                    Color.black.opacity(0.35)
                        .ignoresSafeArea()
                        .onTapGesture { closeOptions() }
                        .transition(.opacity)
                    optionsPanel(item)
                        .padding(.horizontal, 16)
                        .padding(.bottom, isWide ? 0 : 12)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isWide ? .center : .bottom)
                        .transition(.scale(scale: 0.94).combined(with: .opacity))
                }
            }
            .onAppear { wide = isWide }
            .onChange(of: isWide) { _, w in wide = w }
        }
        .statusBarHidden(wide)   // across, the home screen has its own clock
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: selectedId)
        .animation(.spring(response: 0.3, dampingFraction: 0.86), value: optionsId)
        .animation(.spring(response: 0.38, dampingFraction: 0.84), value: showingSearch)
        .animation(.snappy(duration: 0.25), value: showingFavorites)
        .sheet(item: $sheet) { s in
            switch s {
            case .add: OunceAddGameView { sheet = nil }
            case .settings: OunceSettingsView()
            case .build(let b): OunceBuildDetailView(build: b) { sheet = nil }
            }
        }
        .sheet(item: $details) { app in OunceGameInfoView(app: app) }
        .sheet(isPresented: $library.needsCertificate) { OunceSetupView(step: .signature, fromHome: true).environmentObject(library) }
        .sheet(item: $setup) { step in OunceSetupView(step: step, fromHome: true).environmentObject(library) }
        .sheet(isPresented: $refreshing) { OunceSignInView(refresh: true) }
        .sheet(isPresented: $updatingGames) { OunceRefreshView().environmentObject(library) }
        .onAppear { updates.check() }
        .task { await OunceRefresh.refreshAll(library) }
        .alert(L("home.error"), isPresented: Binding(get: { library.message != nil }, set: { if !$0 { library.message = nil } })) {
            Button(L("common.ok")) { library.message = nil }
        } message: { Text(library.message ?? "") }
        .onChange(of: items.map(\.id)) { _, ids in
            if let s = selectedId, !ids.contains(s) { selectedId = nil }
        }
        .onChange(of: library.builds.count) {
            // A new build takes the selection
            if let b = library.builds.last, !b.isFinished {
                selectedId = OunceHomeItem.build(b).id; centerId = selectedId
                // and its page opens, once the sheet that started it has gone
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { if sheet == nil, !b.isFinished { sheet = .build(b) } }
            }
        }
        .onAppear { pad.handler = { press($0) } }
    }

    // MARK: Backdrop

    /// The cover behind everything, so the glass has something to refract. Two layers: the next cover fades in over the
    /// old one, so changing games never dips to the plain ground. Changes wait a moment, so flicking through the
    /// carousel fades once, to where it settles.
    private var ambientBackdrop: some View {
        ZStack {
            ForEach(0..<2, id: \.self) { i in
                if let image = backdrop[i] {
                    Image(uiImage: image)
                        .resizable().scaledToFill()
                        .frame(width: 160, height: 160)
                        .blur(radius: 9)
                        .saturation(colorScheme == .dark ? 0.6 : 1.4)
                        .scaleEffect(max(UIScreen.main.bounds.width, UIScreen.main.bounds.height) / 160 * 1.6)
                        .opacity(backdropOpacity[i])
                        .zIndex(i == backdropTop ? 1 : 0)
                }
            }
        }
        .opacity(colorScheme == .dark ? 0.32 : 0.62)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay { if colorScheme != .dark { Color.white.opacity(0.14) } }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .onAppear { showBackdrop(backdropGame) }
        .onChange(of: backdropGame?.id) { showBackdrop(backdropGame) }
    }

    private func showBackdrop(_ app: LCAppModel?) {
        guard let app, let image = OunceIcons.tile(for: app.appInfo) else { return }
        if backdrop[backdropTop] == nil {
            backdrop[backdropTop] = image
            backdropShown = app.id
            let layer = backdropTop
            DispatchQueue.main.async { withAnimation(.easeInOut(duration: 0.4)) { backdropOpacity[layer] = 1 } }
            return
        }
        guard backdropShown != app.id else { return }
        backdropWork?.cancel()
        let work = DispatchWorkItem {
            let next = 1 - backdropTop
            backdrop[next] = image
            backdropOpacity[next] = 0
            backdropTop = next
            backdropShown = app.id
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                withAnimation(.easeInOut(duration: wide ? 0.8 : 0.3)) {
                    backdropOpacity[next] = 1
                    backdropOpacity[1 - next] = 0
                }
            }
        }
        backdropWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (wide ? 0.25 : 0.05), execute: work)
    }

    // MARK: Top

    private var topBar: some View {
        HStack(spacing: 12) {
            Text(L(showingFavorites ? "home.favorites" : "home.library"))
                .font(.largeTitle.bold())
                .foregroundStyle(.primary)
                .contentTransition(.opacity)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if wide {
                TimelineView(.everyMinute) { ctx in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(ctx.date, format: .dateTime.hour().minute())
                            .font(.system(size: 22, weight: .bold, design: .rounded))
                            .monospacedDigit()
                        OunceBattery()
                    }
                }
            }
        }
        .padding(.horizontal, wide ? 40 : 20)
        .padding(.top, wide ? 14 : 6)
        .padding(.bottom, 12)
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                OunceSearchField(text: $searchText)
                if !searchText.isEmpty {
                    Button { searchText = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .ounceSurface(Capsule())
            Button { closeSearch() } label: {
                Text(L("common.cancel")).font(.subheadline.weight(.semibold)).foregroundStyle(OunceTheme.accent)
                    .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    /// While the keyboard is up (or an empty search is just opening), a tap anywhere but the search field is the
    /// search's: with nothing typed it closes the search, with text it only puts the keyboard away so the results stay.
    private var searchTapCatcher: Bool { keyboardUp || (showingSearch && searchText.isEmpty && !wide) }

    private func tapAwayFromSearch() {
        if searchText.isEmpty {
            closeSearch()
        } else {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
    }

    private func closeSearch() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        showingSearch = false
        searchText = ""
    }

    @ViewBuilder private var banners: some View {
        if !library.hasCertificate {
            banner(symbol: "signature", title: L("home.certificate.title"),
                   text: OunceDevice.hasPairing ? L("home.certificate.text") : L("home.setup.text")) { setup = .signature }
                .padding(.horizontal, wide ? 40 : 16).padding(.bottom, 14)
        } else if !OunceDevice.hasPairing && !OuncePairing.shared.isActive {
            banner(symbol: "iphone.radiowaves.left.and.right", title: L("home.pairing.title"), text: L("home.pairing.text")) { setup = .pairing }
                .padding(.horizontal, wide ? 40 : 16).padding(.bottom, 14)
        } else if OunceProfiles.expiresSoon {
            let until = OunceProfiles.expires?.formatted(date: .abbreviated, time: .shortened) ?? ""
            banner(symbol: "clock.arrow.circlepath", title: L("refresh.banner.title"), text: L("refresh.banner.text %@", until)) { refreshing = true }
                .padding(.horizontal, wide ? 40 : 16).padding(.bottom, 14)
        }
        // Games that need a new build come first: they do not start until then
        if case let n = OunceRefresh.outdated(library.games).count, n > 0 {
            banner(symbol: "arrow.triangle.2.circlepath", title: L("update.games.banner.title"), text: L("update.games.banner.text %lld", n)) { updatingGames = true }
                .padding(.horizontal, wide ? 40 : 16).padding(.bottom, 14)
        } else if let u = updates.available {
            banner(symbol: "arrow.down.app", title: L("update.app.title %@", u.version), text: L("update.app.text")) { UIApplication.shared.open(u.url) }
                .padding(.horizontal, wide ? 40 : 16).padding(.bottom, 14)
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
            .ounceSurface(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(OuncePressStyle())
    }

    // MARK: Upright: the grid

    /// Two columns; a tap selects (the backdrop follows), a second tap starts. Pulling the list down from the top opens
    /// the search, as there is no search button upright.
    private var grid: some View {
        let list = items
        let columns = [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]
        let resumeGame = showingFavorites || showingSearch ? nil : resume
        return ScrollViewReader { scroller in
            ScrollView(showsIndicators: false) {
                GeometryReader { proxy in
                    Color.clear.preference(key: OunceGridOffsetKey.self, value: proxy.frame(in: .named("ounceGrid")).minY)
                }
                .frame(height: 0)
                VStack(spacing: 0) {
                    if let resumeGame {
                        resumeCard(resumeGame)
                            .padding(.horizontal, 16)
                            .padding(.bottom, 20)
                            .opacity(gridAppeared ? 1 : 0)
                    }
                    LazyVGrid(columns: columns, spacing: 20) {
                        ForEach(Array(list.enumerated()), id: \.element.id) { index, item in
                            gridCell(item)
                                .id(item.id)
                                .opacity(gridAppeared ? 1 : 0)
                                .offset(y: gridAppeared ? 0 : 16)
                                .animation(.spring(response: 0.45, dampingFraction: 0.85).delay(min(Double(index), 8) * 0.03), value: gridAppeared)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 110)
                }
            }
            .coordinateSpace(name: "ounceGrid")
            .onChange(of: selectedId) { _, id in
                guard let id else { return }
                withAnimation(.easeInOut(duration: 0.25)) { scroller.scrollTo(id, anchor: .center) }
            }
        }
        .onAppear { withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) { gridAppeared = true } }
        .overlay { if searchTapCatcher { Color.clear.contentShape(Rectangle()).onTapGesture { tapAwayFromSearch() } } }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardUp = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardUp = false }
        .onPreferenceChange(OunceGridOffsetKey.self) { gridAtTop = $0 >= -2 }
        // Pulled down from the top: the search opens (no spinner, as the list has nothing to reload)
        .simultaneousGesture(
            DragGesture(minimumDistance: 24)
                .onEnded { value in
                    guard gridAtTop, !showingSearch, value.translation.height > 110,
                          abs(value.translation.width) * 2 < value.translation.height else { return }
                    showingSearch = true
                })
    }

    private func gridCell(_ item: OunceHomeItem) -> some View {
        let isSelected = selectedId == item.id
        return Button {
            if isSelected {
                start(item)
            } else {
                UISelectionFeedbackGenerator().selectionChanged()
                withAnimation(.snappy(duration: 0.25)) { centerId = item.id; selectedId = item.id }
            }
        } label: {
            VStack(spacing: 10) {
                OunceCover(item: item, radius: 22)
                    .aspectRatio(1, contentMode: .fit)
                    .overlay(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.55), lineWidth: 3)
                            .opacity(isSelected ? 1 : 0))
                    .scaleEffect(isSelected ? 1.03 : 1)
                    .shadow(color: .black.opacity(0.11), radius: 9, y: 5)
                    .overlay(alignment: .topTrailing) {
                        if case .game(let app) = item, favorites.contains(app) {
                            Image(systemName: "heart.fill")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(.red)
                                .padding(7)
                                .background(.ultraThinMaterial, in: Circle())
                                .padding(7)
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if case .game = item {
                            Image(systemName: "play.fill")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 26, height: 26)
                                .background(.black.opacity(0.35), in: Circle())
                                .padding(8)
                        }
                    }
                Text(title(of: item))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: 36, alignment: .top)
            }
        }
        .buttonStyle(OuncePressStyle())
        .contextMenu { contextMenu(item) }
        .accessibilityLabel(title(of: item))
    }

    private func resumeCard(_ app: LCAppModel) -> some View {
        Button { play(app) } label: {
            HStack(spacing: 14) {
                OunceCover(item: .game(app), radius: 18)
                    .frame(width: 84, height: 84)
                    .shadow(color: .black.opacity(0.11), radius: 8, y: 4)
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("home.continue")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Text(app.appInfo.displayName() ?? "")
                        .font(.body.weight(.semibold)).foregroundStyle(.primary)
                        .lineLimit(2).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Image(systemName: "play.fill")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(OunceTheme.accent, in: Circle())
            }
            .padding(12)
            .frame(maxWidth: .infinity)
            .ounceSurface(RoundedRectangle(cornerRadius: 26, style: .continuous))
        }
        .buttonStyle(OuncePressStyle())
        .contextMenu { contextMenu(.game(app)) }
    }

    // MARK: Across: the carousel

    private func carousel(in size: CGSize) -> some View {
        let list = items
        let center = min(centerIndex, list.count - 1)
        let reserve: CGFloat = 96, info: CGFloat = 112
        let side = max(120, min(size.height - reserve - info, size.width * 0.4))
        let small: CGFloat = 0.62, gap: CGFloat = 34
        let step = side * (0.5 + small * 0.5) + gap
        let farStep = side * small + gap
        let drag = carouselDrag / step
        let item = list[center]
        let focused = pad.connected && selectedId != nil

        return VStack(spacing: 16) {
            ZStack {
                ForEach(Array(list.enumerated()), id: \.element.id) { index, it in
                    let position = CGFloat(index - center) + drag
                    let distance = abs(position)
                    if distance < 3.6 {
                        let near = min(distance, 1)
                        let x = (position < 0 ? -1 : 1) * (near * step + max(distance - 1, 0) * farStep)
                        let isCenter = index == center
                        OunceCover(item: it, radius: 26)
                            .frame(width: side, height: side)
                            .overlay(
                                RoundedRectangle(cornerRadius: 26, style: .continuous)
                                    .strokeBorder(OunceTheme.accent, lineWidth: 5)
                                    .opacity(isCenter && focused ? 1 : 0))
                            .shadow(color: .black.opacity(isCenter ? 0.17 : 0.07), radius: isCenter ? 22 : 8, y: isCenter ? 10 : 4)
                            .contentShape(Rectangle())
                            .onTapGesture { if isCenter { start(it) } else { bringToCenter(index) } }
                            .contextMenu { contextMenu(it) }
                            .scaleEffect(1 - (1 - small) * near)
                            .opacity(1 - 0.22 * min(distance, 2.5))
                            .offset(x: x)
                            .zIndex(-Double(distance))
                            .accessibilityLabel(title(of: it))
                    }
                }
            }
            .frame(width: size.width, height: side)
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 10)
                    .onChanged { carouselDrag = $0.translation.width }
                    .onEnded { value in
                        let moved = Int((-value.predictedEndTranslation.width / step).rounded())
                        let target = min(max(center + moved, 0), list.count - 1)
                        if target != center { UISelectionFeedbackGenerator().selectionChanged() }
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.78)) {
                            carouselDrag = 0
                            bringToCenter(target, animated: false)
                        }
                    })

            VStack(spacing: 12) {
                VStack(spacing: 4) {
                    Text(title(of: item))
                        .font(.title2.bold())
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .padding(.horizontal, 40)
                    Text(L("home.position %lld %lld", center + 1, list.count))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                HStack(spacing: 12) {
                    if case .game(let app) = item {
                        let fav = favorites.contains(app)
                        Button { favorites.toggle(app) } label: {
                            sideButton(fav ? "heart.fill" : "heart", tint: fav ? .red : .primary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L(fav ? "favorite.remove" : "favorite.add"))
                    }
                    Button { start(item) } label: {
                        Text(L(isGame(item) ? "home.start" : "build.details"))
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 34)
                            .frame(height: 46)
                            .background(OunceTheme.accent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    Button { openOptions(item) } label: { sideButton("ellipsis", tint: .primary) }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L("home.more"))
                }
            }
            .animation(nil, value: center)
        }
        .frame(width: size.width, height: size.height - 70, alignment: .center)
        .animation(.spring(response: 0.34, dampingFraction: 0.78), value: center)
    }

    private func sideButton(_ symbol: String, tint: Color) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 18, weight: .bold))
            .foregroundStyle(tint)
            .frame(minWidth: 46, minHeight: 46)
            .ounceSurface(Capsule())
    }

    private func bringToCenter(_ index: Int, animated: Bool = true) {
        let list = items
        guard list.indices.contains(index) else { return }
        let change = { centerId = list[index].id; selectedId = list[index].id }
        if animated { withAnimation(.spring(response: 0.34, dampingFraction: 0.78)) { change() } } else { change() }
    }

    // MARK: Empty

    @ViewBuilder private var emptyState: some View {
        let (symbol, heading, line): (String, String, String) = {
            if !searchText.isEmpty { return ("magnifyingglass", L("home.nomatches"), L("home.nomatches.text %@", searchText)) }
            if showingFavorites { return ("heart", L("home.nofavorites"), L("home.nofavorites.text")) }
            return ("square.grid.2x2", L("home.nogames"), L("home.empty"))
        }()
        VStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 54))
                .foregroundStyle(OunceTheme.accent.opacity(0.7))
            Text(heading).font(.title3.weight(.semibold))
            Text(line).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            if searchText.isEmpty && !showingFavorites {
                Button { sheet = .add } label: {
                    Label(L("home.add"), systemImage: "plus")
                        .font(.body.weight(.semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 24).frame(height: 46)
                        .background(OunceTheme.accent, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.top, 6)
            }
        }
        .frame(maxWidth: 420)
    }

    // MARK: Bar

    /// Upright the list is pulled down to search, so the bar has no search button there.
    private func barItems(wide: Bool) -> [OunceMenuBar.Item] {
        var list: [OunceMenuBar.Item] = [
            .init(title: L("home.add"), systemImage: "plus", tint: OunceTheme.accent, isOn: false) { sheet = .add },
            .init(title: L("home.favorites"), systemImage: showingFavorites ? "heart.fill" : "heart",
                  tint: showingFavorites ? .red : .primary, isOn: showingFavorites) {
                showingFavorites.toggle()
                selectedId = nil
            },
        ]
        if wide {
            list.append(.init(title: L("home.search"), systemImage: "magnifyingglass",
                              tint: showingSearch ? OunceTheme.accent : .primary, isOn: showingSearch) {
                if showingSearch { closeSearch() } else { showingSearch = true }
            })
        }
        list.append(.init(title: L("home.settings"), systemImage: "gearshape.fill", tint: .primary, isOn: false) { sheet = .settings })
        return list
    }

    // MARK: Options

    private struct OptionRow: Identifiable {
        let id: String
        let title: String
        let symbol: String
        var destructive = false
        var confirm = false
        let action: () -> Void
    }

    private var optionsItem: OunceHomeItem? { optionsId.flatMap { id in items.first { $0.id == id } } }

    private func optionRows(_ item: OunceHomeItem) -> [OptionRow] {
        switch item {
        case .game(let app):
            let fav = favorites.contains(app)
            return [
                OptionRow(id: "play", title: L("game.play"), symbol: "play.fill") { play(app) },
                OptionRow(id: "favorite", title: L(fav ? "favorite.remove" : "favorite.add"), symbol: fav ? "heart.slash" : "heart") { favorites.toggle(app) },
                OptionRow(id: "info", title: L("game.info"), symbol: "info.circle") { details = app },
                OptionRow(id: "remove", title: L("game.remove"), symbol: "trash", destructive: true, confirm: true) { library.remove(app) },
            ]
        case .build(let b):
            var rows = [OptionRow(id: "details", title: L("build.details"), symbol: "list.bullet.rectangle") { sheet = .build(b) }]
            if b.isFinished {
                rows.append(OptionRow(id: "dismiss", title: L("build.dismiss"), symbol: "xmark", destructive: true) { library.dismiss(b) })
            }
            return rows
        case .add:
            return []
        }
    }

    private func openOptions(_ item: OunceHomeItem) {
        optionsArmed = nil
        optionsId = item.id
    }

    private func closeOptions() {
        optionsId = nil
        optionsArmed = nil
    }

    private func runOption(_ row: OptionRow) {
        if row.confirm && optionsArmed != row.id {
            // Removing asks for a second tap
            optionsArmed = row.id
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { if optionsArmed == row.id { optionsArmed = nil } }
            return
        }
        if row.id == "favorite" { row.action(); return }
        closeOptions()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { row.action() }
    }

    private func optionsPanel(_ item: OunceHomeItem) -> some View {
        let rows = optionRows(item)
        return VStack(spacing: 14) {
            HStack(spacing: 14) {
                OunceCover(item: item, radius: 16).frame(width: 64, height: 64)
                Text(title(of: item)).font(.headline).lineLimit(2)
                Spacer(minLength: 0)
                Button { closeOptions() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .bold)).foregroundStyle(.secondary)
                        .frame(minWidth: 36, minHeight: 36)
                        .ounceSurface(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("common.done"))
            }
            VStack(spacing: 6) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    let armed = optionsArmed == row.id
                    Button { runOption(row) } label: {
                        HStack(spacing: 14) {
                            Image(systemName: row.symbol)
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(row.destructive ? Color.red : (index == 0 ? Color.white : OunceTheme.accent))
                                .frame(width: 38, height: 38)
                                .background(index == 0 ? AnyShapeStyle(OunceTheme.accent) : AnyShapeStyle(Color.primary.opacity(0.08)),
                                            in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                            Text(armed ? L("home.remove.again") : row.title)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(row.destructive ? Color.red : Color.primary)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .frame(minHeight: 54)
                        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(armed ? Color.red.opacity(0.12) : .clear))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(18)
        .frame(maxWidth: 440)
        .ounceSurface(RoundedRectangle(cornerRadius: 30, style: .continuous))
    }

    @ViewBuilder private func contextMenu(_ item: OunceHomeItem) -> some View {
        if case .game(let app) = item {
            let fav = favorites.contains(app)
            Button { play(app) } label: { Label(L("home.start"), systemImage: "play.fill") }
            Button { favorites.toggle(app) } label: { Label(L(fav ? "favorite.remove" : "favorite.add"), systemImage: fav ? "heart.slash" : "heart") }
            Button { openOptions(item) } label: { Label(L("home.more"), systemImage: "ellipsis.circle") }
        } else if case .build(let b) = item {
            Button { sheet = .build(b) } label: { Label(L("build.details"), systemImage: "list.bullet.rectangle") }
            if b.isFinished {
                Button(role: .destructive) { library.dismiss(b) } label: { Label(L("build.dismiss"), systemImage: "xmark") }
            }
        }
    }

    // MARK: Actions

    private func isGame(_ item: OunceHomeItem) -> Bool { if case .game = item { return true }; return false }

    private func title(of item: OunceHomeItem) -> String {
        switch item {
        case .game(let g): return g.appInfo.displayName() ?? ""
        case .build(let b): return b.name ?? L("build.untitled")
        case .add: return L("home.add")
        }
    }

    private func start(_ item: OunceHomeItem) {
        switch item {
        case .game(let app): play(app)
        case .build(let b): sheet = .build(b)
        case .add: sheet = .add
        }
    }

    private func play(_ app: LCAppModel) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        Task { await library.play(app) }
    }

    /// A game controller: the d-pad moves (upright a whole row up or down), A starts, B steps back, X opens the options,
    /// Y marks a favourite, + opens the settings.
    private func press(_ button: OunceGamepad.Button) {
        guard sheet == nil, details == nil else {
            if button == .b { sheet = nil; details = nil }
            return
        }
        if let item = optionsItem {
            switch button {
            case .a: if let first = optionRows(item).first { runOption(first) }
            case .b, .x: closeOptions()
            default: break
            }
            return
        }
        let list = items
        guard !list.isEmpty else { if button == .plus { sheet = .settings }; return }
        let center = centerIndex
        let current = list.indices.contains(center) ? list[center] : list[0]
        switch button {
        case .left, .right, .up, .down:
            guard selectedId != nil else { bringToCenter(center); return }
            let step = (button == .up || button == .down) ? (wide ? 0 : 2) : 1
            guard step > 0 else { return }
            let target = (button == .left || button == .up) ? center - step : center + step
            if list.indices.contains(target) { UISelectionFeedbackGenerator().selectionChanged(); bringToCenter(target) }
        case .a: if selectedId != nil { start(current) } else { bringToCenter(center) }
        case .b:
            if showingSearch { closeSearch() } else if showingFavorites { showingFavorites = false } else { selectedId = nil }
        case .x: openOptions(current)
        case .y: if case .game(let app) = current { favorites.toggle(app) }
        case .plus: sheet = .settings
        }
    }
}

private struct OunceGridOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

/// A game's or a build's cover with rounded corners.
struct OunceCover: View {
    let item: OunceHomeItem
    let radius: CGFloat

    var body: some View {
        GeometryReader { g in
            ZStack {
                RoundedRectangle(cornerRadius: radius, style: .continuous).fill(OunceTheme.accent.gradient)
                switch item {
                case .game(let app): OunceGameTile(app: app)
                case .build(let b): OunceBuildTile(build: b, side: min(g.size.width, g.size.height))
                case .add: Image(systemName: "plus").font(.system(size: 28)).foregroundStyle(.white)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

/// The floating bar at the bottom: one button per item, with a highlight that follows a finger sliding along it (a
/// slide that ends on another button runs that one).
struct OunceMenuBar: View {
    struct Item {
        let title: String
        let systemImage: String
        let tint: Color
        let isOn: Bool
        let action: () -> Void
    }

    let items: [Item]
    let compact: Bool

    @GestureState private var slideX: CGFloat?
    @State private var lastHovered: Int?
    private let haptics = UISelectionFeedbackGenerator()

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width / CGFloat(max(items.count, 1))
            let hovered = slideX.map { index(at: $0, width: width) }
            ZStack(alignment: .leading) {
                if let slideX {
                    Capsule()
                        .fill(OunceTheme.accent.opacity(0.16))
                        .frame(width: width - 8, height: geo.size.height - 12)
                        .offset(x: min(max(slideX - width / 2, 4), geo.size.width - width + 4))
                        .transition(.opacity)
                }
                HStack(spacing: 0) {
                    ForEach(items.indices, id: \.self) { i in
                        Button(action: items[i].action) {
                            label(items[i], highlighted: hovered == i)
                                .frame(width: width, height: geo.size.height)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(OunceBarButtonStyle(sliding: slideX != nil, height: geo.size.height - 12))
                        .overlay(alignment: .leading) {
                            if i > 0 && slideX == nil {
                                Rectangle().fill(Color.primary.opacity(0.12))
                                    .frame(width: 1, height: geo.size.height * 0.45)
                                    .allowsHitTesting(false)
                            }
                        }
                        .accessibilityLabel(items[i].title)
                        .accessibilityAddTraits(items[i].isOn ? .isSelected : [])
                    }
                }
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 10)
                    .updating($slideX) { value, state, _ in state = value.location.x }
                    .onEnded { value in
                        let start = index(at: value.startLocation.x, width: width)
                        let end = index(at: value.location.x, width: width)
                        let inside = value.location.y > -60 && value.location.y < geo.size.height + 60
                        if inside && start != end { items[end].action() }
                    })
            .onChange(of: hovered) { _, new in
                if new != nil && lastHovered != nil { haptics.selectionChanged() }
                lastHovered = new
                haptics.prepare()
            }
        }
        .padding(.horizontal, 6)
        .frame(height: compact ? 60 : 72)
        .frame(maxWidth: compact ? .infinity : 720)
        .ounceSurface(Capsule())
        .animation(.interactiveSpring(response: 0.3, dampingFraction: 0.86), value: slideX)
    }

    private func index(at x: CGFloat, width: CGFloat) -> Int { min(max(Int(x / width), 0), items.count - 1) }

    private func label(_ item: Item, highlighted: Bool) -> some View {
        VStack(spacing: 4) {
            Image(systemName: item.systemImage)
                .font(.system(size: compact ? 19 : 21, weight: .semibold))
                .foregroundStyle(item.tint)
            if !compact {
                Text(item.title)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(highlighted || item.isOn ? item.tint : .secondary)
            }
        }
        .scaleEffect(highlighted ? 1.06 : 1)
    }
}

private struct OunceBarButtonStyle: ButtonStyle {
    let sliding: Bool
    let height: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                Capsule()
                    .fill(OunceTheme.accent.opacity(configuration.isPressed && !sliding ? 0.16 : 0))
                    .frame(height: height)
                    .padding(.horizontal, 4))
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// The search field, focused as it appears.
private struct OunceSearchField: View {
    @Binding var text: String
    @FocusState private var focused: Bool

    var body: some View {
        TextField(L("home.search"), text: $text)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.search)
            .focused($focused)
            .onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { focused = true } }
    }
}

extension View {
    /// Liquid Glass on iOS 26, a system material before that.
    @ViewBuilder func ounceSurface<S: Shape>(_ shape: S, clear: Bool = false) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(clear ? .clear : .regular, in: shape)
        } else {
            self.background(clear ? .thinMaterial : .regularMaterial, in: shape)
        }
    }
}
