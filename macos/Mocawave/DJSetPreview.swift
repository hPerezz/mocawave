import AppKit
import SwiftUI

/// The whole night on one line: moments on top, tracks alternating between two decks so every mix is
/// the stretch where both decks have sound, and the clock underneath.
struct DJSetPreview: View {
    let set: DJLiveSet
    let schedule: DJSetSchedule
    let metadata: [URL: DJTrackMetadata]
    @ObservedObject var signals: DJSignalQueue
    @ObservedObject var waveforms: DJWaveformQueue
    let vm: AudioPlayerViewModel
    let selection: URL?
    let select: (URL) -> Void
    let play: (URL, Double) -> Void
    /// Moves playback to a point of the night without changing whether it is playing.
    let seek: (URL, Double) -> Void
    /// What sits in the bottom right corner.
    var accessory: AnyView? = nil
    @State private var hover: CGPoint?
    /// Where the marker was put, until playback gets there.
    @State private var marker: Double?
    @State private var wide: CGFloat = 0

    private static let band: CGFloat = 18
    private static let deck: CGFloat = 32
    /// Room between the decks for the ribbon that carries one track into the next.
    private static let gap: CGFloat = 12
    private static let axis: CGFloat = 20
    private static var decks: CGFloat { band + 6 }
    private static var height: CGFloat { decks + deck * 2 + gap + axis }

