import SwiftUI

/// The mascot's copo americano as an energy gauge from E1 to E10: empty and green when calm, half full and
/// yellow in the middle, full and red at the peak. The fill carries the meaning; colour only reinforces it.
struct EnergyCup: View {
    let tenths: Int
    var height: CGFloat = 22

    /// The five steps an artist picks from when planning a moment.
    static let names = ["Calm", "Easy", "Rising", "Strong", "Peak"]
    static func name(_ level: Int) -> String { names[min(max(level, 1), 5) - 1] }

    private var clamped: Int { min(max(tenths, 1), 10) }
    private var line: CGFloat { max(1, height / 24) }

    var body: some View {
        let color = MocaTheme.energy(tenths: clamped)
        ZStack {
            CupBody().fill(Color.ink.opacity(0.07))
            CupLiquid(fill: CGFloat(clamped - 1) / 9)
                .fill(LinearGradient(colors: [color, color.opacity(0.78)], startPoint: .top, endPoint: .bottom))
            CupFlutes(count: height < 30 ? 2 : 4)
                .stroke(Color.ink.opacity(0.26), style: StrokeStyle(lineWidth: line * 0.8, lineCap: .round))
            CupBody().stroke(clamped == 1 ? color : Color.ink.opacity(0.82),
                             style: StrokeStyle(lineWidth: line * 1.2, lineJoin: .round))
        }
        .frame(width: height * 0.78, height: height)
        .animation(MocaMotion.pop, value: clamped)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Energy \(clamped) of 10")
    }
}

/// Copo americano proportions: straight walls that narrow to a thick base.
private enum CupGeometry {
    static let taper: CGFloat = 0.15

    static func inset(_ rect: CGRect, at y: CGFloat) -> CGFloat {
        rect.width * taper * (y - rect.minY) / max(1, rect.height)
    }

    static func outline(_ rect: CGRect) -> Path {
        let bottom = inset(rect, at: rect.maxY)
        let sag = rect.height * 0.045
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - bottom, y: rect.maxY - sag))
        path.addQuadCurve(to: CGPoint(x: rect.minX + bottom, y: rect.maxY - sag),
                          control: CGPoint(x: rect.midX, y: rect.maxY + sag))
        path.closeSubpath()
        return path
    }
}

private struct CupBody: Shape {
    func path(in rect: CGRect) -> Path { CupGeometry.outline(rect.insetBy(dx: rect.width * 0.05, dy: rect.height * 0.04)) }
}

private struct CupLiquid: Shape {
    var fill: CGFloat
    var animatableData: CGFloat {
        get { fill }
        set { fill = newValue }
    }

    func path(in rect: CGRect) -> Path {
        guard fill > 0.001 else { return Path() }
        let body = rect.insetBy(dx: rect.width * 0.05, dy: rect.height * 0.04)
        let top = body.minY + body.height * 0.10
        let base = body.maxY - body.height * 0.10
        let surface = base - (base - top) * min(fill, 1)
        let gap = body.width * 0.09
        let upper = CupGeometry.inset(body, at: surface) + gap
        let lower = CupGeometry.inset(body, at: base) + gap
        var path = Path()
        path.move(to: CGPoint(x: body.minX + upper, y: surface))
        path.addLine(to: CGPoint(x: body.maxX - upper, y: surface))
        path.addLine(to: CGPoint(x: body.maxX - lower, y: base))
        path.addQuadCurve(to: CGPoint(x: body.minX + lower, y: base),
                          control: CGPoint(x: body.midX, y: base + body.height * 0.05))
        path.closeSubpath()
        return path
    }
}

/// The ridges below the smooth rim that make the glass recognisable.
private struct CupFlutes: Shape {
    let count: Int

    func path(in rect: CGRect) -> Path {
        let body = rect.insetBy(dx: rect.width * 0.05, dy: rect.height * 0.04)
        let top = body.minY + body.height * 0.30
        let bottom = body.maxY - body.height * 0.13
        var path = Path()
        for index in 1...count {
            let share = CGFloat(index) / CGFloat(count + 1)
            func x(_ y: CGFloat) -> CGFloat {
                let inset = CupGeometry.inset(body, at: y)
                return body.minX + inset + (body.width - inset * 2) * share
            }
            path.move(to: CGPoint(x: x(top), y: top))
            path.addLine(to: CGPoint(x: x(bottom), y: bottom))
        }
        return path
    }
}
