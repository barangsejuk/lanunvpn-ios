import SwiftUI
import Combine
import CoreImage.CIFilterBuiltins
import UIKit

struct HotspotView: View {
    @ObservedObject var vpn: VPNManager
    @Environment(\.dismiss) private var dismiss

    @State private var selectedClientIndex: Int?
    @State private var showClientsList = false
    @State private var showManualIPSheet = false
    @State private var manualIPInput = ""
    @State private var manualIPError: String?

    @State private var wifiProfiles: [WifiHotspotProfile] = []
    @State private var wifiLocked = false
    @State private var showWifiPassword = false
    @State private var editingWifiProfile: WifiHotspotProfile?
    @State private var showWifiEditor = false
    @State private var showWifiProfilesPicker = false
    @State private var deleteWifiCandidate: WifiHotspotProfile?

    private let statusPollTimer = Timer.publish(every: 2.0, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0x07 / 255, green: 0x1B / 255, blue: 0x2E / 255),
                    Color(red: 0x01 / 255, green: 0x09 / 255, blue: 0x16 / 255),
                    Color(red: 0x05 / 255, green: 0x1A / 255, blue: 0x2C / 255)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    headerView

                    if vpn.hotspotActive && !vpn.hotspotBindIP.isEmpty {
                        activeSharingContent
                    } else {
                        setupContent
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 24)
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            HotspotAppRelay.triggerLocalNetworkAccess()
            loadWifiProfiles()
            vpn.refreshHotspotStatus()
            if !vpn.hotspotActive {
                vpn.discoverHotspotInterfaces()
            }
        }
        .onReceive(statusPollTimer) { _ in
            if vpn.hotspotActive {
                vpn.refreshHotspotStatus()
            } else if vpn.isConnected && !vpn.hotspotPending {
                vpn.discoverHotspotInterfaces(silent: true)
            }
        }
        .alert("Hotspot gateway IP", isPresented: $showManualIPSheet) {
            TextField("Example: 172.20.10.1", text: $manualIPInput)
                .keyboardType(.decimalPad)
                .autocorrectionDisabled()
            Button("Connect") {
                let trimmed = manualIPInput.trimmingCharacters(in: .whitespacesAndNewlines)
                if VPNManager.isPrivateIPv4(trimmed) {
                    manualIPError = nil
                    vpn.startHotspotSharing(device: "manual", ip: trimmed)
                } else {
                    manualIPError = "Enter a valid IPv4 gateway address."
                    showManualIPSheet = true
                }
            }
            Button("Cancel", role: .cancel) {
                manualIPError = nil
            }
        } message: {
            Text(manualIPError ?? "Connect the second phone to the hotspot. Enter the gateway IP shown in its Wi-Fi details.")
        }
        .sheet(isPresented: $showWifiEditor) {
            WifiProfileEditorSheet(
                existing: wifiProfiles,
                editingProfile: editingWifiProfile
            ) { saved in
                saveWifiProfileToTop(saved)
            }
        }
        .confirmationDialog(
            "Saved Wi-Fi hotspots",
            isPresented: $showWifiProfilesPicker,
            titleVisibility: .visible
        ) {
            ForEach(wifiProfiles) { item in
                Button(item.ssid) {
                    saveWifiProfileToTop(item)
                }
            }
            Button("Add profile") {
                editingWifiProfile = nil
                showWifiEditor = true
            }
            if let first = wifiProfiles.first {
                Button("Edit \(first.ssid)") {
                    editingWifiProfile = first
                    showWifiEditor = true
                }
                Button("Delete \(first.ssid)", role: .destructive) {
                    deleteWifiCandidate = first
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert(
            "Delete profile \(deleteWifiCandidate?.ssid ?? "")?",
            isPresented: Binding(
                get: { deleteWifiCandidate != nil },
                set: { if !$0 { deleteWifiCandidate = nil } }
            )
        ) {
            Button("Delete", role: .destructive) {
                if let candidate = deleteWifiCandidate {
                    deleteWifiProfile(candidate)
                }
                deleteWifiCandidate = nil
            }
            Button("Cancel", role: .cancel) {
                deleteWifiCandidate = nil
            }
        } message: {
            Text("This will remove the Wi-Fi details from LanunVPN.")
        }
    }

    private var headerView: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button {
                    if selectedClientIndex != nil {
                        selectedClientIndex = nil
                    } else {
                        dismiss()
                    }
                } label: {
                    MarkIconView(kind: "back", color: Color(red: 0xF6 / 255, green: 0xFB / 255, blue: 0xFF / 255), size: 24)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Back")

                MarkIconView(kind: "pirate", color: Color(red: 0x41 / 255, green: 0xF6 / 255, blue: 0xFF / 255), size: 34)
                HStack(spacing: 0) {
                    Text("Lanun")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundColor(Color(red: 0xF6 / 255, green: 0xFB / 255, blue: 0xFF / 255))
                    Text("VPN")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundColor(Color(red: 0x41 / 255, green: 0xF6 / 255, blue: 0xFF / 255))
                }
            }

            Text(selectedClientTitle ?? "VPN Hotspot")
                .font(.system(size: 28, weight: .bold))
                .foregroundColor(Color(red: 0xF6 / 255, green: 0xFB / 255, blue: 0xFF / 255))
        }
    }

    private var selectedClientTitle: String? {
        switch selectedClientIndex {
        case 0: return "Android phone"
        case 1: return "iPhone"
        case 2: return "Wi-Fi hotspot"
        default: return nil
        }
    }

    @ViewBuilder
    private var setupContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(vpn.hotspotStatusText)
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(Color(red: 0xD1 / 255, green: 0xE4 / 255, blue: 0xEF / 255))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(cardBackground(highlighted: false, radius: 14))

            if vpn.hotspotDetecting || vpn.hotspotPending {
                HStack(spacing: 10) {
                    ProgressView()
                        .tint(LanunColors.cyanText)
                    Text(vpn.hotspotPending ? "Starting local proxy servers..." : "Scanning network interfaces...")
                        .font(.system(size: 13))
                        .foregroundColor(LanunColors.textSecondary)
                }
                .padding(.vertical, 4)
            }

            ForEach(vpn.hotspotOptions) { option in
                VStack(alignment: .leading, spacing: 10) {
                    Text(option.displayLabel)
                        .font(.system(size: 17, weight: .semibold, design: .monospaced))
                        .foregroundColor(Color(red: 0x73 / 255, green: 0xEC / 255, blue: 0xFF / 255))
                    actionButton("Enable proxy") {
                        vpn.startHotspotSharing(device: option.device, ip: option.ip)
                    }
                }
                .padding(14)
                .background(cardBackground(highlighted: option.isLikelyAp, radius: 16))
            }

            if vpn.isConnected {
                if !vpn.hotspotOptions.contains(where: { $0.ip == "172.20.10.1" }) {
                    actionButton("Start Personal Hotspot (172.20.10.1)") {
                        AppGroup.hotspotStoppedHere = false
                        vpn.startHotspotSharing(device: "bridge100", ip: "172.20.10.1")
                    }
                }
                actionButton("Enter gateway IP") {
                    manualIPError = nil
                    manualIPInput = AppGroup.hotspotBindIP
                    showManualIPSheet = true
                }
                actionButton("Scan again") {
                    AppGroup.hotspotStoppedHere = false
                    vpn.discoverHotspotInterfaces()
                }
            }
        }
    }

    @ViewBuilder
    private var activeSharingContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Active status summary card matching Android Hotspot.overview()
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    MarkIconView(kind: "dot", color: LanunColors.okGreen, size: 14)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Sharing via Proxy")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundColor(Color(red: 0xF6 / 255, green: 0xFB / 255, blue: 0xFF / 255))
                        Text("\(vpn.hotspotBindIP) · \(vpn.downRateText) ↓ · \(vpn.upRateText) ↑")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundColor(LanunColors.cyanText)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    Button {
                        showClientsList.toggle()
                    } label: {
                        Text("Clients · \(vpn.hotspotClients.count)")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(LanunColors.cyanText)
                            .padding(.horizontal, 10)
                            .frame(minHeight: 36)
                            .background(Color.black.opacity(0.28))
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                if vpn.hotspotMode == "app_relay" {
                    Text("Foreground relay active. Keep LanunVPN open while sharing.")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(Color(red: 0xFF / 255, green: 0xD1 / 255, blue: 0x66 / 255))
                }

                if showClientsList {
                    if vpn.hotspotClients.isEmpty {
                        Text("No devices connected yet.")
                            .font(.system(size: 12))
                            .foregroundColor(LanunColors.textSecondary)
                    } else {
                        Text(vpn.hotspotClients.joined(separator: "\n"))
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundColor(LanunColors.textPrimary)
                    }
                }
            }
            .padding(14)
            .background(cardBackground(highlighted: true, radius: 18))

            if let idx = selectedClientIndex {
                clientDetailView(index: idx)
            } else {
                clientSelectionRows
            }

            Spacer(minLength: 10)

            Button {
                vpn.stopHotspotSharing()
            } label: {
                HStack(spacing: 10) {
                    MarkIconView(kind: "power", color: Color(red: 1.0, green: 0x62 / 255, blue: 0x6C / 255), size: 22)
                    Text("Stop sharing")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundColor(Color(red: 1.0, green: 0x62 / 255, blue: 0x6C / 255))
                }
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color(red: 0x0F / 255, green: 0x1D / 255, blue: 0x30 / 255).opacity(0.25))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(Color(red: 1.0, green: 0x62 / 255, blue: 0x6C / 255), lineWidth: 1)
                        )
                )
            }
            .buttonStyle(.plain)
        }
    }

    private var clientSelectionRows: some View {
        VStack(alignment: .leading, spacing: 10) {
            clientRow(
                index: 0,
                icon: "android",
                title: "Android phone",
                subtitle: "Scan LanunVPN QR on the other phone",
                accent: LanunColors.okGreen
            )
            clientRow(
                index: 1,
                icon: "apple",
                title: "iPhone",
                subtitle: "Proxya, Shadowrocket, or manual HTTP proxy",
                accent: Color(red: 0xF6 / 255, green: 0xFB / 255, blue: 0xFF / 255)
            )
            clientRow(
                index: 2,
                icon: "wifi",
                title: "Wi-Fi hotspot",
                subtitle: wifiProfiles.first.map { "Saved: \($0.ssid)" } ?? "Share Wi-Fi details via QR",
                accent: Color(red: 0x41 / 255, green: 0xF6 / 255, blue: 0xFF / 255)
            )
        }
    }

    private func clientRow(index: Int, icon: String, title: String, subtitle: String, accent: Color) -> some View {
        Button {
            selectedClientIndex = index
        } label: {
            HStack(spacing: 12) {
                MarkIconView(kind: icon, color: accent, size: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(Color(red: 0xF6 / 255, green: 0xFB / 255, blue: 0xFF / 255))
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundColor(Color(red: 0xD1 / 255, green: 0xE4 / 255, blue: 0xEF / 255))
                }
                Spacer(minLength: 6)
                MarkIconView(kind: "next", color: LanunColors.cyanText, size: 20)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(minHeight: 54)
            .background(cardBackground(highlighted: false, radius: 14))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func clientDetailView(index: Int) -> some View {
        switch index {
        case 0:
            let ssLink = androidShadowsocksURI()
            VStack(alignment: .leading, spacing: 12) {
                Text("Scan in LanunVPN on Android (Import -> Scan LanunVPN QR) or any Shadowsocks client.")
                    .font(.system(size: 13))
                    .foregroundColor(Color(red: 0xD1 / 255, green: 0xE4 / 255, blue: 0xEF / 255))

                if let qr = HotspotQRRenderer.makeImage(from: ssLink) {
                    HStack {
                        Spacer(minLength: 0)
                        Image(uiImage: qr)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 220, height: 220)
                            .padding(10)
                            .background(Color.white)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        Spacer(minLength: 0)
                    }
                }

                dataRow(label: "Shadowsocks", value: ssLink, copyable: true)
            }
            .padding(14)
            .background(cardBackground(highlighted: false, radius: 16))

        case 1:
            let ssLink = androidShadowsocksURI()
            let pacURL = "http://\(vpn.hotspotBindIP):18080/proxy.pac"
            VStack(alignment: .leading, spacing: 12) {
                Text("Scan in LanunVPN on a second iPhone (Nodes -> Scan QR) or copy the Wi-Fi proxy details into iOS Settings -> Wi-Fi -> Configure Proxy.")
                    .font(.system(size: 13))
                    .foregroundColor(Color(red: 0xD1 / 255, green: 0xE4 / 255, blue: 0xEF / 255))

                if let qr = HotspotQRRenderer.makeImage(from: ssLink) {
                    HStack {
                        Spacer(minLength: 0)
                        Image(uiImage: qr)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 200, height: 200)
                            .padding(10)
                            .background(Color.white)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        Spacer(minLength: 0)
                    }
                }

                dataRow(label: "LanunVPN / Shadowsocks", value: ssLink, copyable: true)
                dataRow(label: "Auto proxy URL (PAC)", value: pacURL, copyable: true)
                dataRow(label: "HTTP proxy", value: "\(vpn.hotspotBindIP):10809", copyable: true)
                dataRow(label: "SOCKS5", value: "\(vpn.hotspotBindIP):10808", copyable: true)
            }
            .padding(14)
            .background(cardBackground(highlighted: false, radius: 16))

        default:
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    MarkIconView(kind: "wifi", color: Color(red: 0x41 / 255, green: 0xF6 / 255, blue: 0xFF / 255), size: 24)
                    Text(wifiLocked ? "Keychain locked" : (wifiProfiles.first?.ssid ?? "No Wi-Fi profile saved"))
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(Color(red: 0xF6 / 255, green: 0xFB / 255, blue: 0xFF / 255))
                    Spacer(minLength: 6)
                    Button {
                        if wifiLocked {
                            loadWifiProfiles()
                        } else if wifiProfiles.isEmpty {
                            editingWifiProfile = nil
                            showWifiEditor = true
                        } else {
                            showWifiProfilesPicker = true
                        }
                    } label: {
                        Text(wifiLocked ? "Try again" : (wifiProfiles.isEmpty ? "Add profile" : "Manage"))
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(LanunColors.cyanText)
                            .padding(.horizontal, 12)
                            .frame(minHeight: 36)
                            .background(Color.black.opacity(0.25))
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                if let activeWifi = wifiProfiles.first, !wifiLocked {
                    if let qr = HotspotQRRenderer.makeImage(from: activeWifi.wifiQRPayload) {
                        HStack {
                            Spacer(minLength: 0)
                            Image(uiImage: qr)
                                .interpolation(.none)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 200, height: 200)
                                .padding(10)
                                .background(Color.white)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            Spacer(minLength: 0)
                        }
                    }

                    dataRow(label: "SSID", value: activeWifi.ssid, copyable: true)
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Password")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(LanunColors.textSecondary)
                            Text(showWifiPassword ? activeWifi.password : "••••••••")
                                .font(.system(size: 14, design: .monospaced))
                                .foregroundColor(LanunColors.textPrimary)
                        }
                        Spacer(minLength: 8)
                        Button {
                            showWifiPassword.toggle()
                        } label: {
                            MarkIconView(kind: showWifiPassword ? "hide" : "eye", color: Color(red: 0xF6 / 255, green: 0xFB / 255, blue: 0xFF / 255), size: 22)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(showWifiPassword ? "Hide password" : "Show password")
                    }
                    .padding(10)
                    .background(Color.black.opacity(0.22))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
            .padding(14)
            .background(cardBackground(highlighted: false, radius: 16))
        }
    }

    private func dataRow(label: String, value: String, copyable: Bool) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(LanunColors.textSecondary)
                Text(value)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundColor(LanunColors.textPrimary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            if copyable {
                Button {
                    UIPasteboard.general.string = value
                    vpn.showBanner("\(label) copied.")
                } label: {
                    Text("Copy")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(LanunColors.cyanText)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 36)
                        .background(Color.black.opacity(0.28))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(10)
        .background(Color.black.opacity(0.22))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func actionButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 15, weight: .bold))
                .foregroundColor(Color(red: 0xF6 / 255, green: 0xFB / 255, blue: 0xFF / 255))
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(cardBackground(highlighted: true, radius: 12))
        }
        .buttonStyle(.plain)
    }

    private func cardBackground(highlighted: Bool, radius: CGFloat) -> some View {
        let colors: [Color] = highlighted
            ? [
                Color(red: 0x09 / 255, green: 0x45 / 255, blue: 0x52 / 255),
                Color(red: 0x03 / 255, green: 0x24 / 255, blue: 0x35 / 255),
                Color(red: 0x04 / 255, green: 0x36 / 255, blue: 0x44 / 255)
            ]
            : [
                Color(red: 0x07 / 255, green: 0x32 / 255, blue: 0x3F / 255),
                Color(red: 0x03 / 255, green: 0x16 / 255, blue: 0x24 / 255),
                Color(red: 0x06 / 255, green: 0x27 / 255, blue: 0x34 / 255)
            ]
        let stroke = highlighted
            ? Color(red: 0x23 / 255, green: 0xDB / 255, blue: 0xE4 / 255)
            : Color(red: 0x23 / 255, green: 0x69 / 255, blue: 0x78 / 255)

        return RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(stroke, lineWidth: 1)
            )
    }

    private func androidShadowsocksURI() -> String {
        let b64 = Profile.encodeBase64URL("aes-128-gcm:\(vpn.hotspotPassword)")
        return "ss://\(b64)@\(vpn.hotspotBindIP):10810#LanunVPN-Hotspot"
    }

    private func loadWifiProfiles() {
        let result = WifiHotspotStore.load()
        wifiProfiles = result.profiles
        wifiLocked = result.locked
    }

    private func saveWifiProfileToTop(_ profile: WifiHotspotProfile) {
        var next = wifiProfiles.filter { $0.id != profile.id }
        next.insert(profile, at: 0)
        if WifiHotspotStore.save(next) {
            wifiProfiles = next
            wifiLocked = false
        } else {
            vpn.showBanner("Could not save profile. Try again.", isError: true)
        }
    }

    private func deleteWifiProfile(_ profile: WifiHotspotProfile) {
        let next = wifiProfiles.filter { $0.id != profile.id }
        if WifiHotspotStore.save(next) {
            wifiProfiles = next
        } else {
            vpn.showBanner("Could not save profile. Try again.", isError: true)
        }
    }
}

