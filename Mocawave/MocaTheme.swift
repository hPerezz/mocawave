import AppKit
import SwiftUI

/// Single source for colours and motion so every feature (drawers, Camelot, cues, stems) shares one rhythm.
enum MocaTheme {
    // Shared surfaces from the Mix and Stems frames.
    static let canvas = Color(red: 8/255, green: 13/255, blue: 28/255)
    static let secondaryText = Color(red: 160/255, green: 174/255, blue: 196/255)
    static let segmentSelected = Color(red: 48/255, green: 62/255, blue: 86/255)
    static let segmentWell = Color(red: 9/255, green: 15/255, blue: 28/255)
    static let wavePlayed = Color(red: 207/255, green: 220/255, blue: 241/255)
    static let waveRemaining = Color(red: 85/255, green: 103/255, blue: 131/255)
    static let transportGradient = LinearGradient(stops: [
        .init(color: Color(red: 24/255, green: 36/255, blue: 59/255), location: 0),
        .init(color: Color(red: 17/255, green: 24/255, blue: 42/255), location: 0.62),
        .init(color: Color(red: 16/255, green: 22/255, blue: 38/255), location: 1)
    ], startPoint: .leading, endPoint: .trailing)

    // MARK: Compatibility tiers (Camelot)
    static func color(for tier: CamelotTier) -> Color {
        switch tier {
        case .perfect: return Color(red: 0.13, green: 0.77, blue: 0.37)   // #22C55E
        case .good: return Color(red: 0.08, green: 0.72, blue: 0.65)      // #14B8A6
        case .energy: return Color(red: 0.96, green: 0.62, blue: 0.04)    // #F59E0B
        case .avoid: return Color.white.opacity(0.06)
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
    }

    // MARK: Surfaces (glass)
    /// Wells (waveform box, drawers) sit on the blurred window as slightly darker translucent panes.
    static let panelBackground = canvas
    static let panelStroke = Color.white.opacity(0.055)
    static let panelRadius: CGFloat = 12
    static let barBackground = Color.white.opacity(0.06)
    /// Window chrome under the tabs (selected tab + top bar): one surface, so the tab flows into the bar.
    static let chrome = Color.white.opacity(0.07)
    static let chromeHairline = Color.white.opacity(0.10)
    static let tabSelected = segmentSelected.opacity(0.72)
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
    /// Window frame animation matching drawerIn / drawerOut.
    static var windowInDuration: TimeInterval { reduceMotion ? 0 : 0.32 }
    static var windowOutDuration: TimeInterval { reduceMotion ? 0 : 0.22 }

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