    private var span: Double { max(1, schedule.end, Double(set.minutes * 60)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            GeometryReader { geometry in
                ZStack(alignment: .topLeading) {
                    Canvas { context, size in draw(context, size: size) }
                    DJSetPlayhead(vm: vm, marker: $marker, slots: schedule.slots, span: span, start: set.startsAt,
                                  width: geometry.size.width, top: Self.band + 1, height: Self.decks - Self.band - 1 + Self.deck * 2 + Self.gap)
                    DJSetPointer(hover: { hover = $0 },
                                 drag: { marker = min(schedule.end, max(0, second(at: $0, width: geometry.size.width))) },
                                 click: { point, count in
                                     let point = CGPoint(x: min(max(point.x, 0), geometry.size.width - 0.5), y: point.y)
                                     let time = second(at: point, width: geometry.size.width)
                                     guard let slot = slot(at: point, width: geometry.size.width) else { marker = nil; return }
                                     marker = time
                                     select(slot.url)
                                     if count == 2 { play(slot.url, time - slot.start) } else { seek(slot.url, time - slot.start) }
                                 })
                }
            }
            .frame(height: Self.height)
            .background(GeometryReader { geometry in
                Color.clear.onAppear { wide = geometry.size.width }.onChange(of: geometry.size.width) { wide = $0 }
            })
            .overlay(alignment: .topLeading) {
                GeometryReader { geometry in
                    if let hover, let slot = slot(at: hover, width: geometry.size.width) {
                        let width = min(DJSetHoverCard.width, geometry.size.width)
                        card(slot).frame(width: width, height: DJSetHoverCard.height)
                            .offset(x: min(max(hover.x - width / 2, 0), geometry.size.width - width), y: -DJSetHoverCard.height - 6)
                    }
                }
                .allowsHitTesting(false)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Set timeline, \(schedule.slots.count) tracks, \(DJSetClock.length(schedule.end))")
            .accessibilityValue(DJSetClock.text(position ?? 0, start: set.startsAt))
            .accessibilityAdjustableAction { direction in
                let time = min(schedule.end - 1, max(0, (position ?? 0) + (direction == .increment ? 60 : -60)))
                guard let slot = schedule.slots.last(where: { $0.start <= time }) else { return }
                marker = time
                select(slot.url)
                seek(slot.url, time - slot.start)
            }
            HStack(spacing: 12) {
                GeometryReader { geometry in
                    // The pointer is measured along the whole timeline, not along this line.
                    Text(detail(width: wide > 0 ? wide : geometry.size.width)).lineLimit(1).font(.caption).foregroundStyle(.secondary)
                        .frame(maxHeight: .infinity)
                }
                if let accessory { accessory.controlSize(.regular).fixedSize() }
            }
            .frame(height: accessory == nil ? 14 : 26)
        }
        .padding(.horizontal, 18).padding(.top, 10).padding(.bottom, 8)
        .background(Color.primary.opacity(0.025))
        .background {
            // Each track in the set keeps its waveform loaded while the preview is on screen.
            ZStack {
                ForEach(schedule.slots.map(\.url), id: \.self) { url in
                    Color.clear.frame(width: 0, height: 0)
                        .onAppear { waveforms.request(url) }
                        .onDisappear { waveforms.release(url) }
                }
            }
        }
    }

    private func second(at point: CGPoint, width: CGFloat) -> Double { Double(point.x / max(1, width)) * span }

    /// The marker, or where the playing track is in the night.
    private var position: Double? {
        marker ?? schedule.slots.first { $0.url == vm.loadedURL?.standardizedFileURL }.map { $0.start + vm.currentTime }
    }

    private func slot(at point: CGPoint, width: CGFloat) -> DJSetSchedule.Slot? {
        let time = second(at: point, width: width)
        let hits = schedule.slots.enumerated().filter { time >= $0.element.start && time < $0.element.end }
        // During a mix the pointer's deck decides which of the two tracks is meant.
        let lower = point.y > Self.decks + Self.deck + Self.gap / 2
        return (hits.first { ($0.offset % 2 == 1) == lower } ?? hits.first)?.element
    }

    private func name(_ url: URL) -> String { DJTrackName(url, title: metadata[url]?.title, artist: nil).title }

    private func detail(width: CGFloat) -> String {
        guard let hover, let slot = slot(at: hover, width: width) else {
            return String(localized: "Click or drag to move through the night · Double-click to play from there")
        }
        let time = second(at: hover, width: width)
        var parts = [DJSetClock.text(time, start: set.startsAt)]
        if set.moments?.indices.contains(slot.moment) == true { parts.append(set.moments![slot.moment].name) }
        if let part = signals.shapes[slot.url]?.part(at: time - slot.start) { parts.append(part.rawValue) }
        if let mix = slot.mixText { parts.append("mixes in over " + mix) }
        return parts.joined(separator: " · ")
    }

    /// The track under the pointer between its neighbours.
    private func card(_ slot: DJSetSchedule.Slot) -> some View {
        let index = schedule.slots.firstIndex(of: slot) ?? 0
        func side(_ index: Int) -> DJSetHoverCard.Side? {
            guard schedule.slots.indices.contains(index) else { return nil }
            let url = schedule.slots[index].url, info = metadata[url]
            return .init(title: name(url), metadata: info, energy: signals.energy(url, info)?.tenths, style: signals.style(url, info))
        }
        return DJSetHoverCard(previous: side(index - 1), current: side(index)!, next: side(index + 1))
    }

    /// Each track in the colour of its own energy.
    private func tint(_ url: URL) -> Color {
        signals.energy(url, metadata[url]).map { MocaTheme.energy(tenths: $0.tenths) } ?? .secondary
    }

    private func draw(_ context: GraphicsContext, size: CGSize) {
        let scale = size.width / CGFloat(span)
        let decks = Self.decks
        func top(_ index: Int) -> CGFloat { decks + (index % 2 == 0 ? 0 : Self.deck + Self.gap) }
        func x(_ seconds: Double) -> CGFloat { CGFloat(seconds) * scale }

        for (index, moment) in (set.moments ?? []).enumerated() {
            let slots = schedule.slots.filter { $0.moment == index }
            guard let first = slots.first, let last = slots.last else { continue }
            let next = schedule.slots.first { $0.moment > index }?.start ?? last.end
            let rect = CGRect(x: x(first.start), y: 0, width: max(1, x(next) - x(first.start) - 1.5), height: Self.band)
            let color = MocaTheme.energy(moment.energy)
            context.fill(Path(roundedRect: rect, cornerRadius: 3), with: .color(color))
            // Dark ink keeps the name readable on every energy colour. Short moments get smaller type.
            for points in [11.0, 9.5, 8.5] {
                let label = context.resolve(Text(moment.name).font(.system(size: points, weight: .semibold)).foregroundColor(.black.opacity(0.85)))
                guard label.measure(in: size).width + 6 < rect.width else { continue }
                context.draw(label, at: CGPoint(x: rect.midX, y: rect.midY))
                break
            }
        }

        for (index, slot) in schedule.slots.enumerated().dropFirst() {
            let last = schedule.slots[index - 1]
            handover(context, from: x(last.end), to: x(slot.start), upper: decks + Self.deck, downwards: index % 2 == 1,
                     colors: (tint(last.url), tint(slot.url)), fit: DJSetTransition(metadata[last.url], metadata[slot.url]).fit)
        }

        for (index, slot) in schedule.slots.enumerated() {
            let color = tint(slot.url)
            let shape = signals.shapes[slot.url]
            let rect = CGRect(x: x(slot.start), y: top(index),
                              width: max(1, x(slot.end) - x(slot.start)), height: Self.deck)
            let picked = slot.url == selection
            context.fill(Path(roundedRect: rect, cornerRadius: 3), with: .color(color.opacity(picked ? 0.34 : 0.16)))
            let bars = waveforms.results[slot.url]?.levels ?? []
            // One bar every two points stays legible however many tracks the night has.
            let count = min(bars.count, max(1, Int(rect.width / 2)))
            if !bars.isEmpty {
                let step = rect.width / CGFloat(count)
                for bar in 0..<count {
                    let from = bar * bars.count / count, to = max(from + 1, (bar + 1) * bars.count / count)
                    let value = CGFloat(bars[from..<to].max() ?? 0)
                    let height = max(1, value * (Self.deck - 10))
                    // Drops glow and breaks fade; without sections the loudness alone sets it.
                    let level = shape?.intensity(at: (Double(bar) + 0.5) / Double(count) * slot.duration) ?? Double(value)
                    context.fill(Path(CGRect(x: rect.minX + CGFloat(bar) * step, y: rect.midY - height / 2,
                                             width: max(0.8, step * 0.62), height: height)),
                                 with: .color(color.opacity(0.22 + 0.78 * level * (0.7 + 0.3 * Double(value)))))
                }
            }
            if picked {
                context.stroke(Path(roundedRect: rect.insetBy(dx: 0.75, dy: 0.75), cornerRadius: 3), with: .color(.primary.opacity(0.85)), lineWidth: 1.5)
            }
        }

        let bottom = decks + Self.deck * 2 + Self.gap
        let minutes = Int(span / 60)
        let step = [5, 10, 15, 30, 60].first { x(Double($0 * 60)) >= 52 } ?? 60
        let offset = set.startsAt.map { (step - $0 % step) % step } ?? 0
        for minute in Swift.stride(from: offset, through: minutes, by: step) {
            let position = x(Double(minute * 60))
            context.fill(Path(CGRect(x: position, y: bottom, width: 1, height: 4)), with: .color(.primary.opacity(0.3)))
            let label = context.resolve(Text(DJSetClock.text(Double(minute * 60), start: set.startsAt)).font(.system(size: 10).monospacedDigit()).foregroundColor(.secondary))
            let half = label.measure(in: size).width / 2
            context.draw(label, at: CGPoint(x: min(max(position, half), size.width - half), y: bottom + 10))
        }
        if schedule.end > Double(set.minutes * 60) + 1 {
            let position = x(Double(set.minutes * 60))
            context.fill(Path(CGRect(x: position, y: decks, width: size.width - position, height: Self.deck * 2 + Self.gap)), with: .color(.orange.opacity(0.18)))
        }
        if let landing = schedule.landing {
            let position = x(landing)
            let color: Color = schedule.anchorDrift == 0 ? .primary : .orange
            context.fill(Path(CGRect(x: position - 0.75, y: Self.band, width: 1.5, height: bottom - Self.band)), with: .color(color))
            var flag = Path()
            flag.move(to: CGPoint(x: position, y: Self.band)); flag.addLine(to: CGPoint(x: position + 9, y: Self.band + 4))
            flag.addLine(to: CGPoint(x: position, y: Self.band + 8)); flag.closeSubpath()
            context.fill(flag, with: .color(color))
        }
    }

    /// The end of one track pours into the start of the next on the other deck. The ribbon is broken in
    /// two when the tempo jumps, so that reads without colour.
    private func handover(_ context: GraphicsContext, from end: CGFloat, to start: CGFloat, upper: CGFloat, downwards: Bool,
                          colors: (Color, Color), fit: DJSetTransition.Fit) {
        let width: CGFloat = 12, lower = upper + Self.gap, middle = upper + Self.gap / 2
        // x of the ribbon's left side where it meets the upper and the lower deck.
        let top = downwards ? end - width : start, bottom = downwards ? start : end - width
        var ribbon = Path()
        ribbon.move(to: CGPoint(x: top, y: upper))
        ribbon.addCurve(to: CGPoint(x: bottom, y: lower), control1: CGPoint(x: top, y: middle), control2: CGPoint(x: bottom, y: middle))
        ribbon.addLine(to: CGPoint(x: bottom + width, y: lower))
        ribbon.addCurve(to: CGPoint(x: top + width, y: upper), control1: CGPoint(x: bottom + width, y: middle), control2: CGPoint(x: top + width, y: middle))
        ribbon.closeSubpath()
        var layer = context
        if fit == .jump {
            var open = Path()
            open.addRect(CGRect(x: min(top, bottom) - 1, y: upper, width: abs(top - bottom) + width + 2, height: Self.gap / 2 - 1.5))
            open.addRect(CGRect(x: min(top, bottom) - 1, y: middle + 1.5, width: abs(top - bottom) + width + 2, height: Self.gap / 2 - 1.5))
            layer.clip(to: open)
        }
        let ends = downwards ? [colors.0, colors.1] : [colors.1, colors.0]
        layer.fill(ribbon, with: .linearGradient(Gradient(colors: ends.map { $0.opacity(0.5) }),
                                                 startPoint: CGPoint(x: 0, y: upper), endPoint: CGPoint(x: 0, y: lower)))
    }
}

/// Follows playback on its own so the night is not redrawn on every tick.
private struct DJSetPlayhead: View {
    @ObservedObject var vm: AudioPlayerViewModel
    @Binding var marker: Double?
    let slots: [DJSetSchedule.Slot]
    let span: Double
    let start: Int?
    let width: CGFloat
    let top: CGFloat
    let height: CGFloat

