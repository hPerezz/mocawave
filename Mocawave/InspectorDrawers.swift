import SwiftUI

/// Panels that open below the player strip. Order of `allCases` = stacking order.
enum InspectorDrawer: String, CaseIterable, Identifiable {
    case stems
    var id: String { rawValue }

    var title: String {
        switch self {
        case .stems: return "STEMS"
        }
    }

    var shortcutHint: String {
        switch self {
        case .stems: return "M"
        }
    }

    /// Height of the panel itself (without the gap above it). The stems panel follows its content (state,
    /// lane count, collapsed lanes): the caller passes `StemLanesView.panelHeight(...)`.
    func height(stems: CGFloat) -> CGFloat {
        switch self {
        case .stems: return stems
        }
    }

    static let gap: CGFloat = 10
    static let bottomInset: CGFloat = 14
    /// Panel chrome around the content: top padding 6 + header 24 + spacing 6 + bottom padding 10.
    static let chromeHeight: CGFloat = 46

    /// Extra window content height needed for a set of open drawers.
    static func extraHeight(for open: [InspectorDrawer], stemsHeight: CGFloat) -> CGFloat {
        guard !open.isEmpty else { return 0 }
        return open.reduce(0) { $0 + gap + $1.height(stems: stemsHeight) } + bottomInset - gap
    }
}

/// Shared chrome for every drawer: same surface as the waveform box, a small header and a close button.
/// The accessory receives whether the actual panel width calls for compact controls.
struct DrawerPanel<Content: View, Accessory: View>: View {
    let drawer: InspectorDrawer
    let height: CGFloat
    var inline = false
    let onClose: () -> Void
    @ViewBuilder let accessory: (Bool) -> Accessory
    @ViewBuilder let content: () -> Content

    @State private var isCloseHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geometry in
                HStack(spacing: 8) {
                    if inline {
                        content().frame(maxWidth: .infinity).padding(.trailing, 6)
                    } else {
                        Text(drawer.title)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(MocaTheme.secondaryText)
                            .fixedSize()
                        Rectangle().fill(Color.white.opacity(0.12)).frame(width: 1, height: 12)
                        HStack(spacing: 8) {
                            accessory(geometry.size.width < 826)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Rectangle().fill(Color.white.opacity(0.12)).frame(width: 1, height: 14)
                    }
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(.white.opacity(isCloseHovered ? 0.95 : 0.6))
                            .frame(width: 22, height: 22)
                            .background(Circle().fill(Color.white.opacity(isCloseHovered ? 0.1 : 0)))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .onHover { isCloseHovered = $0 }
                    .help("Close (\(drawer.shortcutHint))")
                    .accessibilityLabel("Close \(drawer.title.lowercased()) panel")
                }
                .frame(maxHeight: .infinity)
            }
            .frame(height: inline ? max(0, height - 16) : 24)
            if !inline {
                content().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, inline ? 8 : 6)
        .padding(.bottom, inline ? 8 : 10)
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .background(MocaTheme.panelBackground)
        .clipShape(RoundedRectangle(cornerRadius: MocaTheme.panelRadius))
        .overlay(RoundedRectangle(cornerRadius: MocaTheme.panelRadius).stroke(MocaTheme.panelStroke, lineWidth: 1))
    }
}

extension DrawerPanel where Accessory == EmptyView {
    init(drawer: InspectorDrawer, height: CGFloat, onClose: @escaping () -> Void, @ViewBuilder content: @escaping () -> Content) {
        self.init(drawer: drawer, height: height, onClose: onClose, accessory: { _ in EmptyView() }, content: content)
    }
}

/// Key and tempo are independent from the mixer and spectrum drawers.
struct TopBarAdjustmentCell: View {
    let title: String
    let value: String
    let hint: String
    let isOpen: Bool
    let modified: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    Text(title.uppercased())
                        .font(.system(size: 10, weight: .medium))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 7, weight: .semibold))
                        .rotationEffect(.degrees(isOpen ? 180 : 0))
                        .opacity(isHovered || isOpen ? 1 : 0.45)
                }
                .foregroundColor(MocaTheme.secondaryText)
                .lineLimit(1)
                Text(value)
                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                    .foregroundColor(modified ? MocaTheme.Stem.guitar : .white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(isOpen ? 0.08 : (isHovered ? 0.05 : 0))))
            .contentShape(Rectangle())
            .animation(MocaMotion.state, value: isOpen)
            .animation(MocaMotion.state, value: isHovered)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(hint)
        .accessibilityLabel("\(title) \(value)")
        .accessibilityHint(hint)
    }
}

/// Top-bar STEMS cell: opens the stems drawer and shows where separation is at a glance
/// (idle chevron · inline progress · ready check · agent offline).
struct TopBarStemsCell: View {
    let state: StemsState
    let isOpen: Bool
    let action: () -> Void

