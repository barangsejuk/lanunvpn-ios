import Foundation

enum CustomPayload {
    static let maxLength = 32768
    static let maxRequests = 8
    static let allowedTLSKeys: Set<String> = ["serverName", "alpn", "fingerprint", "allowInsecure"]

    private static let customTokenPattern = #"(?i)\[(crlf|split|host)\]|[\r\n]"#
    private static let requestLinePattern = #"^[A-Za-z0-9!#$%&'*+.^_`|~-]+ [^\s]+ HTTP/1\.[01]$"#
    private static let headerLinePattern = #"^[A-Za-z0-9!#$%&'*+.^_`|~-]+:.*$"#
    private static let invalidHostPattern = #"[\s\[\]]"#

    static func isSupported(protocol proto: String, transport: String) -> Bool {
        proto.lowercased() == "vless" && isSupportedTransport(transport)
    }

    static func isSupportedTransport(_ transport: String) -> Bool {
        let net = transport.lowercased()
        return net == "ws" || net == "httpupgrade"
    }

    static func isCustom(_ value: String) -> Bool {
        guard !value.isEmpty else { return false }
        if value.range(of: customTokenPattern, options: .regularExpression) != nil {
            return true
        }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.range(of: requestLinePattern, options: .regularExpression) != nil
    }

    static func defaultTemplate(forPath rawPath: String) -> String {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let path: String
        if trimmed.isEmpty {
            path = "/"
        } else if trimmed.hasPrefix("/") {
            path = trimmed
        } else {
            path = "/" + trimmed
        }
        return "GET \(path) HTTP/1.1[crlf]Host: [host][crlf]Connection: Upgrade[crlf]Upgrade: websocket[crlf][crlf]"
    }

    static func normalizeQueryParams(_ params: inout [String: String], scheme: String, transport: String) {
        let proto = scheme.lowercased()
        guard proto == "vless" || proto == "trojan", isSupportedTransport(transport) else { return }
        let path = params["path"] ?? ""
        let payload = params["payload"] ?? ""
        if !isCustom(path) && isCustom(payload) {
            params["path"] = payload
        }
    }

    static func validate(
        transport: String,
        security: String,
        tlsSettings: [String: Any]?,
        host: String,
        path: String
    ) throws {
        guard isCustom(path) else { return }
        let net = transport.lowercased()
        guard isSupportedTransport(net) else {
            throw ProfileError.message("Custom payloads require WebSocket or HTTPUpgrade transport.")
        }
        let sec = security.lowercased()
        guard sec.isEmpty || sec == "none" || sec == "tls" else {
            throw ProfileError.message("Custom payloads require standard TLS or no TLS.")
        }
        if let tlsSettings {
            for key in tlsSettings.keys where !allowedTLSKeys.contains(key) {
                throw ProfileError.message("Additional TLS settings are unsupported for custom payloads.")
            }
        }
        let testHost = host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "example.test"
            : host.trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try buildPreview(template: path, host: testHost, isWS: net == "ws")
    }

    @discardableResult
    static func buildPreview(template: String, host: String, isWS: Bool) throws -> [String] {
        guard !template.isEmpty else {
            throw ProfileError.message("Check the payload.")
        }
        guard template.count <= maxLength,
              !template.contains("\0"),
              host.range(of: invalidHostPattern, options: .regularExpression) == nil else {
            throw ProfileError.message("Check the host and payload length.")
        }

        var normalized = template
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\n", with: "\r\n")

        normalized = replaceCaseInsensitive(normalized, pattern: #"\[crlf\]"#, with: "\r\n")
        normalized = replaceCaseInsensitive(normalized, pattern: #"\[host\]"#, with: host)
        normalized = replaceCaseInsensitive(normalized, pattern: #"\[split\]"#, with: "\0")

        let plain = normalized.replacingOccurrences(of: "\0", with: "")
        var sections = plain.components(separatedBy: "\r\n\r\n")
        if sections.count > 1 && sections.last == "" {
            sections.removeLast()
        }
        guard !sections.isEmpty else {
            throw ProfileError.message("Check the payload.")
        }
        guard sections.count <= maxRequests else {
            throw ProfileError.message("Too many requests in the payload.")
        }

        var lastHeaders = Set<String>()
        for section in sections {
            if section.isEmpty {
                throw ProfileError.message("Check the HTTP header format.")
            }
            let lines = section.components(separatedBy: "\r\n")
            guard let first = lines.first,
                  first.range(of: requestLinePattern, options: .regularExpression) != nil else {
                throw ProfileError.message("Check the HTTP method and path in the payload.")
            }
            var hdrs = Set<String>()
            for line in lines.dropFirst() {
                guard line.range(of: headerLinePattern, options: .regularExpression) != nil else {
                    throw ProfileError.message("Check the HTTP header format.")
                }
                if let colon = line.firstIndex(of: ":") {
                    hdrs.insert(line[..<colon].trimmingCharacters(in: .whitespaces).lowercased())
                }
            }
            lastHeaders = hdrs
        }

        var extra: [String] = []
        if !lastHeaders.contains("host") && !host.isEmpty {
            extra.append("Host: \(host)")
        }
        if !lastHeaders.contains("upgrade") {
            extra.append("Upgrade: websocket")
        }
        if !lastHeaders.contains("connection") {
            extra.append("Connection: Upgrade")
        }
        if isWS && !lastHeaders.contains("sec-websocket-version") {
            extra.append("Sec-WebSocket-Version: 13")
        }

        var built = normalized
        if !extra.isEmpty {
            let block = extra.joined(separator: "\r\n")
            if built.hasSuffix("\r\n\r\n") {
                built = String(built.dropLast(4)) + "\r\n" + block + "\r\n\r\n"
            } else if built.hasSuffix("\r\n") {
                built += block + "\r\n\r\n"
            } else {
                built += "\r\n" + block + "\r\n\r\n"
            }
        } else if !built.hasSuffix("\r\n\r\n") {
            built += built.hasSuffix("\r\n") ? "\r\n" : "\r\n\r\n"
        }

        guard built.replacingOccurrences(of: "\0", with: "").count <= maxLength else {
            throw ProfileError.message("Check the host and payload length.")
        }

        let chunks = built.components(separatedBy: "\0").filter { !$0.isEmpty }
        guard !chunks.isEmpty else {
            throw ProfileError.message("Check the payload.")
        }
        return chunks
    }

    private static func replaceCaseInsensitive(_ input: String, pattern: String, with replacement: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return input
        }
        let escaped = NSRegularExpression.escapedTemplate(for: replacement)
        let range = NSRange(input.startIndex..., in: input)
        return regex.stringByReplacingMatches(in: input, options: [], range: range, withTemplate: escaped)
    }
}

extension Profile {
    var supportsAutoSwitchFallback: Bool {
        !isSsh
    }

    var fallbackSummaryLabel: String {
        "\(protocolType.uppercased()) · \(transport.uppercased())"
    }

    var usesCustomPayload: Bool {
        CustomPayload.isSupported(protocol: protocolType, transport: transport) &&
            CustomPayload.isCustom(editorFields().path)
    }
}
