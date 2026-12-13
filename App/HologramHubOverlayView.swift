import SwiftUI

struct HologramHubOverlayView: View {
    let is3DReady: Bool
    let isJoining: Bool
    let isOnline: Bool
    let downBytesPerSec: Double
    let upBytesPerSec: Double

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phaseState = PhaseAccumulator()

    private final class PhaseAccumulator {
        var lastTimestamp: TimeInterval = 0
        var inPhase: Double = 0
        var outPhase: Double = 0
        var startedAt: TimeInterval = 0
        var connectedAt: TimeInterval = 0
        var stoppedAt: TimeInterval = 0
        var wasJoining: Bool = false
        var wasOnline: Bool = false
    }

    var body: some View {
        ZStack {
            if !is3DReady {
                Image("PirateMesh")
                    .resizable()
                    .scaledToFit()
            }

            let bursting = isJoining || (downBytesPerSec + upBytesPerSec >= 32768)
            let paused = (!isJoining && !isOnline) || reduceMotion || scenePhase != .active
            TimelineView(.animation(minimumInterval: bursting ? (1.0 / 60.0) : (1.0 / 30.0), paused: paused)) { timeline in
                Canvas { context, size in
                    let now = timeline.date.timeIntervalSinceReferenceDate
                    updateTransitions(now: now)

                    let dt: Double
                    if phaseState.lastTimestamp > 0 {
                        dt = min(0.1, max(0.0, now - phaseState.lastTimestamp))
                    } else {
                        dt = 0.016
                    }
                    phaseState.lastTimestamp = now

                    let scaleX = size.width / 266.0
                    let scaleY = size.height / 368.0
                    let active = isJoining || isOnline
                    let fadeOut: Double
                    if active {
                        fadeOut = 1.0
                    } else if phaseState.stoppedAt > 0 {
                        fadeOut = max(0.0, 1.0 - (now - phaseState.stoppedAt))
                    } else {
                        fadeOut = 0.0
                    }

                    // Eye glow fallback when 3D model is not rendering
                    if !is3DReady && fadeOut > 0 {
                        let cMod = (now - phaseState.connectedAt).truncatingRemainder(dividingBy: 5.0)
                        let pulseA = exp(-pow((cMod - 0.36) / 0.15, 2.0))
                        let pulseB = 0.55 * exp(-pow((cMod - 0.75) / 0.12, 2.0))
                        let pulseVal = pulseA + pulseB
                        let eyeAlpha: Double
                        if isJoining {
                            eyeAlpha = min(1.0, (now - phaseState.startedAt) / 0.95)
                        } else {
                            eyeAlpha = (0.3 + 0.67 * pulseVal) * fadeOut
                        }
                        let eyeColor = Color(red: 104 / 255, green: 1.0, blue: 1.0)
                        for xPos in [126.0, 178.0] {
                            drawGlow(
                                context: &context,
                                cx: xPos * scaleX,
                                cy: 182.0 * scaleY,
                                baseRadius: 2.6 * min(scaleX, scaleY),
                                color: eyeColor,
                                alphaFactor: eyeAlpha
                            )
                        }
                    }

                    // Connecting scanline
                    if isJoining {
                        let sweep = (now - phaseState.startedAt).truncatingRemainder(dividingBy: 1.6)
                        let scanY = (302.0 - (sweep * 250.0 / 1.6)) * scaleY
                        var path = Path()
                        path.move(to: CGPoint(x: 23.0 * scaleX, y: scanY))
                        path.addLine(to: CGPoint(x: 240.0 * scaleX, y: scanY))
                        context.stroke(
                            path,
                            with: .color(Color(red: 128 / 255, green: 1.0, blue: 1.0).opacity(0.667)),
                            lineWidth: 2.0 * min(scaleX, scaleY)
                        )
                    }

                    // Connected traffic orbital particles & rotating telemetry arc
                    if isOnline {
                        let inSpeed = min(4.0, log1p(max(0.0, downBytesPerSec) / 2048.0)) + 0.38
                        let outSpeed = min(4.0, log1p(max(0.0, upBytesPerSec) / 2048.0)) + 0.38
                        phaseState.inPhase += dt * inSpeed
                        phaseState.outPhase += dt * outSpeed

                        if downBytesPerSec > 0 {
                            let angle = -phaseState.inPhase * 2.0 * .pi
                            let cx = (132.0 + 113.0 * cos(angle)) * scaleX
                            let cy = (342.0 + 13.0 * sin(angle)) * scaleY
                            drawGlow(
                                context: &context,
                                cx: cx,
                                cy: cy,
                                baseRadius: 2.6 * min(scaleX, scaleY),
                                color: Color(red: 72 / 255, green: 1.0, blue: 1.0),
                                alphaFactor: 1.0
                            )
                        }

                        if upBytesPerSec > 0 {
                            let angle = phaseState.outPhase * 2.0 * .pi
                            let cx = (132.0 + 113.0 * cos(angle)) * scaleX
                            let cy = (39.0 + 13.0 * sin(angle)) * scaleY
                            drawGlow(
                                context: &context,
                                cx: cx,
                                cy: cy,
                                baseRadius: 2.6 * min(scaleX, scaleY),
                                color: Color(red: 183 / 255, green: 116 / 255, blue: 1.0),
                                alphaFactor: 1.0
                            )
                        }

                        let tMod = now.truncatingRemainder(dividingBy: 60.0)
                        let startDeg = (tMod * 60.0).truncatingRemainder(dividingBy: 360.0)
                        let rect = CGRect(
                            x: 10.0 * scaleX,
                            y: 325.0 * scaleY,
                            width: 244.0 * scaleX,
                            height: 30.0 * scaleY
                        )
                        var arcPath = Path()
                        arcPath.addEllipse(in: rect)
                        let trimmed = arcPath.trimmedPath(
                            from: startDeg / 360.0,
                            to: (startDeg + 43.0) / 360.0
                        )
                        // Handle wrap-around cleanly across 360 degrees
                        if startDeg + 43.0 <= 360.0 {
                            context.stroke(
                                trimmed,
                                with: .color(Color(red: 152 / 255, green: 1.0, blue: 1.0).opacity(130.0 / 255.0)),
                                lineWidth: 1.8 * min(scaleX, scaleY)
                            )
                        } else {
                            let part1 = arcPath.trimmedPath(from: startDeg / 360.0, to: 1.0)
                            let part2 = arcPath.trimmedPath(from: 0.0, to: (startDeg + 43.0 - 360.0) / 360.0)
                            let strokeColor = Color(red: 152 / 255, green: 1.0, blue: 1.0).opacity(130.0 / 255.0)
                            let lw = 1.8 * min(scaleX, scaleY)
                            context.stroke(part1, with: .color(strokeColor), lineWidth: lw)
                            context.stroke(part2, with: .color(strokeColor), lineWidth: lw)
                        }
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func updateTransitions(now: TimeInterval) {
        if isJoining && !phaseState.wasJoining {
            phaseState.startedAt = now
        }
        if isOnline && !phaseState.wasOnline {
            phaseState.connectedAt = now
        }
        if !isOnline && !isJoining && (phaseState.wasOnline || phaseState.wasJoining) {
            phaseState.stoppedAt = now
        }
        phaseState.wasJoining = isJoining
        phaseState.wasOnline = isOnline
    }

    private func drawGlow(
        context: inout GraphicsContext,
        cx: Double,
        cy: Double,
        baseRadius: Double,
        color: Color,
        alphaFactor: Double
    ) {
        for ring in stride(from: 3, through: 1, by: -1) {
            let alpha = ((ring == 1 ? 235.0 : 35.0) / 255.0) * alphaFactor
            let r = Double(ring) * baseRadius
            let circleRect = CGRect(x: cx - r, y: cy - r, width: r * 2.0, height: r * 2.0)
            context.fill(Path(ellipseIn: circleRect), with: .color(color.opacity(alpha)))
        }
    }
}
