import SwiftUI

struct NodeEditorView: View {
    let existingProfile: Profile?
    let onSave: (Profile, UUID?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var fields: EditorFields
    @State private var importInput: String = ""
    @State private var showImportAlert: Bool = false
    @State private var showAdvanced: Bool
    @State private var revealSecret: Bool = false
    @State private var customPayloadMode: Bool
    @State private var stashedStandardPath: String
    @State private var stashedCustomPayload: String
    @State private var errorMessage: String?

    init(existingProfile: Profile?, onSave: @escaping (Profile, UUID?) -> Void) {
        self.existingProfile = existingProfile
        self.onSave = onSave
        let initial = existingProfile?.editorFields() ?? EditorFields()
        let initialIsCustom = CustomPayload.isSupported(protocol: initial.protocolType, transport: initial.transport)
            && CustomPayload.isCustom(initial.path)
        _fields = State(initialValue: initial)
        _customPayloadMode = State(initialValue: initialIsCustom)
        _stashedStandardPath = State(initialValue: initialIsCustom ? "/" : initial.path)
        _stashedCustomPayload = State(initialValue: initialIsCustom ? initial.path : "")
        let hasAdvancedValues = !initial.sni.isEmpty
            || !initial.fp.isEmpty
            || !initial.alpn.isEmpty
            || !initial.pbk.isEmpty
            || !initial.sid.isEmpty
            || !initial.httpHost.isEmpty
            || !initial.path.isEmpty
            || !initial.serviceName.isEmpty
            || !initial.flow.isEmpty
            || (initial.security != "none" && initial.security != "tls")
        _showAdvanced = State(initialValue: existingProfile != nil && hasAdvancedValues)
    }

    var body: some View {
        ZStack {
            Color(red: 0x09 / 255, green: 0x0D / 255, blue: 0x19 / 255)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                // Top brand banner
                Image("EditorBrand")
                    .resizable()
                    .scaledToFill()
                    .frame(height: 45)
                    .clipped()

                // Header bar matching NodeEditorActivity
                HStack(spacing: 8) {
                    Button {
                        dismiss()
                    } label: {
                        Text("\u{2039}")
                            .font(.system(size: 26, weight: .bold))
                            .foregroundColor(LanunColors.textPrimary)
                            .frame(width: 48, height: 48)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Back")

                    Text(existingProfile == nil ? "New Node" : "Edit Node")
                        .font(.system(size: 21, weight: .bold))
                        .foregroundColor(Color(red: 0xED / 255, green: 0xF6 / 255, blue: 1.0))

                    Spacer()

                    if existingProfile != nil {
                        Menu {
                            Button("Save as new node") {
                                save(replacingExisting: false)
                            }
                        } label: {
                            Text("\u{22EF}")
                                .font(.system(size: 23, weight: .bold))
                                .foregroundColor(LanunColors.textPrimary)
                                .frame(width: 48, height: 48)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("Node actions")
                    }

                    Button {
                        importInput = UIPasteboard.general.string ?? ""
                        showImportAlert = true
                    } label: {
                        Text("\u{2193} Import Link")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(LanunColors.accent)
                            .frame(width: 102, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.top, 4)
                .padding(.bottom, 6)

                // Scrollable editor card
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 10) {
                        labeledField("\u{2261}   Node name", placeholder: "Optional", text: $fields.name)
                        labeledField("\u{2197}   Server address", placeholder: "Hostname or IP address", text: $fields.host)

                        HStack(alignment: .top, spacing: 10) {
                            labeledField("\u{22A3}   Port", placeholder: "443", text: $fields.port, keyboard: .numberPad)
                                .frame(width: 94)

                            choiceField(
                                title: "\u{25C7}   Protocol",
                                display: protocolLabel(fields.protocolType),
                                options: [
                                    ("vless", "VLESS"),
                                    ("vmess", "VMess"),
                                    ("trojan", "Trojan"),
                                    ("shadowsocks", "Shadowsocks"),
                                    ("ssh", "SSH")
                                ],
                                selection: $fields.protocolType
                            )
                        }

                        labeledField("\u{25CE}   Country (optional)", placeholder: "Country code \u{00B7} MY, SG, JP", text: $fields.country)

                        if fields.protocolType != "ssh" && fields.protocolType != "shadowsocks" {
                            choiceField(
                                title: "\u{21C4}   Transport",
                                display: transportLabel(fields.transport),
                                options: [
                                    ("raw", "TCP"),
                                    ("ws", "WebSocket"),
                                    ("httpupgrade", "HTTPUpgrade"),
                                    ("grpc", "gRPC"),
                                    ("xhttp", "XHTTP")
                                ],
                                selection: $fields.transport
                            )
                        }

                        // Advanced toggle button matching NodeEditorActivity
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                showAdvanced.toggle()
                            }
                        } label: {
                            Text(showAdvanced ? "\u{2699}   Advanced  \u{25B4}" : "\u{2699}   Advanced  \u{25BE}")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundColor(LanunColors.textPrimary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .nodeEditorGlassFrame(cut: 11)
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 4)

                        if showAdvanced {
                            advancedSettingsCard
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 15)
                    .padding(.bottom, 13)
                    .overlay(alignment: .topTrailing) {
                        NodeEditorCircuitDecoration()
                            .frame(width: 108, height: 64)
                            .padding(.top, 6)
                    }
                    .nodeEditorGlassFrame(cut: 11)
                    .padding(.horizontal, 12)
                    .padding(.top, 6)
                    .padding(.bottom, 12)
                }

                // Bottom Save bar matching NodeEditorActivity
                VStack(spacing: 8) {
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.system(size: 13))
                            .foregroundColor(Color(red: 1.0, green: 0xA0 / 255, blue: 0xAC / 255))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    Button {
                        save(replacingExisting: true)
                    } label: {
                        // EditorSave already has "Save Node" painted in the artwork.
                        Image("EditorSave")
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity)
                            .frame(height: 60)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Save Node")
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 12)
                .background(Color(red: 0x09 / 255, green: 0x0D / 255, blue: 0x19 / 255))
            }
        }
        .preferredColorScheme(.dark)
        .onChange(of: fields.transport) { _ in
            syncPayloadModeForProtocolOrTransport()
        }
        .onChange(of: fields.protocolType) { _ in
            syncPayloadModeForProtocolOrTransport()
        }
        .alert("Import Link", isPresented: $showImportAlert) {
            TextField("Paste a node link", text: $importInput)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Load into editor") {
                loadFromLink()
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    @ViewBuilder
    private var advancedSettingsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Credentials section
            Text("Credentials")
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(LanunColors.cyanText)

            if fields.protocolType == "vless" || fields.protocolType == "vmess" {
                HStack(alignment: .bottom, spacing: 8) {
                    labeledField("User ID", placeholder: "UUID or custom ID", text: $fields.uuid)
                    Button("Generate UUID") {
                        fields.uuid = UUID().uuidString.lowercased()
                    }
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(LanunColors.cyanText)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 11)
                    .lanunGlass(highlighted: true, radius: 8)
                }
                if fields.protocolType == "vless" {
                    labeledField("Flow", placeholder: "Optional \u{00B7} e.g. xtls-rprx-vision", text: $fields.flow)
                    labeledField("VLESS encryption", placeholder: "none", text: $fields.encryption)
                } else {
                    choiceField(
                        title: "VMess cipher",
                        display: fields.cipher.isEmpty ? "auto" : fields.cipher,
                        options: [
                            ("auto", "auto"),
                            ("aes-128-gcm", "aes-128-gcm"),
                            ("chacha20-poly1305", "chacha20-poly1305"),
                            ("zero", "zero")
                        ],
                        selection: $fields.cipher
                    )
                }
            } else if fields.protocolType == "ssh" {
                labeledField("SSH username", placeholder: "Username", text: $fields.username)
                labeledField("Host key SHA256 (optional)", placeholder: "SHA256:...", text: $fields.pin)
                Text("LanunVPN asks for the SSH password when you connect.")
                    .font(.caption2)
                    .foregroundColor(LanunColors.textSecondary)
            } else {
                if fields.protocolType == "shadowsocks" {
                    labeledField("Shadowsocks cipher", placeholder: "e.g. chacha20-ietf-poly1305", text: $fields.method)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Password")
                        .font(.caption)
                        .foregroundColor(LanunColors.textSecondary)
                    HStack {
                        if revealSecret {
                            TextField("Node password", text: $fields.password)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        } else {
                            SecureField("Node password", text: $fields.password)
                        }
                        Button(revealSecret ? "Hide" : "Reveal") {
                            revealSecret.toggle()
                        }
                        .font(.caption.bold())
                        .foregroundColor(LanunColors.cyanText)
                    }
                    .foregroundColor(LanunColors.textPrimary)
                    .padding(10)
                    .background(Color.black.opacity(0.32))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }

            if fields.protocolType != "ssh" && fields.protocolType != "shadowsocks" {
                if fields.transport == "ws" || fields.transport == "httpupgrade" || fields.transport == "xhttp" {
                    Text("Transport settings")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(LanunColors.cyanText)
                        .padding(.top, 4)
                    labeledField("HTTP host", placeholder: "Optional", text: $fields.httpHost)
                    if CustomPayload.isSupported(protocol: fields.protocolType, transport: fields.transport) {
                        payloadEditorSection
                    } else {
                        labeledField("Path", placeholder: "/", text: $fields.path)
                    }
                    if fields.transport == "xhttp" {
                        choiceField(
                            title: "XHTTP mode",
                            display: fields.xhttpMode.isEmpty ? "auto" : fields.xhttpMode,
                            options: [
                                ("auto", "auto"),
                                ("packet-up", "packet-up"),
                                ("stream-up", "stream-up"),
                                ("stream-one", "stream-one")
                            ],
                            selection: $fields.xhttpMode
                        )
                    }
                } else if fields.transport == "grpc" {
                    Text("Transport settings")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(LanunColors.cyanText)
                        .padding(.top, 4)
                    labeledField("Service name", placeholder: "gRPC service", text: $fields.serviceName)
                    labeledField("Authority", placeholder: "Optional", text: $fields.authority)
                    choiceField(
                        title: "gRPC mode",
                        display: fields.grpcMode.isEmpty ? "single" : fields.grpcMode,
                        options: [("single", "single"), ("multi", "multi")],
                        selection: $fields.grpcMode
                    )
                }

                Text("Security")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(LanunColors.cyanText)
                    .padding(.top, 4)

                choiceField(
                    title: "Connection security",
                    display: securityLabel(fields.security),
                    options: [("none", "None"), ("tls", "TLS"), ("reality", "REALITY")],
                    selection: $fields.security
                )

                if fields.security == "tls" || fields.security == "reality" {
                    labeledField(
                        "Server name (SNI)",
                        placeholder: fields.security == "reality" ? "Required" : "Uses server address by default",
                        text: $fields.sni
                    )
                    labeledField(
                        "Client fingerprint",
                        placeholder: fields.security == "reality" ? "chrome" : "Optional \u{00B7} e.g. chrome",
                        text: $fields.fp
                    )
                }
                if fields.security == "tls" {
                    labeledField("ALPN protocols", placeholder: "e.g. h2,http/1.1", text: $fields.alpn)
                }
                if fields.security == "reality" {
                    labeledField("REALITY public key", placeholder: "Required", text: $fields.pbk)
                    labeledField("Short ID", placeholder: "Optional", text: $fields.sid)
                    labeledField("Spider path", placeholder: "/", text: $fields.spx)
                    labeledField("ML-DSA-65 verification key", placeholder: "Optional", text: $fields.pqv)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color(red: 0x0B / 255, green: 0x20 / 255, blue: 0x2C / 255))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color(red: 0x33 / 255, green: 0x68 / 255, blue: 0x79 / 255), lineWidth: 1)
        )
    }

    private func labeledField(
        _ title: String,
        placeholder: String,
        text: Binding<String>,
        keyboard: UIKeyboardType = .default
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption.bold())
                .foregroundColor(LanunColors.textSecondary)
            TextField(placeholder, text: text)
                .keyboardType(keyboard)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .foregroundColor(LanunColors.textPrimary)
                .padding(10)
                .background(Color.black.opacity(0.32))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color(red: 0x29 / 255, green: 0x4E / 255, blue: 0x63 / 255), lineWidth: 1)
                )
        }
    }

    private func choiceField(
        title: String,
        display: String,
        options: [(String, String)],
        selection: Binding<String>
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption.bold())
                .foregroundColor(LanunColors.textSecondary)
            Menu {
                ForEach(options, id: \.0) { value, label in
                    Button {
                        selection.wrappedValue = value
                    } label: {
                        if selection.wrappedValue == value {
                            Label(label, systemImage: "checkmark")
                        } else {
                            Text(label)
                        }
                    }
                }
            } label: {
                HStack {
                    Text("\(display)  \u{25BE}")
                        .font(.subheadline)
                        .foregroundColor(LanunColors.textPrimary)
                        .lineLimit(1)
                    Spacer()
                }
                .padding(10)
                .background(Color.black.opacity(0.32))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color(red: 0x29 / 255, green: 0x4E / 255, blue: 0x63 / 255), lineWidth: 1)
                )
            }
        }
    }

    private func protocolLabel(_ raw: String) -> String {
        switch raw {
        case "vmess": return "VMess"
        case "trojan": return "Trojan"
        case "shadowsocks": return "Shadowsocks"
        case "ssh": return "SSH"
        default: return "VLESS"
        }
    }

    private func transportLabel(_ raw: String) -> String {
        switch raw {
        case "xhttp": return "XHTTP"
        case "grpc": return "gRPC"
        case "ws": return "WebSocket"
        case "httpupgrade": return "HTTPUpgrade"
        default: return "TCP"
        }
    }

    private func securityLabel(_ raw: String) -> String {
        switch raw {
        case "tls": return "TLS"
        case "reality": return "REALITY"
        default: return "None"
        }
    }

    private func loadFromLink() {
        errorMessage = nil
        do {
            let parsed = try Profile.parse(importInput)
            guard !parsed.isCustom && !parsed.isLinkOnly else {
                errorMessage = "Import WireGuard, Hysteria2, or Custom JSON from the Nodes tab."
                return
            }
            fields = parsed.editorFields()
            let parsedIsCustom = CustomPayload.isSupported(protocol: fields.protocolType, transport: fields.transport)
                && CustomPayload.isCustom(fields.path)
            customPayloadMode = parsedIsCustom
            if parsedIsCustom {
                stashedCustomPayload = fields.path
                stashedStandardPath = "/"
            } else {
                stashedStandardPath = fields.path
                stashedCustomPayload = ""
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func syncPayloadModeForProtocolOrTransport() {
        let supported = CustomPayload.isSupported(protocol: fields.protocolType, transport: fields.transport)
        if !supported && customPayloadMode {
            stashedCustomPayload = fields.path
            fields.path = stashedStandardPath.isEmpty ? "/" : stashedStandardPath
            customPayloadMode = false
        } else if supported && CustomPayload.isCustom(fields.path) {
            customPayloadMode = true
        }
    }

    private var payloadEditorSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text(customPayloadMode ? "Custom payload mode" : "Standard mode")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(LanunColors.textSecondary)
                Spacer(minLength: 8)
                Toggle(
                    "Custom mode",
                    isOn: Binding(
                        get: { customPayloadMode },
                        set: { enableCustom in
                            guard enableCustom != customPayloadMode else { return }
                            customPayloadMode = enableCustom
                            if enableCustom {
                                stashedStandardPath = fields.path
                                if stashedCustomPayload.isEmpty {
                                    stashedCustomPayload = CustomPayload.defaultTemplate(forPath: fields.path)
                                }
                                fields.path = stashedCustomPayload
                            } else {
                                stashedCustomPayload = fields.path
                                fields.path = stashedStandardPath.isEmpty ? "/" : stashedStandardPath
                            }
                        }
                    )
                )
                .labelsHidden()
                .tint(LanunColors.cyan)
            }
            .padding(.top, 2)

            if customPayloadMode {
                Text("HTTP upgrade payload template")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(LanunColors.textSecondary)

                TextEditor(text: $fields.path)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundColor(LanunColors.textPrimary)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .modifier(EditorClearBackground())
                    .padding(8)
                    .frame(minHeight: 112)
                    .background(Color.black.opacity(0.32))
                    .cornerRadius(10)
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(LanunColors.border, lineWidth: 1))

                HStack(spacing: 8) {
                    ForEach(["[crlf]", "[host]", "[split]"], id: \.self) { token in
                        Button {
                            fields.path += token
                        } label: {
                            Text(token)
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundColor(LanunColors.cyanText)
                                .padding(.horizontal, 10)
                                .frame(minHeight: 32)
                                .background(Color.black.opacity(0.30))
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .stroke(LanunColors.border, lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer(minLength: 0)
                }

                Text("Use [host], [crlf], and [split]. Custom TLS uses Apple system TLS without Xray fingerprinting.")
                    .font(.system(size: 11))
                    .foregroundColor(LanunColors.textSecondary)
            } else {
                labeledField("Path", placeholder: "/", text: $fields.path)
            }
        }
    }

    private func save(replacingExisting: Bool) {
        errorMessage = nil
        do {
            let built = try Profile.fromEditor(fields)
            let finalProfile = try Profile(
                id: replacingExisting ? (existingProfile?.id ?? built.id) : UUID(),
                name: built.name,
                host: built.host,
                port: built.port,
                protocolType: built.protocolType,
                transport: built.transport,
                data: built.dataDictionary(),
                country: built.country
            )
            onSave(finalProfile, replacingExisting ? existingProfile?.id : nil)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct EditorClearBackground: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content.scrollContentBackground(.hidden)
        } else {
            content
        }
    }
}
