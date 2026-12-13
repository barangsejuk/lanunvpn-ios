import SwiftUI

struct MarkIconView: View {
    let kind: String
    let color: Color
    var size: CGFloat = 24

    var body: some View {
        Canvas { context, canvasSize in
            let dim = min(canvasSize.width, canvasSize.height)
            let scale = dim / 48.0
            context.translateBy(x: (canvasSize.width - dim) / 2.0, y: (canvasSize.height - dim) / 2.0)
            context.scaleBy(x: scale, y: scale)

            switch kind {
            case "route":
                strokeLine(&context, 6, 15, 41, 15, width: 3)
                strokeLine(&context, 31, 5, 41, 15, width: 3)
                strokeLine(&context, 31, 25, 41, 15, width: 3)
                strokeLine(&context, 7, 33, 42, 33, width: 3)
                strokeLine(&context, 17, 23, 7, 33, width: 3)
                strokeLine(&context, 17, 43, 7, 33, width: 3)

            case "dashboard":
                for x in [6.0, 27.0] {
                    for y in [6.0, 27.0] {
                        let rect = CGRect(x: x, y: y, width: 15, height: 15)
                        context.stroke(
                            Path(roundedRect: rect, cornerRadius: 3),
                            with: .color(color),
                            style: strokeStyle(3)
                        )
                    }
                }

            case "nodes":
                for y in [6.0, 26.0] {
                    let rect = CGRect(x: 5, y: y, width: 38, height: 15)
                    context.stroke(
                        Path(roundedRect: rect, cornerRadius: 4),
                        with: .color(color),
                        style: strokeStyle(3)
                    )
                    strokeLine(&context, 12, y + 7, 14, y + 7, width: 3)
                    strokeLine(&context, 22, y + 7, 35, y + 7, width: 3)
                }

            case "plus":
                strokeLine(&context, 10, 24, 38, 24, width: 3)
                strokeLine(&context, 24, 10, 24, 38, width: 3)

            case "minus":
                strokeLine(&context, 10, 24, 38, 24, width: 3)

            case "next", "back", "up", "down":
                var ctx = context
                ctx.translateBy(x: 24, y: 24)
                if kind == "back" {
                    ctx.rotate(by: .degrees(180))
                } else if kind == "down" {
                    ctx.rotate(by: .degrees(90))
                } else if kind == "up" {
                    ctx.rotate(by: .degrees(-90))
                }
                ctx.translateBy(x: -24, y: -24)
                var p = Path()
                p.move(to: CGPoint(x: 17, y: 10))
                p.addLine(to: CGPoint(x: 31, y: 24))
                p.addLine(to: CGPoint(x: 17, y: 38))
                ctx.stroke(p, with: .color(color), style: strokeStyle(3))

            case "edit":
                var p = Path()
                p.move(to: CGPoint(x: 6, y: 42))
                p.addLine(to: CGPoint(x: 8, y: 32))
                p.addLine(to: CGPoint(x: 34, y: 6))
                p.addLine(to: CGPoint(x: 42, y: 14))
                p.addLine(to: CGPoint(x: 16, y: 40))
                p.closeSubpath()
                context.stroke(p, with: .color(color), style: strokeStyle(3))
                strokeLine(&context, 29, 11, 37, 19, width: 3)

            case "eye", "hide":
                var p = Path()
                p.move(to: CGPoint(x: 3, y: 24))
                p.addQuadCurve(to: CGPoint(x: 45, y: 24), control: CGPoint(x: 24, y: -6))
                p.addQuadCurve(to: CGPoint(x: 3, y: 24), control: CGPoint(x: 24, y: 54))
                context.stroke(p, with: .color(color), style: strokeStyle(3))
                let pupil = CGRect(x: 18, y: 18, width: 12, height: 12)
                context.fill(Path(ellipseIn: pupil), with: .color(color))
                if kind == "hide" {
                    strokeLine(&context, 6, 5, 42, 43, width: 3)
                }

            case "dot":
                let dotRect = CGRect(x: 11, y: 11, width: 26, height: 26)
                context.fill(Path(ellipseIn: dotRect), with: .color(color))

            case "power":
                var arc = Path()
                arc.addArc(
                    center: CGPoint(x: 24, y: 24),
                    radius: 18,
                    startAngle: .degrees(-52),
                    endAngle: .degrees(232),
                    clockwise: false
                )
                context.stroke(arc, with: .color(color), style: strokeStyle(4))
                strokeLine(&context, 24, 3, 24, 22, width: 4)

            case "wifi":
                let centerDot = CGRect(x: 20.5, y: 34.5, width: 7, height: 7)
                context.fill(Path(ellipseIn: centerDot), with: .color(color))
                for radius in [12.0, 22.0, 32.0] {
                    var arc = Path()
                    arc.addArc(
                        center: CGPoint(x: 24, y: 39),
                        radius: radius,
                        startAngle: .degrees(228),
                        endAngle: .degrees(312),
                        clockwise: false
                    )
                    context.stroke(arc, with: .color(color), style: strokeStyle(5))
                }

            case "signal":
                for radius in [13.0, 21.0] {
                    var rightArc = Path()
                    rightArc.addArc(
                        center: CGPoint(x: 24, y: 21),
                        radius: radius,
                        startAngle: .degrees(-40),
                        endAngle: .degrees(40),
                        clockwise: false
                    )
                    context.stroke(rightArc, with: .color(color), style: strokeStyle(3))

                    var leftArc = Path()
                    leftArc.addArc(
                        center: CGPoint(x: 24, y: 21),
                        radius: radius,
                        startAngle: .degrees(140),
                        endAngle: .degrees(220),
                        clockwise: false
                    )
                    context.stroke(leftArc, with: .color(color), style: strokeStyle(3))
                }
                context.fill(Path(ellipseIn: CGRect(x: 19, y: 16, width: 10, height: 10)), with: .color(color))
                var mast = Path()
                mast.move(to: CGPoint(x: 23, y: 26))
                mast.addLine(to: CGPoint(x: 25, y: 26))
                mast.addLine(to: CGPoint(x: 28, y: 44))
                mast.addLine(to: CGPoint(x: 20, y: 44))
                mast.closeSubpath()
                context.fill(mast, with: .color(color))

            case "apple":
                var leaf = Path()
                leaf.move(to: CGPoint(x: 24, y: 13))
                leaf.addCurve(to: CGPoint(x: 35, y: 1), control1: CGPoint(x: 24, y: 7), control2: CGPoint(x: 28, y: 2))
                leaf.addCurve(to: CGPoint(x: 24, y: 13), control1: CGPoint(x: 35, y: 7), control2: CGPoint(x: 30, y: 13))
                leaf.move(to: CGPoint(x: 24, y: 16))
                leaf.addCurve(to: CGPoint(x: 5, y: 26), control1: CGPoint(x: 15, y: 10), control2: CGPoint(x: 5, y: 15))
                leaf.addCurve(to: CGPoint(x: 17, y: 46), control1: CGPoint(x: 5, y: 34), control2: CGPoint(x: 12, y: 46))
                leaf.addCurve(to: CGPoint(x: 29, y: 45), control1: CGPoint(x: 22, y: 46), control2: CGPoint(x: 23, y: 42))
                leaf.addCurve(to: CGPoint(x: 43, y: 34), control1: CGPoint(x: 35, y: 48), control2: CGPoint(x: 40, y: 40))
                leaf.addCurve(to: CGPoint(x: 41, y: 17), control1: CGPoint(x: 43, y: 31), control2: CGPoint(x: 33, y: 22))
                leaf.addCurve(to: CGPoint(x: 24, y: 16), control1: CGPoint(x: 35, y: 10), control2: CGPoint(x: 29, y: 14))
                context.fill(leaf, with: .color(color))

            case "android":
                strokeLine(&context, 12, 5, 17, 13, width: 2)
                strokeLine(&context, 36, 5, 31, 13, width: 2)
                var head = Path()
                head.addArc(
                    center: CGPoint(x: 24, y: 21),
                    radius: 14,
                    startAngle: .degrees(180),
                    endAngle: .degrees(360),
                    clockwise: false
                )
                head.closeSubpath()
                context.fill(head, with: .color(color))
                context.fill(Path(roundedRect: CGRect(x: 10, y: 23, width: 28, height: 15), cornerRadius: 3), with: .color(color))
                strokeLine(&context, 5, 25, 5, 35, width: 5)
                strokeLine(&context, 43, 25, 43, 35, width: 5)
                strokeLine(&context, 17, 36, 17, 44, width: 5)
                strokeLine(&context, 31, 36, 31, 44, width: 5)
                let eyeColor = Color(red: 0x07 / 255, green: 0x36 / 255, blue: 0x3A / 255)
                context.fill(Path(ellipseIn: CGRect(x: 15.6, y: 14.6, width: 2.8, height: 2.8)), with: .color(eyeColor))
                context.fill(Path(ellipseIn: CGRect(x: 29.6, y: 14.6, width: 2.8, height: 2.8)), with: .color(eyeColor))

            case "pirate":
                strokeLine(&context, 8, 34, 39, 45, width: 1.8)
                strokeLine(&context, 40, 34, 9, 45, width: 1.8)
                strokeLine(&context, 6, 37, 10, 31, width: 1.8)
                strokeLine(&context, 42, 37, 38, 31, width: 1.8)

                var skull = Path()
                skull.move(to: CGPoint(x: 14, y: 14))
                skull.addCurve(to: CGPoint(x: 24, y: 2), control1: CGPoint(x: 13, y: 22), control2: CGPoint(x: 10, y: 2))
                skull.addCurve(to: CGPoint(x: 45, y: 14), control1: CGPoint(x: 38, y: 2), control2: CGPoint(x: 35, y: 22))
                skull.addQuadCurve(to: CGPoint(x: 24, y: 18), control: CGPoint(x: 45, y: 28))
                skull.addQuadCurve(to: CGPoint(x: 14, y: 14), control: CGPoint(x: 14, y: 28))
                context.stroke(skull, with: .color(color), style: strokeStyle(1.8))

                context.fill(Path(roundedRect: CGRect(x: 14, y: 21, width: 20, height: 13), cornerRadius: 6), with: .color(color))
                context.fill(Path(roundedRect: CGRect(x: 18, y: 30, width: 12, height: 8), cornerRadius: 2), with: .color(color))
                context.fill(Path(ellipseIn: CGRect(x: 18, y: 28, width: 12, height: 12)), with: .color(color))

                let cut = Color(red: 0x06 / 255, green: 0x13 / 255, blue: 0x22 / 255)
                context.fill(Path(ellipseIn: CGRect(x: 17.5, y: 25, width: 4, height: 4)), with: .color(cut))
                context.fill(Path(ellipseIn: CGRect(x: 26.5, y: 25, width: 4, height: 4)), with: .color(cut))
                strokeLine(&context, 22, 35, 22, 38, width: 1.3, customColor: cut)
                strokeLine(&context, 26, 35, 26, 38, width: 1.3, customColor: cut)

            default:
                EmptyView()
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private func strokeStyle(_ width: CGFloat) -> StrokeStyle {
        StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)
    }

    private func strokeLine(
        _ context: inout GraphicsContext,
        _ x1: CGFloat,
        _ y1: CGFloat,
        _ x2: CGFloat,
        _ y2: CGFloat,
        width: CGFloat,
        customColor: Color? = nil
    ) {
        var p = Path()
        p.move(to: CGPoint(x: x1, y: y1))
        p.addLine(to: CGPoint(x: x2, y: y2))
        context.stroke(p, with: .color(customColor ?? color), style: strokeStyle(width))
    }
}
