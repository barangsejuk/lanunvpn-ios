import Foundation

enum AppGroup {
    static let telemetryPorts: [UInt16] = [47829, 47830, 47831]

    struct TelemetrySnapshot: Codable, Equatable {
        let rxBytes: UInt64
        let txBytes: UInt64
        let country: String
        let detail: String
        let startedAt: TimeInterval
        let updatedAt: TimeInterval
        let utunName: String
    }

    private static let baseAppBundleId: String = {
        let bundleId = Bundle.main.bundleIdentifier ?? "my.ghostroute.ios"
        if Bundle.main.bundleURL.pathExtension == "appex",
           let dotIdx = bundleId.lastIndex(of: ".") {
            return String(bundleId[..<dotIdx])
        }
        return bundleId
    }()

    static var appBundleId: String { baseAppBundleId }

    static let tunnelBundleId: String = {
        if Bundle.main.bundleURL.pathExtension == "appex" {
            return Bundle.main.bundleIdentifier ?? "\(baseAppBundleId).tunnel"
        }
        if let plugInsURL = Bundle.main.builtInPlugInsURL,
           let urls = try? FileManager.default.contentsOfDirectory(
               at: plugInsURL,
               includingPropertiesForKeys: nil,
               options: [.skipsHiddenFiles]
           ) {
            let appexURLs = urls.filter { $0.pathExtension == "appex" }
            var fallbackId: String?
            for url in appexURLs {
                guard let bundle = Bundle(url: url),
                      let bid = bundle.bundleIdentifier,
                      !bid.isEmpty else {
                    continue
                }
                if let ext = bundle.infoDictionary?["NSExtension"] as? [String: Any],
                   let point = ext["NSExtensionPointIdentifier"] as? String,
                   point == "com.apple.networkextension.packet-tunnel" {
                    return bid
                }
                if fallbackId == nil {
                    fallbackId = bid
                }
            }
            if let fallbackId {
                return fallbackId
            }
        }
        return "\(baseAppBundleId).tunnel"
    }()

    private static func provisionedAppGroups() -> [String] {
        var urls: [URL] = []
        if let ownProfile = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision") {
            urls.append(ownProfile)
        }
        if Bundle.main.bundleURL.pathExtension == "appex" {
            let appProfile = Bundle.main.bundleURL
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("embedded.mobileprovision")
            urls.append(appProfile)
        }

        let plistStartMarker = Data("<plist".utf8)
        let plistEndMarker = Data("</plist>".utf8)
        var discovered: [String] = []