    private var loaded: DJSetSchedule.Slot? { slots.first { $0.url == vm.loadedURL?.standardizedFileURL } }

    private var time: Double? {
        marker ?? loaded.flatMap { vm.duration > 0 ? $0.start + min(vm.currentTime, $0.duration) : nil }
    }

    var body: some View { Ticking(vm) { line } }

    private var line: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            if let time {
                let x = CGFloat(time / span) * width
                Rectangle().fill(Color.accentColor).frame(width: 2, height: height).offset(x: x - 1, y: top)
                Text(DJSetClock.text(time, start: start))
                    .font(.system(size: 10, weight: .semibold).monospacedDigit()).foregroundStyle(.white)
                    .frame(width: 38, height: 15).background(Color.accentColor, in: Capsule())
                    .offset(x: min(max(x - 19, 0), width - 38), y: top + height + 2)
            }
        }
        .allowsHitTesting(false)
        .onChange(of: vm.currentTime) { now in
            // Playback reached the marker: from here on the marker follows it.
            if let marker, let loaded, abs(loaded.start + now - marker) < 1.5 { self.marker = nil }
        }
        .onChange(of: vm.loadedURL) { _ in
            if let marker, let loaded, !(loaded.start...loaded.end).contains(marker) { self.marker = nil }
        }
    }
}

