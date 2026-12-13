import Foundation
import NetworkExtension
import Darwin

struct HotspotInterfaceOption: Identifiable, Equatable {
    let device: String
    let ip: String
    let isLikelyAp: Bool

    var id: String { "\(device)#\(ip)" }
    var displayLabel: String { "\(device) · \(ip)" }
}

extension VPNManager {
    var fallbackPriorityProfiles: [Profile] {
        let validById = Dictionary(
            uniqueKeysWithValues: profiles.filter(\.supportsAutoSwitchFallback).map { ($0.id, $0) }
        )
        return fallbackProfileIds.compactMap { validById[$0] }
    }

    var availableFallbackProfiles: [Profile] {
        let chosen = Set(fallbackProfileIds)
        return profiles.filter { $0.supportsAutoSwitchFallback && !chosen.contains($0.id) }
    }

    func setAutoSwitchEnabled(_ enabled: Bool) {
        autoSwitchEnabled = enabled
        AppGroup.autoSwitchEnabled = enabled
        if !enabled {
            fallbackTriedIds = []
            AppGroup.fallbackTriedIds = []
        }
        sendReloadAutoSwitchCommand()
    }

    func addFallbackProfile(_ id: UUID) {
        guard !fallbackProfileIds.contains(id) else { return }
        fallbackProfileIds.append(id)
        AppGroup.fallbackProfileIds = fallbackProfileIds
        sendReloadAutoSwitchCommand()
    }

    func removeFallbackProfile(_ id: UUID) {
        fallbackProfileIds.removeAll { $0 == id }
        AppGroup.fallbackProfileIds = fallbackProfileIds
        sendReloadAutoSwitchCommand()
    }

    func moveFallbackProfile(_ id: UUID, delta: Int) {
        guard let idx = fallbackProfileIds.firstIndex(of: id) else { return }
        let target = idx + delta
        guard fallbackProfileIds.indices.contains(target) else { return }
        fallbackProfileIds.swapAt(idx, target)
        AppGroup.fallbackProfileIds = fallbackProfileIds
        sendReloadAutoSwitchCommand()
    }

    func pruneFallbackProfiles() {
        let validIds = Set(profiles.filter(\.supportsAutoSwitchFallback).map(\.id))
        let pruned = fallbackProfileIds.filter { validIds.contains($0) }
        if pruned != fallbackProfileIds {
            fallbackProfileIds = pruned
            AppGroup.fallbackProfileIds = pruned
        }
    }

    func syncAutoSwitchFromTunnelPayload(_ obj: [String: Any]) {
        if let idStr = obj["profileId"] as? String,
           let switchedId = UUID(uuidString: idStr),
           profiles.contains(where: { $0.id == switchedId }),
           selectedProfileId != switchedId {
            selectedProfileId = switchedId
            AppGroup.selectedProfileId = switchedId
            activeLatencyMs = latencies[switchedId]
        }
        let tried = AppGroup.fallbackTriedIds
        if tried != fallbackTriedIds {
            fallbackTriedIds = tried
        }
    }

    private func sendReloadAutoSwitchCommand() {
        guard isConnected else { return }
        let body = (try? JSONSerialization.data(withJSONObject: ["cmd": "reloadAutoSwitch"], options: [])) ?? Data()
        sendProviderFeatureCommand(body) { _ in }
    }

    func enumerateHotspotInterfaces() -> [HotspotInterfaceOption] {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let head = ifaddr else { return [] }
        defer { freeifaddrs(head) }

        var options: [HotspotInterfaceOption] = []
        var seenIPs = Set<String>()
        var cursor: UnsafeMutablePointer<ifaddrs>? = head

        while let ptr = cursor {
            let iface = ptr.pointee
            cursor = iface.ifa_next

            let name = String(cString: iface.ifa_name)
            guard Self.isEligibleHotspotInterface(name),
                  (iface.ifa_flags & UInt32(IFF_UP)) != 0,
                  (iface.ifa_flags & UInt32(IFF_LOOPBACK)) == 0,
                  let addrPtr = iface.ifa_addr,
                  addrPtr.pointee.sa_family == UInt8(AF_INET) else {
                continue
            }

            var addrIn = sockaddr_in()
            memcpy(&addrIn, addrPtr, MemoryLayout<sockaddr_in>.size)
            var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            var sinAddr = addrIn.sin_addr
            guard inet_ntop(AF_INET, &sinAddr, &buf, socklen_t(INET_ADDRSTRLEN)) != nil else {
                continue
            }
            let ip = String(cString: buf)
            guard Self.isPrivateIPv4(ip), seenIPs.insert("\(name)#\(ip)").inserted else {
                continue
            }
            options.append(HotspotInterfaceOption(
                device: name,
                ip: ip,
                isLikelyAp: Self.isLikelyAPInterface(name)
            ))
        }

        return options.sorted { lhs, rhs in
            if lhs.isLikelyAp != rhs.isLikelyAp {
                return lhs.isLikelyAp && !rhs.isLikelyAp
            }
            return lhs.displayLabel < rhs.displayLabel
        }
    }

