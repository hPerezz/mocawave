import AppKit
import SwiftUI

/// Single source for colours and motion so every feature (drawers, Camelot, cues, stems) shares one rhythm.
enum MocaTheme {
    // A neutral tint lets the native behind-window material show through.
    static let canvas = Color.tone(0.06).opacity(0.56)
    /// Whatever Moca proposes on her own, and only that.
    static let suggested = Color.look(dark: Color(red: 0.70, green: 0.60, blue: 1.0), light: Color(red: 0.42, green: 0.28, blue: 0.84))
    static let secondaryText = Color.tone(0.78)
    static let segmentSelected = Color.ink.opacity(0.19)
    static let segmentWell = Color.paper.opacity(0.25)
    static let wavePlayed = Color.tone(0.94)
    static let waveRemaining = Color.tone(0.56)
    static let transportGradient = LinearGradient(
        colors: [Color.tone(0.21), Color.tone(0.14)], startPoint: .top, endPoint: .bottom)

    // MARK: Compatibility tiers (Camelot)
    static func color(for tier: CamelotTier) -> Color {
        switch tier {
        case .perfect: return Color.look(dark: Color(red: 0.13, green: 0.77, blue: 0.37), light: Color(red: 0.05, green: 0.50, blue: 0.22))   // #22C55E
        case .good: return Color.look(dark: Color(red: 0.08, green: 0.72, blue: 0.65), light: Color(red: 0.0, green: 0.46, blue: 0.42))      // #14B8A6
        case .energy: return Color.look(dark: Color(red: 0.96, green: 0.62, blue: 0.04), light: Color(red: 0.70, green: 0.40, blue: 0.0))    // #F59E0B
        case .avoid: return Color.ink.opacity(0.06)
        }
    }

    // MARK: Stems (M4) and cues (M2) — defined now so every view reuses the same palette
    enum Stem {
        static let drums = Color(red: 255/255, green: 166/255, blue: 102/255)
        static let bass = Color(red: 182/255, green: 153/255, blue: 255/255)
        static let vocals = Color(red: 245/255, green: 145/255, blue: 190/255)
        static let guitar = Color(red: 120/255, green: 181/255, blue: 255/255)
        static let piano = Color(red: 246/255, green: 207/255, blue: 128/255)
        static let other = Color(red: 169/255, green: 198/255, blue: 220/255)
    }

    /// Stem mixer toggles (DAW convention: mute and solo never share a colour; neither is the stem's own).
    enum Mix {
        static let mute = Color(red: 0.23, green: 0.51, blue: 0.96)
        static let solo = Color(red: 0.96, green: 0.70, blue: 0.10)
    }

    /// Section palette, shared by flags, the sectioned waveform and the mascot: drop red (energy peak),
    /// build amber (tension), break purple (calm), intro/outro blue (the app's default waveform blue, the
    /// mixing zones). No green, so the red/green pair never appears; every flag also carries a letter.
    enum Cue {
        static let introOutro = Color(red: 0.23, green: 0.51, blue: 0.96)
        static let build = Color(red: 0.96, green: 0.70, blue: 0.10)
        static let drop = Color(red: 0.94, green: 0.27, blue: 0.27)
        static let breakdown = Color(red: 0.62, green: 0.38, blue: 0.98)
        static let verse = Color(red: 0.16, green: 0.66, blue: 0.56)
    }

    /// Lows, mids and highs in the waveform: the blue, orange and white DJs know from the club players.
    enum Band {
        static let low = Color(red: 0.13, green: 0.38, blue: 0.90)
        static let mid = Color(red: 0.95, green: 0.55, blue: 0.15)
        // Cream in light mode: a dark center reads as a hole, and white gets lost on the background.
        static let high = Color.look(dark: Color(red: 0.96, green: 0.95, blue: 0.92), light: Color(red: 1, green: 0.85, blue: 0.57))
    }

    /// Energy from calm to peak. Always shown with a level (a cup's fill, a label), never on its own,
    /// because it runs through green and red.
    static func energy(_ level: Int) -> Color {
        switch level {
        case ...1: return Color(red: 0.20, green: 0.68, blue: 0.40)
        case 2: return Color(red: 0.55, green: 0.70, blue: 0.24)
        case 3: return Color(red: 0.90, green: 0.70, blue: 0.14)
        case 4: return Color(red: 0.93, green: 0.49, blue: 0.18)
        default: return Color(red: 0.90, green: 0.27, blue: 0.27)
        }
    }

    /// The same colours for E1–E10, blended so one step already shows.
    static func energy(tenths: Int) -> Color {
        let stops: [(Double, Double, Double)] = [(0.20, 0.68, 0.40), (0.55, 0.70, 0.24), (0.90, 0.70, 0.14), (0.93, 0.49, 0.18), (0.90, 0.27, 0.27)]
        let place = Double(min(max(tenths, 1), 10) - 1) / 9 * 4
        let from = min(3, Int(place)), share = place - Double(from)
        let a = stops[from], b = stops[from + 1]
        return Color(red: a.0 + (b.0 - a.0) * share, green: a.1 + (b.1 - a.1) * share, blue: a.2 + (b.2 - a.2) * share)
    }

    // MARK: Surfaces (glass)
    /// Wells (waveform box, drawers) sit on the blurred window as slightly darker translucent panes.
    static let panelBackground = Color.paper.opacity(0.20)
    static let panelStroke = Color.ink.opacity(0.115)
    static let panelRadius: CGFloat = 12
    static let barBackground = Color.ink.opacity(0.06)
    /// Window chrome under the tabs (selected tab + top bar): one surface, so the tab flows into the bar.
    static let chrome = Color.ink.opacity(0.07)
    static let chromeHairline = Color.ink.opacity(0.10)
    static let tabSelected = chrome
}

