import SwiftUI

struct DashboardView: View {
    @ObservedObject var vpn: VPNManager
    @Binding var selectedTab: Int

    @State private var skull3DReady = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var skull3DReady = false
    @State private var showDnsSheet = false
    @State private var showHotspotSheet = false

    var body: some View {
        GeometryReader { geo in
            let consoleWidth = min(geo.size.width, 520)
            ScrollView(showsIndicators: false) {
                VStack(spacing: 12) {
                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        OriginalConsoleCanvas(
                            width: consoleWidth,
                            designWidth: 653,
                            designHeight: 979,
                            minHeight: vpn.isConnected ? max(0, geo.size.height - 64) : geo.size.height,
                            backgroundImage: "ConsoleBody"
                        ) { m in
                        let statusFontSize = min(13.0, m.height * 54.0 / 979.0 * 0.45)
                        let activeFontSize = min(21.0, m.height * 64.0 / 979.0 * 0.52)
                        let flagFontSize = min(28.0, m.height * 60.0 / 979.0 * 0.68)
                        let speedFontSize = min(35.0, m.height * 83.0 / 979.0 * 0.65)
                        let pingFontSize = min(20.0, m.height * 58.0 / 979.0 * 0.56)
                        let totalFontSize = min(28.0, m.height * 77.0 / 979.0 * 0.56)
                        let buttonFontSize = max(14.0, min(19.0, 19.0 * max(0.85, m.scaleX)))

                        // Top-left brand hotspot opens DNS settings
                        Button {
                            showDnsSheet = true
                        } label: {
                            Color.clear
                                .contentShape(Rectangle())
                                .overlay(alignment: .bottomLeading) {
                                    if vpn.vpnDns != "1.1.1.1" {
                                        Text("DNS \(vpn.vpnDns)")
                                            .font(.system(size: max(9, 10 * m.scaleX), weight: .semibold))
                                            .foregroundColor(LanunColors.cyanText.opacity(0.85))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.black.opacity(0.45))
                                            .clipShape(Capsule())
                                            .padding(.leading, 8)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("VPN DNS Settings")
                        .consoleSlot(m, x: 24, y: 28, w: 320, h: 68)

                        // Status pill (399, 39, 236, 54)
                        Button {
                            showDnsSheet = true
                        } label: {
                            Text("\u{25CF}  \(vpn.statusBadgeText)")
                                .font(.system(size: max(10, statusFontSize), weight: .bold))
                                .foregroundColor(statusBadgeColor)
                                .lineLimit(1)
                                .minimumScaleFactor(0.55)
                                .padding(.horizontal, 8 * m.scaleX)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .lanunGlass(highlighted: vpn.isConnected, radius: 12 * min(m.scaleX, 1.2))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Connection status: \(vpn.statusBadgeText)")
                        .consoleSlot(m, x: 399, y: 39, w: 236, h: 54)

                        // Active node title (46, 130, 482, 64)
                        Button {
                            selectedTab = 1
                        } label: {
                            Text(activeTitleText)
                                .font(.system(size: max(12, activeFontSize), weight: .bold))
                                .foregroundColor(LanunColors.textPrimary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.45)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .consoleSlot(m, x: 46, y: 130, w: 482, h: 64)

                        // Flag badge (533, 132, 89, 60)
                        Button {
                            selectedTab = 1
                        } label: {
                            Text(activeFlagText)
                                .font(.system(size: max(16, flagFontSize)))
                                .lineLimit(1)
                                .minimumScaleFactor(0.5)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                        }
                        .buttonStyle(.plain)
                        .consoleSlot(m, x: 533, y: 132, w: 89, h: 60)

                        // Optional warning / status detail bar below active node
                        if let detailLine = detailBarText {
                            Text(detailLine)
                                .font(.system(size: max(10, 11.5 * max(0.85, m.scaleX)), weight: .medium))
                                .foregroundColor(detailBarColor)
                                .lineLimit(1)
                                .minimumScaleFactor(0.65)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Color.black.opacity(0.35))
                                .clipShape(Capsule())
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                                .consoleSlot(m, x: 46, y: 202, w: 561, h: 36)
                        }

                        // 3D Skull Hologram + Live Telemetry Hub (50, 261, 298, 357)
                        let isJoining = vpn.vpnStatus == .connecting || vpn.vpnStatus == .reasserting
                        let isBursting = isJoining || (vpn.downRateBytes + vpn.upRateBytes >= 32768)
                        let animateHub = (vpn.isConnected || vpn.isBusy) && !reduceMotion && scenePhase == .active
                        ZStack {
                            SkullSurfaceView(
                                isAnimating: animateHub,
                                isBursting: isBursting,
                                onReady: { ready in
                                    skull3DReady = ready
                                }
                            )
                            HologramHubOverlayView(
                                is3DReady: skull3DReady,
                                isJoining: isJoining,
                                isOnline: vpn.isConnected,
                                downBytesPerSec: vpn.downRateBytes,
                                upBytesPerSec: vpn.upRateBytes
                            )
                        }
                        .consoleSlot(m, x: 50, y: 261, w: 298, h: 357)

                        // Download speed (425, 308, 212, 83)
                        Text(vpn.isConnected ? vpn.downRateText : "\u{2014}")
                            .font(.system(size: max(14, speedFontSize), weight: .bold).monospacedDigit())
                            .foregroundColor(LanunColors.textPrimary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.32)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                            .consoleSlot(m, x: 425, y: 308, w: 212, h: 83)

                        // Upload speed (425, 442, 212, 82)
                        Text(vpn.isConnected ? vpn.upRateText : "\u{2014}")
                            .font(.system(size: max(14, speedFontSize), weight: .bold).monospacedDigit())
                            .foregroundColor(LanunColors.textPrimary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.32)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                            .consoleSlot(m, x: 425, y: 442, w: 212, h: 82)

                        // TCP Ping (469, 546, 155, 58)
                        Button {
                            if let p = vpn.selectedProfile {
                                Task { await vpn.pingProfile(p) }
                            }
                        } label: {
                            Text(pingDisplay)
                                .font(.system(size: max(11, pingFontSize), weight: .bold).monospacedDigit())
                                .foregroundColor(pingColor)
                                .lineLimit(1)
                                .minimumScaleFactor(0.45)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Test TCP ping")
                        .consoleSlot(m, x: 469, y: 546, w: 155, h: 58)

                        // Total Download (66, 749, 240, 77)
                        Text(vpn.isConnected ? vpn.downTotalText : "\u{2014}")
                            .font(.system(size: max(13, totalFontSize), weight: .bold).monospacedDigit())
                            .foregroundColor(LanunColors.cyan)
                            .lineLimit(1)
                            .minimumScaleFactor(0.35)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                            .consoleSlot(m, x: 66, y: 749, w: 240, h: 77)

                        // Total Upload (366, 749, 252, 77)
                        Text(vpn.isConnected ? vpn.upTotalText : "\u{2014}")
                            .font(.system(size: max(13, totalFontSize), weight: .bold).monospacedDigit())
                            .foregroundColor(LanunColors.cyan)
                            .lineLimit(1)
                            .minimumScaleFactor(0.35)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                            .consoleSlot(m, x: 366, y: 749, w: 252, h: 77)

                        // Start / Stop VPN Button (105, 845, 440, 107)
                        connectButton(fontSize: buttonFontSize)
                            .consoleSlot(m, x: 105, y: 845, w: 440, h: 107)
                        }
                        Spacer(minLength: 0)
                    }

                    if vpn.isConnected {
                        hotspotButton(width: min(consoleWidth - 36, 360))
                            .padding(.bottom, 12)
                    }
                }
            }
        }
        .onAppear {
            if vpn.isConnected {
                vpn.refreshHotspotStatus()
            }
        }
        .onChange(of: vpn.isConnected) { connected in
            if connected {
                vpn.refreshHotspotStatus()
            }
        }
        .sheet(isPresented: $showDnsSheet) {
            VPNDNSSettingsSheet(vpn: vpn)
        }
        .fullScreenCover(isPresented: $showHotspotSheet) {
            HotspotView(vpn: vpn)
        }
    }

    private func hotspotButton(width: CGFloat) -> some View {
        Button {
            showHotspotSheet = true
        } label: {
            HStack(spacing: 10) {
                MarkIconView(kind: "signal", color: LanunColors.cyanText, size: 20)
                Text("VPN Hotspot")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(LanunColors.textPrimary)
                if vpn.hotspotActive {
                    Text("· Active")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(LanunColors.okGreen)
                }
            }
            .frame(width: width, height: 48)
            .lanunGlass(highlighted: vpn.hotspotActive, radius: 14)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("VPN Hotspot")
    }

    @ViewBuilder
    private func connectButton(fontSize: CGFloat) -> some View {
        let isDisconnecting = vpn.vpnStatus == .disconnecting
        let isConnecting = vpn.vpnStatus == .connecting || vpn.vpnStatus == .reasserting
        let isIdle = !vpn.isConnected && !isConnecting && !isDisconnecting
        let isDisabled = isDisconnecting || (vpn.selectedProfile == nil && isIdle)

        Button {
            vpn.toggleConnection()
        } label: {
            ZStack {
                if vpn.isConnected && !isDisconnecting {
                    // ConsoleStop already has "Stop VPN" painted in the artwork.
                    Image("ConsoleStop")
                        .resizable()
                } else if isConnecting || isDisconnecting {
                    Image("StopGlass")
                        .resizable()
                    Text(isDisconnecting ? "Disconnecting\u{2026}" : "Cancel")
                        .font(.system(size: fontSize, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                } else {
                    Image("StartGlass")
                        .resizable()
                    Text("\u{25B6}   Start VPN")
                        .font(.system(size: fontSize, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .opacity(isDisabled ? 0.56 : 1.0)
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .accessibilityLabel(connectAccessibilityLabel)
    }

    private var connectAccessibilityLabel: String {
        switch vpn.vpnStatus {
        case .connected: return "Stop VPN"
        case .connecting, .reasserting: return "Cancel"
        case .disconnecting: return "Disconnecting"
        default: return "Start VPN"
        }
    }

    private var activeTitleText: String {
        vpn.selectedProfile?.name ?? "No profile selected"
    }

    private var activeFlagText: String {
        if vpn.isConnected && vpn.exitCountry.count == 2 {
            return Profile.flagFromISO(vpn.exitCountry)
        }
        return vpn.selectedProfile?.flagEmoji ?? ""
    }

    private var statusBadgeColor: Color {
        switch vpn.vpnStatus {
        case .connected:
            return LanunColors.okGreen
        case .connecting, .reasserting:
            return LanunColors.accent(for: vpn.selectedProfile)
        case .disconnecting:
            return LanunColors.warnAmber
        default:
            return LanunColors.textSecondary
        }
    }

    private var detailBarText: String? {
        if !vpn.statusDetail.isEmpty {
            return vpn.statusDetail
        }
        if vpn.selectedProfile?.isUnencryptedVless == true {
            return "Unencrypted connection to server"
        }
        return nil
    }

    private var detailBarColor: Color {
        if vpn.selectedProfile?.isUnencryptedVless == true && vpn.statusDetail.isEmpty {
            return LanunColors.warnAmber
        }
        return LanunColors.textSecondary
    }

    private var pingDisplay: String {
        guard let id = vpn.selectedProfile?.id else { return "\u{2014}" }
        if vpn.testingProfileIds.contains(id) {
            return "\u{2026}"
        }
        guard let ms = vpn.activeLatencyMs ?? vpn.latencies[id] else {
            return "\u{2014}"
        }
        return ms == Latency.unavailable ? "Timeout" : "\(ms) ms"
    }

    private var pingColor: Color {
        guard let id = vpn.selectedProfile?.id else { return LanunColors.textSecondary }
        if vpn.testingProfileIds.contains(id) {
            return LanunColors.cyanText
        }
        guard let ms = vpn.activeLatencyMs ?? vpn.latencies[id] else {
            return LanunColors.textPrimary
        }
        return ms > 0 ? LanunColors.okGreen : LanunColors.warnAmber
    }
}

struct VPNDNSSettingsSheet: View {
    @ObservedObject var vpn: VPNManager
    @Environment(\.dismiss) private var dismiss
    @State private var dnsDraft: String = ""

    var body: some View {
        NavigationView {
            ZStack {
                LanunColors.bg.ignoresSafeArea()
                VStack(alignment: .leading, spacing: 14) {
                    Text("VPN DNS Server")
                        .font(.subheadline.bold())
                        .foregroundColor(LanunColors.cyanText)
                    TextField("1.1.1.1", text: $dnsDraft)
                        .keyboardType(.numbersAndPunctuation)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .foregroundColor(LanunColors.textPrimary)
                        .padding(12)
                        .background(Color.black.opacity(0.35))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    Text("Used for Xray tunnel profiles (SSH profiles use built-in mapdns 198.18.0.2).")
                        .font(.caption)
                        .foregroundColor(LanunColors.textSecondary)
                    Button("Save DNS") {
                        vpn.updateDns(dnsDraft)
                        dismiss()
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .lanunGlass(highlighted: true, radius: 12)
                    .foregroundColor(LanunColors.cyanText)
                    Spacer()
                }
                .padding()
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                        .foregroundColor(LanunColors.cyanText)
                }
            }
        }
        .navigationViewStyle(.stack)
        .onAppear {
            dnsDraft = vpn.vpnDns
        }
    }
}
