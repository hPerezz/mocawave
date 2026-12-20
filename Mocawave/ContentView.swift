import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

struct LoadingWaveformView: View {
    let title: String
    @State private var dotCount = 0
    private let timer = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    init(title: String = "Loading waveform") {
        self.title = title
    }

    var body: some View {
        HStack(spacing: 0) {
            Text(title)
            Text(String(repeating: ".", count: dotCount))
        }
        .foregroundColor(.secondary)
        .onReceive(timer) { _ in
            withAnimation {
                dotCount = (dotCount + 1) % 4
            }
        }
    }
}

struct DebugWindow: View {
    @ObservedObject var viewModel: AudioPlayerViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Debug Log")
                .font(.headline)

            HStack {
                Text("isAnalyzingBPM:")
                Text(viewModel.isAnalyzingBPM ? "true" : "false")
                    .foregroundColor(viewModel.isAnalyzingBPM ? .yellow : .green)
            }
            HStack {
                Text("metadata BPM:")
                Text(viewModel.bpm.map { "\($0)" } ?? "nil")
                    .foregroundColor(viewModel.bpm != nil ? .green : .secondary)
            }
            HStack {
                Text("analyzed BPM:")
                Text(viewModel.analyzedBPM.map { "\($0)" } ?? "nil")
                    .foregroundColor(viewModel.analyzedBPM != nil ? .green : .secondary)
            }
            HStack {
                Text("isAnalyzingKey:")
                Text(viewModel.isAnalyzingKey ? "true" : "false")
                    .foregroundColor(viewModel.isAnalyzingKey ? .yellow : .green)
            }
            HStack {
                Text("key status:")
                Text(viewModel.keyAnalysisResult?.status.rawValue ?? "nil")
                    .foregroundColor(keyStatusColor(viewModel: viewModel))
            }
            HStack {
                Text("analyzed Key:")
                Text(debugKeyLabel(viewModel: viewModel))
                    .foregroundColor(keyStatusColor(viewModel: viewModel))
            }
            HStack {
                Text("camelot:")
                Text(viewModel.analyzedCamelot ?? "nil")
                    .foregroundColor(viewModel.analyzedCamelot != nil ? .green : .secondary)
            }
            HStack {
                Text("key confidence:")
                Text(viewModel.keyAnalysisResult.map { String(format: "%.2f", $0.confidence) } ?? "nil")
                    .foregroundColor(viewModel.keyAnalysisResult != nil ? .green : .secondary)
            }
            HStack {
                Text("key reason:")
                Text(viewModel.keyAnalysisResult?.uncertaintyReason?.rawValue ?? "nil")
                    .foregroundColor(viewModel.keyAnalysisResult?.uncertaintyReason != nil ? .orange : .secondary)
            }

            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(viewModel.debugLog.enumerated()), id: \.offset) { index, log in
                            Text(log)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundColor(.secondary)
                                .id(index)
                        }
                    }
                }
                .onChange(of: viewModel.debugLog.count) { _ in
                    if let last = viewModel.debugLog.indices.last {
                        proxy.scrollTo(last, anchor: .bottom)
                    }
                }
            }

            HStack {
                Button("Copy Logs") {
                    let text = viewModel.debugLogSnapshot().joined(separator: "\n")
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
                Button("Clear Log") {
                    viewModel.clearDebugLog()
                }
            }
        }
        .padding()
        .frame(width: 400, height: 300)
    }

    private func debugKeyLabel(viewModel: AudioPlayerViewModel) -> String {
        if let keyResult = viewModel.keyAnalysisResult {
            if keyResult.isResolved {
                return keyResult.key ?? "nil"
            }
            return "UNCERTAIN"
        }
        return "nil"
    }

    private func keyStatusColor(viewModel: AudioPlayerViewModel) -> Color {
        guard let keyResult = viewModel.keyAnalysisResult else { return .secondary }
        return keyResult.isResolved ? .green : .orange
    }
}

class FixedHeightWindowDelegate: NSObject, NSWindowDelegate {
    static var associatedKey = 0
    var fixedHeight: CGFloat
    init(fixedHeight: CGFloat) {
        self.fixedHeight = fixedHeight
    }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        let clampedWidth = min(max(frameSize.width, sender.minSize.width), sender.maxSize.width)
        let fixedFrameHeight = sender.frameRect(
            forContentRect: NSRect(origin: .zero, size: NSSize(width: clampedWidth, height: fixedHeight))
        ).height
        return NSSize(width: clampedWidth, height: fixedFrameHeight)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        MainActor.assumeIsolated {
            TabStore.shared.closeAll()   // the red button closes the window and every tab in it
        }
        return true
    }
}

struct VolumeFaceView: View {
    static let preferredWidth: CGFloat = 48
    static let preferredHeight: CGFloat = 36
    static let xEyesActivityThreshold: Double = 0.7

    let expression: Double
    let isDisabled: Bool
    let isSleeping: Bool
    let isAngry: Bool
    /// Drop moment: the whole mascot turns the drop red.
    var isDropping: Bool = false

    static func normalizedActivity(for expression: Double) -> Double {
        let clampedExpression = min(max(expression, -1), 1)
        return (clampedExpression + 1) / 2
    }

    static func usesXEyes(for expression: Double) -> Bool {
        normalizedActivity(for: expression) > xEyesActivityThreshold
    }

    private var clampedSmileExpression: Double {
        min(max(displayedSmileExpression, -0.4), 1)
    }

    private var displayedActivityExpression: Double {
        if isSleeping {
            return -0.6
        }
        if isAngry {
            return -0.2
        }
        return expression
    }

    private var displayedSmileExpression: Double {
        isSleeping ? 0.16 : expression
    }

    private var activity: Double {
        Self.normalizedActivity(for: displayedActivityExpression)
    }

    private var strokeColor: Color {
        if isDropping { return MocaTheme.Cue.drop }
        return Color.white.opacity(isDisabled ? 0.26 : 0.72)
    }

    private var accentColor: Color {
        if isDropping { return MocaTheme.Cue.drop }
        return Color.white.opacity(isDisabled ? 0.20 : 0.88)
    }