/// Spacing tokens on a 4 pt grid (one scale for every margin and gap; no loose numbers in views).
enum MocaSpace {
    static let xxs: CGFloat = 2
    static let xs: CGFloat = 4
    static let s: CGFloat = 8
    static let m: CGFloat = 12
    static let l: CGFloat = 16
}

/// Motion tokens. Springs to arrive, faster ease-in to leave, short stagger; everything collapses to a
/// short fade when the user enables Reduce Motion.
enum MocaMotion {
    static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    static var drawerIn: Animation {
        reduceMotion ? .easeOut(duration: 0.1) : .spring(response: 0.38, dampingFraction: 0.86)
    }
    static var drawerOut: Animation {
        reduceMotion ? .easeOut(duration: 0.1) : .easeIn(duration: 0.24)
    }
    /// Between Analyze and the library. One edge moves, once and without bounce, so it stays with Reduce Motion:
    /// without it the window jumps to three times its height.
    static let modeDuration: TimeInterval = 0.36

    static var state: Animation { .easeOut(duration: 0.15) }
    static var pop: Animation {
        reduceMotion ? .easeOut(duration: 0.1) : .spring(response: 0.32, dampingFraction: 0.8)
    }

    /// Delay between items revealed in sequence (lanes, wheel slices).
    static let staggerStep: TimeInterval = 0.04
    /// Delay between cue flags appearing one by one (M2).
    static let cueStaggerStep: TimeInterval = 0.09
}

/// Frosted window background: blurs whatever is behind the window — the closest native material before
/// macOS 26's Liquid Glass (which needs the macOS 26 SDK; add a `glassEffect` branch when building with it).
///
/// Installed at window level, below SwiftUI's hosting view. Inside a SwiftUI background the effect view
/// lives in a layer-backed subtree and the window server never applies the behind-window blur: the window
/// just turned transparent.
final class GlassBackdrop: NSVisualEffectView {
    static func install(in window: NSWindow, material: NSVisualEffectView.Material = .hudWindow) {
        guard let content = window.contentView, let frame = content.superview,
              !frame.subviews.contains(where: { $0 is GlassBackdrop }) else { return }
        let backdrop = GlassBackdrop(frame: frame.bounds)
        backdrop.material = material
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active            // stay frosted when the window is not key
        backdrop.autoresizingMask = [.width, .height]
        frame.addSubview(backdrop, positioned: .below, relativeTo: content)
    }
}

/// Dark, the one it was drawn for, and light, its opposite.
enum MocaLook: String, CaseIterable {
    case dark, light
    static let key = "MocaLook"
    var appearance: NSAppearance? { NSAppearance(named: self == .light ? .aqua : .darkAqua) }
}

private struct MocaLooked: ViewModifier {
    @AppStorage(MocaLook.key) private var look = MocaLook.dark

    func body(content: Content) -> some View {
        content.preferredColorScheme(look == .light ? .light : .dark)
            // Panels and menus are windows of their own.
            .onAppear { NSApp.appearance = look.appearance }
            .onChange(of: look) { NSApp.appearance = $0.appearance }
    }
}

/// Every colour that is not a meaning is one of these, so light is dark turned around.
extension Color {
    /// White in the dark, black in the light.
    static let ink = tone(1)
    /// Black in the dark, white in the light.
    static let paper = tone(0)
    static func tone(_ white: Double) -> Color { look(dark: Color(white: white), light: Color(white: 1 - white)) }
    static func look(dark: Color, light: Color) -> Color {
        let dark = NSColor(dark), light = NSColor(light)
        return Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .aqua ? light : dark })
    }
}

extension ShapeStyle where Self == Color {
    static var ink: Color { Color.ink }
    static var paper: Color { Color.paper }
}

/// A sheet of glass that floats over the window: Liquid Glass on macOS 26, and before it a blur with light on its rim.
private struct MocaGlass: ViewModifier {
    let radius: CGFloat
    /// How much the dark one is darkened, for what is read over it.
    let shade: Double

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if #available(macOS 26.0, *) {
            content.background { Color.clear.glassEffect(.regular.tint(Color.paper.opacity(0.35)), in: shape) }.clipShape(shape)
        } else {
            content
                .background {
                    ZStack {
                        shape.fill(.ultraThinMaterial)
                        shape.fill(Color.look(dark: .black.opacity(shade), light: .white.opacity(0.62)))
                        shape.fill(LinearGradient(colors: [.white.opacity(0.10), .clear], startPoint: .top, endPoint: .center))
                    }
                }
                .clipShape(shape)
                .overlay {
                    shape.strokeBorder(LinearGradient(stops: [.init(color: .white.opacity(0.50), location: 0), .init(color: .white.opacity(0.08), location: 0.35),
                                                              .init(color: .white.opacity(0.06), location: 0.7), .init(color: .white.opacity(0.28), location: 1)],
                                                      startPoint: .topLeading, endPoint: .bottomTrailing)).allowsHitTesting(false)
                }
        }
    }
}

extension View {
    func mocaGlass(radius: CGFloat, shade: Double = 0.34) -> some View { modifier(MocaGlass(radius: radius, shade: shade)) }

    /// Dark or light, as chosen in Settings.
    func mocaLook() -> some View { modifier(MocaLooked()) }

    /// Panels with colored text need a darker glass: over the plain one the green loses its contrast.
    /// The extra size reaches the arrow, which the panel draws outside its content.
    func solidPopover() -> some View { background(Color.tone(0.04).opacity(0.55).padding(-60)) }
}
