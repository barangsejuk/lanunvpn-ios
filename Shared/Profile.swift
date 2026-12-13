import Foundation

enum ProfileError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let msg): return msg
        }
    }
}

struct EditorFields: Codable, Equatable {
    var name: String = ""
    var country: String = ""
    var host: String = ""
    var port: String = "443"
    var protocolType: String = "vless"
    var transport: String = "raw"

    // Auth / protocol specific
    var uuid: String = ""
    var password: String = ""
    var method: String = ""
    var encryption: String = "none"
    var flow: String = ""
    var cipher: String = "auto"
    var username: String = ""
    var pin: String = ""

    // Transport / TLS / REALITY
    var security: String = "none"
    var httpHost: String = ""
    var path: String = ""
    var serviceName: String = ""
    var authority: String = ""
    var grpcMode: String = "single"
    var xhttpMode: String = "auto"
    var sni: String = ""
    var fp: String = ""
    var alpn: String = ""
    var pbk: String = ""
    var sid: String = ""
    var spx: String = ""
    var pqv: String = ""
}

struct Profile: Identifiable, Codable, Equatable, Hashable {
    var id: UUID
    var name: String
    var host: String
    var port: Int
    var protocolType: String
    var transport: String
    var dataJSON: String
    var country: String
    var subscription: String
    var originalLink: String

    enum CodingKeys: String, CodingKey {
        case id, name, host, port, transport, country, subscription, originalLink
        case protocolType = "protocol"
        case dataJSON = "data"
    }

    init(
        id: UUID = UUID(),
        name: String,
        host: String,
        port: Int,
        protocolType: String,
        transport: String,
        data: [String: Any],
        country: String = "",
        subscription: String = "",
        originalLink: String = ""
    ) throws {
        guard !host.isEmpty, (1...65535).contains(port) else {
            throw ProfileError.message("Enter a valid server and port.")
        }
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.id = id
        self.name = cleanName.isEmpty ? host : cleanName
        self.host = host
        self.port = port
        self.protocolType = protocolType
        self.transport = transport
        let encoded = try JSONSerialization.data(withJSONObject: data, options: [.sortedKeys])
        self.dataJSON = String(data: encoded, encoding: .utf8) ?? "{}"
        self.country = Self.countryCode(country)
        self.subscription = subscription
        self.originalLink = originalLink
    }

