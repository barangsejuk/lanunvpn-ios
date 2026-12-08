import SwiftUI

enum LanunColors {
    static let bg = Color(red: 3 / 255, green: 9 / 255, blue: 27 / 255)
    static let glassTop = Color(red: 22 / 255, green: 52 / 255, blue: 66 / 255)
    static let glassMid = Color(red: 17 / 255, green: 35 / 255, blue: 47 / 255)
    static let glassBottom = Color(red: 32 / 255, green: 29 / 255, blue: 53 / 255)
    static let border = Color(red: 54 / 255, green: 89 / 255, blue: 105 / 255)
    static let cyan = Color(red: 61 / 255, green: 242 / 255, blue: 224 / 255)
    static let cyanText = Color(red: 133 / 255, green: 239 / 255, blue: 250 / 255)
    static let accent = Color(red: 103 / 255, green: 244 / 255, blue: 220 / 255)
    static let textPrimary = Color(red: 236 / 255, green: 250 / 255, blue: 255 / 255)
    static let textSecondary = Color(red: 175 / 255, green: 197 / 255, blue: 214 / 255)
    static let warnAmber = Color(red: 255 / 255, green: 198 / 255, blue: 92 / 255)
    static let dangerRed = Color(red: 255 / 255, green: 154 / 255, blue: 176 / 255)
    static let okGreen = Color(red: 98 / 255, green: 238 / 255, blue: 144 / 255)

    static func accent(for profile: Profile?) -> Color {
        guard let profile else { return cyan }
        let hay = profile.name.lowercased()
        if hasWord(hay, "yes") {
            return Color(red: 1.0, green: 114 / 255, blue: 218 / 255)
        }
        if hasWord(hay, "maxis") {
            return Color(red: 123 / 255, green: 235 / 255, blue: 121 / 255)
        }
        if hasWord(hay, "digi") {
            return Color(red: 250 / 255, green: 228 / 255, blue: 102 / 255)
        }
        if hasWord(hay, "celcom") {
            return Color(red: 94 / 255, green: 183 / 255, blue: 1.0)
        }
        if hasWord(hay, "umobile") || hasWord(hay, "unifi") {
            return Color(red: 1.0, green: 159 / 255, blue: 103 / 255)
        }
        return cyan
    }

    private static func hasWord(_ haystack: String, _ word: String) -> Bool {
        let pattern = "\\b" + NSRegularExpression.escapedPattern(for: word) + "\\b"
        return haystack.range(of: pattern, options: .regularExpression) != nil
    }
}

struct LanunGlassCard: ViewModifier {
    var highlighted: Bool = false
    var radius: CGFloat = 12

    func body(content: Content) -> some View {
        let colors: [Color] = highlighted
            ? [
                Color(red: 52 / 255, green: 100 / 255, blue: 112 / 255).opacity(0.92),
                Color(red: 28 / 255, green: 60 / 255, blue: 72 / 255).opacity(0.89),
                Color(red: 12 / 255, green: 32 / 255, blue: 44 / 255).opacity(0.89),
                Color(red: 23 / 255, green: 38 / 255, blue: 57 / 255).opacity(0.90)
            ]
            : [
                Color(red: 59 / 255, green: 76 / 255, blue: 90 / 255).opacity(0.88),
                Color(red: 28 / 255, green: 43 / 255, blue: 57 / 255).opacity(0.86),
                Color(red: 18 / 255, green: 28 / 255, blue: 41 / 255).opacity(0.86),
                Color(red: 33 / 255, green: 41 / 255, blue: 57 / 255).opacity(0.89)
            ]

        let strokeColor = highlighted
            ? LanunColors.cyan
            : Color(red: 72 / 255, green: 96 / 255, blue: 114 / 255)

        content
            .background(
                LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
            )
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(strokeColor, lineWidth: 1)
            )
    }
}

extension View {
    func lanunGlass(highlighted: Bool = false, radius: CGFloat = 12) -> some View {
        modifier(LanunGlassCard(highlighted: highlighted, radius: radius))
    }
}

struct ConsoleCanvasMetrics {
    let width: CGFloat
    let height: CGFloat
    let scaleX: CGFloat
    let scaleY: CGFloat

