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
    @State private var sharePayload: String?
    @State private var showShareSheet = false

    private var displayedProfiles: [Profile] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = vpn.profiles.filter { p in
            q.isEmpty
                || p.name.lowercased().contains(q)
                || p.host.lowercased().contains(q)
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
        ZStack {
            LanunColors.bg.ignoresSafeArea()
            VStack(spacing: 12) {
                // Header
                HStack {
                    Text("Nodes")
                        .font(.title2.bold())
                        .foregroundColor(LanunColors.textPrimary)
                    Spacer()
                    Button {
                        Task { await vpn.pingAll() }
                    } label: {
                        Label(vpn.isTestingPings ? "Testing..." : "Test all", systemImage: "bolt.horizontal.fill")
                            .font(.caption.bold())
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .lanunGlass(radius: 10)
                            .foregroundColor(LanunColors.cyanText)
                    }
                    .disabled(vpn.isTestingPings)

                    Menu {
                        Button("New Node") { showNewEditor = true }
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
                    } label: {
                        Label("Add", systemImage: "plus")
                            .font(.caption.bold())
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .lanunGlass(highlighted: true, radius: 10)
                            .foregroundColor(LanunColors.cyanText)
                    }
                }
                .padding(.horizontal)
                .padding(.top, 8)

                // Search + sort
                HStack(spacing: 10) {
                    HStack {
                        Image(systemName: "magnifyingglass")
                            .foregroundColor(LanunColors.textSecondary)
                        TextField("Find a node", text: $searchText)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .foregroundColor(LanunColors.textPrimary)
                    }
                    .padding(10)
                    .lanunGlass(radius: 12)

                    Button {
                        vpn.setSortByPing(!vpn.sortByPing)
                    } label: {
                        Text(vpn.sortByPing ? "By ping" : "Saved order")
                            .font(.caption.bold())
                            .padding(.horizontal, 12)
                            .padding(.vertical, 11)
                            .lanunGlass(highlighted: vpn.sortByPing, radius: 12)
                            .foregroundColor(LanunColors.cyanText)
                    }
                }
                .padding(.horizontal)

                if displayedProfiles.isEmpty {
                    Spacer()
                    VStack(spacing: 8) {
                        Image("PirateMesh")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 72, height: 84)
                            .opacity(0.6)
                        Text(vpn.profiles.isEmpty ? "Add or import a node" : "No matching nodes.")
                            .foregroundColor(LanunColors.textSecondary)
                    }
                    Spacer()
                } else {
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(displayedProfiles) { profile in
                                nodeRow(profile)
                            }
                        }
                        .padding(.horizontal)
                        .padding(.bottom, 20)
                    }
                }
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
    }

    private func nodeRow(_ profile: Profile) -> some View {
        let isSelected = (vpn.selectedProfile?.id == profile.id)
        let ping = vpn.latencies[profile.id]

        return HStack(spacing: 12) {
            Button {
                vpn.selectProfile(profile)
                selectedTab = 0
            } label: {
                HStack(spacing: 12) {
                    Text(profile.flagEmoji.isEmpty ? "\u{1F310}" : profile.flagEmoji)
                        .font(.title2)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(profile.name)
                            .font(.subheadline.bold())
                            .foregroundColor(LanunColors.textPrimary)
                            .lineLimit(1)
                        Text(profile.typeLabel)
                            .font(.caption)
                            .foregroundColor(LanunColors.textSecondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    if let ping {
                        Text(ping == Latency.unavailable ? "Timeout" : "\(ping) ms")
                            .font(.caption.bold().monospacedDigit())
                            .foregroundColor(ping > 0 ? LanunColors.okGreen : LanunColors.warnAmber)
                    }
                }
            }
            .buttonStyle(.plain)

            Menu {
                Button("Select") { vpn.selectProfile(profile) }
                if profile.hasTcpProbe {
                    Button("Test TCP ping") {
                        Task { await vpn.pingProfile(profile) }
                    }
                }
                if !profile.isCustom && !profile.isLinkOnly {
                    Button("Edit") { editingProfile = profile }
                }
                Button("Copy / Share link") {
                    if let link = try? profile.shareLink() {
                        UIPasteboard.general.string = link
                        sharePayload = link
                        showShareSheet = true
                    }
                }
                Button("QR code") { qrProfile = profile }
                Button("Remove", role: .destructive) {
                    vpn.deleteProfile(profile)
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
                    .foregroundColor(LanunColors.cyanText)
                    .padding(6)
            }
        }
        .padding(14)
        .lanunGlass(highlighted: isSelected, radius: 14)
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
