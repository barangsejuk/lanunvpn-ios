import SwiftUI

struct NodesView: View {
    @ObservedObject var vpn: VPNManager
    @Binding var selectedTab: Int

    @State private var searchText = ""
    @State private var showNewEditor = false
    @State private var editingProfile: Profile?
    @State private var qrProfile: Profile?
    @State private var showScanner = false
    @State private var showSubscriptionPrompt = false
    @State private var subscriptionURL = ""
    @State private var showCustomJSON = false
    @State private var customName = ""
    @State private var customJSONText = ""
    @State private var showDnsSheet = false
    @State private var sharePayload: String?
    @State private var showShareSheet = false
    @State private var profileToDelete: Profile?

    private var displayedProfiles: [Profile] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = vpn.profiles.filter { p in
            q.isEmpty
                || p.name.lowercased().contains(q)
                || p.host.lowercased().contains(q)
                || p.typeLabel.lowercased().contains(q)
                || p.protocolType.lowercased().contains(q)
        }
        if vpn.sortByPing {
            return filtered.sorted { a, b in
                let la = vpn.latencies[a.id] ?? Int.max
                let lb = vpn.latencies[b.id] ?? Int.max
                let normA = la > 0 ? la : Int.max
                let normB = lb > 0 ? lb : Int.max
                return normA < normB
            }
        }
        return filtered
    }

    var body: some View {
        GeometryReader { geo in
            let containerWidth = min(geo.size.width, 520)
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                VStack(spacing: 0) {
                    OriginalConsoleCanvas(
                        width: containerWidth,
                        designWidth: 653,
                        designHeight: 371,
                        backgroundImage: "DirectoryHeader"
                    ) { m in
                        let actionFontSize = max(12.0, min(15.0, 15.0 * max(0.85, m.scaleX)))

                        // Import hotspot (338, 122, 142, 80) — label baked into directory_header.png
                        Menu {
                            Button("Import from Clipboard") { vpn.importFromClipboard() }
                            Button("Import Subscription URL") {
                                subscriptionURL = ""
                                showSubscriptionPrompt = true
                            }
                            Button("Custom Xray JSON") {
                                customName = ""
                                customJSONText = ""
                                showCustomJSON = true
                            }
                            Button("Scan QR Code") { showScanner = true }
                            Divider()
                            Button("VPN DNS (\(vpn.vpnDns))") { showDnsSheet = true }
                        } label: {
                            Color.clear
                                .contentShape(Rectangle())
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                        .accessibilityLabel("Import")
                        .consoleSlot(m, x: 338, y: 122, w: 142, h: 80)

                        // + Add hotspot (483, 122, 152, 80) — label baked into directory_header.png
                        Button {
                            showNewEditor = true
                        } label: {
                            Color.clear
                                .contentShape(Rectangle())
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Add node")
                        .consoleSlot(m, x: 483, y: 122, w: 152, h: 80)

                        // Search bar slot (75, 208, 545, 78)
                        HStack(spacing: 6) {
                            ZStack(alignment: .leading) {
                                if searchText.isEmpty {
                                    Text("Find a node")
                                        .font(.system(size: actionFontSize))
                                        .foregroundColor(LanunColors.textSecondary.opacity(0.75))
                                        .allowsHitTesting(false)
                                }
                                TextField("", text: $searchText)
                                    .font(.system(size: actionFontSize))
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .foregroundColor(LanunColors.textPrimary)
                            }
                            if !searchText.isEmpty {
                                Button {
                                    searchText = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.caption)
                                        .foregroundColor(LanunColors.textSecondary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 6 * m.scaleX)
                        .consoleSlot(m, x: 75, y: 208, w: 545, h: 78)

                        // Test all button (28, 288, 291, 78)
                        Button {
                            Task { await vpn.pingAll() }
                        } label: {
                            Text(vpn.isTestingPings ? "Testing\u{2026}" : "Test all")
                                .font(.system(size: actionFontSize, weight: .bold))
                                .foregroundColor(LanunColors.textPrimary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.65)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(vpn.isTestingPings)
                        .consoleSlot(m, x: 28, y: 288, w: 291, h: 78)

                        // Saved order / By ping sort button (337, 288, 289, 78)
                        Button {
                            vpn.setSortByPing(!vpn.sortByPing)
                        } label: {
                            Text(vpn.sortByPing ? "By ping" : "Saved order")
                                .font(.system(size: actionFontSize, weight: .bold))
                                .foregroundColor(LanunColors.textPrimary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.65)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .consoleSlot(m, x: 337, y: 288, w: 289, h: 78)
                    }

                    if displayedProfiles.isEmpty {
                        ScrollView(showsIndicators: false) {
                            VStack(spacing: 12) {
                                Text(vpn.profiles.isEmpty ? "Add or import a node to connect." : "No matching nodes.")
                                    .font(.system(size: 14))
                                    .foregroundColor(LanunColors.textSecondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 15)
                                    .background(Color(red: 0x10 / 255, green: 0x19 / 255, blue: 0x27 / 255))
                                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                                            .stroke(Color(red: 0x29 / 255, green: 0x3C / 255, blue: 0x50 / 255), lineWidth: 1)
                                    )
                            }
                            .padding(.horizontal, 12)
                            .padding(.top, 8)
                            .padding(.bottom, 16)
                        }
                    } else {
                        ScrollView(showsIndicators: false) {
                            LazyVStack(spacing: 6) {
                                ForEach(displayedProfiles) { profile in
                                    nodeRow(profile)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.top, 6)
                            .padding(.bottom, 16)
                        }
                    }
                }
                .frame(width: containerWidth, height: geo.size.height, alignment: .top)
                Spacer(minLength: 0)
            }
        }
        .sheet(isPresented: $showNewEditor) {
            NodeEditorView(existingProfile: nil) { built, oldId in
                vpn.saveProfile(built, replacing: oldId)
            }
        }
        .sheet(item: $editingProfile) { profile in
            NodeEditorView(existingProfile: profile) { built, oldId in
                vpn.saveProfile(built, replacing: oldId)
            }
        }
        .sheet(item: $qrProfile) { profile in
            QRDisplaySheet(profile: profile)
        }
        .sheet(isPresented: $showScanner) {
            QRScannerSheet { scanned in
                vpn.importLink(scanned)
            }
        }
        .sheet(isPresented: $showCustomJSON) {
            customJSONSheet
        }
        .sheet(isPresented: $showDnsSheet) {
            VPNDNSSettingsSheet(vpn: vpn)
        }
        .sheet(isPresented: $showShareSheet) {
            if let text = sharePayload {
                ActivityShareSheet(items: [text])
            }
        }
        .alert("Import Subscription URL", isPresented: $showSubscriptionPrompt) {
            TextField("https://...", text: $subscriptionURL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Import") {
                Task { await vpn.importSubscription(urlString: subscriptionURL) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Enter an HTTPS subscription link containing node links or Base64 output.")
        }
        .alert(
            profileToDelete.map { "Remove \($0.name)?" } ?? "Remove node?",
            isPresented: Binding(
                get: { profileToDelete != nil },
                set: { if !$0 { profileToDelete = nil } }
            ),
            presenting: profileToDelete
        ) { target in
            Button("Remove node", role: .destructive) {
                vpn.deleteProfile(target)
                profileToDelete = nil
            }
            Button("Cancel", role: .cancel) {
                profileToDelete = nil
            }
        } message: { _ in
            Text("This deletes the saved node from LanunVPN.")
        }
    }

    private func nodeRow(_ profile: Profile) -> some View {
        let isSelected = (vpn.selectedProfile?.id == profile.id)
        let isTesting = vpn.testingProfileIds.contains(profile.id)
        let ping = vpn.latencies[profile.id]
        let accent = LanunColors.accent(for: profile)

        return HStack(spacing: 4) {
            Button {
                vpn.selectProfile(profile)
                selectedTab = 0
            } label: {
                HStack(spacing: 6) {
                    let flag = profile.flagEmoji
                    if !flag.isEmpty {
                        Text(flag)
                            .font(.system(size: 18))
                            .frame(width: 32, height: 48)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(profile.name)
                            .font(.system(size: 15, weight: .bold))
                            .foregroundColor(LanunColors.textPrimary)
                            .lineLimit(1)
                        Text(profile.typeLabel)
                            .font(.system(size: 12))
                            .foregroundColor(LanunColors.textSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }
                .padding(.trailing, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isSelected {
                Text("\u{2713}")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundColor(accent)
                    .padding(.horizontal, 4)
            }

            Button {
                Task { await vpn.pingProfile(profile) }
            } label: {
                Text(rowPingText(isTesting: isTesting, ping: ping))
                    .font(.system(size: 11, weight: .bold).monospacedDigit())
                    .foregroundColor(rowPingColor(isTesting: isTesting, ping: ping))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .frame(width: 55, height: 48)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isTesting)

            Menu {
                Button("Select") {
                    vpn.selectProfile(profile)
                    selectedTab = 0
                }
                if profile.hasTcpProbe {
                    Button("Test TCP ping") {
                        Task { await vpn.pingProfile(profile) }
                    }
                }
                if !profile.isCustom && !profile.isLinkOnly {
                    Button("Edit") { editingProfile = profile }
                }
                Button("QR code") { qrProfile = profile }
                Button("Share") {
                    if let link = try? profile.shareLink() {
                        UIPasteboard.general.string = link
                        sharePayload = link
                        showShareSheet = true
                    }
                }
                Button("Remove", role: .destructive) {
                    profileToDelete = profile
                }
            } label: {
                Text("\u{22EE}")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundColor(LanunColors.textSecondary)
                    .frame(width: 44, height: 48)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Actions for \(profile.name)")
        }
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .padding(.vertical, 6)
        .frame(minHeight: 58)
        .background(
            Image(isSelected ? "DirOn" : "DirOff")
                .resizable()
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func rowPingText(isTesting: Bool, ping: Int?) -> String {
        if isTesting { return "\u{2026}" }
        guard let ping else { return "Test" }
        return ping == Latency.unavailable ? "Timeout" : "\(ping) ms"
    }

    private func rowPingColor(isTesting: Bool, ping: Int?) -> Color {
        if isTesting { return LanunColors.cyanText }
        guard let ping else { return LanunColors.cyan }
        return ping > 0 ? LanunColors.okGreen : LanunColors.warnAmber
    }

    private var customJSONSheet: some View {
        NavigationView {
            ZStack {
                LanunColors.bg.ignoresSafeArea()
                VStack(alignment: .leading, spacing: 12) {
                    TextField("Profile name (optional)", text: $customName)
                        .foregroundColor(LanunColors.textPrimary)
                        .padding(10)
                        .background(Color.black.opacity(0.28))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                    Text("Use outbounds, routing and DNS. LanunVPN supplies the local inbound with tag lanun-in.")
                        .font(.caption)
                        .foregroundColor(LanunColors.textSecondary)

                    customTextEditor

                    Button("Save Xray JSON") {
                        vpn.importCustomJSON(name: customName, jsonText: customJSONText)
                        showCustomJSON = false
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .lanunGlass(highlighted: true, radius: 12)
                    .foregroundColor(LanunColors.cyanText)
                }
                .padding()
            }
            .navigationTitle("Custom Xray JSON")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { showCustomJSON = false }
                        .foregroundColor(LanunColors.cyanText)
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    @ViewBuilder
    private var customTextEditor: some View {
        if #available(iOS 16.0, *) {
            TextEditor(text: $customJSONText)
                .scrollContentBackground(.hidden)
                .font(.system(.caption, design: .monospaced))
                .foregroundColor(LanunColors.textPrimary)
                .padding(8)
                .background(Color.black.opacity(0.32))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        } else {
            TextEditor(text: $customJSONText)
                .onAppear { UITextView.appearance().backgroundColor = .clear }
                .font(.system(.caption, design: .monospaced))
                .foregroundColor(LanunColors.textPrimary)
                .padding(8)
                .background(Color.black.opacity(0.32))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }
}
