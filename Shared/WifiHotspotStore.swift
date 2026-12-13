import Foundation
import Security

struct WifiHotspotProfile: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var ssid: String
    var password: String
    var isHidden: Bool

    var wifiQRPayload: String {
        let s = Self.escapeWifi(ssid)
        let p = Self.escapeWifi(password)
        let hiddenPart = isHidden ? "H:true;" : ""
        return "WIFI:T:WPA;S:\(s);P:\(p);\(hiddenPart);"
    }

    static func escapeWifi(_ value: String) -> String {
        var out = ""
        out.reserveCapacity(value.count)
        for ch in value {
            if ch == "\\" || ch == ";" || ch == "," || ch == ":" || ch == "\"" {
                out.append("\\")
            }
            out.append(ch)
        }
        return out
    }

    static func validate(ssid: String, password: String, existing: [WifiHotspotProfile], editingId: UUID?) -> String? {
        let utf8Count = ssid.lengthOfBytes(using: .utf8)
        if ssid.isEmpty || utf8Count > 32 {
            return "Use 1 to 32 bytes."
        }
        if password.count < 8 || password.count > 63 {
            return "Use 8 to 63 characters."
        }
        if existing.contains(where: { $0.id != editingId && $0.ssid == ssid }) {
            return "Name already saved. Edit the existing profile."
        }
        return nil
    }
}

enum WifiHotspotStore {
    private static let service = "my.lanunvpn.hotspot.wifi"
    private static let account = "profiles-v1"
    private static let fallbackDefaultsKey = "hotspot_wifi_profiles_fallback_v1"

    static func load() -> (profiles: [WifiHotspotProfile], locked: Bool) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data {
            let decoded = (try? JSONDecoder().decode([WifiHotspotProfile].self, from: data)) ?? []
            return (decoded, false)
        }
        if status == errSecItemNotFound {
            return (loadFallback(), false)
        }
        if status == errSecMissingEntitlement {
            return (loadFallback(), false)
        }
        return ([], true)
    }

    @discardableResult
    static func save(_ profiles: [WifiHotspotProfile]) -> Bool {
        guard let data = try? JSONEncoder().encode(profiles) else {
            return false
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let updateStatus = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if updateStatus == errSecSuccess {
            clearFallback()
            return true
        }
        if updateStatus == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            if addStatus == errSecSuccess {
                clearFallback()
                return true
            }
            if addStatus == errSecMissingEntitlement {
                return saveFallback(data)
            }
            return false
        }
        if updateStatus == errSecMissingEntitlement {
            return saveFallback(data)
        }
        return false
    }

    private static func loadFallback() -> [WifiHotspotProfile] {
        guard let data = AppGroup.defaults?.data(forKey: fallbackDefaultsKey) else {
            return []
        }
        return (try? JSONDecoder().decode([WifiHotspotProfile].self, from: data)) ?? []
    }

    private static func saveFallback(_ data: Data) -> Bool {
        AppGroup.defaults?.set(data, forKey: fallbackDefaultsKey)
        return AppGroup.defaults != nil
    }

    private static func clearFallback() {
        AppGroup.defaults?.removeObject(forKey: fallbackDefaultsKey)
    }
}
