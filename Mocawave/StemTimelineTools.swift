import SwiftUI

struct StemToolMenuLabel: View {
    let title: String
    var icon: String? = nil
    var color: Color = .secondary

    var body: some View {
        HStack(spacing: 4) {
            if let icon {
                Image(systemName: icon)
                    .accessibilityHidden(true)
            }
            Text(title).monospacedDigit()
        }
        .foregroundColor(color)
        .frame(minHeight: 22)
    }
}

private struct StemToolGroup: ViewModifier {
    var tint: Color = .white

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 3)
            .frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 7).fill(tint.opacity(0.055)))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(tint.opacity(0.12), lineWidth: 1))
    }
}

private struct StemToolButton: View {
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false
    let title: String
    var icon: String? = nil
    var showsTitle = false
    var selected = false
    var accessibilityName: String? = nil
    var stateValue: String? = nil
    var hint: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let icon {
                    Image(systemName: icon).accessibilityHidden(true)
                }
                if showsTitle {
                    Text(title).monospacedDigit()
                }
            }
            .padding(.horizontal, showsTitle ? 4 : 0)
            .frame(minWidth: 22, minHeight: 22)
            .foregroundColor(selected ? .cyan : .primary)
            .opacity(enabled ? 1 : 0.3)
            .background(RoundedRectangle(cornerRadius: 5)
                .fill(selected ? Color.blue.opacity(0.22) : Color.white.opacity(hovered && enabled ? 0.10 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(hint ?? title)
        .accessibilityLabel(accessibilityName ?? title)
        .accessibilityValue(stateValue ?? "")
    }
}

struct StemTimelineTools<MIDI: View, BarsMenu: View>: View {
    let compact: Bool
    let bars: Int?
    let peakEnabled: Bool
    let loopActive: Bool
    let loopEnabled: Bool
    let selectionLength: Double?
    let scale: Double
    let canPanLeft: Bool
    let canPanRight: Bool
    let onPeak: () -> Void
    let onLoop: () -> Void
    let onClear: () -> Void
    let onPanLeft: () -> Void
    let onZoomOut: () -> Void
    let onFit: () -> Void
    let onZoomIn: () -> Void
    let onPanRight: () -> Void
    @ViewBuilder let midi: () -> MIDI
    @ViewBuilder let barsMenu: () -> BarsMenu

    private var scaleTitle: String {
        scale.formatted(.number.precision(.fractionLength(0...1))) + "×"
    }

    var body: some View {
        HStack(spacing: 4) {
            midi().modifier(StemToolGroup(tint: .purple))
            HStack(spacing: 1) {
                if let bars {
                    barsMenu()
                    StemToolButton(title: "Peak", icon: "waveform", showsTitle: !compact,
                                   hint: "Loop the fullest \(bars) bars by sustained energy and overlapping stems",
                                   action: onPeak)
                        .disabled(!peakEnabled)
                }
                StemToolButton(title: "Loop", icon: "repeat", showsTitle: !compact, selected: loopActive,
                               stateValue: loopActive ? "On" : "Off",
                               hint: loopActive ? "Turn off loop (L)" : "Loop selection or playhead (L) · Drag to select · ⌥-drag or click a section to loop",
                               action: onLoop)
                    .disabled(!loopEnabled)
            }
            .modifier(StemToolGroup())
            if let selectionLength {
                HStack(spacing: 0) {
                    Text(String(format: "%.1fs", selectionLength))
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                        .padding(.leading, 3)
                        .accessibilityLabel("Selected duration " + String(format: "%.1f seconds", selectionLength))
                    StemToolButton(title: "Clear selection and loop", icon: "xmark", action: onClear)
                }
                .modifier(StemToolGroup())
            }
            HStack(spacing: 0) {
                StemToolButton(title: "Previous page", icon: "chevron.left", action: onPanLeft)
                    .disabled(!canPanLeft)
                if compact {
                    Menu {
                        Button("Zoom out", action: onZoomOut).disabled(scale <= 1)
                        Button("Fit track", action: onFit)
                        Button("Zoom around selection or playhead", action: onZoomIn).disabled(scale >= 16)
                    } label: {
                        StemToolMenuLabel(title: scaleTitle)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Zoom")
                } else {
                    StemToolButton(title: "Zoom out", icon: "minus", action: onZoomOut)
                        .disabled(scale <= 1)
                    StemToolButton(title: scaleTitle, showsTitle: true, accessibilityName: "Fit track", stateValue: scaleTitle, hint: "Fit track", action: onFit)
                    StemToolButton(title: "Zoom in", icon: "plus", hint: "Zoom around selection or playhead", action: onZoomIn)
                        .disabled(scale >= 16)
                }
                StemToolButton(title: "Next page", icon: "chevron.right", action: onPanRight)
                    .disabled(!canPanRight)
            }
            .modifier(StemToolGroup())
        }
        .font(.system(size: 11, weight: .medium))
        .fixedSize()
    }
}
