import SwiftUI

@main
struct LanunVPNApp: App {
    @StateObject private var vpn = VPNManager()
    @State private var selectedTab = 0
    @State private var sshPassword = ""

    var body: some Scene {
        WindowGroup {
            ZStack(alignment: .top) {
                TabView(selection: $selectedTab) {
                    DashboardView(vpn: vpn, selectedTab: $selectedTab)
                        .tabItem {
                            Label("Dashboard", systemImage: "house.fill")
                        }
                        .tag(0)

                    NodesView(vpn: vpn, selectedTab: $selectedTab)
                        .tabItem {
                            Label("Nodes", systemImage: "list.bullet.rectangle")
                        }
                        .tag(1)
                }
                .accentColor(LanunColors.accent)
                .preferredColorScheme(.dark)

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
