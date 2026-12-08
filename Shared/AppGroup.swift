import Foundation

enum AppGroup {
    static let id = "group.my.ghostroute.ios"
    static let appBundleId = "my.ghostroute.ios"
    static let tunnelBundleId = "my.ghostroute.ios.tunnel"

    private static let profilesKey = "lanun_profiles_v1"
    private static let selectedIdKey = "lanun_selected_profile_id"
    private static let recentIdsKey = "lanun_recent_profile_ids"
    private static let sortByPingKey = "lanun_sort_by_ping"
    private static let vpnDnsKey = "lanun_vpn_dns"
    private static let sshKnownHostsKey = "lanun_ssh_known_hosts"
    private static let activeProfileKey = "lanun_active_profile_json"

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
}
