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
                            } else {
                                NodesView(vpn: vpn, selectedTab: $selectedTab)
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

    var body: some View {
        let navWidth = containerWidth
        let navHeight = max(48, (navWidth * 120.0 / 653.0).rounded())

        HStack(spacing: 0) {
            Spacer(minLength: 0)
            ZStack {
                // ConsoleNav & ConsoleNavNodes already contain the icons and tab titles in the bitmap.
                Image(selectedTab == 0 ? "ConsoleNav" : "ConsoleNavNodes")
                    .resizable()
                    .frame(width: navWidth, height: navHeight)

                HStack(spacing: 0) {
                    Button {
                        selectedTab = 0
                    } label: {
                        Color.clear
                            .contentShape(Rectangle())
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dashboard")

                    Button {
                        selectedTab = 1
                    } label: {
                        Color.clear
                            .contentShape(Rectangle())
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Nodes")
                }
            }
            .frame(width: navWidth, height: navHeight)
            Spacer(minLength: 0)
        }
        .background(Color(red: 5 / 255, green: 11 / 255, blue: 24 / 255).ignoresSafeArea(edges: .bottom))
    }
}