        for url in urls {
            guard let raw = try? Data(contentsOf: url),
                  let startRange = raw.range(of: plistStartMarker),
                  let endRange = raw.range(of: plistEndMarker, in: startRange.lowerBound..<raw.endIndex) else {
                continue
            }
            let plistData = raw.subdata(in: startRange.lowerBound..<endRange.upperBound)
            guard let plist = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any],
                  let entitlements = plist["Entitlements"] as? [String: Any],
                  let groups = entitlements["com.apple.security.application-groups"] as? [String] else {
                continue
            }
            for group in groups where !group.isEmpty && !discovered.contains(group) {
                discovered.append(group)
            }
        }
        return discovered
    }

    private static let resolvedGroupId: String = {
        var candidates = provisionedAppGroups()
        for fallback in ["group.my.ghostroute.ios", "group.\(baseAppBundleId)"] where !candidates.contains(fallback) {
            candidates.append(fallback)
        }
        for candidate in candidates {
            if FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: candidate) != nil {
                return candidate
            }
        }
        return "group.my.ghostroute.ios"
    }()

    static var id: String { resolvedGroupId }

    private static let profilesKey = "lanun_profiles_v1"
    private static let selectedIdKey = "lanun_selected_profile_id"
    private static let recentIdsKey = "lanun_recent_profile_ids"
    private static let sortByPingKey = "lanun_sort_by_ping"
    private static let vpnDnsKey = "lanun_vpn_dns"
    private static let sshKnownHostsKey = "lanun_ssh_known_hosts"
    private static let activeProfileKey = "lanun_active_profile_json"
    private static let telemetryKey = "lanun_telemetry_v1"
    private static let autoSwitchEnabledKey = "lanun_auto_switch_enabled"
    private static let fallbackProfileIdsKey = "lanun_fallback_profile_ids"
    private static let fallbackTriedIdsKey = "lanun_fallback_tried_ids"
    private static let hotspotBindIPKey = "lanun_hotspot_bind_ip"
    private static let hotspotBindDeviceKey = "lanun_hotspot_bind_device"
    private static let hotspotStoppedKey = "lanun_hotspot_stopped_here"
    private static let hotspotStatusKey = "lanun_hotspot_status_v1"

    static var defaults: UserDefaults {
        UserDefaults(suiteName: id) ?? .standard
    }

    static var containerURL: URL {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id)
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
    }

    static var xrayAssetsURL: URL {
        let dir = containerURL.appendingPathComponent("xray-assets", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func loadProfiles() -> [Profile] {
        guard let data = defaults.data(forKey: profilesKey) else { return [] }
        return (try? JSONDecoder().decode([Profile].self, from: data)) ?? []
    }

    static func saveProfiles(_ profiles: [Profile]) {
        if let data = try? JSONEncoder().encode(profiles) {
            defaults.set(data, forKey: profilesKey)
        }
    }

    static var selectedProfileId: UUID? {
        get {
            guard let raw = defaults.string(forKey: selectedIdKey) else { return nil }
            return UUID(uuidString: raw)
        }
        set {
            defaults.set(newValue?.uuidString, forKey: selectedIdKey)
        }
    }

    static var recentProfileIds: [UUID] {
        get {
            let list = defaults.stringArray(forKey: recentIdsKey) ?? []
            return list.compactMap(UUID.init(uuidString:))
        }
        set {
            defaults.set(newValue.map(\.uuidString), forKey: recentIdsKey)
        }
    }

    static var sortByPing: Bool {
        get { defaults.bool(forKey: sortByPingKey) }
        set { defaults.set(newValue, forKey: sortByPingKey) }
    }

    static var vpnDns: String {
        get {
            let v = defaults.string(forKey: vpnDnsKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return v.isEmpty ? "1.1.1.1" : v
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            defaults.set(trimmed.isEmpty ? "1.1.1.1" : trimmed, forKey: vpnDnsKey)
        }
    }

    static func getSshKnownHost(for hostPortKey: String) -> String? {
        let map = defaults.dictionary(forKey: sshKnownHostsKey) as? [String: String] ?? [:]
        return map[hostPortKey.lowercased()]
    }

    static func saveSshKnownHost(_ fingerprint: String, for hostPortKey: String) {
        var map = defaults.dictionary(forKey: sshKnownHostsKey) as? [String: String] ?? [:]
        map[hostPortKey.lowercased()] = fingerprint
        defaults.set(map, forKey: sshKnownHostsKey)
    }

    static func saveActiveProfile(_ profile: Profile) {
        if let data = try? JSONEncoder().encode(profile) {
            defaults.set(data, forKey: activeProfileKey)
        }
    }

    static func loadActiveProfile() -> Profile? {
        guard let data = defaults.data(forKey: activeProfileKey) else { return nil }
        return try? JSONDecoder().decode(Profile.self, from: data)
    }

    static func saveTelemetrySnapshot(_ snapshot: TelemetrySnapshot) {
        if let data = try? JSONEncoder().encode(snapshot) {
            defaults.set(data, forKey: telemetryKey)
        }
    }

    static func loadTelemetrySnapshot() -> TelemetrySnapshot? {
        guard let data = defaults.data(forKey: telemetryKey) else { return nil }
        return try? JSONDecoder().decode(TelemetrySnapshot.self, from: data)
    }

    static func clearTelemetrySnapshot() {
        defaults.removeObject(forKey: telemetryKey)
    }

    static var autoSwitchEnabled: Bool {
        get { defaults.bool(forKey: autoSwitchEnabledKey) }
        set { defaults.set(newValue, forKey: autoSwitchEnabledKey) }
    }

    static var fallbackProfileIds: [UUID] {
        get {
            let list = defaults.stringArray(forKey: fallbackProfileIdsKey) ?? []
            return list.compactMap(UUID.init(uuidString:))
        }
        set {
            defaults.set(newValue.map(\.uuidString), forKey: fallbackProfileIdsKey)
        }
    }

    static var fallbackTriedIds: [UUID] {
        get {
            let list = defaults.stringArray(forKey: fallbackTriedIdsKey) ?? []
            return list.compactMap(UUID.init(uuidString:))
        }
        set {
            defaults.set(newValue.map(\.uuidString), forKey: fallbackTriedIdsKey)
        }
    }

    static var hotspotBindIP: String {
        get { defaults.string(forKey: hotspotBindIPKey) ?? "" }
        set { defaults.set(newValue, forKey: hotspotBindIPKey) }
    }

    static var hotspotBindDevice: String {
        get { defaults.string(forKey: hotspotBindDeviceKey) ?? "" }
        set { defaults.set(newValue, forKey: hotspotBindDeviceKey) }
    }

    static var hotspotStoppedHere: Bool {
        get { defaults.bool(forKey: hotspotStoppedKey) }
        set { defaults.set(newValue, forKey: hotspotStoppedKey) }
    }

    static func saveHotspotStatusJSON(_ rawJSON: String) {
        defaults.set(rawJSON, forKey: hotspotStatusKey)
    }

    static func loadHotspotStatusJSON() -> String {
        defaults.string(forKey: hotspotStatusKey) ?? ""
    }
}