    var body: some View {
        GeometryReader { geometry in
            let drawingScale = min(
                geometry.size.width / Self.preferredWidth,
                geometry.size.height / Self.preferredHeight
            )
            let mugWidth = geometry.size.width * 0.44
            let mugHeight = geometry.size.height * 0.82
            let mugRect = CGRect(
                x: (geometry.size.width - mugWidth) / 2 - drawingScale,
                y: drawingScale,
                width: mugWidth,
                height: mugHeight
            )
            let rimY = mugRect.minY + mugHeight * 0.12
            let coffeeY = mugRect.minY + mugHeight * 0.24
            let mugBaseY = mugRect.maxY - mugHeight * 0.05
            let mugBaseInset = mugWidth * 0.14
            let mugWallInset = mugWidth * 0.04
            let eyeY = mugRect.midY - mugHeight * 0.06
            let eyeOffsetX = mugWidth * 0.15
            let eyeWidth = max(2.0 * drawingScale, mugWidth * 0.10)
            let eyeHeight = max(3.0 * drawingScale, mugHeight * 0.16)
            let showsXEyes = !isSleeping && Self.usesXEyes(for: expression)
            let xEyeSize = max(3.0 * drawingScale, mugWidth * 0.13)
            let xEyeLineWidth = 1.1 * drawingScale
            let leftEyeCenter = CGPoint(x: mugRect.midX - eyeOffsetX, y: eyeY)
            let rightEyeCenter = CGPoint(x: mugRect.midX + eyeOffsetX, y: eyeY)
            let sleepyEyeWidth = max(5.0 * drawingScale, mugWidth * 0.21)
            let smileY = mugRect.midY + mugHeight * 0.18
            let smileInset = mugWidth * 0.24
            let smileControlY = isAngry
                ? smileY
                : smileY + clampedSmileExpression * mugHeight * 0.22
            let shoulderY = mugRect.midY + mugHeight * 0.02
            let armDrop = geometry.size.height * 0.3
            let armLift = geometry.size.height * 0.9
            let handY = shoulderY + armDrop - activity * armLift
            let armSpread = mugWidth * (0.20 + activity * 0.20)
            let leftShoulder = CGPoint(x: mugRect.minX + mugWidth * 0.10, y: shoulderY)
            let rightShoulder = CGPoint(x: mugRect.maxX - mugWidth * 0.08, y: shoulderY)
            let leftHand = CGPoint(x: mugRect.minX - armSpread, y: handY)
            let rightHand = CGPoint(x: mugRect.maxX + armSpread, y: handY)
            let handSize = max(2.4 * drawingScale, mugWidth * 0.12)
            let armLineWidth = (1.2 + activity * 0.18) * drawingScale
            let smileLineWidth = (1.5 + activity * 0.25) * drawingScale
            let eyebrowWidth = max(6.0 * drawingScale, mugWidth * 0.20)
            let eyebrowLift = mugHeight * 0.10
            let eyebrowTilt = mugHeight * 0.05

            ZStack {
                Path { path in
                    path.move(to: CGPoint(x: mugRect.minX + mugWallInset, y: rimY))
                    path.addLine(to: CGPoint(x: mugRect.maxX - mugWallInset, y: rimY))
                    path.addLine(to: CGPoint(x: mugRect.maxX - mugBaseInset, y: mugBaseY))
                    path.addQuadCurve(
                        to: CGPoint(x: mugRect.minX + mugBaseInset, y: mugBaseY),
                        control: CGPoint(x: mugRect.midX, y: mugRect.maxY + mugHeight * 0.06)
                    )
                    path.addLine(to: CGPoint(x: mugRect.minX + mugWallInset, y: rimY))
                }
                .fill(isDropping ? MocaTheme.Cue.drop.opacity(0.35) : Color.white.opacity(isDisabled ? 0.05 : 0.08))

                Path { path in
                    path.move(to: leftShoulder)
                    path.addLine(to: leftHand)
                    path.move(to: rightShoulder)
                    path.addLine(to: rightHand)
                }
                .stroke(accentColor.opacity(0.92), style: StrokeStyle(lineWidth: armLineWidth, lineCap: .round, lineJoin: .round))

                Path { path in
                    path.move(to: CGPoint(x: mugRect.minX + mugWallInset, y: rimY))
                    path.addLine(to: CGPoint(x: mugRect.maxX - mugWallInset, y: rimY))
                    path.addLine(to: CGPoint(x: mugRect.maxX - mugBaseInset, y: mugBaseY))
                    path.addQuadCurve(
                        to: CGPoint(x: mugRect.minX + mugBaseInset, y: mugBaseY),
                        control: CGPoint(x: mugRect.midX, y: mugRect.maxY + mugHeight * 0.06)
                    )
                    path.addLine(to: CGPoint(x: mugRect.minX + mugWallInset, y: rimY))
                }
                .stroke(
                    strokeColor.opacity(0.88),
                    style: StrokeStyle(lineWidth: 1.2 * drawingScale, lineCap: .round, lineJoin: .round)
                )

                Path { path in
                    path.move(to: CGPoint(x: mugRect.minX + mugWidth * 0.14, y: coffeeY))
                    path.addQuadCurve(
                        to: CGPoint(x: mugRect.maxX - mugWidth * 0.14, y: coffeeY),
                        control: CGPoint(x: mugRect.midX, y: coffeeY - mugHeight * 0.10)
                    )
                    path.move(to: CGPoint(x: mugRect.minX + mugWidth * 0.24, y: mugBaseY - mugHeight * 0.04))
                    path.addQuadCurve(
                        to: CGPoint(x: mugRect.maxX - mugWidth * 0.24, y: mugBaseY - mugHeight * 0.04),
                        control: CGPoint(x: mugRect.midX, y: mugBaseY + mugHeight * 0.02)
                    )
                }
                .stroke(
                    strokeColor.opacity(0.60),
                    style: StrokeStyle(lineWidth: 1.0 * drawingScale, lineCap: .round)
                )

                if showsXEyes {
                    Path { path in
                        path.move(to: CGPoint(x: leftEyeCenter.x - xEyeSize / 2, y: leftEyeCenter.y - xEyeSize / 2))
                        path.addLine(to: CGPoint(x: leftEyeCenter.x + xEyeSize / 2, y: leftEyeCenter.y + xEyeSize / 2))
                        path.move(to: CGPoint(x: leftEyeCenter.x - xEyeSize / 2, y: leftEyeCenter.y + xEyeSize / 2))
                        path.addLine(to: CGPoint(x: leftEyeCenter.x + xEyeSize / 2, y: leftEyeCenter.y - xEyeSize / 2))

                        path.move(to: CGPoint(x: rightEyeCenter.x - xEyeSize / 2, y: rightEyeCenter.y - xEyeSize / 2))
                        path.addLine(to: CGPoint(x: rightEyeCenter.x + xEyeSize / 2, y: rightEyeCenter.y + xEyeSize / 2))
                        path.move(to: CGPoint(x: rightEyeCenter.x - xEyeSize / 2, y: rightEyeCenter.y + xEyeSize / 2))
                        path.addLine(to: CGPoint(x: rightEyeCenter.x + xEyeSize / 2, y: rightEyeCenter.y - xEyeSize / 2))
                    }
                    .stroke(accentColor, style: StrokeStyle(lineWidth: xEyeLineWidth, lineCap: .round))
                } else if isSleeping {
                    Path { path in
                        path.move(
                            to: CGPoint(
                                x: leftEyeCenter.x - sleepyEyeWidth / 2,
                                y: leftEyeCenter.y
                            )
                        )
                        path.addLine(
                            to: CGPoint(
                                x: leftEyeCenter.x + sleepyEyeWidth / 2,
                                y: leftEyeCenter.y
                            )
                        )

                        path.move(
                            to: CGPoint(
                                x: rightEyeCenter.x - sleepyEyeWidth / 2,
                                y: rightEyeCenter.y
                            )
                        )
                        path.addLine(
                            to: CGPoint(
                                x: rightEyeCenter.x + sleepyEyeWidth / 2,
                                y: rightEyeCenter.y
                            )
                        )
                    }
                    .stroke(
                        accentColor.opacity(0.96),
                        style: StrokeStyle(lineWidth: 1.2 * drawingScale, lineCap: .round, lineJoin: .round)
                    )
                } else {
                    Ellipse()
                        .fill(accentColor)
                        .frame(width: eyeWidth, height: eyeHeight)
                        .position(leftEyeCenter)

                    Ellipse()
                        .fill(accentColor)
                        .frame(width: eyeWidth, height: eyeHeight)
                        .position(rightEyeCenter)
                }

                if isAngry && !showsXEyes && !isSleeping {
                    Path { path in
                        path.move(
                            to: CGPoint(
                                x: leftEyeCenter.x - eyebrowWidth / 2,
                                y: leftEyeCenter.y - eyebrowLift - eyebrowTilt / 2
                            )
                        )
                        path.addLine(
                            to: CGPoint(
                                x: leftEyeCenter.x + eyebrowWidth / 2,
                                y: leftEyeCenter.y - eyebrowLift + eyebrowTilt / 2
                            )
                        )

                        path.move(
                            to: CGPoint(
                                x: rightEyeCenter.x - eyebrowWidth / 2,
                                y: rightEyeCenter.y - eyebrowLift + eyebrowTilt / 2
                            )
                        )
                        path.addLine(
                            to: CGPoint(
                                x: rightEyeCenter.x + eyebrowWidth / 2,
                                y: rightEyeCenter.y - eyebrowLift - eyebrowTilt / 2
                            )
                        )
                    }
                    .stroke(
                        accentColor.opacity(0.98),
                        style: StrokeStyle(lineWidth: 1.2 * drawingScale, lineCap: .round)
                    )
                }

                Path { path in
                    path.move(to: CGPoint(x: mugRect.minX + smileInset, y: smileY))
                    path.addQuadCurve(
                        to: CGPoint(x: mugRect.maxX - smileInset, y: smileY),
                        control: CGPoint(x: mugRect.midX, y: smileControlY)
                    )
                }
                .stroke(accentColor, style: StrokeStyle(lineWidth: smileLineWidth, lineCap: .round))

                Circle()
                    .fill(accentColor)
                    .frame(width: handSize, height: handSize)
                    .position(leftHand)

                Circle()
                    .fill(accentColor)
                    .frame(width: handSize, height: handSize)
                    .position(rightHand)
            }
        }
        .aspectRatio(Self.preferredWidth / Self.preferredHeight, contentMode: .fit)
        .opacity(isDisabled ? 0.7 : 1)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

enum CoffeeSteamStyle {
    case steam
    case sleep
    case co2   // drop moment: dense white jet
}

struct CoffeeSteamView: View {
    let expression: Double
    let isDisabled: Bool
    let cupHeight: CGFloat
    let style: CoffeeSteamStyle

    private let columnOffsets: [CGFloat] = [-0.16, 0.0, 0.16]
    private let sleepOffsets: [CGFloat] = [-0.10, 0.02, 0.16]
    private let co2Offsets: [CGFloat] = [-0.2, -0.1, 0, 0.1, 0.2]

    var body: some View {
        GeometryReader { geometry in
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: false)) { context in
                let size = geometry.size
                let rise = min(size.height * 0.42, cupHeight * 0.68) * 0.5
                let cupTop = size.height - cupHeight
                let startY = cupTop + cupHeight * 0.48 - 25
                let time = context.date.timeIntervalSinceReferenceDate

                ZStack {
                    switch style {
                    case .steam:
                        let lineWidth = max(2.2, cupHeight * 0.024)
                        let visibleColumnIndices = VolumeFaceView.usesXEyes(for: expression) ? Array(columnOffsets.indices) : [1]

                        ForEach(visibleColumnIndices, id: \.self) { index in
                            let offset = columnOffsets[index]
                            let path = steamPath(
                                in: size,
                                columnOffset: offset,
                                index: index,
                                time: time,
                                startY: startY,
                                rise: rise
                            )
                            let opacityPulse = 0.76 + 0.24 * sin(time * 1.35 + Double(index) * 0.85)
                            let softOpacity = (isDisabled ? 0.08 : 0.16) * opacityPulse
                            let coreOpacity = (isDisabled ? 0.15 : 0.30) * opacityPulse

                            path
                                .trim(from: 0.06, to: 1)
                                .stroke(
                                    Color.white.opacity(softOpacity),
                                    style: StrokeStyle(lineWidth: lineWidth * 2.4, lineCap: .round, lineJoin: .round)
                                )
                                .blur(radius: lineWidth * 0.9)

                            path
                                .trim(from: 0.06, to: 1)
                                .stroke(
                                    Color.white.opacity(coreOpacity),
                                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
                                )
                        }
                    case .co2:
                        // Five fast, nearly straight columns with dashes racing upward: a CO2 burst.
                        let lineWidth = max(3, cupHeight * 0.05)
                        ForEach(co2Offsets.indices, id: \.self) { index in
                            let x = size.width * (0.5 + co2Offsets[index])
                            let sway = CGFloat(sin(time * 9 + Double(index) * 1.7)) * size.width * 0.012
                            let top = startY - rise * (1.5 + 0.12 * CGFloat(sin(time * 7 + Double(index))))
                            let jet = Path { path in
                                path.move(to: CGPoint(x: x, y: startY))
                                path.addLine(to: CGPoint(x: x + sway, y: top))
                            }
                            jet.stroke(Color.white.opacity(0.35),
                                       style: StrokeStyle(lineWidth: lineWidth * 2.6, lineCap: .round))
                                .blur(radius: lineWidth)
                            jet.stroke(Color.white.opacity(0.9),
                                       style: StrokeStyle(lineWidth: lineWidth, lineCap: .round,
                                                          dash: [lineWidth * 2.2, lineWidth * 1.4],
                                                          dashPhase: CGFloat(time * 140)))
                        }
                    case .sleep:
                        ForEach(sleepOffsets.indices, id: \.self) { index in
                            let travelProgress = (time * 0.28 + Double(index) * 0.23).truncatingRemainder(dividingBy: 1)
                            let verticalLift = rise * CGFloat(0.14 + travelProgress * 0.98)
                            let drift = CGFloat(sin(time * 1.7 + Double(index) * 1.3)) * size.width * 0.035
                            let horizontalOffset = size.width * sleepOffsets[index] + drift
                            let fontSize = max(10, cupHeight * (0.14 + CGFloat(index) * 0.02 + CGFloat(travelProgress) * 0.015))
                            let opacity = (isDisabled ? 0.16 : 0.34) * (1.04 - travelProgress * 0.42)

                            Text("ZzZ")
                                .font(.system(size: fontSize, weight: .bold, design: .rounded))
                                .foregroundStyle(Color.white.opacity(opacity))
                                .rotationEffect(.degrees(-12 + Double(index) * 5))
                                .scaleEffect(0.88 + CGFloat(travelProgress) * 0.24)
                                .offset(x: horizontalOffset, y: -verticalLift - 22)
                                .blur(radius: CGFloat(0.2 + travelProgress * 0.6))
                        }
                    }
                }
                .frame(width: size.width, height: size.height)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func steamPath(
        in size: CGSize,
        columnOffset: CGFloat,
        index: Int,
        time: TimeInterval,
        startY: CGFloat,
        rise: CGFloat
    ) -> Path {
        let baseX = size.width * (0.5 + columnOffset)
        let phase = time * (0.9 + Double(index) * 0.12) + Double(index) * 1.6
        let firstBend = CGFloat(sin(phase * 1.25)) * size.width * 0.035
        let secondBend = CGFloat(cos(phase * 1.55 + 0.5)) * size.width * 0.06
        let thirdBend = CGFloat(sin(phase * 1.15 + 1.4)) * size.width * 0.08

        let p0 = CGPoint(x: baseX, y: startY)
        let p1 = CGPoint(x: baseX + firstBend, y: startY - rise * 0.26)
        let p2 = CGPoint(x: baseX + secondBend, y: startY - rise * 0.58)
        let p3 = CGPoint(x: baseX + thirdBend, y: startY - rise * 0.98)

        var path = Path()
        path.move(to: p0)
        path.addCurve(
            to: p1,
            control1: CGPoint(x: baseX + firstBend * 0.30, y: startY - rise * 0.10),
            control2: CGPoint(x: baseX + firstBend, y: startY - rise * 0.18)
        )
        path.addCurve(
            to: p2,
            control1: CGPoint(x: p1.x - firstBend * 0.16, y: startY - rise * 0.38),
            control2: CGPoint(x: p2.x, y: startY - rise * 0.48)
        )
        path.addCurve(
            to: p3,
            control1: CGPoint(x: p2.x, y: startY - rise * 0.74),
            control2: CGPoint(x: p3.x, y: startY - rise * 0.88)
        )
        return path
    }
}

struct CoffeeMessageArrowShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let width = rect.width
        let height = rect.height
        let bodyEndX = rect.maxX - width * 0.18
        let cornerRadius = height * 0.28

        path.move(to: CGPoint(x: rect.minX + cornerRadius, y: rect.minY))
        path.addLine(to: CGPoint(x: bodyEndX - cornerRadius * 0.45, y: rect.minY))
        path.addQuadCurve(
            to: CGPoint(x: bodyEndX, y: rect.minY + height * 0.18),
            control: CGPoint(x: bodyEndX + cornerRadius * 0.34, y: rect.minY)
        )
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        path.addLine(to: CGPoint(x: bodyEndX, y: rect.maxY - height * 0.18))
        path.addQuadCurve(
            to: CGPoint(x: bodyEndX - cornerRadius * 0.45, y: rect.maxY),
            control: CGPoint(x: bodyEndX + cornerRadius * 0.34, y: rect.maxY)
        )
        path.addLine(to: CGPoint(x: rect.minX + cornerRadius, y: rect.maxY))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX, y: rect.maxY - cornerRadius),
            control: CGPoint(x: rect.minX, y: rect.maxY)
        )
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + cornerRadius))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX + cornerRadius, y: rect.minY),
            control: CGPoint(x: rect.minX, y: rect.minY)
        )
        path.closeSubpath()
        return path
    }
}