    func discoverHotspotInterfaces(silent: Bool = false) {
        guard isConnected else {
            hotspotOptions = []
            hotspotStatusText = "Connect to the VPN first, then open VPN Hotspot."
            return
        }
        guard !hotspotActive && !hotspotPending else { return }

        if !silent {
            hotspotDetecting = true
            hotspotStatusText = "Detecting hotspot..."
        }
        let found = enumerateHotspotInterfaces()
        if !silent {
            hotspotDetecting = false
        }
        hotspotOptions = found

        let likely = found.filter(\.isLikelyAp)
        if likely.count == 1 && !AppGroup.hotspotStoppedHere {
            startHotspotSharing(device: likely[0].device, ip: likely[0].ip)
            return
        }
        if found.isEmpty {
            hotspotStatusText = "Turn on Personal Hotspot. Start proxy on 172.20.10.1 or connect the other device so iOS brings up bridge100."
        } else {
            hotspotStatusText = "Choose the hotspot IP."
        }
    }

    func startHotspotSharing(device: String, ip: String) {
        let cleanIP = ip.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isPrivateIPv4(cleanIP) else {
            hotspotStatusText = "Enter a valid IPv4 gateway address."
            return
        }
        guard isConnected else {
            hotspotStatusText = "Connect to the VPN before starting hotspot sharing."
            return
        }
        guard !hotspotPending else { return }

        hotspotPending = true
        AppGroup.hotspotStoppedHere = false
        hotspotStatusText = "Starting proxy..."

        let payload: [String: Any] = [
            "cmd": "startHotspot",
            "bindIP": cleanIP,
            "bindDevice": device
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload, options: []) else {
            hotspotPending = false
            hotspotStatusText = "Could not encode hotspot request."
            return
        }

        sendProviderFeatureCommand(body) { [weak self] data in
            Task { @MainActor in
                guard let self else { return }
                self.hotspotPending = false
                self.applyHotspotJSONData(data, fallbackError: "Could not start the hotspot proxy on \(cleanIP).")
            }
        }
    }

    func stopHotspotSharing() {
        AppGroup.hotspotStoppedHere = true
        hotspotPending = false
        let body = (try? JSONSerialization.data(withJSONObject: ["cmd": "stopHotspot"], options: [])) ?? Data()
        sendProviderFeatureCommand(body) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.hotspotActive = false
                self.hotspotBindIP = ""
                self.hotspotBindDevice = ""
                self.hotspotPassword = ""
                self.hotspotClients = []
                self.hotspotStatusText = "Sharing stopped."
            }
        }
    }

    func refreshHotspotStatus() {
        guard isConnected else {
            hotspotActive = false
            hotspotPassword = ""
            hotspotClients = []
            return
        }
        let body = (try? JSONSerialization.data(withJSONObject: ["cmd": "hotspotStatus"], options: [])) ?? Data()
        sendProviderFeatureCommand(body) { [weak self] data in
            Task { @MainActor in
                self?.applyHotspotJSONData(data, fallbackError: nil)
            }
        }
    }

    private func applyHotspotJSONData(_ data: Data?, fallbackError: String?) {
        guard let data,
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            if let fallbackError {
                hotspotStatusText = fallbackError
            }
            return
        }
        if let err = obj["error"] as? String, !err.isEmpty {
            hotspotActive = false
            hotspotStatusText = err
            return
        }
        let active = obj["active"] as? Bool ?? false
        hotspotActive = active
        hotspotBindIP = obj["bindIP"] as? String ?? ""
        hotspotPassword = obj["password"] as? String ?? ""
        hotspotClients = obj["clients"] as? [String] ?? []
        if active {
            hotspotStatusText = "Sharing via Proxy"
        } else if hotspotOptions.isEmpty && fallbackError == nil {
            hotspotStatusText = "Turn on Personal Hotspot and connect the second device."
        }
    }

    private func sendProviderFeatureCommand(_ data: Data, completion: @escaping (Data?) -> Void) {
        guard let session = providerSession else {
            completion(nil)
            return
        }
        do {
            try session.sendProviderMessage(data) { response in
                completion(response)
            }
        } catch {
            completion(nil)
        }
    }

    static func isEligibleHotspotInterface(_ name: String) -> Bool {
        let lower = name.lowercased()
        guard lower.range(of: #"^[a-zA-Z0-9_.-]+$"#, options: .regularExpression) != nil else {
            return false
        }
        let ignoredPrefixes = [
            "lo", "utun", "tun", "tap", "ppp", "pdp_ip", "ipsec", "awdl", "llw", "anpi", "gif", "stf"
        ]
        return !ignoredPrefixes.contains(where: { lower.hasPrefix($0) })
    }

    static func isLikelyAPInterface(_ name: String) -> Bool {
        name.range(
            of: #"(?i)(wlan|swlan|ap|softap|wifi|bridge|br|sap|ath|mlan|hotspot|wlp|uap)[a-zA-Z0-9_.-]*"#,
            options: .regularExpression
        ) != nil
    }

    static func isPrivateIPv4(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        var nums: [Int] = []
        nums.reserveCapacity(4)
        for p in parts {
            guard p.range(of: #"^(0|[1-9][0-9]{0,2})$"#, options: .regularExpression) != nil,
                  let v = Int(p), v <= 255 else {
                return false
            }
            nums.append(v)
        }
        if nums[0] == 10 { return true }
        if nums[0] == 192 && nums[1] == 168 { return true }
        if nums[0] == 172 && (16...31).contains(nums[1]) { return true }
        return false
    }
}
