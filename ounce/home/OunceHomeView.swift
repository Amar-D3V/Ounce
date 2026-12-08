// The home screen's parts (OunceHomeScreen.swift is the screen): its colours, its items (the games and the builds in
// progress), their tiles and covers, and the game controller input.
import Combine
import GameController
import SwiftUI

enum OunceTheme {
    static let accent = Color(red: 0.0, green: 0.76, blue: 0.89)
    static let background = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.17, alpha: 1) : UIColor(white: 0.92, alpha: 1) })
    static let tile = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.24, alpha: 1) : UIColor(white: 1, alpha: 1) })
    static let button = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.30, alpha: 1) : UIColor(white: 1, alpha: 1) })
    static let line = Color.primary.opacity(0.18)
    static let ground = Color(UIColor.systemGroupedBackground)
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

struct OunceGameTile: View {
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

struct OunceBuildTile: View {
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
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let f = build.fraction(at: context.date)
                        OunceRing(fraction: f)
                            .frame(width: side * 0.32, height: side * 0.32)
                            .overlay(Text(f.formatted(.percent.precision(.fractionLength(0)))).font(.system(size: side * 0.07, weight: .semibold)).monospacedDigit().foregroundStyle(.white))
                    }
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
    enum Button { case left, right, up, down, a, b, x, y, plus }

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
        pad.dpad.up.pressedChangedHandler = send(.up)
        pad.dpad.down.pressedChangedHandler = send(.down)
        pad.leftThumbstick.up.pressedChangedHandler = send(.up)
        pad.leftThumbstick.down.pressedChangedHandler = send(.down)
        pad.buttonY.pressedChangedHandler = send(.y)
        // The controller's layout: A is the right face button on Nintendo's, the bottom one elsewhere
        pad.buttonA.pressedChangedHandler = send(.a)
        pad.buttonB.pressedChangedHandler = send(.b)
        pad.buttonX.pressedChangedHandler = send(.x)
        pad.buttonMenu.pressedChangedHandler = send(.plus)
    }
}