struct CoffeeMessageArrowView: View {
    private let arrowFill = Color(red: 0.31, green: 0.33, blue: 0.37)
    private let accentFill = Color.accentColor

    var body: some View {
        ZStack(alignment: .leading) {
            Group {
                CoffeeMessageArrowShape()
                    .fill(accentFill.opacity(0.94))
                    .frame(width: 226, height: 52)
                    .offset(x: 5, y: 5)
            }

            Group {
                CoffeeMessageArrowShape()
                    .fill(arrowFill)
                    .frame(width: 226, height: 52)
                    .overlay(
                        CoffeeMessageArrowShape()
                            .stroke(
                                Color.black.opacity(0.96),
                                style: StrokeStyle(lineWidth: 3.2, lineCap: .round, lineJoin: .round)
                            )
                    )
            }

            Capsule()
                .fill(Color.white.opacity(0.08))
                .frame(width: 108, height: 10)
                .offset(x: 20, y: -11)

            Text("FEED ME WITH MUSIC,\nYOU MONSTER!!")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundColor(.white.opacity(0.92))
                .multilineTextAlignment(.center)
                .lineSpacing(1)
                .frame(width: 164)
                .offset(x: 16, y: -1)
        }
        .rotationEffect(.degrees(-2))
        .shadow(color: Color.black.opacity(0.18), radius: 8, y: 3)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct PlayPauseButton: View {
    static let size: CGFloat = 56

    let isPlaying: Bool
    let isDisabled: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: 24))
                .frame(width: Self.size, height: Self.size)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.white.opacity(isHovered ? 0.05: 0))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
        .disabled(isDisabled)
    }
}

struct TopBarDividerView: View {
    var body: some View {
        Rectangle()
            .fill(Color.white.opacity(0.08))
            .frame(width: 1)
            .padding(.vertical, 4)
    }
}

struct TopBarValueCell: View {
    let title: String
    let value: String

    var body: some View {
        HStack(spacing: 5) {
            Text(title)
                .font(.system(size: 8, weight: .semibold, design: .monospaced))
                .foregroundColor(.secondary)
                .lineLimit(1)

            Text(value)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundColor(.white.opacity(0.92))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

private struct OutputMeter<Cup: View>: View {
    @ViewBuilder let cup: () -> Cup
    let showDetails: Bool
    @ObservedObject var model: AudioPlayerViewModel
    @ObservedObject private var volume = PlayerVolume.shared
    @State private var hovering = false
    @State private var dragging = false

    private func tint(_ peak: Float) -> Color {
        switch PlayerLevel.band(peak) {
        case .quiet: return Color(white: 0.67)
        case .normal: return Color(red: 0.51, green: 0.78, blue: 0.65)
        case .nearLimit: return Color(red: 0.92, green: 0.71, blue: 0.41)
        case .clip: return MocaTheme.Cue.drop
        }
    }

    private func reading(_ value: Float?) -> String {
        guard let value, value.isFinite else { return "—" }
        return String(format: "%.1f", value)
    }

    var body: some View {
        let peak = model.isPlaying ? model.realtimeAmplitudeDB ?? -.infinity : -.infinity
        let level = min(1, max(0, (Double(peak) + 48) / 48))
        let gain = PlayerLevel.gain(at: volume.position)
        let gainText = gain > 0 ? reading(20 * log10f(gain)) + " dB" : "Mute"
        HStack(spacing: 0) {
            cup()
            ZStack(alignment: .bottom) {
                Capsule().fill(Color.black.opacity(0.38)).frame(width: 7)
                Capsule().fill(tint(peak))
                    .frame(width: 7, height: 52 * level)
                    .animation(MocaMotion.reduceMotion || peak >= 0 ? nil : .easeOut(duration: 0.12), value: level)
                Capsule().fill(Color.white).frame(width: 15, height: 3)
                    .shadow(radius: 1).offset(y: -49 * volume.position)
            }
            .frame(width: 26, height: 52)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                dragging = true
                volume.position = min(1, max(0, 1 - (Double(drag.location.y) - 1.5) / 49))
            }.onEnded { _ in dragging = false })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Player volume")
            .accessibilityValue(gainText)
            .accessibilityAdjustableAction { direction in
                volume.position = min(1, max(0, volume.position + (direction == .increment ? 0.05 : -0.05)))
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .frame(height: 90)
        .overlay(alignment: .topTrailing) {
            if showDetails && (hovering || dragging) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Volume   \(gainText)")
                    Divider()
                    Text("Peak     \(reading(model.realtimeAmplitudeDB)) dBFS")
                    Text("3 s      \(reading(model.realtimeLUFS)) LUFS")
                }
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .padding(12).frame(width: 170)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                .fixedSize()
                .shadow(color: .black.opacity(0.28), radius: 8, y: 3)
                // Keep the entire drag path free, even beyond the lower end of the fader.
                .offset(x: -34, y: 98)
                .allowsHitTesting(false)
            }
        }

    }
}

struct TopBarWaveformToggleCell: View {
    let isOn: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: isOn ? "checkmark.square.fill" : "square")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(iconColor)

                Text("RGB WAVE")
                    .font(.system(size: 8, weight: .semibold, design: .monospaced))
                    .foregroundColor(.white.opacity(0.86))
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(
                Rectangle()
                    .fill(Color.white.opacity(isHovered ? 0.05 : 0))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
        .help("Toggle colored waveform")
    }

    private var iconColor: Color {
        isOn ? Color.accentColor : Color.white.opacity(0.72)
    }
}

struct ContentView: View {
    @StateObject private var viewModel: AudioPlayerViewModel
    @State private var isDropTargeted = false
    @State private var isImportingAudio = false
    @State private var keyMonitor: Any?
    @State private var windowRef: NSWindow?
    @State private var showDebugWindow = false
    @State private var openDrawers: Set<InspectorDrawer> = []
    @ObservedObject private var tabStore: TabStore
    private var showTabs: Bool { tabStore.tabs.count > 1 }
    private enum Adjustment { case key, tempo, speed, details }
    @State private var adjustment: Adjustment?
    /// Applied stems panel height: follows the content (state, collapsed lanes) a beat later, together with
    /// the window, so quick state hops (idle → loading → ready on a cached track) resize once.
    @State private var stemsLayout: StemsLayout
    private var stemsPanelHeight: CGFloat { stemsLayout.height }
    private var stripHeight: CGFloat {
        let header = Self.topBarHeight + (showTabs ? TabStripMetrics.height : 0)
        return openDrawers.contains(.stems) ? header : header + Self.mainControlHeight + 40
    }

    // Apply the transport and the lanes together, including a cached tab's first layout.
    private struct StemsLayout: Equatable {
        let height: CGFloat

        init(state: StemsState, lanes: [StemLane], hasGrid: Bool, folded: Set<StemKind> = []) {
            let count = state == .ready ? lanes.filter { folded.contains($0.kind) }.count : 0
            height = StemLanesView.panelHeight(state: state, lanes: lanes, hasGrid: hasGrid)
                - CGFloat(count) * (StemLaneMetrics.laneHeight - StemLaneMetrics.foldedHeight)
        }
    }
    @State private var stemsResizeTask: Task<Void, Never>?
    /// The stem whose MIDI is shown under the lanes (in the analyzer's slot: one or the other).
    @State private var midiViewer: StemKind?
    @State private var baseline: MidiSet?
    @State private var revision: MidiSet?
    @State private var revisedLab = false
    private var labSet: MidiSet? { revisedLab ? (revision ?? baseline) : (baseline ?? revision) }
    @State private var preferLab = true
    @State private var autoGuide = true
    @State private var showSavedStudio = false
    @State private var pendingStudioGuideSelection = false
    @State private var viewport = StemViewport()
    @State private var folded: Set<StemKind> = []
    @State private var selection: Range<Double>?
    @State private var timelineSource: URL?
    @State private var selectionLoop: Range<Double>?

    private var displayedMidi: MidiState {
        if (showSavedStudio || autoGuide), let saved = viewModel.studioGuide { return .ready(saved) }
        if preferLab, let labSet { return .ready(labSet) }
        return viewModel.midiState
    }