private struct WifiProfileEditorSheet: View {
    let existing: [WifiHotspotProfile]
    let editingProfile: WifiHotspotProfile?
    let onSave: (WifiHotspotProfile) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var ssid: String
    @State private var password: String
    @State private var isHidden: Bool
    @State private var errorText: String?

    init(
        existing: [WifiHotspotProfile],
        editingProfile: WifiHotspotProfile?,
        onSave: @escaping (WifiHotspotProfile) -> Void
    ) {
        self.existing = existing
        self.editingProfile = editingProfile
        self.onSave = onSave
        _ssid = State(initialValue: editingProfile?.ssid ?? "")
        _password = State(initialValue: editingProfile?.password ?? "")
        _isHidden = State(initialValue: editingProfile?.isHidden ?? false)
    }

    var body: some View {
        NavigationView {
            ZStack {
                LanunColors.bg.ignoresSafeArea()
                VStack(alignment: .leading, spacing: 14) {
                    Text("Enter the details of your iPhone Personal Hotspot.")
                        .font(.subheadline)
                        .foregroundColor(LanunColors.textSecondary)

                    TextField("Hotspot name (SSID)", text: $ssid)
                        .padding(12)
                        .background(Color.black.opacity(0.32))
                        .cornerRadius(10)
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(LanunColors.border, lineWidth: 1))
                        .foregroundColor(LanunColors.textPrimary)

                    SecureField("Wi-Fi password", text: $password)
                        .padding(12)
                        .background(Color.black.opacity(0.32))
                        .cornerRadius(10)
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(LanunColors.border, lineWidth: 1))
                        .foregroundColor(LanunColors.textPrimary)

                    Toggle("Hidden SSID", isOn: $isHidden)
                        .tint(LanunColors.cyan)
                        .foregroundColor(LanunColors.textPrimary)

                    if let errorText {
                        Text(errorText)
                            .font(.footnote.bold())
                            .foregroundColor(LanunColors.dangerRed)
                    }

                    Spacer()
                }
                .padding(18)
            }
            .navigationTitle(editingProfile == nil ? "Add profile • WPA/WPA2" : "Edit profile • WPA/WPA2")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save and select") {
                        if let err = WifiHotspotProfile.validate(
                            ssid: ssid,
                            password: password,
                            existing: existing,
                            editingId: editingProfile?.id
                        ) {
                            errorText = err
                            return
                        }
                        let profile = WifiHotspotProfile(
                            id: editingProfile?.id ?? UUID(),
                            ssid: ssid,
                            password: password,
                            isHidden: isHidden
                        )
                        onSave(profile)
                        dismiss()
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
        .preferredColorScheme(.dark)
    }
}

private enum HotspotQRRenderer {
    private static let context = CIContext()

    static func makeImage(from text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scale = 600.0 / max(1.0, output.extent.width)
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
