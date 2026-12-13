import SwiftUI

@main
struct LanunVPNApp: App {
    @StateObject private var vpn = VPNManager()
    @State private var selectedTab = 0
    @State private var sshPassword = ""

    var body: some Scene {
        WindowGroup {
            ZStack(alignment: .top) {
                LanunColors.bg.ignoresSafeArea()

                Image("DirectoryWall")
                    .resizable(resizingMode: .tile)
                    .opacity(0.85)
                    .ignoresSafeArea()

                GeometryReader { geo in
                    VStack(spacing: 0) {
                        Group {
                            if selectedTab == 0 {
                                DashboardView(vpn: vpn, selectedTab: $selectedTab)
                            } else if selectedTab == 1 {
                                NodesView(vpn: vpn, selectedTab: $selectedTab)
                            } else {
                                FallbackView(vpn: vpn)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                        OriginalBottomNavBar(
                            containerWidth: min(geo.size.width, 520),
                            selectedTab: $selectedTab
                        )
                    }
                }

                if let msg = vpn.bannerMessage {
                    HStack {
                        Text(msg)
                            .font(.caption.bold())
                            .foregroundColor(vpn.bannerIsError ? LanunColors.dangerRed : LanunColors.cyanText)
                        Spacer()
                        Button {
                            vpn.clearBanner()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption)
                                .foregroundColor(LanunColors.textSecondary)
                        }
                    }
                    .padding(12)
                    .lanunGlass(highlighted: !vpn.bannerIsError, radius: 12)
                    .padding(.horizontal)
                    .padding(.top, 8)
                }
            }
            .preferredColorScheme(.dark)
            .onOpenURL { url in
                vpn.importLink(url.absoluteString)
            }
            .alert("Enter the SSH password.", isPresented: Binding(
                get: { vpn.pendingSshProfile != nil },
                set: { if !$0 { vpn.pendingSshProfile = nil; sshPassword = "" } }
            )) {
                SecureField("SSH password", text: $sshPassword)
                Button("Connect") {
                    let pass = sshPassword
                    sshPassword = ""
                    vpn.connectWithSshPassword(pass)
                }
                Button("Cancel", role: .cancel) {
                    sshPassword = ""
                    vpn.pendingSshProfile = nil
                }
            } message: {
                if let p = vpn.pendingSshProfile {
                    Text("\(p.sshUsername)@\(p.host):\(p.port)")
                }
            }
        }
    }
}

private struct OriginalBottomNavBar: View {
    let containerWidth: CGFloat
    @Binding var selectedTab: Int

    private let barTopColor = Color(red: 0x09 / 255, green: 0x1D / 255, blue: 0x2E / 255)
    private let barBottomColor = Color(red: 0x04 / 255, green: 0x11 / 255, blue: 0x1E / 255)
    private let barBorderColor = Color(red: 0x12 / 255, green: 0x30 / 255, blue: 0x44 / 255)
    private let activeColor = Color(red: 0x5A / 255, green: 0xF5 / 255, blue: 0xFF / 255)
    private let mutedColor = Color(red: 0xB4 / 255, green: 0xCA / 255, blue: 0xDB / 255)

    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                tabButton(index: 0, icon: "dashboard", title: "Dashboard")
                tabButton(index: 1, icon: "nodes", title: "Nodes")
                tabButton(index: 2, icon: "route", title: "Auto Switch")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(width: containerWidth, height: 64)
            .background(
                LinearGradient(
                    colors: [barTopColor, barBottomColor],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(barBorderColor)
                    .frame(height: 1)
            }
            Spacer(minLength: 0)
        }
        .background(barBottomColor.ignoresSafeArea(edges: .bottom))
    }

    private func tabButton(index: Int, icon: String, title: String) -> some View {
        let isSelected = selectedTab == index
        let tint = isSelected ? activeColor : mutedColor

        return Button {
            selectedTab = index
        } label: {
            VStack(spacing: 3) {
                MarkIconView(kind: icon, color: tint, size: 22)
                Text(title)
                    .font(.system(size: 11, weight: isSelected ? .bold : .medium))
                    .foregroundColor(tint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isSelected ? Color(red: 0x41 / 255, green: 0xF6 / 255, blue: 0xFF / 255).opacity(0.11) : .clear)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(isSelected ? activeColor.opacity(0.35) : .clear, lineWidth: 1)
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