    func dataDictionary() -> [String: Any] {
        guard let raw = dataJSON.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] else {
            return [:]
        }
        return obj
    }

    var canonicalSignature: String {
        "\(name)|\(host)|\(port)|\(protocolType)|\(transport)|\(dataJSON)"
    }

    var isCustom: Bool { protocolType == "xray" }
    var isSsh: Bool { protocolType == "ssh" }
    var isLinkOnly: Bool { protocolType == "wireguard" || protocolType == "hysteria2" }
    var hasTcpProbe: Bool { !isCustom && !isLinkOnly }

    var sshUsername: String {
        dataDictionary()["username"] as? String ?? ""
    }

    var sshPin: String {
        dataDictionary()["fingerprint"] as? String ?? ""
    }

    var isUnencryptedVless: Bool {
        guard protocolType == "vless" else { return false }
        let data = dataDictionary()
        guard let stream = data["streamSettings"] as? [String: Any],
              let settings = data["settings"] as? [String: Any] else {
            return false
        }
        let sec = (stream["security"] as? String) ?? "none"
        guard sec == "none" else { return false }
        guard let vnext = settings["vnext"] as? [[String: Any]],
              let firstServer = vnext.first,
              let users = firstServer["users"] as? [[String: Any]],
              let firstUser = users.first else {
            return false
        }
        let enc = (firstUser["encryption"] as? String) ?? "none"
        return enc == "none"
    }

    var typeLabel: String {
        let proto = protocolType == "shadowsocks" ? "Shadowsocks" : protocolType.uppercased()
        let trans = transport == "httpupgrade" ? "HTTPUpgrade" : transport
        let suffix = isUnencryptedVless ? "  \u{00B7}  Unencrypted" : ""
        return "\(proto)  \u{00B7}  \(trans)\(suffix)"
    }

    var flagEmoji: String {
        let iso = Self.countryCode(country)
        if !iso.isEmpty {
            return Self.flagFromISO(iso)
        }
        let hay = "\(name) \(host) \(subscription)".lowercased()
        if let m = hay.range(of: #"[\U0001F1E6-\U0001F1FF]{2}"#, options: .regularExpression) {
            return String(hay[m])
        }
        let myKeywords = ["malaysia", "kuala lumpur", "kuching", "celcom", "digi", "maxis", "umobile", "unifi", "yes"]
        for kw in myKeywords where Self.hasWord(hay, kw) {
            return "\u{1F1F2}\u{1F1FE}"
        }
        if Self.hasWord(hay, "singapore") {
            return "\u{1F1F8}\u{1F1EC}"
        }
        return ""
    }

    private static func hasWord(_ haystack: String, _ word: String) -> Bool {
        let pattern = "\\b" + NSRegularExpression.escapedPattern(for: word) + "\\b"
        return haystack.range(of: pattern, options: .regularExpression) != nil
    }

    static func flagFromISO(_ code: String) -> String {
        let base: UInt32 = 127397
        var scalars = String.UnicodeScalarView()
        for u in code.uppercased().unicodeScalars {
            if let v = UnicodeScalar(base + u.value) {
                scalars.append(v)
            }
        }
        return String(scalars)
    }

    static func countryCode(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard trimmed.count == 2 else { return "" }
        let isoSet = Set(Locale.isoRegionCodes.map { $0.uppercased() })
        return isoSet.contains(trimmed) ? trimmed : ""
    }

    static func unbracket(_ host: String?) -> String {
        guard let host else { return "" }
        if host.hasPrefix("[") && host.hasSuffix("]") && host.count >= 2 {
            return String(host.dropFirst().dropLast())
        }
        return host
    }

    private static func orEmpty(_ a: String?, _ fallback: String) -> String {
        guard let a, !a.isEmpty else { return fallback }
        return a
    }

    private static func truthy(_ v: String?) -> Bool {
        guard let v else { return false }
        return v == "1" || v.caseInsensitiveCompare("true") == .orderedSame
    }

    static func decodeBase64(_ raw: String) throws -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = s.count % 4
        if rem != 0 {
            s += String(repeating: "=", count: 4 - rem)
        }
        guard let data = Data(base64Encoded: s, options: [.ignoreUnknownCharacters]),
              let out = String(data: data, encoding: .utf8) else {
            throw ProfileError.message("Invalid Base64 node payload.")
        }
        return out
    }

    static func encodeBase64URL(_ raw: String) -> String {
        let data = Data(raw.utf8)
        return data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func normalizeTransport(_ raw: String) throws -> String {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "", "tcp", "raw": return "raw"
        case "ws", "httpupgrade", "grpc", "xhttp": return raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        default: throw ProfileError.message("Unsupported transport: \(raw)")
        }
    }

    // MARK: - Custom JSON & SSH constructors

    static func custom(name: String, jsonText: String) throws -> Profile {
        guard jsonText.utf8.count <= 240_000 else {
            throw ProfileError.message("Xray JSON exceeds 240 KB.")
        }
        guard let rawData = jsonText.data(using: .utf8),
              let src = try JSONSerialization.jsonObject(with: rawData) as? [String: Any] else {
            throw ProfileError.message("Invalid Xray JSON.")
        }
        var dst: [String: Any] = [:]
        if src["protocol"] != nil && src["outbounds"] == nil {
            dst["outbounds"] = [src]
        } else {
            guard let outbounds = src["outbounds"] as? [Any], !outbounds.isEmpty else {
                throw ProfileError.message("Include at least one outbound.")
            }
            dst["outbounds"] = outbounds
            for key in ["routing", "dns", "policy", "balancers", "observatory", "burstObservatory"] {
                if let val = src[key] {
                    dst[key] = val
                }
            }
        }
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return try Profile(
            name: clean.isEmpty ? "Custom Xray" : clean,
            host: "localhost",
            port: 1,
            protocolType: "xray",
            transport: "JSON",
            data: dst
        )
    }

    static func ssh(name: String, host: String, port: Int, username: String, pin: String) throws -> Profile {
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !user.isEmpty else {
            throw ProfileError.message("Enter the SSH username.")
        }
        let cleanPin = pin.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanPin.isEmpty {
            let valid = cleanPin.range(of: #"^SHA256:[A-Za-z0-9+/]{43}=?$"#, options: .regularExpression) != nil
            guard valid else {
                throw ProfileError.message("Enter the server's SHA256 host-key fingerprint.")
            }
        }
        let normalizedPin = cleanPin.replacingOccurrences(of: "=", with: "")
        return try Profile(
            name: name,
            host: host,
            port: port,
            protocolType: "ssh",
            transport: "TCP",
            data: [
                "username": user,
                "fingerprint": normalizedPin
            ]
        )
    }

    // MARK: - Link Parsing

    static func parse(_ rawInput: String) throws -> Profile {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        var profile = try parseLink(trimmed)
        if !trimmed.hasPrefix("lanunvpn://node/") {
            profile.originalLink = trimmed
        }
        return profile
    }

    private static func parseLink(_ link: String) throws -> Profile {
        guard link.count <= 32768, !link.contains("\n"), !link.contains("\r") else {
            throw ProfileError.message("Paste one node link at a time.")
        }

        if link.hasPrefix("lanunvpn://node/") {
            let payload = String(link.dropFirst("lanunvpn://node/".count))
            let decoded = try decodeBase64(payload)
            guard let jsonData = decoded.data(using: .utf8),
                  let fields = try? JSONDecoder().decode(EditorFields.self, from: jsonData) else {
                throw ProfileError.message("Unsupported shared node protocol.")
            }
            guard ["vless", "vmess", "trojan", "shadowsocks", "ssh"].contains(fields.protocolType) else {
                throw ProfileError.message("Unsupported shared node protocol.")
            }
            return try fromEditor(fields)
        }

        let schemeLower: String
        if let range = link.range(of: "://") {
            schemeLower = link[..<range.lowerBound].lowercased()
        } else {
            schemeLower = ""
        }

        switch schemeLower {
        case "wireguard":
            return try parseWireGuard(link)
        case "hysteria2", "hy2":
            return try parseHysteria2(link)
        case "vmess":
            return try parseVMess(link)
        case "ss":
            return try parseShadowsocks(link)
        case "vless", "trojan":
            return try parseVlessOrTrojan(link, scheme: schemeLower)
        default:
            throw ProfileError.message("Use a VLESS, VMess, Trojan or Shadowsocks link.")
        }
    }

    private static func parseURLComponentsTolerant(_ raw: String) -> URLComponents? {
        if let comps = URLComponents(string: raw) {
            return comps
        }
        var work = raw
        var fragmentSuffix = ""
        if let hashIdx = work.firstIndex(of: "#") {
            let frag = String(work[work.index(after: hashIdx)...])
            work = String(work[..<hashIdx])
            fragmentSuffix = "#" + percentEscapeUnencoded(frag, allowed: .urlFragmentAllowed)
        }
        var querySuffix = ""
        if let qIdx = work.firstIndex(of: "?") {
            let q = String(work[work.index(after: qIdx)...])
            work = String(work[..<qIdx])
            querySuffix = "?" + percentEscapeUnencoded(q, allowed: .urlQueryAllowed)
        }
        return URLComponents(string: work + querySuffix + fragmentSuffix)
    }

    private static func percentEscapeUnencoded(_ s: String, allowed: CharacterSet) -> String {
        let chars = Array(s.unicodeScalars)
        var out = String()
        out.reserveCapacity(s.count + 16)
        var i = 0
        while i < chars.count {
            let scalar = chars[i]
            if scalar == "%", i + 2 < chars.count,
               isHexDigit(chars[i + 1]), isHexDigit(chars[i + 2]) {
                out.unicodeScalars.append(scalar)
                out.unicodeScalars.append(chars[i + 1])
                out.unicodeScalars.append(chars[i + 2])
                i += 3
                continue
            }
            if allowed.contains(scalar) && scalar != "[" && scalar != "]" {
                out.unicodeScalars.append(scalar)
            } else {
                for byte in scalar.utf8 {
                    out += String(format: "%%%02X", byte)
                }
            }
            i += 1
        }
        return out
    }

    private static func isHexDigit(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (v >= 48 && v <= 57) || (v >= 65 && v <= 70) || (v >= 97 && v <= 102)
    }

    private static func queryDict(from components: URLComponents) -> [String: String] {
        var dict: [String: String] = [:]
        for item in components.queryItems ?? [] {
            dict[item.name] = item.value ?? ""
        }
        return dict
    }

    private static func parseVMess(_ link: String) throws -> Profile {
        let rest = String(link.dropFirst("vmess://".count))
        let b64Part = rest.split(separator: "#", maxSplits: 1).first.map(String.init) ?? ""
        let decoded = try decodeBase64(b64Part)
        guard let data = decoded.data(using: .utf8),
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ProfileError.message("Invalid VMess node link.")
        }
        let aid: Int
        if let i = json["aid"] as? Int {
            aid = i
        } else if let s = json["aid"] as? String, let i = Int(s) {
            aid = i
        } else {
            aid = 0
        }
        guard aid == 0 else {
            throw ProfileError.message("VMess profiles require alterId 0.")
        }
        let host = unbracket(json["add"] as? String)
        let port: Int
        if let p = json["port"] as? Int {
            port = p
        } else if let s = json["port"] as? String, let p = Int(s) {
            port = p
        } else {
            port = 0
        }
        guard let uuid = json["id"] as? String, !uuid.isEmpty else {
            throw ProfileError.message("Node credentials are missing.")
        }
        let net = (json["net"] as? String) ?? ""
        let transport = try normalizeTransport(net)
        let scy = orEmpty(json["scy"] as? String, "auto")
        let sec = orEmpty(json["tls"] as? String, "none")

        var stringified: [String: String] = [:]
        for (k, v) in json {
            if let s = v as? String {
                stringified[k] = s
            } else if let n = v as? NSNumber {
                stringified[k] = n.stringValue
            }
        }
        let streamObj = try buildStreamSettings(transport: transport, security: sec, params: stringified)
        let nodeObj: [String: Any] = [
            "protocol": "vmess",
            "settings": [
                "vnext": [
                    [
                        "address": host,
                        "port": port,
                        "users": [
                            [
                                "id": uuid,
                                "alterId": 0,
                                "security": scy
                            ]
                        ]
                    ]
                ]
            ],
            "streamSettings": streamObj
        ]
        let name = (json["ps"] as? String) ?? ""
        return try Profile(name: name, host: host, port: port, protocolType: "vmess", transport: transport, data: nodeObj)
    }

    private static func parseVlessOrTrojan(_ link: String, scheme: String) throws -> Profile {
        guard let comps = parseURLComponentsTolerant(link) else {
            throw ProfileError.message("Invalid \(scheme.uppercased()) link.")
        }
        var params = queryDict(from: comps)
        let transportRaw = params["type"] ?? "tcp"
        CustomPayload.normalizeQueryParams(&params, scheme: scheme, transport: transportRaw)
        let host = unbracket(comps.host)
        let port = comps.port ?? 0
        let userInfo = comps.user ?? ""
        guard !userInfo.isEmpty else {
            throw ProfileError.message("Node credentials are missing.")
        }
        let transport = try normalizeTransport(params["type"] ?? "")
        let isVless = (scheme == "vless")

        var userOrServer: [String: Any] = [:]
        if isVless {
            let enc = orEmpty(params["encryption"], "none")
            userOrServer["id"] = userInfo
            userOrServer["encryption"] = enc
            let flow = params["flow"] ?? ""
            if !flow.isEmpty && flow != "none" {
                userOrServer["flow"] = flow
            }
        } else {
            userOrServer["password"] = userInfo
        }

        var serverObj: [String: Any] = [
            "address": host,
            "port": port
        ]
        if isVless {
            serverObj["users"] = [userOrServer]
        } else {
            serverObj["password"] = userInfo
        }

        let secDefault = isVless ? "none" : "tls"
        let security = orEmpty(params["security"], secDefault).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let streamObj = try buildStreamSettings(transport: transport, security: security, params: params)
        if isVless && CustomPayload.isSupportedTransport(transport) {
            let pathValue = params["path"] ?? ""
            try CustomPayload.validate(
                transport: transport,
                security: security,
                tlsSettings: streamObj["tlsSettings"] as? [String: Any],
                host: params["host"] ?? "",
                path: pathValue
            )
        }

        let settingsObj: [String: Any] = isVless ? ["vnext": [serverObj]] : ["servers": [serverObj]]
        let nodeObj: [String: Any] = [
            "protocol": scheme,
            "settings": settingsObj,
            "streamSettings": streamObj
        ]
        return try Profile(
            name: comps.fragment ?? "",
            host: host,
            port: port,
            protocolType: scheme,
            transport: transport,
            data: nodeObj
        )
    }

    private static func parseShadowsocks(_ link: String) throws -> Profile {
        let fullComps = parseURLComponentsTolerant(link)
        let fragment = fullComps?.fragment ?? ""

        let afterScheme = String(link.dropFirst("ss://".count))
        var body = afterScheme.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        guard !body.contains("?") else {
            throw ProfileError.message("Shadowsocks plugins are unsupported.")
        }
        if body.hasSuffix("/") {
            body = String(body.dropLast())
        }
        if !body.contains("@") {
            body = try decodeBase64(body)
        }
        guard let atIdx = body.lastIndex(of: "@") else {
            throw ProfileError.message("Invalid Shadowsocks credentials.")
        }
        var creds = String(body[..<atIdx]).removingPercentEncoding ?? String(body[..<atIdx])
        if !creds.contains(":") {
            creds = try decodeBase64(creds)
        }
        guard let colonIdx = creds.firstIndex(of: ":") else {
            throw ProfileError.message("Shadowsocks method or password is missing.")
        }
        let method = String(creds[..<colonIdx])
        let password = String(creds[creds.index(after: colonIdx)...])
        guard !method.isEmpty, !password.isEmpty else {
            throw ProfileError.message("Shadowsocks method or password is missing.")
        }

        let hostPart = "ss://" + String(body[body.index(after: atIdx)...])
        guard let hostComps = URLComponents(string: hostPart) else {
            throw ProfileError.message("Invalid Shadowsocks host.")
        }
        let host = unbracket(hostComps.host)
        let port = hostComps.port ?? 0

        let nodeObj: [String: Any] = [
            "protocol": "shadowsocks",
            "settings": [
                "servers": [
                    [
                        "address": host,
                        "port": port,
                        "method": method,
                        "password": password
                    ]
                ]
            ]
        ]
        return try Profile(
            name: fragment,
            host: host,
            port: port,
            protocolType: "shadowsocks",
            transport: "TCP",
            data: nodeObj
        )
    }

    private static func parseHysteria2(_ link: String) throws -> Profile {
        guard let comps = parseURLComponentsTolerant(link) else {
            throw ProfileError.message("Invalid Hysteria2 link.")
        }
        let params = queryDict(from: comps)
        let host = unbracket(comps.host)
        let port = comps.port ?? 443
        let auth = comps.user ?? ""
        guard !host.isEmpty, !auth.isEmpty else {
            throw ProfileError.message("Hysteria2 requires a server and authentication.")
        }
        if params["mport"] != nil {
            throw ProfileError.message("Import port-hopping profiles as custom Xray JSON.")
        }
        let sni = orEmpty(params["sni"], host)
        var tlsSettings: [String: Any] = ["serverName": sni]
        let pin = params["pinSHA256"] ?? ""
        if !pin.isEmpty {
            tlsSettings["pinnedPeerCertSha256"] = pin
        }
        if truthy(params["insecure"]) && pin.isEmpty {
            throw ProfileError.message("Hysteria2 requires certificate verification or a certificate pin.")
        }
        let alpn = params["alpn"] ?? ""
        if !alpn.isEmpty {
            tlsSettings["alpn"] = alpn.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        }

        var streamSettings: [String: Any] = [
            "network": "hysteria",
            "security": "tls",
            "tlsSettings": tlsSettings,
            "hysteriaSettings": [
                "version": 2,
                "auth": auth
            ]
        ]

        let obfs = params["obfs"] ?? ""
        if !obfs.isEmpty && obfs.caseInsensitiveCompare("none") != .orderedSame {
            let obfsLower = obfs.lowercased()
            guard obfsLower == "salamander" || obfsLower == "gecko" else {
                throw ProfileError.message("Unsupported Hysteria2 obfuscation.")
            }
            let obfsPass = params["obfs-password"] ?? ""
            guard !obfsPass.isEmpty else {
                throw ProfileError.message("Hysteria2 obfuscation needs a password.")
            }
            var obfsSettings: [String: Any] = ["password": obfsPass]
            if obfsLower == "gecko" {
                let minPkt = orEmpty(params["minPacketSize"], "512")
                let maxPkt = orEmpty(params["maxPacketSize"], "1200")
                obfsSettings["packetSize"] = "\(minPkt)-\(maxPkt)"
            }
            streamSettings["finalmask"] = [
                "udp": [
                    [
                        "type": obfs,
                        "settings": obfsSettings
                    ]
                ]
            ]
        }

        let nodeObj: [String: Any] = [
            "protocol": "hysteria",
            "settings": [
                "version": 2,
                "address": host,
                "port": port
            ],
            "streamSettings": streamSettings,
            "_shareLink": link
        ]
        return try Profile(
            name: comps.fragment ?? "",
            host: host,
            port: port,
            protocolType: "hysteria2",
            transport: "QUIC",
            data: nodeObj
        )
    }

    private static func parseWireGuard(_ link: String) throws -> Profile {
        guard let comps = parseURLComponentsTolerant(link) else {
            throw ProfileError.message("Invalid WireGuard link.")
        }
        let params = queryDict(from: comps)
        let host = unbracket(comps.host)
        let port = comps.port ?? 0
        let secretKey = comps.user ?? ""
        let pubKey = (params["publickey"] ?? "").replacingOccurrences(of: " ", with: "+")
        let addrRaw = params["address"] ?? ""
        guard !host.isEmpty, port >= 1, !secretKey.isEmpty, !pubKey.isEmpty, !addrRaw.isEmpty else {
            throw ProfileError.message("WireGuard requires an endpoint, both keys and a local address.")
        }

        let endpointHost = host.contains(":") ? "[\(host)]" : host
        var peer: [String: Any] = [
            "endpoint": "\(endpointHost):\(port)",
            "publicKey": pubKey
        ]
        let psk = (params["presharedkey"] ?? "").replacingOccurrences(of: " ", with: "+")
        if !psk.isEmpty {
            peer["preSharedKey"] = psk
        }

        let addresses = addrRaw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var wgSettings: [String: Any] = [
            "secretKey": secretKey,
            "address": addresses,
            "noKernelTun": true,
            "peers": [peer]
        ]

        if let mtuStr = params["mtu"], !mtuStr.isEmpty, let mtu = Int(mtuStr) {
            wgSettings["mtu"] = mtu
        }
        if let resStr = params["reserved"], !resStr.isEmpty {
            let parts = resStr.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard parts.count == 3 else {
                throw ProfileError.message("WireGuard uses three reserved bytes.")
            }
            var bytes: [Int] = []
            for p in parts {
                guard let v = Int(p), (0...255).contains(v) else {
                    throw ProfileError.message("Invalid WireGuard reserved bytes.")
                }
                bytes.append(v)
            }
            wgSettings["reserved"] = bytes
        }
        if let dnsStr = params["dns"], !dnsStr.isEmpty {
            wgSettings["remoteDNS"] = dnsStr.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        }

        var nodeObj: [String: Any] = [
            "protocol": "wireguard",
            "settings": wgSettings,
            "_shareLink": link
        ]
        let fm = orEmpty(params["fm"], orEmpty(params["finalmask"], params["finalMask"] ?? ""))
        if !fm.isEmpty, let fmData = fm.data(using: .utf8),
           let fmObj = try? JSONSerialization.jsonObject(with: fmData) {
            nodeObj["streamSettings"] = ["finalmask": fmObj]
        }

        return try Profile(
            name: comps.fragment ?? "",
            host: host,
            port: port,
            protocolType: "wireguard",
            transport: "UDP",
            data: nodeObj
        )
    }

    private static func buildStreamSettings(transport: String, security: String, params: [String: String]) throws -> [String: Any] {
        if truthy(params["allowInsecure"]) || truthy(params["insecure"]) {
            throw ProfileError.message("This node disables TLS certificate verification.")
        }
        var stream: [String: Any] = [
            "network": transport,
            "security": security
        ]
        let sni = orEmpty(params["sni"], params["serverName"] ?? "")
        let fp = params["fp"] ?? ""

        switch security {
        case "none":
            break
        case "tls":
            var tlsObj: [String: Any] = [:]
            if !sni.isEmpty { tlsObj["serverName"] = sni }
            if !fp.isEmpty { tlsObj["fingerprint"] = fp }
            let alpn = params["alpn"] ?? ""
            if !alpn.isEmpty {
                tlsObj["alpn"] = alpn.split(separator: ",").map(String.init)
            }
            stream["tlsSettings"] = tlsObj
        case "reality":
            let pbk = params["pbk"] ?? ""
            guard !pbk.isEmpty, !sni.isEmpty else {
                throw ProfileError.message("REALITY requires a server name and public key.")
            }
            var realityObj: [String: Any] = [
                "serverName": sni,
                "password": pbk,
                "fingerprint": orEmpty(fp, "chrome"),
                "shortId": params["sid"] ?? "",
                "spiderX": orEmpty(params["spx"], "/")
            ]
            if let pqv = params["pqv"], !pqv.isEmpty {
                realityObj["mldsa65Verify"] = pqv
            }
            stream["realitySettings"] = realityObj
        default:
            throw ProfileError.message("Unsupported security setting.")
        }

        let hostVal = params["host"] ?? ""
        let pathVal = orEmpty(params["path"], "/")

        switch transport {
        case "ws":
            stream["wsSettings"] = ["path": pathVal, "host": hostVal]
        case "httpupgrade":
            stream["httpupgradeSettings"] = ["path": pathVal, "host": hostVal]
        case "grpc":
            let svc = orEmpty(params["serviceName"], params["path"] ?? "")
            let multiMode = (params["mode"] == "multi")
            stream["grpcSettings"] = [
                "serviceName": svc,
                "multiMode": multiMode,
                "authority": params["authority"] ?? ""
            ]
        case "xhttp":
            stream["xhttpSettings"] = [
                "path": pathVal,
                "host": hostVal,
                "mode": orEmpty(params["mode"], "auto")
            ]
        default:
            let headerType = params["headerType"] ?? ""
            if !headerType.isEmpty && headerType != "none" {
                throw ProfileError.message("Unsupported TCP header type.")
            }
        }
        return stream
    }

    // MARK: - Editor Conversion & Share Link

    static func fromEditor(_ fields: EditorFields) throws -> Profile {
        let host = unbracket(fields.host.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !host.isEmpty,
              host.range(of: #".*[\s/?#@].*"#, options: .regularExpression) == nil else {
            throw ProfileError.message("Enter a server hostname or IP address.")
        }
        let port = Int(fields.port.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        guard (1...65535).contains(port) else {
            throw ProfileError.message("Enter a port from 1 to 65535.")
        }
        let name = fields.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let proto = fields.protocolType

        var result: Profile
        if proto == "ssh" {
            result = try ssh(name: name, host: host, port: port, username: fields.username, pin: fields.pin)
            result.country = countryCode(fields.country)
            return result
        }

        var serverObj: [String: Any] = [
            "address": host,
            "port": port
        ]
        let isVlessOrVmess = (proto == "vless" || proto == "vmess")
        if isVlessOrVmess {
            let uuid = fields.uuid.trimmingCharacters(in: .whitespacesAndNewlines)
            let isUuid = uuid.range(of: #"(?i)^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$"#, options: .regularExpression) != nil
            if !isUuid {
                guard !uuid.isEmpty, uuid.utf8.count <= 30 else {
                    throw ProfileError.message("Enter a UUID or an Xray custom ID of up to 30 bytes.")
                }
            }
            var userObj: [String: Any] = ["id": uuid]
            if proto == "vless" {
                let enc = fields.encryption.trimmingCharacters(in: .whitespacesAndNewlines)
                userObj["encryption"] = enc.isEmpty ? "none" : enc
                let flow = fields.flow.trimmingCharacters(in: .whitespacesAndNewlines)
                if !flow.isEmpty && flow != "none" {
                    userObj["flow"] = flow
                }
            } else {
                userObj["alterId"] = 0
                userObj["security"] = fields.cipher.isEmpty ? "auto" : fields.cipher
            }
            serverObj["users"] = [userObj]
        } else {
            guard !fields.password.isEmpty else {
                throw ProfileError.message("Enter the server password.")
            }
            serverObj["password"] = fields.password
        }

        if proto == "shadowsocks" {
            let method = fields.method.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !method.isEmpty else {
                throw ProfileError.message("Enter the Shadowsocks cipher.")
            }
            serverObj["method"] = method
            let nodeObj: [String: Any] = [
                "protocol": "shadowsocks",
                "settings": ["servers": [serverObj]]
            ]
            result = try Profile(name: name, host: host, port: port, protocolType: proto, transport: "TCP", data: nodeObj, country: fields.country)
            return result
        }

        let transport = try normalizeTransport(fields.transport)
        let security = fields.security.isEmpty ? "none" : fields.security
        let streamParams: [String: String] = [
            "host": fields.httpHost.trimmingCharacters(in: .whitespacesAndNewlines),
            "path": transport == "grpc" ? "" : fields.path,
            "serviceName": fields.serviceName,
            "authority": fields.authority.trimmingCharacters(in: .whitespacesAndNewlines),
            "mode": transport == "grpc" ? fields.grpcMode : fields.xhttpMode,
            "sni": fields.sni.trimmingCharacters(in: .whitespacesAndNewlines),
            "fp": fields.fp.trimmingCharacters(in: .whitespacesAndNewlines),
            "alpn": fields.alpn.replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression),
            "pbk": fields.pbk.trimmingCharacters(in: .whitespacesAndNewlines),
            "sid": fields.sid.trimmingCharacters(in: .whitespacesAndNewlines),
            "spx": fields.spx,
            "pqv": fields.pqv.trimmingCharacters(in: .whitespacesAndNewlines)
        ]
        let streamObj = try buildStreamSettings(transport: transport, security: security, params: streamParams)
        if proto == "vless" && CustomPayload.isSupportedTransport(transport) {
            let pathValue = streamParams["path"] ?? ""
            try CustomPayload.validate(
                transport: transport,
                security: security,
                tlsSettings: streamObj["tlsSettings"] as? [String: Any],
                host: streamParams["host"] ?? "",
                path: pathValue
            )
        }
        let settingsKey = isVlessOrVmess ? "vnext" : "servers"
        let nodeObj: [String: Any] = [
            "protocol": proto,
            "settings": [settingsKey: [serverObj]],
            "streamSettings": streamObj
        ]
        return try Profile(name: name, host: host, port: port, protocolType: proto, transport: transport, data: nodeObj, country: fields.country)
    }

    func editorFields() -> EditorFields {
        var f = EditorFields()
        f.name = name
        f.country = country
        f.host = host
        f.port = String(port)
        f.protocolType = protocolType
        f.transport = (isSsh || protocolType == "shadowsocks") ? "raw" : transport

        let data = dataDictionary()
        if isSsh {
            f.username = data["username"] as? String ?? ""
            f.pin = data["fingerprint"] as? String ?? ""
            return f
        }

        let isVlessOrVmess = (protocolType == "vless" || protocolType == "vmess")
        if let settings = data["settings"] as? [String: Any],
           let list = settings[isVlessOrVmess ? "vnext" : "servers"] as? [[String: Any]],
           let first = list.first {
            let entry: [String: Any]
            if isVlessOrVmess, let users = first["users"] as? [[String: Any]], let u = users.first {
                entry = u
                f.uuid = u["id"] as? String ?? ""
            } else {
                entry = first
                f.password = first["password"] as? String ?? ""
            }
            f.method = entry["method"] as? String ?? ""
            f.encryption = entry["encryption"] as? String ?? "none"
            f.flow = entry["flow"] as? String ?? ""
            if protocolType == "vmess" {
                f.cipher = entry["security"] as? String ?? "auto"
            }
        }

        if let stream = data["streamSettings"] as? [String: Any] {
            f.security = stream["security"] as? String ?? "none"
            if let tSettings = stream["\(transport)Settings"] as? [String: Any] {
                let directHost = tSettings["host"] as? String ?? ""
                let headerHost = (tSettings["headers"] as? [String: Any])?["Host"] as? String ?? ""
                f.httpHost = directHost.isEmpty ? headerHost : directHost
                f.path = tSettings["path"] as? String ?? ""
                f.serviceName = tSettings["serviceName"] as? String ?? ""
                f.authority = tSettings["authority"] as? String ?? ""
                f.xhttpMode = tSettings["mode"] as? String ?? "auto"
                f.grpcMode = (tSettings["multiMode"] as? Bool ?? false) ? "multi" : "single"
            }
            if let tls = stream["tlsSettings"] as? [String: Any] {
                f.sni = tls["serverName"] as? String ?? ""
                f.fp = tls["fingerprint"] as? String ?? ""
                if let alpn = tls["alpn"] as? [String] {
                    f.alpn = alpn.joined(separator: ",")
                }
            }
            if let reality = stream["realitySettings"] as? [String: Any] {
                f.sni = reality["serverName"] as? String ?? ""
                f.fp = reality["fingerprint"] as? String ?? ""
                f.pbk = reality["password"] as? String ?? ""
                f.sid = reality["shortId"] as? String ?? ""
                f.spx = reality["spiderX"] as? String ?? ""
                f.pqv = reality["mldsa65Verify"] as? String ?? ""
            }
        }
        return f
    }

    func shareLink() throws -> String {
        if !originalLink.isEmpty { return originalLink }
        let data = dataDictionary()
        if isLinkOnly, let saved = data["_shareLink"] as? String {
            return saved
        }
        if isCustom {
            let pretty = try JSONSerialization.data(withJSONObject: data, options: [.prettyPrinted, .sortedKeys])
            return String(data: pretty, encoding: .utf8) ?? dataJSON
        }

        let f = editorFields()
        let formattedHost = (host.contains(":") && !host.hasPrefix("[")) ? "[\(host)]" : host
        let hostPort = "\(formattedHost):\(port)"

        if protocolType == "shadowsocks" {
            let raw = "\(f.method):\(f.password)"
            let b64 = Self.encodeBase64URL(raw)
            let frag = name.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? name
            return "ss://\(b64)@\(hostPort)#\(frag)"
        }

        if protocolType == "vmess" {
            var vmessObj: [String: String] = [
                "v": "2",
                "ps": name,
                "add": host,
                "port": String(port),
                "id": f.uuid,
                "aid": "0",
                "scy": f.cipher.isEmpty ? "auto" : f.cipher,
                "net": transport == "raw" ? "tcp" : transport,
                "type": "none",
                "tls": f.security.isEmpty ? "none" : f.security,
                "host": f.httpHost,
                "path": f.path
            ]
            if !f.sni.isEmpty { vmessObj["sni"] = f.sni }
            if !f.fp.isEmpty { vmessObj["fp"] = f.fp }
            if !f.alpn.isEmpty { vmessObj["alpn"] = f.alpn }
            if !f.pbk.isEmpty { vmessObj["pbk"] = f.pbk }
            if !f.sid.isEmpty { vmessObj["sid"] = f.sid }
            if !f.spx.isEmpty { vmessObj["spx"] = f.spx }
            if !f.pqv.isEmpty { vmessObj["pqv"] = f.pqv }
            if !f.serviceName.isEmpty { vmessObj["serviceName"] = f.serviceName }
            if !f.authority.isEmpty { vmessObj["authority"] = f.authority }
            if transport == "grpc" {
                vmessObj["mode"] = f.grpcMode
                vmessObj["path"] = f.serviceName
            } else if transport == "xhttp" {
                vmessObj["mode"] = f.xhttpMode
            }
            let encoded = try JSONSerialization.data(withJSONObject: vmessObj, options: [.sortedKeys])
            return "vmess://\(encoded.base64EncodedString())"
        }

        if protocolType == "vless" || protocolType == "trojan" {
            var comps = URLComponents()
            comps.scheme = protocolType
            comps.user = (protocolType == "vless") ? f.uuid : f.password
            comps.host = host
            comps.port = port
            var items: [URLQueryItem] = [
                URLQueryItem(name: "type", value: transport == "raw" ? "tcp" : transport)
            ]
            let pairs: [(String, String)] = [
                ("security", f.security),
                ("encryption", f.encryption),
                ("flow", f.flow),
                ("sni", f.sni),
                ("fp", f.fp),
                ("alpn", f.alpn),
                ("pbk", f.pbk),
                ("sid", f.sid),
                ("spx", f.spx),
                ("pqv", f.pqv),
                ("serviceName", f.serviceName),
                ("authority", f.authority),
                ("path", f.path),
                ("host", f.httpHost)
            ]
            for (k, v) in pairs where !v.isEmpty {
                items.append(URLQueryItem(name: k, value: v))
            }
            if transport == "grpc" {
                items.append(URLQueryItem(name: "mode", value: f.grpcMode))
            } else if transport == "xhttp" {
                items.append(URLQueryItem(name: "mode", value: f.xhttpMode))
            }
            comps.queryItems = items
            comps.fragment = name
            return comps.string ?? hostPort
        }

        let encoded = try JSONEncoder().encode(f)
        let rawStr = String(data: encoded, encoding: .utf8) ?? "{}"
        return "lanunvpn://node/\(Self.encodeBase64URL(rawStr))"
    }
}

enum LanunXrayConfig {
    static func extractOutboundHosts(from profile: Profile) -> [String] {
        var hosts: [String] = []
        func appendHost(_ raw: String?) {
            let trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let clean = trimmed.hasPrefix("[") && trimmed.hasSuffix("]") && trimmed.count >= 2
                ? String(trimmed.dropFirst().dropLast())
                : trimmed
            guard !clean.isEmpty,
                  clean.caseInsensitiveCompare("localhost") != .orderedSame,
                  clean != "127.0.0.1",
                  clean != "::1",
                  !hosts.contains(clean) else {
                return
            }
            hosts.append(clean)
        }

        if !profile.isCustom {
            appendHost(profile.host)
            return hosts
        }

        let root = profile.dataDictionary()
        guard let outbounds = root["outbounds"] as? [[String: Any]] else {
            appendHost(profile.host)
            return hosts
        }
        for outbound in outbounds {
            guard let settings = outbound["settings"] as? [String: Any] else { continue }
            if let vnext = settings["vnext"] as? [[String: Any]] {
                for entry in vnext {
                    appendHost(entry["address"] as? String)
                }
            }
            if let servers = settings["servers"] as? [[String: Any]] {
                for entry in servers {
                    appendHost(entry["address"] as? String)
                }
            }
            if let directAddr = settings["address"] as? String {
                appendHost(directAddr)
            }
        }
        return hosts
    }

    static func build(
        profile: Profile,
        socksPort: Int,
        socksPassword: String,
        vpnDns: String = "1.1.1.1",
        resolvedAddress: String? = nil,
        resolvedHosts: [String: String] = [:]
    ) throws -> String {
        let trimmedDns = vpnDns.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanDns = trimmedDns.isEmpty ? "1.1.1.1" : trimmedDns
        let tcpPrimaryDns = (cleanDns.contains(":") && !cleanDns.hasPrefix("["))
            ? "tcp://[\(cleanDns)]"
            : "tcp://\(cleanDns)"
        var dnsServers: [String] = [tcpPrimaryDns]
        if cleanDns != "1.1.1.1" {
            dnsServers.append("tcp://1.1.1.1")
        }
        dnsServers.append("tcp://8.8.8.8")

        let dnsConfig: [String: Any] = [
            "servers": dnsServers,
            "queryStrategy": "UseIP"
        ]
        let dnsRule: [String: Any] = [
            "type": "field",
            "inboundTag": ["lanun-in"],
            "network": "udp",
            "port": "53",
            "outboundTag": "dns-out"
        ]
        let dnsOutbound: [String: Any] = [
            "tag": "dns-out",
            "protocol": "dns"
        ]

        let inbound: [String: Any] = [
            "tag": "lanun-in",
            "listen": "127.0.0.1",
            "port": socksPort,
            "protocol": "socks",
            "settings": [
                "auth": "password",
                "accounts": [
                    ["user": "lanun", "pass": socksPassword]
                ],
                "udp": true,
                "ip": "127.0.0.1"
            ],
            "sniffing": [
                "enabled": true,
                "routeOnly": true,
                "destOverride": ["http", "tls", "quic"]
            ]
        ]

        var hostMap: [String: String] = [:]
        for (k, v) in resolvedHosts {
            let ck = k.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let cv = v.trimmingCharacters(in: .whitespacesAndNewlines)
            if !ck.isEmpty && !cv.isEmpty {
                hostMap[ck] = cv
            }
        }
        let dialIP = resolvedAddress?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !dialIP.isEmpty {
            let cleanHost = profile.host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !cleanHost.isEmpty && hostMap[cleanHost] == nil {
                hostMap[cleanHost] = dialIP
            }
        }

        var root: [String: Any]
        if profile.isCustom {
            root = profile.dataDictionary()
            root["inbounds"] = [inbound]
            root["log"] = ["loglevel": "error"]

            var outbounds = (root["outbounds"] as? [[String: Any]]) ?? []
            if !hostMap.isEmpty {
                outbounds = outbounds.map { applyingResolvedHosts(hostMap, to: $0) }
            }
            if root["dns"] == nil {
                root["dns"] = dnsConfig
                let hasDnsOut = outbounds.contains { ($0["tag"] as? String) == "dns-out" }
                if !hasDnsOut {
                    outbounds.append(dnsOutbound)
                }
                var routing = (root["routing"] as? [String: Any]) ?? ["domainStrategy": "AsIs"]
                var rules = (routing["rules"] as? [[String: Any]]) ?? []
                rules.insert(dnsRule, at: 0)
                routing["rules"] = rules
                root["routing"] = routing
            }
            root["outbounds"] = outbounds
        } else {
            var outbound = profile.dataDictionary()
            outbound.removeValue(forKey: "_shareLink")
            if var stream = outbound["streamSettings"] as? [String: Any],
               var tls = stream["tlsSettings"] as? [String: Any] {
                tls.removeValue(forKey: "allowInsecure")
                stream["tlsSettings"] = tls
                outbound["streamSettings"] = stream
            }
            outbound["tag"] = "proxy"
            if !hostMap.isEmpty {
                outbound = applyingResolvedHosts(hostMap, to: outbound)
            } else if !dialIP.isEmpty {
                outbound = applyingResolvedAddress(dialIP, to: outbound)
            }
            root = [
                "log": ["loglevel": "error"],
                "dns": dnsConfig,
                "routing": [
                    "domainStrategy": "AsIs",
                    "rules": [dnsRule]
                ],
                "inbounds": [inbound],
                "outbounds": [outbound, dnsOutbound]
            ]
        }
        let data = try JSONSerialization.data(withJSONObject: root, options: [])
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    private static func applyingResolvedHosts(_ hostMap: [String: String], to outbound: [String: Any]) -> [String: Any] {
        guard let settings = outbound["settings"] as? [String: Any] else {
            return outbound
        }
        var originalAddr = ""
        var dialIP = ""

        if let vnext = settings["vnext"] as? [[String: Any]], let first = vnext.first {
            originalAddr = (first["address"] as? String) ?? ""
        } else if let servers = settings["servers"] as? [[String: Any]], let first = servers.first {
            originalAddr = (first["address"] as? String) ?? ""
        } else if let addr = settings["address"] as? String {
            originalAddr = addr
        }

        let trimmed = originalAddr.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lookupKey = trimmed.hasPrefix("[") && trimmed.hasSuffix("]") && trimmed.count >= 2
            ? String(trimmed.dropFirst().dropLast())
            : trimmed
        if let mapped = hostMap[lookupKey], !mapped.isEmpty {
            dialIP = mapped
        }
        guard !dialIP.isEmpty else {
            return outbound
        }
        return applyingResolvedAddress(dialIP, to: outbound)
    }

    private static func applyingResolvedAddress(_ dialIP: String, to outbound: [String: Any]) -> [String: Any] {
        var out = outbound
        var originalAddr = ""

        if var settings = out["settings"] as? [String: Any] {
            if var vnext = settings["vnext"] as? [[String: Any]], !vnext.isEmpty {
                originalAddr = (vnext[0]["address"] as? String) ?? ""
                if !originalAddr.isEmpty && originalAddr != dialIP {
                    vnext[0]["address"] = dialIP
                    settings["vnext"] = vnext
                    out["settings"] = settings
                }
            } else if var servers = settings["servers"] as? [[String: Any]], !servers.isEmpty {
                originalAddr = (servers[0]["address"] as? String) ?? ""
                if !originalAddr.isEmpty && originalAddr != dialIP {
                    servers[0]["address"] = dialIP
                    settings["servers"] = servers
                    out["settings"] = settings
                }
            } else if let addr = settings["address"] as? String {
                originalAddr = addr
                if !originalAddr.isEmpty && originalAddr != dialIP {
                    settings["address"] = dialIP
                    out["settings"] = settings
                }
            }
        }

        guard !originalAddr.isEmpty && originalAddr != dialIP,
              var stream = out["streamSettings"] as? [String: Any] else {
            return out
        }

        let sec = (stream["security"] as? String ?? "").lowercased()
        if sec == "tls" {
            var tls = (stream["tlsSettings"] as? [String: Any]) ?? [:]
            if ((tls["serverName"] as? String) ?? "").isEmpty {
                tls["serverName"] = originalAddr
                stream["tlsSettings"] = tls
            }
        }

        let net = (stream["network"] as? String ?? "").lowercased()
        if net == "ws" || net == "httpupgrade" || net == "xhttp" {
            let key = "\(net)Settings"
            var tSettings = (stream[key] as? [String: Any]) ?? [:]
            let curHost = (tSettings["host"] as? String) ?? ""
            let hdrHost = ((tSettings["headers"] as? [String: Any])?["Host"] as? String) ?? ""
            if curHost.isEmpty && hdrHost.isEmpty {
                tSettings["host"] = originalAddr
                stream[key] = tSettings
            }
        }

        out["streamSettings"] = stream
        return out
    }

    static func tunnelYAML(socksPort: Int, socksPassword: String, isSsh: Bool) -> String {
        var yaml = """
        tunnel:
          mtu: 1500
          ipv4: 198.18.0.1
          ipv6: 'fd00:198:18::1'
        socks5:
          address: '127.0.0.1'
          port: \(socksPort)
          username: 'lanun'
          password: '\(socksPassword)'
          udp: 'udp'
        misc:
          task-stack-size: 86016
          log-level: error
        """
        if isSsh {
            yaml += """
            \nmapdns:
              address: 198.18.0.2
              port: 53
              network: 198.19.0.0
              netmask: 255.255.0.0
              cache-size: 4096
            """
        }
        return yaml
    }

    static func friendlyStartupError(_ raw: String) -> String {
        if raw.contains("vless without TLS or other encryption is prohibited") {
            return "This VLESS transport requires TLS, REALITY, or VLESS encryption for public servers."
        }
        if raw.localizedCaseInsensitiveContains("failed to build TLS config") {
            return "Xray rejected the TLS settings. Check the node link with your provider."
        }
        if raw.localizedCaseInsensitiveContains("failed to build REALITY config") {
            return "Xray rejected the REALITY settings. Check the node link with your provider."
        }
        if raw.contains("address already in use") {
            return "Xray's local listener port was busy. Tap Connect to retry."
        }
        return raw.isEmpty ? "The VPN engine could not start." : raw
    }
}