private struct DJSetPointer: NSViewRepresentable {
    let hover: (CGPoint?) -> Void
    let drag: (CGPoint) -> Void
    let click: (CGPoint, Int) -> Void

    func makeNSView(context: Context) -> PointerView { PointerView() }

    func updateNSView(_ view: PointerView, context: Context) {
        view.hover = hover
        view.drag = drag
        view.click = click
    }

    final class PointerView: NSView {
        var hover: (CGPoint?) -> Void = { _ in }
        var drag: (CGPoint) -> Void = { _ in }
        var click: (CGPoint, Int) -> Void = { _, _ in }
        override var isFlipped: Bool { true }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach { removeTrackingArea($0) }
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect],
                                           owner: self, userInfo: nil))
        }

        private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }
        override func mouseEntered(with event: NSEvent) { hover(point(event)) }
        override func mouseMoved(with event: NSEvent) { hover(point(event)) }
        override func mouseExited(with event: NSEvent) { hover(nil) }
        override func mouseDown(with event: NSEvent) { drag(point(event)) }
        override func mouseDragged(with event: NSEvent) { hover(point(event)); drag(point(event)) }
        override func mouseUp(with event: NSEvent) { click(point(event), event.clickCount) }
    }
}

/// A small table: the track before, this one and the next side by side, with the change between them.
/// Rows are tempo, key, energy and style; the values name themselves.
private struct DJSetHoverCard: View {
    static let width: CGFloat = 430
    static let height: CGFloat = 82

