import Foundation

enum NodeTransfers {
    private static let maxBytes = 1_048_576
    private static let maxRedirects = 4

    private final class RedirectGuard: NSObject, URLSessionTaskDelegate {
        var redirectCount = 0

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            redirectCount += 1
            guard redirectCount <= maxRedirects,
                  let target = request.url,
                  target.scheme?.lowercased() == "https",
                  !(target.host?.isEmpty ?? true),
                  target.user == nil,
                  target.password == nil else {
                completionHandler(nil)
                return
            }
            var next = request
            next.setValue("LanunVPN/3.0.0", forHTTPHeaderField: "User-Agent")
            completionHandler(next)
        }
    }

    static func downloadSubscription(urlString: String) async throws -> [Profile] {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              url.scheme?.lowercased() == "https",
              !(url.host?.isEmpty ?? true),
              url.user == nil,
              url.password == nil else {
            throw ProfileError.message("Use an HTTPS subscription URL without embedded credentials.")
        }

        let guardDelegate = RedirectGuard()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        let session = URLSession(configuration: config, delegate: guardDelegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var req = URLRequest(url: url)
        req.setValue("LanunVPN/3.0.0", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: req)
        if let http = response as? HTTPURLResponse {
            if (300...399).contains(http.statusCode) {
                throw ProfileError.message("Too many subscription redirects.")
            }
            guard http.statusCode == 200 else {
                throw ProfileError.message("Subscription returned HTTP \(http.statusCode).")
            }
        }
        guard data.count <= maxBytes else {
            throw ProfileError.message("Subscription exceeds 1 MB.")
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw ProfileError.message("This subscription is not a plain-text or Base64 node list.")
        }
        return try parseSubscription(text, sourceURL: trimmed)
    }

    static func parseSubscription(_ rawText: String, sourceURL: String = "") throws -> [Profile] {
        var text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("\u{FEFF}") {
            text = String(text.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if !text.contains("://") {
            do {
                text = try Profile.decodeBase64(text)
            } catch {
                throw ProfileError.message("This subscription is not a plain-text or Base64 node list.")
            }
        }
        let lines = text.components(separatedBy: .newlines)
        guard lines.count <= 1500 else {
            throw ProfileError.message("Subscription exceeds 1,500 entries.")
        }

        var seen = Set<String>()
        var result: [Profile] = []
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.contains("://") else { continue }
            if var profile = try? Profile.parse(trimmed) {
                profile.subscription = sourceURL
                if seen.insert(profile.canonicalSignature).inserted {
                    result.append(profile)
                }
            }
        }
        guard !result.isEmpty else {
            throw ProfileError.message("No supported nodes were found in this subscription.")
        }
        return result
    }
}
