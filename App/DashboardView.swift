import SwiftUI

struct DashboardView: View {
    @ObservedObject var vpn: VPNManager
    @Binding var selectedTab: Int
    @State private var showDnsSheet = false
    @State private var dnsDraft = ""

    var body: some View {
        ZStack {
            LanunColors.bg.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 16) {
                    // Header
                    HStack {
                        Image("LanunWordmark")
                            .resizable()
                            .scaledToFit()
                            .frame(height: 28)
                        Spacer()
                        Button {
                            dnsDraft = vpn.vpnDns
                            showDnsSheet = true
                        } label: {
                            Image(systemName: "gearshape.fill")
                                .font(.title3)
                                .foregroundColor(LanunColors.cyanText)
                                .padding(8)
                                .lanunGlass(radius: 10)
                        }
                    }

                    // Console Hub
                    VStack(spacing: 10) {
                        LanunConsoleHubView(isOnline: vpn.isConnected, isTransitioning: vpn.isBusy)

                        HStack(spacing: 8) {
                            Circle()
                                .fill(statusColor)
                                .frame(width: 8, height: 8)
                            Text(vpn.statusBadgeText)
                                .font(.caption.bold())
                                .tracking(1.1)
                                .foregroundColor(statusColor)
                            if !vpn.exitCountry.isEmpty {
                                Text("\u{00B7} \(Profile.flagFromISO(vpn.exitCountry)) \(vpn.exitCountry)")
                                    .font(.caption.bold())
                                    .foregroundColor(LanunColors.cyanText)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.black.opacity(0.32))
                        .clipShape(Capsule())

                        if !vpn.statusDetail.isEmpty {
                            Text(vpn.statusDetail)
                                .font(.caption)
                                .foregroundColor(LanunColors.textSecondary)
                        }

                        if let active = vpn.selectedProfile, active.isUnencryptedVless {
                            Text("Unencrypted connection to server")
                                .font(.caption2.bold())
                                .foregroundColor(LanunColors.warnAmber)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .lanunGlass(highlighted: vpn.isConnected, radius: 20)

                    // Metrics Strip
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        metricCard(title: "DURATION", value: vpn.durationText, sub: vpn.isConnected ? "Active" : "Standby")
                        Button {
                            if let p = vpn.selectedProfile {
                                Task { await vpn.pingProfile(p) }
                            }
                        } label: {
                            metricCard(
                                title: "TCP PING",
                                value: pingDisplay,
                                sub: "Tap to test"
                            )
                        }
                        .buttonStyle(.plain)
                        metricCard(title: "\u{2193} DOWNLOAD", value: vpn.downRateText, sub: "Total \(vpn.downTotalText)")
                        metricCard(title: "\u{2191} UPLOAD", value: vpn.upRateText, sub: "Total \(vpn.upTotalText)")
                    }

                    // Connect / Disconnect button
                    Button {
                        vpn.toggleConnection()
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: vpn.isConnected || vpn.isBusy ? "stop.fill" : "play.fill")
                            Text(vpn.isConnected || vpn.isBusy ? "Stop VPN" : "Start VPN")
                                .font(.headline)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .foregroundColor(vpn.isConnected ? LanunColors.dangerRed : LanunColors.cyanText)
                    }
                    .lanunGlass(highlighted: !vpn.isConnected, radius: 16)

                    // Active Node Card
                    Button {
                        selectedTab = 1
                    } label: {
                        HStack(spacing: 12) {
                            if let node = vpn.selectedProfile {
                                Text(node.flagEmoji.isEmpty ? "\u{1F310}" : node.flagEmoji)
                                    .font(.title2)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(node.name)
                                        .font(.subheadline.bold())
                                        .foregroundColor(LanunColors.textPrimary)
                                        .lineLimit(1)
                                    Text(node.typeLabel)
                                        .font(.caption)
                                        .foregroundColor(LanunColors.textSecondary)
                                }
                            } else {
                                Image(systemName: "plus.circle")
                                    .font(.title2)
                                    .foregroundColor(LanunColors.cyanText)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("No profile selected")
                                        .font(.subheadline.bold())
                                        .foregroundColor(LanunColors.textPrimary)
                                    Text("Add or import a node to connect.")
                                        .font(.caption)
                                        .foregroundColor(LanunColors.textSecondary)
                                }
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .foregroundColor(LanunColors.textSecondary)
                        }
                        .padding(14)
                        .lanunGlass()
                    }
                    .buttonStyle(.plain)

                    // Recent Nodes
                    if !vpn.recentProfiles.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Recent Nodes")
                                .font(.caption.bold())
                                .foregroundColor(LanunColors.cyanText)
                                .padding(.horizontal, 4)

                            ForEach(vpn.recentProfiles) { node in
                                Button {
                                    vpn.selectProfile(node)
                                } label: {
                                    HStack {
                                        Text(node.flagEmoji.isEmpty ? "\u{25C7}" : node.flagEmoji)
                                        Text(node.name)
                                            .font(.subheadline)
                                            .foregroundColor(LanunColors.textPrimary)
                                            .lineLimit(1)
                                        Spacer()
                                        if vpn.selectedProfile?.id == node.id {
                                            Image(systemName: "checkmark.circle.fill")
                                                .foregroundColor(LanunColors.accent)
                                        }
                                    }
                                    .padding(12)
                                    .lanunGlass(highlighted: vpn.selectedProfile?.id == node.id, radius: 12)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding()
            }
        }
        .sheet(isPresented: $showDnsSheet) {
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
                            .background(Color.black.opacity(0.3))
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        Text("Used for Xray tunnel profiles (SSH profiles use built-in mapdns 198.18.0.2).")
                            .font(.caption)
                            .foregroundColor(LanunColors.textSecondary)
                        Button("Save DNS") {
                            vpn.updateDns(dnsDraft)
                            showDnsSheet = false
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
                        Button("Close") { showDnsSheet = false }
                            .foregroundColor(LanunColors.cyanText)
                    }
                }
            }
            .navigationViewStyle(.stack)
        }
    }

    private var statusColor: Color {
        switch vpn.vpnStatus {
        case .connected: return LanunColors.okGreen
        case .connecting, .reasserting, .disconnecting: return LanunColors.warnAmber
        default: return LanunColors.textSecondary
        }
    }

    private var pingDisplay: String {
        guard let ms = vpn.activeLatencyMs else { return "\u{2014}" }
        return ms == Latency.unavailable ? "Unavailable" : "\(ms) ms"
    }

    private func metricCard(title: String, value: String, sub: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption2.bold())
                .foregroundColor(LanunColors.cyanText)
            Text(value)
                .font(.subheadline.bold().monospacedDigit())
                .foregroundColor(LanunColors.textPrimary)
                .lineLimit(1)
            Text(sub)
                .font(.caption2)
                .foregroundColor(LanunColors.textSecondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .lanunGlass(radius: 14)
    }
}