    static let width: CGFloat = 96

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(iconColor)
                    .frame(width: 11)
                if state.isWorking {
                    StemProgressBar(progress: state.displayProgress)
                        .frame(height: 3)
                    Text(state.displayProgress.map { "\(Int(($0 * 100).rounded(.down)))%" } ?? "···")
                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                        .foregroundColor(.white.opacity(0.92))
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize()
                } else {
                    Text("STEMS")
                        .font(.system(size: 8, weight: .semibold, design: .monospaced))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                    if state == .ready {
                        Image(systemName: "checkmark")
                            .font(.system(size: 7, weight: .heavy))
                            .foregroundColor(.accentColor)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 7, weight: .bold))
                        .foregroundColor(.white.opacity(isHovered || isOpen ? 0.85 : 0.45))
                        .rotationEffect(.degrees(isOpen ? 180 : 0))
                }
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(Rectangle().fill(Color.white.opacity(isOpen ? 0.07 : (isHovered ? 0.05 : 0))))
            .contentShape(Rectangle())
            .animation(MocaMotion.state, value: isOpen)
            .animation(MocaMotion.state, value: isHovered)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(help)
        .accessibilityLabel("Stems. \(accessibilityStatus)")
        .accessibilityHint(isOpen ? "Closes the stems panel" : "Opens the stems panel")
    }

    private var icon: String {
        switch state {
        case .offline: return "power"
        case .failed: return "exclamationmark.triangle"
        default: return "slider.horizontal.3"
        }
    }

    private var iconColor: Color {
        switch state {
        case .failed: return MocaTheme.Cue.drop
        case .offline: return .white.opacity(0.5)
        default: return isOpen || state.isWorking || state == .ready ? .accentColor : .white.opacity(0.72)
        }
    }

    private var help: String {
        switch state {
        case .offline: return "Stems engine not running · open to start it (M)"
        case .failed(let m): return "Stems failed: \(m) (M)"
        case .ready: return "Stems ready (M)"
        default:
            if state.isWorking { return "\(state.stageLabel)… (M)" }
            return "Stems (M)"
        }
    }

    private var accessibilityStatus: String {
        switch state {
        case .ready: return "Ready"
        case .offline: return "Engine not running"
        case .failed(let m): return "Failed: \(m)"
        default:
            if let p = state.displayProgress { return "\(state.stageLabel), \(Int(p * 100)) percent" }
            return state.isWorking ? state.stageLabel : "Not separated"
        }
    }
}

enum InspectorSize {
    static func fit(_ proposed: CGFloat, available: CGFloat) -> CGFloat {
        min(max(0, available), max(available < 156 ? 88 : 156, proposed))
    }
}

/// Sample the lanes inside the window, leaving the foreground plots untouched.
private struct InspectorGlass: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder var body: some View {
        if reduceTransparency {
            Color(white: 0.115)
        } else {
            if #available(macOS 26.0, *) {
                Color.clear.glassEffect(.regular.tint(.black.opacity(0.18)), in: Rectangle())
            } else {
                Rectangle().fill(.thinMaterial).overlay(Color.black.opacity(0.22))
            }
        }
    }
}

struct FloatingInspector<Panel: View>: View {
    let available: CGFloat
    let title: String
    let close: () -> Void
    @ViewBuilder var panel: (CGFloat) -> Panel
    @AppStorage("stemInspectorHeight") private var large = 184.0
    @AppStorage("mixInspectorHeight") private var small = 116.0
    @State private var origin: CGFloat?
    @State private var dragging: CGFloat?

    var body: some View {
        let compact = available < 156
        let height = InspectorSize.fit(dragging ?? (compact ? small : large), available: available)
        VStack(spacing: 0) {
            ZStack {
                Capsule().fill(Color.white.opacity(0.36)).frame(width: 42, height: 4)
                Text(title).font(.system(size: 10, weight: .semibold))
                    .foregroundColor(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 24)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    if origin == nil { origin = height }
                    dragging = InspectorSize.fit((origin ?? height) - value.translation.height, available: available)
                }
                .onEnded { _ in
                    if compact { small = dragging ?? height } else { large = dragging ?? height }
                    origin = nil
                    dragging = nil
                })
            .accessibilityLabel("Inspector height")
            .accessibilityAdjustableAction { direction in
                let next = InspectorSize.fit(height + (direction == .increment ? 12 : -12), available: available)
                if compact { small = next } else { large = next }
            }
            .overlay(alignment: .trailing) {
                Button(action: close) {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
                        .frame(width: 24, height: 24).contentShape(Rectangle())
                }.buttonStyle(.plain).help("Close (Esc)")
            }
            panel(max(0, height - 32)).clipped()
        }
        .padding(.horizontal, 26).padding(.bottom, 8)
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .background { InspectorGlass().allowsHitTesting(false) }
        .contentShape(Rectangle())
        .overlay(alignment: .top) { Rectangle().fill(MocaTheme.chromeHairline).frame(height: 1) }
        .shadow(color: .black.opacity(0.2), radius: 8, y: -2)
    }
}