    private let seekStep: TimeInterval = 5
    private static let footerHeight: CGFloat = FeatureFlags.trackInfo ? 34 : 0
    private static let topBarHeight: CGFloat = 90
    private static let mainControlHeight: CGFloat = 78
    private static let stripHorizontalPadding: CGFloat = 14
    // Dev builds carry the STEMS cell in the top bar.
    private static let minimumWindowWidth: CGFloat = FeatureFlags.trackInfo ? 806 + TopBarStemsCell.width + 1 : 806
    private static let drawerInnerPadding: CGFloat = 12
    /// Lanes in the stems drawer use the strip's columns: under the play button / waveform box / mascot.
    /// DAW layout: track headers (name, M/S, fader) on the left, lanes to the drawer's right edge.
    private static let stemColumns = StemLaneColumns(leading: StemLaneMetrics.headerWidth, trailing: 0)
    private static let supportedAudioContentTypes = ["mp3", "wav", "aac", "m4a", "flac", "aif", "aiff"].compactMap { UTType(filenameExtension: $0) }

    /// The tab this view shows; open drawers are kept on it across tab switches.
    @ObservedObject private var tab: PlayerTab

    @MainActor
    init(tab: PlayerTab) {
        self.tab = tab
        _tabStore = ObservedObject(wrappedValue: TabStore.shared)
        _viewModel = StateObject(wrappedValue: tab.viewModel)
        // One drawer at a time (a tab may remember two from before that rule): keep the first in stacking order.
        _openDrawers = State(initialValue: Set(InspectorDrawer.allCases.first { tab.openDrawers.contains($0) }.map { [$0] } ?? []))
        _stemsLayout = State(initialValue: StemsLayout(
            state: tab.viewModel.stemsState, lanes: tab.viewModel.visibleStemLanes,
            hasGrid: FeatureFlags.barRuler && tab.viewModel.beatGrid != nil && tab.viewModel.duration > 0
        ))
    }