    func rect(x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat) -> CGRect {
        CGRect(x: x * scaleX, y: y * scaleY, width: w * scaleX, height: h * scaleY)
    }
}

struct ConsoleSlotModifier: ViewModifier {
    let metrics: ConsoleCanvasMetrics
    let x: CGFloat
    let y: CGFloat
    let w: CGFloat
    let h: CGFloat

    func body(content: Content) -> some View {
        let r = metrics.rect(x: x, y: y, w: w, h: h)
        content
            .frame(width: r.width, height: r.height)
            .position(x: r.midX, y: r.midY)
    }
}

extension View {
    func consoleSlot(_ metrics: ConsoleCanvasMetrics, x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat) -> some View {
        modifier(ConsoleSlotModifier(metrics: metrics, x: x, y: y, w: w, h: h))
    }
}

struct OriginalConsoleCanvas<Content: View>: View {
    let width: CGFloat
    let designWidth: CGFloat
    let designHeight: CGFloat
    let minHeight: CGFloat
    let backgroundImage: String
    let content: (ConsoleCanvasMetrics) -> Content

    init(
        width: CGFloat,
        designWidth: CGFloat = 653,
        designHeight: CGFloat,
        minHeight: CGFloat = 0,
        backgroundImage: String,
        @ViewBuilder content: @escaping (ConsoleCanvasMetrics) -> Content
    ) {
        self.width = width
        self.designWidth = designWidth
        self.designHeight = designHeight
        self.minHeight = minHeight
        self.backgroundImage = backgroundImage
        self.content = content
    }

    var body: some View {
        let sx = width / designWidth
        let h = max(minHeight, (width * designHeight / designWidth).rounded())
        let sy = h / designHeight
        let metrics = ConsoleCanvasMetrics(width: width, height: h, scaleX: sx, scaleY: sy)

        ZStack(alignment: .topLeading) {
            Image(backgroundImage)
                .resizable()
                .frame(width: width, height: h)
            content(metrics)
        }
        .frame(width: width, height: h)
    }
}

struct ChamferedOctagonShape: Shape {
    var cut: CGFloat = 11

    func path(in rect: CGRect) -> Path {
        let insetRect = rect.insetBy(dx: 1, dy: 1)
        let l = insetRect.minX
        let t = insetRect.minY
        let r = insetRect.maxX
        let b = insetRect.maxY
        let c = min(cut, min(insetRect.width, insetRect.height) * 0.45)

        var path = Path()
        path.move(to: CGPoint(x: l + c, y: t))
        path.addLine(to: CGPoint(x: r - c, y: t))
        path.addLine(to: CGPoint(x: r, y: t + c))
        path.addLine(to: CGPoint(x: r, y: b - c))
        path.addLine(to: CGPoint(x: r - c, y: b))
        path.addLine(to: CGPoint(x: l + c, y: b))
        path.addLine(to: CGPoint(x: l, y: b - c))
        path.addLine(to: CGPoint(x: l, y: t + c))
        path.closeSubpath()
        return path
    }
}

struct NodeEditorGlassFrame: ViewModifier {
    var cut: CGFloat = 11

