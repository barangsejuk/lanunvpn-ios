import SwiftUI

struct NodeEditorView: View {
    let existingProfile: Profile?
    let onSave: (Profile, UUID?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var fields: EditorFields
    @State private var importInput: String = ""
    @State private var showAdvanced: Bool = false
    @State private var revealSecret: Bool = false
    @State private var errorMessage: String?

    init(existingProfile: Profile?, onSave: @escaping (Profile, UUID?) -> Void) {
        self.existingProfile = existingProfile
        self.onSave = onSave
        _fields = State(initialValue: existingProfile?.editorFields() ?? EditorFields())
    }

    var body: some View {
        NavigationView {
            ZStack {
                LanunColors.bg.ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 14) {
                        if let errorMessage {
                            Text(errorMessage)
                                .font(.footnote)
                                .foregroundColor(LanunColors.dangerRed)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(12)
                                .lanunGlass(radius: 12)
                        }

                        // Import link helper
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Import Link")
                                .font(.caption.bold())
                                .foregroundColor(LanunColors.cyanText)
                            HStack(spacing: 8) {
                                TextField("Paste a node link", text: $importInput)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .foregroundColor(LanunColors.textPrimary)
                                    .padding(10)
                                    .background(Color.black.opacity(0.28))
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                Button("Load") {
                                    loadFromLink()
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                .lanunGlass(highlighted: true, radius: 10)
                                .foregroundColor(LanunColors.cyanText)
                            }
                        }
                        .padding(14)
                        .lanunGlass()

                        // Core server section
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Server & Protocol")
                                .font(.caption.bold())
                                .foregroundColor(LanunColors.cyanText)

                            labeledField("Node name", placeholder: "Optional", text: $fields.name)
                            labeledField("Country (optional)", placeholder: "Country code \u{00B7} MY, SG, JP", text: $fields.country)
                            labeledField("Server address", placeholder: "Hostname or IP address", text: $fields.host)
                            labeledField("Port", placeholder: "443", text: $fields.port, keyboard: .numberPad)

                            VStack(alignment: .leading, spacing: 4) {
                                Text("Protocol")
                                    .font(.caption)
                                    .foregroundColor(LanunColors.textSecondary)
                                Picker("Protocol", selection: $fields.protocolType) {
                                    Text("VLESS").tag("vless")
                                    Text("VMess").tag("vmess")
                                    Text("Trojan").tag("trojan")
                                    Text("Shadowsocks").tag("shadowsocks")
                                    Text("SSH").tag("ssh")
                                }
                                .pickerStyle(.segmented)
                            }
                        }
                        .padding(14)
                        .lanunGlass()

                        // Credentials section
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Credentials")
                                .font(.caption.bold())
                                .foregroundColor(LanunColors.cyanText)

                            if fields.protocolType == "vless" || fields.protocolType == "vmess" {
                                HStack {
                                    labeledField("User ID", placeholder: "UUID or custom ID", text: $fields.uuid)
                                    Button("Generate") {
                                        fields.uuid = UUID().uuidString.lowercased()
                                    }
                                    .font(.caption.bold())
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 8)
                                    .lanunGlass(highlighted: true, radius: 8)
                                    .foregroundColor(LanunColors.cyanText)
                                }
                                if fields.protocolType == "vless" {
                                    labeledField("Flow", placeholder: "Optional \u{00B7} e.g. xtls-rprx-vision", text: $fields.flow)
                                    labeledField("VLESS encryption", placeholder: "none", text: $fields.encryption)
                                } else {
                                    labeledField("VMess cipher", placeholder: "auto", text: $fields.cipher)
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
                                    .background(Color.black.opacity(0.28))
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }
                            }
                        }
                        .padding(14)
                        .lanunGlass()

                        if fields.protocolType != "ssh" && fields.protocolType != "shadowsocks" {
                            // Transport & Security
                            VStack(alignment: .leading, spacing: 10) {
                                Text("Transport & Security")
                                    .font(.caption.bold())
                                    .foregroundColor(LanunColors.cyanText)

                                Picker("Transport", selection: $fields.transport) {
                                    Text("TCP").tag("raw")
                                    Text("WS").tag("ws")
                                    Text("HTTPUp").tag("httpupgrade")
                                    Text("gRPC").tag("grpc")
                                    Text("XHTTP").tag("xhttp")
                                }
                                .pickerStyle(.segmented)

                                if fields.transport == "ws" || fields.transport == "httpupgrade" || fields.transport == "xhttp" {
                                    labeledField("HTTP host", placeholder: "Optional", text: $fields.httpHost)
                                    labeledField("Path", placeholder: "/", text: $fields.path)
                                    if fields.transport == "xhttp" {
                                        labeledField("XHTTP mode", placeholder: "auto / packet-up / stream-one", text: $fields.xhttpMode)
                                    }
                                } else if fields.transport == "grpc" {
                                    labeledField("gRPC service", placeholder: "Service name", text: $fields.serviceName)
                                    labeledField("Authority", placeholder: "Optional", text: $fields.authority)
                                    Picker("gRPC mode", selection: $fields.grpcMode) {
                                        Text("single").tag("single")
                                        Text("multi").tag("multi")
                                    }
                                    .pickerStyle(.segmented)
                                }

                                Picker("Security", selection: $fields.security) {
                                    Text("None").tag("none")
                                    Text("TLS").tag("tls")
                                    Text("REALITY").tag("reality")
                                }
                                .pickerStyle(.segmented)

                                if fields.security == "tls" || fields.security == "reality" {
                                    labeledField("Server name (SNI)", placeholder: "Uses server address by default", text: $fields.sni)
                                    labeledField("Client fingerprint", placeholder: "Optional \u{00B7} e.g. chrome", text: $fields.fp)
                                }
                                if fields.security == "tls" {
                                    labeledField("ALPN protocols", placeholder: "e.g. h2,http/1.1", text: $fields.alpn)
                                }
                                if fields.security == "reality" {
                                    labeledField("REALITY public key", placeholder: "Required", text: $fields.pbk)
                                    labeledField("Short ID", placeholder: "Optional", text: $fields.sid)
                                    DisclosureGroup("Advanced REALITY", isExpanded: $showAdvanced) {
                                        VStack(spacing: 10) {
                                            labeledField("Spider path", placeholder: "/", text: $fields.spx)
                                            labeledField("ML-DSA-65 verification key", placeholder: "Optional", text: $fields.pqv)
                                        }
                                        .padding(.top, 8)
                                    }
                                    .foregroundColor(LanunColors.cyanText)
                                }
                            }
                            .padding(14)
                            .lanunGlass()
                        }

                        // Save buttons
                        HStack(spacing: 12) {
                            if existingProfile != nil {
                                Button {
                                    save(replacingExisting: false)
                                } label: {
                                    Text("Save as new")
                                        .font(.subheadline.bold())
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 13)
                                }
                                .lanunGlass(radius: 12)
                                .foregroundColor(LanunColors.textPrimary)
                            }
                            Button {
                                save(replacingExisting: true)
                            } label: {
                                Text("Save Node")
                                    .font(.subheadline.bold())
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 13)
                            }
                            .lanunGlass(highlighted: true, radius: 12)
                            .foregroundColor(LanunColors.cyanText)
                        }
                    }
                    .padding()
                }
            }
            .navigationTitle(existingProfile == nil ? "New Node" : "Edit Node")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .foregroundColor(LanunColors.cyanText)
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private func labeledField(
        _ title: String,
        placeholder: String,
        text: Binding<String>,
        keyboard: UIKeyboardType = .default
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundColor(LanunColors.textSecondary)
            TextField(placeholder, text: text)
                .keyboardType(keyboard)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .foregroundColor(LanunColors.textPrimary)
                .padding(10)
                .background(Color.black.opacity(0.28))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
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
        } catch {
            errorMessage = error.localizedDescription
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
