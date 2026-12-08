import SwiftUI

enum LanunColors {
    static let bg = Color(red: 3 / 255, green: 9 / 255, blue: 27 / 255)
    static let glassTop = Color(red: 22 / 255, green: 52 / 255, blue: 66 / 255)
    static let glassMid = Color(red: 17 / 255, green: 35 / 255, blue: 47 / 255)
    static let glassBottom = Color(red: 32 / 255, green: 29 / 255, blue: 53 / 255)
    static let border = Color(red: 54 / 255, green: 89 / 255, blue: 105 / 255)
    static let accent = Color(red: 101 / 255, green: 236 / 255, blue: 236 / 255)
    static let cyanText = Color(red: 133 / 255, green: 239 / 255, blue: 250 / 255)
    static let textPrimary = Color(red: 239 / 255, green: 250 / 255, blue: 255 / 255)
    static let textSecondary = Color(red: 184 / 255, green: 206 / 255, blue: 222 / 255)
    static let warnAmber = Color(red: 255 / 255, green: 198 / 255, blue: 92 / 255)
    static let dangerRed = Color(red: 255 / 255, green: 107 / 255, blue: 122 / 255)
    static let okGreen = Color(red: 94 / 255, green: 237 / 255, blue: 177 / 255)
}

struct LanunGlassCard: ViewModifier {
    var highlighted: Bool = false
    var radius: CGFloat = 16

    func body(content: Content) -> some View {
        content
            .background(
                LinearGradient(
                    colors: [LanunColors.glassTop.opacity(0.85), LanunColors.glassMid.opacity(0.9), LanunColors.glassBottom.opacity(0.9)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(highlighted ? LanunColors.accent.opacity(0.85) : LanunColors.border.opacity(0.75), lineWidth: highlighted ? 1.5 : 1)
            )
    }
}

extension View {
    func lanunGlass(highlighted: Bool = false, radius: CGFloat = 16) -> some View {
        modifier(LanunGlassCard(highlighted: highlighted, radius: radius))
    }
}

struct LanunConsoleHubView: View {
    let isOnline: Bool
    let isTransitioning: Bool
    @State private var pulse = false

    var body: some View {
        ZStack {
            Circle()
                .fill(
                    RadialGradient(
                        colors: [
                            (isOnline ? LanunColors.accent : LanunColors.border).opacity(isOnline ? 0.30 : 0.16),
                            Color.clear
                        ],
                        center: .center,
                        startRadius: 10,
                        endRadius: 96
                    )
                )
                .frame(width: 192, height: 192)
                .scaleEffect(isTransitioning || isOnline ? (pulse ? 1.07 : 0.96) : 1.0)
                .animation(
                    (isTransitioning || isOnline)
                        ? .easeInOut(duration: isTransitioning ? 0.85 : 1.8).repeatForever(autoreverses: true)
                        : .default,
                    value: pulse
                )

            Image("HologramGlow")
                .resizable()
                .scaledToFit()
                .frame(width: 168, height: 112)
                .opacity(isOnline ? 0.95 : 0.50)

            Image("PirateMesh")
                .resizable()
                .scaledToFit()
                .frame(width: 112, height: 124)
                .opacity(isOnline ? 1.0 : 0.65)
                .shadow(color: (isOnline ? LanunColors.accent : .clear).opacity(0.55), radius: 14)

            Image("PortholeRing")
                .resizable()
                .scaledToFit()
                .frame(width: 176, height: 120)
                .opacity(0.88)
        }
        .onAppear {
            pulse = true
        }
    }
}