    struct Side { let title: String; let metadata: DJTrackMetadata?; let energy: Int?; let style: String? }
    /// A change and whether it blends. Icons repeat what the colour says.
    private typealias Change = (text: String, fits: Bool?)

    let previous: Side?
    let current: Side
    let next: Side?

    var body: some View {
        VStack(spacing: 1) {
            line({ $0.title }, { _, _ -> Change? in nil }, header: true)
            line({ $0.metadata?.bpm.map { "\($0) BPM" } }) { a, b in
                DJSetTransition(a.metadata, b.metadata).tempoChange.map {
                    (abs($0) < 0.0005 ? "same" : String(format: "%+.1f%%", $0 * 100), abs($0) <= 0.04)
                }
            }
            line({ $0.metadata?.key.map { KeyNotation.current.text($0) } }) { a, b in
                DJSetTransition(a.metadata, b.metadata).keySteps.map { ($0 == 0 ? "same" : $0 == 1 ? "1 step" : "\($0) steps", $0 <= 1) }
            }
            line({ $0.energy.map { "E\($0)" } }, cup: true) { a, b in
                guard let from = a.energy, let to = b.energy else { return nil }
                return (from == to ? "same" : String(format: "%+d", to - from), abs(to - from) <= 2)
            }
            line({ $0.style }) { a, b in
                guard let from = a.style, let to = b.style else { return nil }
                let near = DJTag.family(from) == DJTag.family(to)
                return (from == to ? "same" : near ? "close" : "", near)
            }
        }
        .font(.system(size: 10.5).monospacedDigit())
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .mocaGlass(radius: 12)
        .shadow(color: .black.opacity(0.3), radius: 6, y: 2)
    }

    private func line(_ value: @escaping (Side) -> String?, cup: Bool = false, _ change: @escaping (Side, Side) -> Change?, header: Bool = false) -> some View {
        func cell(_ side: Side?, now: Bool = false) -> some View {
            HStack(spacing: 4) {
                if cup, let energy = side?.energy { EnergyCup(tenths: energy, height: 13) }
                Text(side.map { value($0) ?? "—" } ?? "").fontWeight(now ? .semibold : .regular)
                    .foregroundColor(now ? .primary : .primary.opacity(0.8)).lineLimit(1)
            }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        func step(_ from: Side?, _ to: Side?) -> some View {
            let found = from.flatMap { from in to.flatMap { change(from, $0) } }
            return HStack(spacing: 4) {
                if header, from != nil, to != nil { Image(systemName: "arrow.right").foregroundStyle(.secondary) }
                if let found {
                    Image(systemName: found.fits == true ? "checkmark" : "exclamationmark.triangle.fill").font(.system(size: 8, weight: .bold))
                    if !found.text.isEmpty { Text(found.text).lineLimit(1) }
                }
            }
            .foregroundColor(found?.fits == true ? MocaTheme.color(for: .perfect) : MocaTheme.energy(4))
            .frame(width: 58, alignment: .leading)
        }
        return HStack(spacing: 6) {
            cell(previous)
            step(previous, current)
            cell(current, now: true)
            step(current, next)
            cell(next)
        }
        .frame(height: 14)
    }
}
