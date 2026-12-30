import SwiftUI
import StewardCore

// A native response card, not external map tiles or a URL in model text.
struct WalkCard: View {
    @Binding var route: Route
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Chart(route: route).frame(height: 146)
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(route.timing).font(.headline.monospacedDigit())
                    Text(route.stops).font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Picker("Path", selection: $route) {
                    ForEach(Route.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
            }.padding(12)
        }
        .background(.background)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(.primary.opacity(0.1)))
    }
}

private struct Chart: View {
    let route: Route
    private let ink = Color(red: 0.03, green: 0.29, blue: 0.27)
    private let land = Color(red: 0.89, green: 0.92, blue: 0.81)
    private let sea = Color(red: 0.68, green: 0.84, blue: 0.84)

    var body: some View {
        Canvas { context, size in
            let scale = size.width / 680
            var map = context
            map.scaleBy(x: scale, y: 1)
            map.fill(Path(CGRect(x: 0, y: 0, width: 680, height: 146)), with: .color(sea))
            shoreline(&map)
            path(&map)
            for (x, y, label) in stops {
                let point = CGPoint(x: x * scale, y: y)
                let pin = Path(ellipseIn: CGRect(x: point.x - 5, y: point.y - 5, width: 10, height: 10))
                context.fill(pin, with: .color(.white))
                context.stroke(pin, with: .color(ink), lineWidth: 3)
                context.draw(Text(label).font(.system(size: 12, weight: .semibold)).foregroundColor(ink),
                             at: CGPoint(x: point.x, y: y - 19))
            }
            beacon(&context, x: 555 * scale + 19)
        }.accessibilityLabel("Illustrated route: \(route.stops)")
    }

    private var stops: [(CGFloat, CGFloat, String)] {
        var pins: [(CGFloat, CGFloat, String)] = [(85, 105, "Quay"), (530, 93, "North Light")]
        if route == .scenic { pins.append((291, 44, "Lookout")) }
        return pins
    }

    private func shoreline(_ ctx: inout GraphicsContext) {
        var coast = Path()
        coast.move(to: CGPoint(x: 0, y: 124))
        coast.addCurve(to: CGPoint(x: 224, y: 111), control1: CGPoint(x: 90, y: 120), control2: CGPoint(x: 148, y: 163))
        coast.addCurve(to: CGPoint(x: 399, y: 125), control1: CGPoint(x: 311, y: 69), control2: CGPoint(x: 350, y: 147))
        coast.addCurve(to: CGPoint(x: 596, y: 85), control1: CGPoint(x: 476, y: 98), control2: CGPoint(x: 573, y: 158))
        coast.addQuadCurve(to: CGPoint(x: 680, y: 48), control: CGPoint(x: 615, y: 43))
        for offset in [24, 13, 6] {
            var surf = ctx
            surf.translateBy(x: 0, y: CGFloat(offset))
            surf.stroke(coast, with: .color(.white.opacity(0.6)), lineWidth: 1.3)
        }
        ctx.stroke(coast, with: .color(.white.opacity(0.85)), lineWidth: 6)
        coast.addLine(to: CGPoint(x: 680, y: 0))
        coast.addLine(to: .zero)
        coast.closeSubpath()
        ctx.fill(coast, with: .color(land))
        ctx.clip(to: coast)
        for i in 1...9 {
            let d = CGFloat(i * 13)
            let oval = CGRect(x: 120 - d, y: -30 - d / 2, width: 80 + 2 * d, height: 44 + d)
            ctx.stroke(Path(ellipseIn: oval), with: .color(ink.opacity(0.13)), lineWidth: 1)
            let hill = CGRect(x: 440 - d, y: -65 - d / 2, width: 106 + 2 * d, height: 66 + d)
            ctx.stroke(Path(ellipseIn: hill), with: .color(ink.opacity(0.13)), lineWidth: 1)
        }
    }

    private func path(_ ctx: inout GraphicsContext) {
        var line = Path()
        line.move(to: CGPoint(x: 85, y: 105))
        if route == .scenic {
            line.addCurve(to: CGPoint(x: 291, y: 44), control1: CGPoint(x: 158, y: 110), control2: CGPoint(x: 171, y: 36))
            line.addCurve(to: CGPoint(x: 530, y: 93), control1: CGPoint(x: 390, y: 50), control2: CGPoint(x: 344, y: 115))
        } else {
            line.addCurve(to: CGPoint(x: 530, y: 93), control1: CGPoint(x: 258, y: 64), control2: CGPoint(x: 291, y: 94))
        }
        ctx.stroke(line, with: .color(.white), lineWidth: 7)
        ctx.stroke(line, with: .color(ink), style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [5, 6]))
    }

    private func beacon(_ ctx: inout GraphicsContext, x: CGFloat) {
        var tower = Path()
        tower.move(to: CGPoint(x: x - 8, y: 100))
        tower.addLine(to: CGPoint(x: x - 4, y: 74))
        tower.addLine(to: CGPoint(x: x + 4, y: 74))
        tower.addLine(to: CGPoint(x: x + 8, y: 100))
        tower.closeSubpath()
        ctx.fill(tower, with: .color(.white))
        ctx.stroke(tower, with: .color(ink), lineWidth: 1.5)
        let red = Color(red: 0.82, green: 0.31, blue: 0.16)
        ctx.fill(Path(CGRect(x: x - 6, y: 83, width: 12, height: 7)), with: .color(red))
        ctx.fill(Path(CGRect(x: x - 5, y: 66, width: 10, height: 8)), with: .color(ink))
        ctx.fill(Path(ellipseIn: CGRect(x: x - 2, y: 68, width: 4, height: 4)), with: .color(.yellow))
        ctx.fill(Path(CGRect(x: x - 7, y: 64, width: 14, height: 3)), with: .color(red))
    }
}
