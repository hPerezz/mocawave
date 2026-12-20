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

struct StemTimelineLoop {
    static func length(_ bars: Int, grid: BeatGrid?, duration: Double,
                       active: Range<Double>?, selection: Range<Double>?, playhead: Double) -> Range<Double>? {
        guard [4, 8, 16].contains(bars), let grid,
              grid.barPeriod.isFinite, grid.barPeriod > 0, grid.downbeat.isFinite,
              duration.isFinite, duration > 0 else { return nil }
        let anchor = active?.lowerBound ?? selection?.lowerBound ?? playhead
        guard anchor.isFinite, anchor >= 0, anchor < duration else { return nil }
        let bar = grid.bar(at: anchor)
        let beginning = grid.time(ofBar: bar)
        let period = grid.time(ofBar: bar + 1) - beginning
        guard period > 0 else { return nil }
        // Preserve the anchor's musical position even when a free selection starts between beats.
        let phase = (anchor - beginning) / period
        let target = grid.time(ofBar: bar + bars)
        let targetPeriod = grid.time(ofBar: bar + bars + 1) - target
        let end = target + phase * targetPeriod
        guard end.isFinite, end > anchor, end <= duration + 1e-8 else { return nil }
        return anchor..<min(duration, end)
    }

    static func section(at time: Double, markers: [Double], duration: Double) -> Range<Double>? {
        guard duration > 0, time >= 0, time < duration else { return nil }
        let starts = Array(Set(markers.filter { $0 >= 0 && $0 < duration })).sorted()
        guard let start = starts.last(where: { $0 <= time }) else { return nil }
        let end = starts.first(where: { $0 > start }) ?? duration
        guard end - start >= 0.25 else { return nil }
        return start..<end
    }
}

struct StemLoopLengthMenu: View {
    let ranges: [Int: Range<Double>]
    let select: (Int) -> Void

    var body: some View {
        ForEach([4, 8, 16], id: \.self) { bars in
            Button("\(bars) bars") { select(bars) }
                .disabled(ranges[bars] == nil)
        }
    }
}

struct StemTimelineTools<MIDI: View>: View {
    let peakEnabled: Bool
    let loopActive: Bool
    let loopEnabled: Bool
    let onPeak: () -> Void
    let onLoop: () -> Void
    var loopLengths: [Int: Range<Double>] = [:]
    var onLoopLength: (Int) -> Void = { _ in }
    @ViewBuilder let midi: () -> MIDI

    var body: some View {
        HStack(spacing: 5) {
            HStack(spacing: 1) {
                StemToolButton(title: "Peak", icon: "waveform", showsTitle: true,
                               hint: "Loop the fullest 8 bars by sustained energy and overlapping stems",
                               action: onPeak)
                    .disabled(!peakEnabled)
                StemToolButton(title: "Loop", icon: "repeat", showsTitle: true, selected: loopActive,
                               stateValue: loopActive ? "On" : "Off",
                               hint: loopActive ? "Turn off loop (L)" : "Loop selection or section (L) · Drag to select · ⌥-drag or click a section to loop",
                               action: onLoop)
                    .disabled(!loopEnabled)
                    .contextMenu {
                        StemLoopLengthMenu(ranges: loopLengths, select: onLoopLength)
                    }
            }
            .modifier(StemToolGroup())
            midi().modifier(StemToolGroup())
        }
        .font(.system(size: 11, weight: .medium))
        .fixedSize()
    }
}