    private var mixControls: some View {
        ZStack {
            if viewModel.showSpectrogram {
                SpectrogramView(
                    image: viewModel.spectrogramImage,
                    progress: viewModel.progress,
                    onSeek: { fraction in
                        viewModel.seekToFraction(fraction)
                    }
                )
                if viewModel.spectrogramImage == nil && viewModel.isAnalyzingSpectrogram {
                    LoadingWaveformView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                if viewModel.shouldRenderColoredWaveform {
                    if let coloredWaveform = viewModel.coloredWaveformData {
                        ColoredWaveformView(
                            samples: viewModel.waveformSamples,
                            data: coloredWaveform,
                            progress: viewModel.progress,
                            onSeek: { fraction in
                                viewModel.seekToFraction(fraction)
                            }
                        )
                    } else if viewModel.isAnalyzingColoredWaveform && !viewModel.waveformSamples.isEmpty {
                        PendingColoredWaveformView(
                            samples: viewModel.waveformSamples,
                            progress: viewModel.progress,
                            onSeek: { fraction in
                                viewModel.seekToFraction(fraction)
                            }
                        )
                    } else {
                        WaveformView(
                            samples: viewModel.waveformSamples,
                            progress: viewModel.progress,
                            onSeek: { fraction in
                                viewModel.seekToFraction(fraction)
                            }
                        )
                    }
                } else {
                    WaveformView(
                        samples: viewModel.waveformSamples,
                        progress: viewModel.progress,
                        onSeek: { fraction in
                            viewModel.seekToFraction(fraction)
                        },
                        sections: waveformSections
                    )
                }
                if viewModel.waveformSamples.isEmpty {
                    if viewModel.duration > 0 {
                        ZStack {
                            PendingWaveformView(
                                progress: viewModel.progress,
                                onSeek: { fraction in
                                    viewModel.seekToFraction(fraction)
                                }
                            )

                            LoadingWaveformView()
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                                .allowsHitTesting(false)
                        }
                    } else if viewModel.isPreparingAudio {
                        // One-time decode (Opus .m4a and other files Core Audio can't read directly).
                        ZStack {
                            LoadingWaveformView()
                            Text("Preparing audio · first open only")
                                .font(.system(size: 9, weight: .medium, design: .monospaced))
                                .foregroundColor(.white.opacity(0.6))
                                .offset(y: 22)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        Text("Drop an audio or click to open")
                            .foregroundColor(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                requestAudioImport()
                            }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: Self.mainControlHeight, maxHeight: Self.mainControlHeight)
        .overlay {
            if viewModel.duration > 0, !viewModel.waveformSamples.isEmpty {
                CueFlagsOverlay(
                    cues: viewModel.cues,
                    duration: viewModel.duration,
                    grid: viewModel.beatGrid,
                    animateIn: viewModel.cuesJustDetected,
                    selectedID: $viewModel.selectedCueID,
                    onSeek: { viewModel.seek(to: $0) },
                    onMove: { id, time, snap in viewModel.moveCue(id: id, to: time, snap: snap) }
                )
            }
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: MocaTheme.panelRadius)
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 20)
    }

    var body: some View {
        VStack(spacing: 0) {
            // The transport lives outside the changing Mix / Stems layout.
            Color.clear.frame(height: Self.topBarHeight + (showTabs ? TabStripMetrics.height : 0))
            // Only the incoming surface fades. Never animate window geometry or transport.
            ZStack(alignment: .top) {
                if !openDrawers.contains(.stems) {
                    mixControls.frame(height: Self.mainControlHeight + 40)
                        .transition(.asymmetric(insertion: .opacity, removal: .identity))
                }
                ForEach(orderedOpenDrawers) { drawer in
                    drawerPanel(drawer)
                        .padding(.top, InspectorDrawer.gap)
                        .transition(.asymmetric(insertion: .opacity, removal: .identity))
                }
            }
            .animation(MocaMotion.reduceMotion ? nil : .easeOut(duration: 0.14), value: openDrawers)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.horizontal, Self.stripHorizontalPadding)
        .background(MocaTheme.canvas)
        .overlay(alignment: .bottom) {
            playerFooter.allowsHitTesting(!inspectorOpen).accessibilityHidden(inspectorOpen)
        }
        .overlay(alignment: .bottom) {
            if inspectorOpen {
                inspector.transition(MocaMotion.reduceMotion ? .opacity : .move(edge: .bottom))
            }
        }
        .overlay(alignment: .top) {
            VStack(spacing: 0) {
                if showTabs { TabStrip(store: tabStore) }
                transportHeader
            }
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .onChange(of: showTabs) { _ in
            resizeWindowForDrawers()
        }
        .background(
            Group {
                Button("") { showDebugWindow.toggle() }
                    .keyboardShortcut("d", modifiers: [.command, .shift])
                    .hidden()
            }
        )
        .configureWindow { window in
            windowRef = window
            applyWindowStyle(window)
        }
        .preferredColorScheme(.dark)
        .ignoresSafeArea()
        .onDrop(of: [UTType.fileURL], isTargeted: $isDropTargeted) { providers in
            TabStore.shared.handleDrop(providers)   // into this tab if it's empty, else new tabs
        }
        .onAppear {
            installKeyMonitor()
        }
        .onDisappear {
            #if MOCA_LIVE_DEV
            evidenceRoute = nil
            #endif
            viewModel.endAudition()
            removeKeyMonitor()
            tab.timelineURL = timelineSource
            tab.viewport = viewport
            tab.folded = folded
            tab.selection = selection
            tab.selectionLoop = selectionLoop
            tab.autoGuide = autoGuide
            tab.showSavedStudio = showSavedStudio
            tab.preferLab = preferLab
            tab.revisedLab = revisedLab
            viewModel.setAnalyzer([])   // another tab is in front: no tap, no timer
        }
        .onChange(of: viewModel.fileName) { newName in
            windowRef?.title = newName
            adjustment = nil
            viewModel.setAnalyzer([])
            midiViewer = nil
        }
        .task(id: viewModel.loadedURL) {
            pendingStudioGuideSelection = false
            baseline = nil
            revision = nil
            let restoring = tab.timelineURL == viewModel.loadedURL
            autoGuide = restoring ? tab.autoGuide : true
            showSavedStudio = restoring && tab.showSavedStudio
            preferLab = restoring ? tab.preferLab : true
            revisedLab = restoring && tab.revisedLab
            viewport = restoring ? tab.viewport : StemViewport()
            folded = restoring ? tab.folded : []
            timelineSource = viewModel.loadedURL
            selectionLoop = viewModel.studioLoop
            selection = PlayerTabSelection.restore(saved: tab.selection, savedLoop: tab.selectionLoop,
                                                   sameTrack: restoring, loop: selectionLoop,
                                                   duration: viewModel.duration)
            if let selection { PlayerTabSelection.reveal(selection, viewport: &viewport) }
            midiViewer = nil
            #if MOCA_LIVE_DEV
            applyAlbumDNAPassage()
            if let url = viewModel.loadedURL {
                let original = await MidiClient.lab(for: url, version: 24)
                guard !Task.isCancelled, url == viewModel.loadedURL else { return }
                let candidate = await MidiClient.lab(for: url, version: 25)
                if !Task.isCancelled, url == viewModel.loadedURL {
                    baseline = original
                    revision = candidate
                }
            }
            #endif
        }
        .onChange(of: viewModel.studioLoop) { loop in
            guard timelineSource == viewModel.loadedURL else { return }
            selectionLoop = loop
            if let loop, viewModel.duration > 0 { selectSeconds(loop, loop: false) }
        }
        #if MOCA_LIVE_DEV
        .onChange(of: tab.albumDNAPassage) { _ in
            applyAlbumDNAPassage()
        }
        #endif
        .onChange(of: midiViewer) { _ in viewModel.endAudition() }
        .onChange(of: displayedMidi) { state in
            if viewModel.studioMidiPhase != nil { return }
            if viewModel.auditioningProposal != nil { viewModel.endAudition() }
            if state.set == nil, midiViewer != nil { toggleMidiViewer(nil) }
        }
        .onChange(of: viewModel.midiState) { state in
            guard pendingStudioGuideSelection, !state.isWorking else { return }
            pendingStudioGuideSelection = false
            if case .ready = state { chooseGuide(0) }
        }
        .onChange(of: openDrawers) { tab.openDrawers = $0 }
        .onChange(of: targetStemsLayout) { layout in
            scheduleStemsResize(to: layout)
        }
        .fileImporter(
            isPresented: $isImportingAudio,
            allowedContentTypes: Self.supportedAudioContentTypes,
            allowsMultipleSelection: false,
            onCompletion: handleImportedAudio
        )
        .sheet(isPresented: $showDebugWindow) {
            DebugWindow(viewModel: viewModel)
        }
    }

    private var trackIdentity: (title: String, artist: String) {
        guard let url = viewModel.loadedURL else { return ("Mocawave", "Open audio") }
        let filename = viewModel.embeddedTitle ?? url.deletingPathExtension().lastPathComponent
        let format = viewModel.embeddedArtist ?? url.pathExtension.uppercased()
        guard case let .ready(info) = viewModel.trackInfo else { return (filename, format) }
        let title = info.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let artist = info.artist?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (title.isEmpty ? filename : title, artist.isEmpty ? format : artist)
    }

    private var trackButton: some View {
        let identity = trackIdentity
        return Button {
            if viewModel.loadedURL == nil { requestAudioImport() } else { toggleAdjustment(.details) }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(identity.title)
                    .font(.system(size: 19, weight: .semibold))
                    .minimumScaleFactor(0.82)
                    .truncationMode(.tail)
                HStack(spacing: 7) {
                    Text(viewModel.errorMessage ?? identity.artist)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(viewModel.errorMessage == nil ? MocaTheme.secondaryText : MocaTheme.Cue.drop)
                }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(viewModel.errorMessage ?? (viewModel.loadedURL == nil ? "Open audio" : "\(viewModel.fileName) · Track details and options"))
        .accessibilityHint("Open track details and options")
        .popover(isPresented: adjustmentBinding(.details), arrowEdge: .bottom) { trackOptions }
    }

    private var animatedCup: some View {
        let expression = viewModel.isDropMoment ? 1 : viewModel.faceExpression
        let cupHeight = VolumeFaceView.preferredHeight * 1.6
        return Button {
            if viewModel.loadedURL == nil { requestAudioImport() } else { toggleAdjustment(.details) }
        } label: {
            ZStack(alignment: .bottom) {
                if viewModel.duration > 0 && !MocaMotion.reduceMotion {
                    CoffeeSteamView(expression: expression, isDisabled: false, cupHeight: cupHeight,
                                    style: viewModel.isDropMoment ? .co2 : (viewModel.isPlaying ? .steam : .sleep))
                        .frame(height: 78)
                }
                VolumeFaceView(expression: expression, isDisabled: false,
                               isSleeping: viewModel.duration > 0 && !viewModel.isPlaying,
                               isAngry: viewModel.duration == 0, isDropping: viewModel.isDropMoment)
                    .frame(height: cupHeight)
                    .animation(MocaMotion.reduceMotion ? nil : .easeOut(duration: viewModel.isDropMoment ? 0.12 : 0.4),
                               value: viewModel.isDropMoment)
            }
            .frame(width: VolumeFaceView.preferredWidth * 1.6, height: 78, alignment: .bottom)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Track details and options")
    }

    private var trackOptions: some View {
        VStack(alignment: .leading, spacing: MocaSpace.m) {
            Text(viewModel.fileName).font(.headline).lineLimit(1).truncationMode(.middle)
            if let message = viewModel.errorMessage { Text(message).font(.caption).textSelection(.enabled) }
            if case .ready(let info) = viewModel.trackInfo, !info.localSources.isEmpty {
                SourceList(info: info, sources: info.localSources)
            }
            Divider()
            HStack {
                Toggle("RGB waveform", isOn: Binding(get: { viewModel.showColoredWaveform },
                                                     set: { _ in viewModel.toggleColoredWaveform() }))
                Toggle("Spectrogram", isOn: Binding(get: { viewModel.showSpectrogram },
                                                    set: { _ in viewModel.toggleSpectrogram() }))
                Spacer()
                if FeatureFlags.freqAnalyzer {
                    Button(viewModel.analyzerTargets == [.mix] ? "Close spectrum" : "Mix spectrum") {
                        adjustment = nil
                        toggleStemsAnalyzer(.mix, adding: false)
                    }
                }
            }
            HStack {
                Button("Previous marker") { viewModel.jumpToCue(forward: false) }
                    .disabled(!viewModel.cues.contains { $0.time < viewModel.currentTime - 0.6 })
                Button("Next marker") { viewModel.jumpToCue(forward: true) }
                    .disabled(!viewModel.cues.contains { $0.time > viewModel.currentTime + 0.05 })
                if let grid = viewModel.beatGrid {
                    Text("Bar \(grid.displayBar(at: viewModel.currentTime))").monospacedDigit()
                }
                Spacer()
            }
        }
        .controlSize(.small)
        .padding(MocaSpace.l)
        .frame(width: 486)
        .background(MocaTheme.transportGradient.ignoresSafeArea())
        .preferredColorScheme(.dark)
    }

    private var playbackButton: some View {
        Button { viewModel.togglePlay() } label: {
            ZStack {
                Circle().fill(Color.white)
                Image(systemName: viewModel.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(.black)
                    .offset(x: viewModel.isPlaying ? 0 : 1)
                    .id(viewModel.isPlaying)
                    .transition(.opacity)
            }
            .frame(width: 46, height: 46)
            .animation(.easeOut(duration: MocaMotion.reduceMotion ? 0 : 0.15), value: viewModel.isPlaying)
        }
        .buttonStyle(.plain)
        .disabled(viewModel.duration <= 0)
        .accessibilityLabel(viewModel.isPlaying ? "Pause" : "Play")
        .help(viewModel.isPlaying ? "Pause (Space)" : "Play (Space)")
    }

    private func modeButton(_ name: String, stems: Bool) -> some View {
        let selected = openDrawers.contains(.stems) == stems
        return Button {
            if !selected { toggleDrawer(.stems) }
        } label: {
            Text(name)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(selected ? .white : MocaTheme.secondaryText)
                .frame(maxWidth: .infinity, minHeight: 34)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(stems ? "Stems (M)" : "Mix (M)")
    }

    private var modeSelector: some View {
        let stems = openDrawers.contains(.stems)
        return HStack(spacing: 4) {
            modeButton("Mix", stems: false)
            modeButton("Stems", stems: true)
        }
        .background {
            GeometryReader { proxy in
                Capsule().fill(MocaTheme.segmentSelected)
                    .frame(width: (proxy.size.width - 4) / 2)
                    .offset(x: stems ? (proxy.size.width + 4) / 2 : 0)
                    .animation(.easeOut(duration: MocaMotion.reduceMotion ? 0 : 0.26), value: stems)
            }
        }
        .padding(4)
        .background(Capsule().fill(MocaTheme.segmentWell))
        .frame(height: 42)
    }

    private func transportValues(tight: Bool) -> some View {
        HStack(spacing: 0) {
            TopBarAdjustmentCell(title: "TEMPO", value: bpmDisplayText(viewModel: viewModel),
                                 hint: "Playback tempo (T)", isOpen: adjustment == .tempo,
                                 modified: viewModel.playbackRate != 1) { toggleAdjustment(.tempo) }
                .frame(width: tight ? 90 : 109)
                .popover(isPresented: adjustmentBinding(.tempo), arrowEdge: .bottom) {
                    TempoPopover(viewModel: viewModel)
                }
            TopBarAdjustmentCell(title: "KEY", value: keyCamelotDisplayText(viewModel: viewModel),
                                 hint: "Transpose key (K)", isOpen: adjustment == .key,
                                 modified: viewModel.keyAdjusted) { toggleAdjustment(.key) }
                .frame(width: tight ? 88 : 104)
                .popover(isPresented: adjustmentBinding(.key), arrowEdge: .bottom) {
                    KeyPopover(viewModel: viewModel)
                }
            TopBarAdjustmentCell(title: "SPEED", value: String(format: "%.2f×", viewModel.playbackRate),
                                 hint: "Playback speed", isOpen: adjustment == .speed,
                                 modified: viewModel.playbackRate != 1) { toggleAdjustment(.speed) }
                .frame(width: tight ? 62 : 78)
                .popover(isPresented: adjustmentBinding(.speed), arrowEdge: .bottom) {
                    TempoPopover(viewModel: viewModel)
                }
        }
        .frame(height: 48)
        .disabled(viewModel.duration <= 0)
    }

    @ViewBuilder
    private var playerFooter: some View {
        if FeatureFlags.trackInfo, viewModel.loadedURL != nil {
            HStack(spacing: 14) {
                #if MOCA_LIVE_DEV
                AlbumDNAButton(shown: $tabStore.showingAlbumDNA)
                Divider().frame(height: 12)
                #endif
                TrackInfoFooter(state: viewModel.trackInfo, quality: qualityDisplayText(viewModel: viewModel),
                            onRetry: { viewModel.retryTrackInfo() },
                            engine: viewModel.engineStart, onStartEngine: { viewModel.startLocalEngine() })
            }
                .padding(.horizontal, 24)
                .frame(height: Self.footerHeight)
        }
    }

    private var transportHeader: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let tight = width < 1040
            let leading: CGFloat = showTabs ? 24 : 84
            HStack(spacing: 0) {
                playbackButton
                trackButton
                    .frame(width: max(116, width * 0.34 - leading - 80))
                    .padding(.leading, tight ? 14 : 20)
                if viewModel.loadedURL == nil && !viewModel.isPreparingAudio {
                    Spacer(minLength: 6)
                    CoffeeMessageArrowView()
                        .padding(.trailing, 6)
                } else {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(viewModel.formattedCurrentTime)
                        Text(viewModel.formattedDuration).foregroundColor(MocaTheme.secondaryText)
                    }
                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                    .accessibilityElement(children: .combine)
                    .fixedSize()
                    .padding(.leading, tight ? 12 : 17)
                    .frame(minWidth: tight ? 70 : 103, alignment: .leading)
                    Rectangle().fill(Color.white.opacity(0.14)).frame(width: 1, height: 36)
                    transportValues(tight: tight).padding(.leading, tight ? 12 : 24)
                    Spacer(minLength: 6)
                    if viewModel.stemsState != .unavailable {
                        modeSelector.frame(width: tight ? 148 : 186)
                    }
                }
                OutputMeter(cup: { animatedCup }, showDetails: adjustment == nil, model: viewModel)
                    .padding(.leading, tight ? 6 : 14)
                    .zIndex(1)
            }
            .padding(.leading, leading)
            .padding(.trailing, tight ? 16 : 24)
            .frame(width: width, height: Self.topBarHeight)
            .background(WindowDragArea())
        }
        .frame(height: Self.topBarHeight)
        .background(MocaTheme.chrome)
    }

    /// Window chrome is set up once (first tab); every tab switch only fits the height to this tab's drawers.
    private func applyWindowStyle(_ window: NSWindow) {
        window.title = viewModel.loadedURL == nil ? "Mocawave" : viewModel.fileName
        if window.delegate is FixedHeightWindowDelegate {
            resizeWindowForDrawers()
            return
        }
        window.titleVisibility = .hidden   // the tab strip is the title
        window.tabbingMode = .disallowed
        window.titlebarAppearsTransparent = true
        window.styleMask.insert(.fullSizeContentView)
        // Moved by the tab strip's empty space (like a browser), not the background: with background
        // moves on, dragging a stem fader (or any SwiftUI drag) dragged the whole window instead.
        window.isMovableByWindowBackground = false
        window.isOpaque = false
        window.backgroundColor = .clear
        GlassBackdrop.install(in: window)   // frosted, blurs what is behind the window
        window.appearance = NSAppearance(named: .darkAqua)

        let contentHeight = currentContentHeight
        let currentContentWidth = window.contentRect(forFrameRect: window.frame).width
        let targetContentWidth = max(currentContentWidth, Self.minimumWindowWidth)
        window.setContentSize(NSSize(width: targetContentWidth, height: contentHeight))
        window.contentMinSize = NSSize(width: Self.minimumWindowWidth, height: contentHeight)
        window.contentMaxSize = NSSize(width: .greatestFiniteMagnitude, height: contentHeight)
        window.minSize = NSSize(width: Self.minimumWindowWidth, height: contentHeight)
        window.maxSize = NSSize(width: .greatestFiniteMagnitude, height: contentHeight)

        // Lock vertical resize
        let resizeDelegate = FixedHeightWindowDelegate(fixedHeight: contentHeight)
        objc_setAssociatedObject(window, &FixedHeightWindowDelegate.associatedKey, resizeDelegate, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        window.delegate = resizeDelegate

        if #available(macOS 11.0, *) {
            window.titlebarSeparatorStyle = .none
        }

        // Activate the app and make the window key
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func requestAudioImport() {
        isImportingAudio = true
    }

    /// Sections for the mono waveform: each cue (except plain "C" markers) colours the stretch it opens.
    private var waveformSections: [WaveformSection] {
        guard viewModel.duration > 0 else { return [] }
        return viewModel.cues.filter { $0.kind != .cue }.sorted { $0.time < $1.time }
            .map { WaveformSection(start: $0.time / viewModel.duration, color: $0.kind.color, label: $0.kind.letter) }
    }

    // MARK: Drawers

    private var orderedOpenDrawers: [InspectorDrawer] {
        InspectorDrawer.allCases.filter { openDrawers.contains($0) }
    }

    private var currentContentHeight: CGFloat {
        stripHeight + Self.footerHeight + InspectorDrawer.extraHeight(for: orderedOpenDrawers, stemsHeight: stemsPanelHeight)
    }

    @ViewBuilder
    private func drawerPanel(_ drawer: InspectorDrawer) -> some View {
        switch drawer {
        case .stems:
            DrawerPanel(drawer: drawer, height: stemsPanelHeight,
                        inline: !viewModel.stemsState.showsLanes,
                        onClose: { toggleDrawer(drawer) }) { compact in
                StemsHeaderAccessory(
                    state: viewModel.stemsState,
                    modelName: viewModel.stemsModelName,
                    isMixDirty: viewModel.isStemMixDirty,
                    audition: viewModel.audition,
                    proposalAudition: viewModel.auditioningProposal,
                    studioPhase: viewModel.studioStemsPhase,
                    trailingWidth: Self.stemColumns.trailing,
                    onCancel: { viewModel.cancelStems() },
                    onReset: { withAnimation(MocaMotion.state) { viewModel.resetStemMix() } }
                )
                if viewModel.stemsState == .ready {
                    Spacer(minLength: 0)
                    timelineTools()
                }
            } content: {
                StemLanesView(
                    state: viewModel.stemsState,
                    lanes: viewModel.visibleStemLanes,
                    progress: viewModel.progress,
                    hasTrack: viewModel.duration > 0,
                    columns: Self.stemColumns,
                    actions: StemLaneActions(
                        openTrack: requestAudioImport,
                        separate: { viewModel.separateStems() },
                        cancel: { viewModel.cancelStems() },
                        seek: { viewModel.seekToFraction($0) },
                        toggleMute: { viewModel.toggleStemMute($0) },
                        toggleSolo: { viewModel.toggleStemSolo($0, exclusive: $1) },
                        setVolume: { viewModel.setStemVolume($0, $1) },
                        resetMix: { viewModel.resetStemMix() },
                        startEngine: { viewModel.startLocalEngine() },
                        muteAll: { viewModel.toggleMuteAllStems() },
                        clearSolo: { viewModel.clearStemSolos() },
                        makeMidi: generateMidi,
                        exportFile: { kind in
                            guard let request = viewModel.stemExportRequest(kind) else { return nil }
                            do { return try StemExport.file(for: request) } catch {
                                viewModel.addDebugLog("Stem export failed: \(error.localizedDescription)")
                                return nil
                            }
                        },
                        toggleAnalyzer: { toggleStemsAnalyzer($0, adding: $1) },
                        toggleMidiViewer: { toggleMidiViewer(midiViewer == $0 ? nil : $0) },
                        fold: { kind in
                            if folded.contains(kind) { folded.remove(kind) } else { folded.insert(kind) }
                        },
                        selectRange: { range in
                            let active = viewModel.studioLoop != nil
                            selection = range
                            if active { applyLoop() }
                        },
                        loopRange: toggleRange,
                        loopLengths: loopLengths,
                        setLoopLength: setLoopLength,
                        looping: viewModel.studioLoop != nil
                    ),
                    engine: viewModel.engineStart,
                    sections: waveformSections,
                    grid: viewModel.beatGrid,
                    duration: viewModel.duration,
                    midi: displayedMidi,
                    midiPhase: viewModel.studioMidiPhase,
                    midiFailure: midiFailure,
                    analyzerTargets: viewModel.analyzerTargets,
                    analyzerFeed: FeatureFlags.freqAnalyzer ? viewModel.analyzerFeed : nil,
                    midiViewer: midiViewer, viewport: viewport, folded: folded, selection: selection,
                    activeLoop: viewModel.duration > 0
                        ? viewModel.studioLoop.map { ($0.lowerBound / viewModel.duration)..<($0.upperBound / viewModel.duration) }
                        : nil
                )
                .stemTimelineScroll(viewport: $viewport, leading: Self.stemColumns.leading,
                                    trailing: Self.stemColumns.trailing,
                                    enabled: viewModel.stemsState == .ready && !viewModel.visibleStemLanes.isEmpty && !inspectorOpen)
                .overlay(alignment: .bottomTrailing) {
                    if viewModel.stemsState == .ready && !inspectorOpen {
                        StemGridZoom(viewport: $viewport,
                                     center: selection.map { ($0.lowerBound + $0.upperBound) / 2 } ?? viewModel.progress)
                            .padding(6)
                    }
                }
            }
        }
    }

    private var targetStemsLayout: StemsLayout {
        StemsLayout(state: viewModel.stemsState, lanes: viewModel.visibleStemLanes,
                    hasGrid: FeatureFlags.barRuler && viewModel.beatGrid != nil && viewModel.duration > 0, folded: folded)
    }

    /// The stems panel changed size (separation started, lanes arrived, track changed): resize once things
    /// settle, panel and window together, top edge fixed like every drawer.
    private func scheduleStemsResize(to layout: StemsLayout) {
        stemsResizeTask?.cancel()
        guard openDrawers.contains(.stems) else {
            stemsLayout = layout
            return
        }
        stemsResizeTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled, openDrawers.contains(.stems), stemsLayout != layout else { return }
            // Cached lanes can arrive after the initial mode switch.
            stemsLayout = layout
            resizeWindowForDrawers()
        }
    }

    private func applyLoop() {
        guard let selection, (selection.upperBound - selection.lowerBound) * viewModel.duration >= 0.25 else {
            viewModel.setStudioLoop(nil)
            return
        }
        viewModel.setStudioLoop((selection.lowerBound * viewModel.duration)..<(selection.upperBound * viewModel.duration))
    }

    private func chooseGuide(_ version: Int) {
        #if MOCA_LIVE_DEV
        evidenceRoute = nil
        #endif
        viewModel.endAudition()
        if version == 0 && midiViewer == .vocals { midiViewer = nil }
        autoGuide = false
        showSavedStudio = version == 26
        preferLab = version == 24 || version == 25
        revisedLab = version == 25
    }

    private func generateMidi() {
        guard !viewModel.midiState.isWorking else { return }
        viewModel.makeMidi()
        pendingStudioGuideSelection = viewModel.studioMidiPhase != nil
        if !pendingStudioGuideSelection { chooseGuide(0) }
    }

    private func cancelMidiPreparation() {
        pendingStudioGuideSelection = false
        viewModel.cancelStudioMidiPreparation()
    }

    private func planner(_ count: Int) -> StemLoopPlanner? {
        StemLoopPlanner(grid: viewModel.beatGrid, duration: viewModel.duration, count: count)
    }

    private func selectSeconds(_ range: Range<Double>, loop: Bool) {
        let duration = viewModel.duration
        selection = (range.lowerBound / duration)..<(range.upperBound / duration)
        if loop { viewModel.setStudioLoop(range) }
        let center = (range.lowerBound + range.upperBound) / (2 * duration)
        if viewport.local(center) < 0 || viewport.local(center) > 1 {
            viewport.zoom(1, around: center)
        }
    }

    private func toggleRange(_ range: Range<Double>) {
        let seconds = (range.lowerBound * viewModel.duration)..<(range.upperBound * viewModel.duration)
        guard seconds.upperBound - seconds.lowerBound >= 0.25 else { return }
        if let active = viewModel.studioLoop,
           abs(active.lowerBound - seconds.lowerBound) < 0.001,
           abs(active.upperBound - seconds.upperBound) < 0.001 {
            viewModel.setStudioLoop(nil)
        } else {
            selectSeconds(seconds, loop: true)
        }
    }

    private var loopLengths: [Int: Range<Double>] {
        let duration = viewModel.duration
        let selected = selection.map { ($0.lowerBound * duration)..<($0.upperBound * duration) }
        return Dictionary(uniqueKeysWithValues: [4, 8, 16].compactMap { bars in
            StemTimelineLoop.length(bars, grid: viewModel.beatGrid, duration: duration,
                                    active: viewModel.studioLoop, selection: selected,
                                    playhead: viewModel.currentTime).map { (bars, $0) }
        })
    }

    private func setLoopLength(_ bars: Int) {
        guard let range = loopLengths[bars] else { return }
        selectSeconds(range, loop: true)
    }

    private func toggleLoop() {
        if viewModel.studioLoop != nil {
            viewModel.setStudioLoop(nil)
        } else if selection != nil {
            applyLoop()
        } else if let section = playheadSection {
            selectSeconds(section, loop: true)
        } else if let planner = planner(8) {
            selectSeconds(planner.at(viewModel.currentTime), loop: true)
        }
    }

    private var playheadSection: Range<Double>? {
        StemTimelineLoop.section(at: viewModel.currentTime,
                                 markers: viewModel.cues.filter { $0.kind != .cue }.map(\.time),
                                 duration: viewModel.duration)
    }

    #if MOCA_LIVE_DEV
    @State private var evidenceRoute: StudioEvidenceRoute?
    private var evidenceGuide: MidiSet? {
        guard viewModel.loadedURL != nil, let saved = viewModel.studioGuide,
              displayedMidi.set == saved,
              saved.manifest.version == 26 else { return nil }
        guard saved.manifest.source.path != nil else { return nil }
        return saved
    }

    private func beginEvidence() {
        guard let source = viewModel.loadedURL, let set = evidenceGuide,
              MidiClient.validStudioManifest(set.manifest, source: source) else { return }
        evidenceRoute = StudioEvidenceRoute(source: source, set: set, tabID: tab.id)
    }

    private func applyAlbumDNAPassage() {
        guard tabStore.selectedID == tab.id,
              timelineSource == viewModel.loadedURL,
              viewModel.duration > 0,
              let request = tab.takeAlbumDNAPassage(for: timelineSource),
              request.range == viewModel.studioLoop else { return }
        let range = (request.range.lowerBound / viewModel.duration)..<(request.range.upperBound / viewModel.duration)
        selection = range
        selectionLoop = viewModel.studioLoop
        PlayerTabSelection.reveal(range, viewport: &viewport)
    }

    private func selectEvidence(_ seconds: Double, loop: Bool, route: StudioEvidenceRoute) {
        guard evidenceRoute == route,
              route.matches(source: viewModel.loadedURL, set: evidenceGuide, tabID: tabStore.selectedID),
              MidiClient.validStudioManifest(route.set.manifest, source: route.source),
              let range = StudioEvidenceRoute.window(at: seconds, duration: viewModel.duration,
                                                      grid: viewModel.beatGrid, bpm: route.set.manifest.bpm) else { return }
        if loop {
            guard let loopRange = StudioEvidenceRoute.loopSeconds(for: range, duration: viewModel.duration) else { return }
            viewModel.setStudioLoop(loopRange)
        }
        selection = range
        StudioEvidenceRoute.reveal(range, viewport: &viewport)
        evidenceRoute = nil
    }

    @State private var reviewAnchor: ReviewAnchor?
    @State private var reviewNote = ""
    private var reviews: URL { MidiClient.root.appendingPathComponent("Review", isDirectory: true) }

    private func beginReview() {
        guard let url = viewModel.loadedURL else { return }
        reviewAnchor = ReviewAnchor(source: url, seconds: viewModel.currentTime, selection: selection,
                                    duration: viewModel.duration, guideSet: displayedMidi.set,
                                    grid: viewModel.beatGrid)
    }
    #endif

    private var midiFailure: String? {
        if case .failed(let reason) = viewModel.midiState { return reason }
        return nil
    }

    private func timelineTools() -> some View {
        let center = selection.map { ($0.lowerBound + $0.upperBound) / 2 } ?? viewModel.progress
        let active = viewModel.studioLoop != nil
        let length = selection.map { ($0.upperBound - $0.lowerBound) * viewModel.duration }
        let plan = planner(8)
        return StemTimelineTools(
            peakEnabled: plan != nil, loopActive: active,
            loopEnabled: active || (length.map { $0 >= 0.25 } ?? (playheadSection != nil || plan != nil)),
            onPeak: {
                if let peak = plan?.peak(envelopes: viewModel.stemLanes.map(\.peaks)) {
                    selectSeconds(peak, loop: true)
                }
            }, onLoop: toggleLoop, loopLengths: loopLengths, onLoopLength: setLoopLength, midi: {
            Menu {
                if displayedMidi.set?.manifest.version == 26 {
                    Text("Current guide · Studio 26")
                } else if preferLab, let labSet {
                    Text("Current guide · Lab " + String(labSet.manifest.version))
                } else {
                    Text(viewModel.midiState.set == nil ? "Current guide · None" : "Current guide · Legacy")
                }
                Divider()
                #if MOCA_LIVE_DEV
                Button("Ask Brisa…", action: beginReview)
                if evidenceGuide != nil {
                    Button("Show Studio DNA", action: beginEvidence)
                }
                Divider()
                #endif
                if viewModel.studioFallback {
                    Text("Studio unavailable · Legacy fallback")
                }
                if let route = viewModel.midiRoute {
                    Text(route == "Legacy" ? "Legacy · MIDI only" : "Studio 26 · MIDI + DNA")
                }
                if let phase = viewModel.studioMidiPhase {
                    Text(phase)
                    Button("Cancel preparation", action: cancelMidiPreparation)
                }
                if let failure = midiFailure {
                    Text(failure)
                }
                Button(midiFailure == nil ? "Generate MIDI + DNA" : "Retry MIDI + DNA", action: generateMidi)
                    .disabled(viewModel.midiState.isWorking || viewModel.studioMidiPhase != nil)
                if labSet != nil || viewModel.studioGuide != nil {
                    Divider()
                    if viewModel.studioGuide != nil {
                        Button("Studio 26 · MIDI + DNA") { chooseGuide(26) }
                    }
                    if baseline != nil { Button("Lab 24 · Baseline") { chooseGuide(24) } }
                    if revision != nil { Button("Lab 25 · Revised + vocal bends") { chooseGuide(25) } }
                    if let set = viewModel.midiState.set, set.manifest.version != 26 {
                        Button("Legacy · Track MIDI") { chooseGuide(0) }
                    }
                }
                Divider()
                Button("Clear selection and loop") {
                    selection = nil
                    viewModel.setStudioLoop(nil)
                }
                .disabled(selection == nil && !active)
                Button("Previous page") { viewport.pan(-0.75) }
                    .disabled(viewport.start <= 0)
                Button("Zoom out") { viewport.zoom(0.5, around: center) }
                    .disabled(viewport.scale <= 1)
                Button("Fit track") { viewport = .init() }
                Button("Zoom in") { viewport.zoom(2, around: center) }
                    .disabled(viewport.scale >= 16)
                Button("Next page") { viewport.pan(0.75) }
                    .disabled(viewport.source(1) >= 1)
            } label: {
                Image(systemName: "ellipsis")
                    .foregroundColor(.secondary)
                    .frame(minWidth: 20, minHeight: 22)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Stem timeline actions")
            #if MOCA_LIVE_DEV
            .popover(item: $reviewAnchor, arrowEdge: .bottom) { anchor in
                ReviewForm(anchor: anchor, directory: reviews, note: $reviewNote)
                    .onAppear { tab.reviewOpen = true }
                    .onDisappear { tab.reviewOpen = false }
            }
            .onChange(of: viewModel.loadedURL) { _ in
                reviewAnchor = nil
                reviewNote = ""
                evidenceRoute = nil
            }
            .onChange(of: tabStore.selectedID) { _ in evidenceRoute = nil }
            .onChange(of: displayedMidi) { _ in evidenceRoute = nil }
            .onChange(of: viewModel.studioGuide) { _ in evidenceRoute = nil }
            #endif
            .help(viewModel.studioMidiPhase ?? midiFailure ?? "Studio generates MIDI + DNA for tracks in Music. Offline fallback generates legacy MIDI only.")
        })
        #if MOCA_LIVE_DEV
        .popover(item: $evidenceRoute, arrowEdge: .bottom) { route in
            StudioEvidenceView(set: route.set, source: route.source) { seconds, loop in
                selectEvidence(seconds, loop: loop, route: route)
            }
        }
        #endif
    }

    @ViewBuilder private var auditionControls: some View {
        if let kind = midiViewer, preferLab, let set = labSet, displayedMidi.set == set, viewModel.isStemMixActive,
           viewModel.auditioningProposal == nil {
            HStack(spacing: 8) {
                ForEach([false, true], id: \.self) { synth in
                    let selected = viewModel.audition == (synth ? .midi(kind) : .stem(kind))
                    Button(synth ? "Lab B · MIDI" : "Lab A · Stem") {
                        viewModel.auditionPart(kind, set: set, midi: synth)
                    }
                    .foregroundColor(selected ? kind.color : .secondary)
                    .help("Solo " + kind.title + (synth ? " reconstruction" : " stem") + ". Click again to restore mix.")
                }
                if viewModel.previewUnavailable { Text("No preview").foregroundColor(.secondary) }
            }
            .font(.system(size: 10, weight: .semibold)).buttonStyle(.plain)
        }
    }

    private var inspectorOpen: Bool {
        (midiViewer != nil && displayedMidi.set != nil) || !viewModel.analyzerTargets.isEmpty
    }

    private var inspector: some View {
        let available = Self.footerHeight + (openDrawers.contains(.stems) ? max(0, stemsPanelHeight - 32) : Self.mainControlHeight + 40)
        let spectrum = !viewModel.analyzerTargets.isEmpty
        let label = midiViewer == .vocals ? "Pitch" : "MIDI"
        let title = midiViewer == nil ? "Spectrum" : (spectrum ? label + " + Spectrum" : label)
        return FloatingInspector(available: available, title: title, close: closeInspector) { height in
            HStack(spacing: 8) {
                if let kind = midiViewer, let set = displayedMidi.set {
                    if kind == .vocals {
                        VocalViewer24(url: set.directory.appendingPathComponent("vocals.json"),
                                      time: viewModel.currentTime, panelHeight: height)
                    } else {
                        #if MOCA_LIVE_DEV
                        let source = viewModel.loadedURL
                        let auditionRoute = viewModel.auditionRouteGeneration
                        let canAudition = viewModel.isStemMixActive && viewModel.stemsState == .ready
                            && set.manifest.source.path == source?.path
                            && viewModel.stemLanes.contains { $0.kind == kind }
                        MidiViewerPanel(kind: kind, set: set, time: viewModel.currentTime, panelHeight: height,
                                        source: source, canAudition: canAudition,
                                        auditioningProposal: viewModel.auditioningProposal,
                                        previewUnavailable: viewModel.previewUnavailable,
                                        onAuditionPair: { pair, proposed in
                                            guard midiViewer == kind, displayedMidi.set == set,
                                                  viewModel.loadedURL == source,
                                                  viewModel.auditionRouteGeneration == auditionRoute else { return }
                                            viewModel.auditionPair(kind, set: set, pair: pair, proposed: proposed)
                                        }, onEndPair: {
                                            if viewModel.auditionRouteGeneration == auditionRoute,
                                               viewModel.auditioningProposal != nil { viewModel.endAudition() }
                                        }, trackDuration: viewModel.duration, onLoopReview: { proposal in
                                            guard tabStore.selectedID == tab.id,
                                                  midiViewer == kind, displayedMidi.set == set,
                                                  let source, timelineSource == source, viewModel.loadedURL == source,
                                                  set.manifest.source.path == source.path,
                                                  viewModel.auditionRouteGeneration == auditionRoute else { return }
                                            ReviewLoopCommand.apply(proposal: proposal, player: viewModel,
                                                                    selection: &selection, selectionLoop: &selectionLoop,
                                                                    viewport: &viewport)
                                        })
                        #else
                        MidiViewerPanel(kind: kind, set: set, time: viewModel.currentTime, panelHeight: height)
                        #endif
                    }
                }
                if spectrum {
                    AnalyzerPanel(panelHeight: height, targets: viewModel.analyzerTargets, feed: viewModel.analyzerFeed,
                                  headerWidth: Self.stemColumns.leading - StemLaneMetrics.headerGap,
                                  compact: midiViewer != nil)
                }
            }
            // Recreate the canvases at their final widths, including while playback is paused.
            .id([title, midiViewer?.rawValue ?? "", displayedMidi.set?.directory.path ?? ""])
            .transition(.identity)
            .transaction { $0.animation = nil }
        }
        .overlay(alignment: .topTrailing) {
            auditionControls.padding(.trailing, 62).frame(height: 24)
        }
    }

    private func closeInspector() {
        withAnimation(MocaMotion.drawerOut) {
            midiViewer = nil
            viewModel.setAnalyzer([])
        }
    }

    private func toggleStemsAnalyzer(_ target: AnalyzerTarget, adding: Bool) {
        withAnimation(midiViewer != nil ? nil : (inspectorOpen ? MocaMotion.drawerOut : MocaMotion.drawerIn)) {
            viewModel.toggleAnalyzer(target, adding: adding)
        }
    }

    private func toggleMidiViewer(_ kind: StemKind?) {
        withAnimation(!viewModel.analyzerTargets.isEmpty ? nil : (kind == nil ? MocaMotion.drawerOut : MocaMotion.drawerIn)) {
            midiViewer = kind
        }
    }

    private func toggleDrawer(_ drawer: InspectorDrawer) {
        let opening = !openDrawers.contains(drawer)
        stemsResizeTask?.cancel()
        if opening { stemsLayout = targetStemsLayout }
        if !opening { viewModel.setStudioLoop(nil) }
        midiViewer = nil
        viewModel.setAnalyzer([])
        openDrawers = opening ? [drawer] : []
        resizeWindowForDrawers()
        viewModel.setStemMixActive(opening)
    }

    /// Keeps the top edge fixed (macOS origin is bottom-left) so the strip never jumps.
    private func resizeWindowForDrawers() {
        guard let window = windowRef else { return }
        let contentHeight = currentContentHeight
        let width = window.contentRect(forFrameRect: window.frame).width
        let frameHeight = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: width, height: contentHeight)).height
        var frame = window.frame
        frame.origin.y = frame.maxY - frameHeight
        frame.size.height = frameHeight

        // Change the frame once. Animating its origin and size separately while
        // pinning the new height causes AppKit to slide the title bar on screen.
        (window.delegate as? FixedHeightWindowDelegate)?.fixedHeight = contentHeight
        window.minSize = NSSize(width: Self.minimumWindowWidth, height: min(window.frame.height, frameHeight))
        window.maxSize = NSSize(width: .greatestFiniteMagnitude, height: max(window.frame.height, frameHeight))
        window.setFrame(frame, display: true, animate: false)
        window.minSize = NSSize(width: Self.minimumWindowWidth, height: frameHeight)
        window.maxSize = NSSize(width: .greatestFiniteMagnitude, height: frameHeight)
    }

    private func toggleAdjustment(_ target: Adjustment) {
        adjustment = adjustment == target ? nil : target
    }

    private func adjustmentBinding(_ target: Adjustment) -> Binding<Bool> {
        Binding(get: { adjustment == target }, set: { presented in
            if presented { adjustment = target }
            else if adjustment == target { adjustment = nil }
        })
    }

    private func handleImportedAudio(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            _ = viewModel.open(url: url)
        case .failure(let error):
            viewModel.addDebugLog("File import error: \(error)")
        }
    }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
            let handled = handleKeyEventIfNeeded(event)
            return handled ? nil : event
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    private func shortKeyName(from fullKey: String) -> String {
        // Convert "A Minor" -> "Am", "C# Major" -> "C#"
        if fullKey.hasSuffix(" Minor") {
            return fullKey.replacingOccurrences(of: " Minor", with: "m")
        } else if fullKey.hasSuffix(" Major") {
            return fullKey.replacingOccurrences(of: " Major", with: "")
        }
        return fullKey
    }

    private func bpmDisplayText(viewModel: AudioPlayerViewModel) -> String {
        if let bpm = viewModel.displayBPM, bpm > 0 {
            return TempoPopover.number(Float(bpm) * viewModel.playbackRate) + " BPM"
        }
        return viewModel.isAnalyzingBPM ? "..." : "--"
    }

    private func keyDisplayText(viewModel: AudioPlayerViewModel) -> String {
        if let keyResult = viewModel.keyAnalysisResult {
            if keyResult.isResolved, let analyzedKey = keyResult.key {
                return shortKeyName(from: analyzedKey)
            }
            return "UNCERTAIN"
        }
        return viewModel.isAnalyzingKey ? "..." : "--"
    }

    private func keyCamelotDisplayText(viewModel: AudioPlayerViewModel) -> String {
        if let key = viewModel.selectedKey {
            let shift = viewModel.pitchSemitones == 0 ? "" : " " + TransposeControl.label(viewModel.pitchSemitones).replacingOccurrences(of: " st", with: "")
            return "\(key.shortName) · \(key.code)" + shift
        }
        if let result = viewModel.keyAnalysisResult, !result.isResolved { return "UNCERTAIN" }
        return keyDisplayText(viewModel: viewModel)
    }

    private func qualityDisplayText(viewModel: AudioPlayerViewModel) -> String {
        if let quality = viewModel.audioQuality {
            return formattedBitrate(quality.estimatedBitrate)
        }
        if viewModel.isAnalyzingQuality {
            return "analyzing..."
        }
        return "-- kbps"
    }

    private func formattedBitrate(_ bitrate: WaveformAnalyzer.EstimatedBitrate) -> String {
        switch bitrate {
        case .kbps128: return "128kbps"
        case .kbps192: return "192kbps"
        case .kbps256: return "256kbps"
        case .kbps320: return "320kbps"
        case .lossless: return "lossless"
        }
    }

    private func handleKeyEventIfNeeded(_ event: NSEvent) -> Bool {
        #if MOCA_LIVE_DEV
        if reviewAnchor != nil || evidenceRoute != nil { return false }
        #endif
        // Numeric tempo entry must never trigger mute, delete-cue or seek shortcuts.
        if event.window?.firstResponder is NSTextView { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if adjustment != nil, event.keyCode == 53 {
            adjustment = nil
            return true
        }
        if adjustment == .key, flags.isEmpty, [27, 24, 29].contains(Int(event.keyCode)) {
            switch event.keyCode {
            case 27: viewModel.transpose(by: -1)
            case 24: viewModel.transpose(by: 1)
            default: viewModel.resetKey()
            }
            return true
        }
        if event.window is NSPanel { return false }
        if viewModel.duration > 0, flags.isEmpty, event.keyCode == 40 || event.keyCode == 17 {
            toggleAdjustment(event.keyCode == 40 ? .key : .tempo)
            return true
        }
        let stemsOpen = openDrawers.contains(.stems)
        if stemsOpen, flags.isEmpty, adjustment == nil {
            let parts: [UInt16: StemKind] = [35: .vocals, 11: .bass, 2: .drums]
            if let kind = parts[event.keyCode], displayedMidi.set?.manifest.parts[kind.rawValue] != nil,
               viewModel.visibleStemLanes.contains(where: { $0.kind == kind }) {
                toggleMidiViewer(midiViewer == kind ? nil : kind)
                return true
            }
            if event.keyCode == 15, baseline != nil, revision != nil {
                chooseGuide(revisedLab ? 24 : 25)
                return true
            }
            if event.keyCode == 9, let kind = midiViewer, preferLab, let set = labSet, displayedMidi.set == set,
               viewModel.auditioningProposal == nil {
                viewModel.auditionPart(kind, set: set, midi: viewModel.audition != .midi(kind))
                return true
            }
            if event.keyCode == 37, viewModel.stemsState == .ready,
               selection != nil || viewModel.studioLoop != nil || playheadSection != nil || planner(8) != nil {
                toggleLoop()
                return true
            }
        }
        if flags.isEmpty, event.keyCode == 46, viewModel.stemsState != .unavailable { // 'm'
            toggleDrawer(.stems)
            return true
        }
        if FeatureFlags.freqAnalyzer, flags.isEmpty, event.keyCode == 0 { // 'a': mix analyzer
            toggleStemsAnalyzer(.mix, adding: false)
            return true
        }
        if inspectorOpen, event.keyCode == 53 {
            closeInspector()
            return true
        }
        // 1–6 mute the lanes while the mixer is open (top row digits; nothing else uses them).
        if stemsOpen, flags.isEmpty, viewModel.stemsState == .ready,
           let lane = [18, 19, 20, 21, 23, 22].firstIndex(of: Int(event.keyCode)), lane < viewModel.visibleStemLanes.count {
            viewModel.toggleStemMute(viewModel.visibleStemLanes[lane].kind)
            return true
        }
        if event.keyCode == 53, viewModel.selectedCueID != nil {
            viewModel.selectedCueID = nil
            return true
        }
        if stemsOpen, event.keyCode == 53 { // esc closes the mixer (after a selected cue)
            toggleDrawer(.stems)
            return true
        }

        guard viewModel.duration > 0 else { return false }

        // Cues: ⇧←/⇧→ jump, ⌫ deletes, ⇧ + I B D R O C add at the playhead (snapped to the bar; ⇧⌥ = free).
        // Shift is required so stray typing while the window has focus never drops cues.
        let plainFlags = flags.subtracting([.numericPad, .function])
        if plainFlags == [.shift], event.keyCode == 123 || event.keyCode == 124 {
            viewModel.jumpToCue(forward: event.keyCode == 124)
            return true
        }
        if plainFlags.isEmpty, event.keyCode == 51 || event.keyCode == 117 { // delete / forward delete
            viewModel.deleteCue()
            return true
        }
        if plainFlags == [.shift] || plainFlags == [.shift, .option],
           let letter = event.charactersIgnoringModifiers, let kind = CueKind.forShortcut(letter) {
            viewModel.addCue(kind: kind, snap: plainFlags == [.shift])
            return true
        }

        switch event.keyCode {
        case 49: // space
            viewModel.togglePlay()
            return true
        case 123: // left arrow
            viewModel.seek(to: viewModel.currentTime - seekStep)
            return true
        case 124: // right arrow
            viewModel.seek(to: viewModel.currentTime + seekStep)
            return true
        case 1: // 's'
            viewModel.toggleSpectrogram()
            return true
        default:
            return false
        }
    }
}