    func body(content: Content) -> some View {
        let shape = ChamferedOctagonShape(cut: cut)
        content
            .background(
                ZStack {
                    LinearGradient(
                        colors: [
                            Color(red: 0x29 / 255, green: 0x47 / 255, blue: 0x5B / 255),
                            Color(red: 0x0B / 255, green: 0x1A / 255, blue: 0x27 / 255).opacity(252.0 / 255.0),
                            Color(red: 0x07 / 255, green: 0x15 / 255, blue: 0x22 / 255).opacity(254.0 / 255.0),
                            Color(red: 0x23 / 255, green: 0x38 / 255, blue: 0x54 / 255)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )

                    Image("EditorCircuits")
                        .resizable()
                        .scaledToFill()
                        .opacity(95.0 / 255.0)

                    Color(red: 0xCC / 255, green: 0xF7 / 255, blue: 1.0)
                        .opacity(37.0 / 255.0)

                    GeometryReader { geo in
                        let w = geo.size.width
                        let h = geo.size.height
                        Path { p in
                            p.move(to: CGPoint(x: w * 0.57, y: 0))
                            p.addLine(to: CGPoint(x: w, y: 0))
                            p.addLine(to: CGPoint(x: w, y: h * 0.08))
                            p.addLine(to: CGPoint(x: w * 0.29, y: h * 0.63))
                            p.closeSubpath()
                        }
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color(red: 0xBB / 255, green: 0xEB / 255, blue: 1.0).opacity(54.0 / 255.0),
                                    Color(red: 0x69 / 255, green: 0x9F / 255, blue: 0xBF / 255).opacity(0.0)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    }
                }
                .clipShape(shape)
            )
            .overlay(
                shape
                    .stroke(
                        Color(red: 0x57 / 255, green: 0x93 / 255, blue: 0xAD / 255).opacity(136.0 / 255.0),
                        lineWidth: 3
                    )
            )
            .overlay(
                shape
                    .stroke(
                        LinearGradient(
                            colors: [
                                Color(red: 0xB9 / 255, green: 0xF4 / 255, blue: 1.0),
                                Color(red: 0x49 / 255, green: 0x96 / 255, blue: 0xB4 / 255),
                                Color(red: 0x29 / 255, green: 0x3E / 255, blue: 0x58 / 255),
                                Color(red: 0xAE / 255, green: 0x91 / 255, blue: 0xF0 / 255),
                                Color(red: 0x81 / 255, green: 0xE8 / 255, blue: 1.0)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
            )
    }
}

extension View {
    func nodeEditorGlassFrame(cut: CGFloat = 11) -> some View {
        modifier(NodeEditorGlassFrame(cut: cut))
    }
}

struct NodeEditorCircuitDecoration: View {
    var body: some View {
        Canvas { context, size in
            let cx = size.width - 43.0
            let cy = size.height / 2.0
            let traceColor = Color(red: 0x6E / 255, green: 0x65 / 255, blue: 0xA3 / 255)
            let nodeColor = Color(red: 0x67 / 255, green: 0xF4 / 255, blue: 0xDC / 255)

            for radius in [28.0, 20.0] {
                let r = CGRect(x: cx - radius, y: cy - radius, width: radius * 2, height: radius * 2)
                context.stroke(Path(ellipseIn: r), with: .color(traceColor), lineWidth: 1)
            }

            for i in -1...1 {
                let fi = CGFloat(i)
                let y = cy + fi * 12.0
                var trace = Path()
                trace.move(to: CGPoint(x: cx - 59.0, y: y + fi * 7.0))
                trace.addLine(to: CGPoint(x: cx - 44.0, y: y + fi * 7.0))
                trace.addLine(to: CGPoint(x: cx - 37.0, y: y))
                trace.addLine(to: CGPoint(x: cx - 24.0, y: y))
                context.stroke(trace, with: .color(traceColor), lineWidth: 1)

                let padRect = CGRect(x: cx - 61.0 - 2.0, y: y + fi * 7.0 - 2.0, width: 4.0, height: 4.0)
                context.stroke(Path(ellipseIn: padRect), with: .color(traceColor), lineWidth: 1)
            }

            let arcRect = CGRect(x: cx - 28.0, y: cy - 28.0, width: 56.0, height: 56.0)
            var fullCircle = Path()
            fullCircle.addEllipse(in: arcRect)
            let arcFrom: CGFloat = (360.0 - 50.0) / 360.0
            let arcPart1 = fullCircle.trimmedPath(from: arcFrom, to: 1.0)
            let arcPart2 = fullCircle.trimmedPath(from: 0.0, to: 31.0 / 360.0)
            context.stroke(arcPart1, with: .color(nodeColor), lineWidth: 1)
            context.stroke(arcPart2, with: .color(nodeColor), lineWidth: 1)

            let chipRect = CGRect(x: cx - 10.0, y: cy - 10.0, width: 20.0, height: 20.0)
            context.stroke(Path(roundedRect: chipRect, cornerRadius: 4), with: .color(nodeColor), lineWidth: 1)

            let centerDot = CGRect(x: cx - 3.0, y: cy - 3.0, width: 6.0, height: 6.0)
            context.stroke(Path(ellipseIn: centerDot), with: .color(nodeColor), lineWidth: 1)
        }
        .allowsHitTesting(false)
    }
}
