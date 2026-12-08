import Foundation
import NetworkExtension
import Combine
import UIKit

@MainActor
final class VPNManager: ObservableObject {
    @Published var profiles: [Profile] = []
    @Published var selectedProfileId: UUID?
    @Published var recentProfileIds: [UUID] = []
    @Published var sortByPing: Bool = false
    @Published var vpnDns: String = "1.1.1.1"
    @Published var latencies: [UUID: Int] = [:]

    @Published var vpnStatus: NEVPNStatus = .disconnected
    @Published var statusDetail: String = ""
    @Published var exitCountry: String = ""
    @Published var durationText: String = "00:00:00"
    @Published var downRateText: String = "0 B/s"
    @Published var upRateText: String = "0 B/s"
    @Published var downRateBytes: Double = 0
    @Published var upRateBytes: Double = 0
    @Published var downTotalText: String = "0 B"
    @Published var upTotalText: String = "0 B"
    @Published var activeLatencyMs: Int?
    @Published var bannerMessage: String?
    @Published var bannerIsError: Bool = false

    @Published var pendingSshProfile: Profile?
    @Published var isTestingPings: Bool = false
    @Published var testingProfileIds: Set<UUID> = []

    private var manager: NETunnelProviderManager?
    private var statusObserver: NSObjectProtocol?
    private var pollTimer: Timer?
    private var lastRxBytes: Int = 0
    private var lastTxBytes: Int = 0
    private var lastSampleTime: Date?
    private var tunnelStartedAt: TimeInterval = 0

    init() {
        profiles = AppGroup.loadProfiles()
        selectedProfileId = AppGroup.selectedProfileId
        recentProfileIds = AppGroup.recentProfileIds
        sortByPing = AppGroup.sortByPing
        vpnDns = AppGroup.vpnDns
        if selectedProfileId == nil || !profiles.contains(where: { $0.id == selectedProfileId }) {
            selectedProfileId = profiles.first?.id
        }
        observeVPNStatus()
        Task {
            await loadTunnelManager()
        }
    }

    deinit {
        if let obs = statusObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        pollTimer?.invalidate()
    }

    var selectedProfile: Profile? {
        guard let id = selectedProfileId else { return profiles.first }
        return profiles.first(where: { $0.id == id }) ?? profiles.first
    }

    var recentProfiles: [Profile] {
        recentProfileIds.compactMap { rid in profiles.first(where: { $0.id == rid }) }
    }

    var isBusy: Bool {
        vpnStatus == .connecting || vpnStatus == .disconnecting || vpnStatus == .reasserting
    }

    var isConnected: Bool {
        vpnStatus == .connected
    }

    var statusBadgeText: String {
        switch vpnStatus {
        case .connected: return "CONNECTED"
        case .connecting, .reasserting: return "CONNECTING"
        case .disconnecting: return "DISCONNECTING"
        default: return "DISCONNECTED"
        }
    }

    func showBanner(_ text: String, isError: Bool = false) {
        bannerMessage = text
        bannerIsError = isError
    }

    func clearBanner() {
        bannerMessage = nil
    }

    // MARK: - Profile Persistence

    func selectProfile(_ profile: Profile) {
        guard !isConnected && !isBusy else {
            showBanner("Disconnect to change the active node.", isError: true)
            return
        }
        selectedProfileId = profile.id
        AppGroup.selectedProfileId = profile.id
        activeLatencyMs = latencies[profile.id]
    }

    func saveProfile(_ profile: Profile, replacing existingId: UUID?) {
        if let existingId, let idx = profiles.firstIndex(where: { $0.id == existingId }) {
            profiles[idx] = profile
            if selectedProfileId == existingId {
                selectedProfileId = profile.id
                AppGroup.selectedProfileId = profile.id
            }
        } else {
            profiles.append(profile)
            selectedProfileId = profile.id
            AppGroup.selectedProfileId = profile.id
        }
        AppGroup.saveProfiles(profiles)
    }

    func deleteProfile(_ profile: Profile) {
        if isConnected || isBusy, selectedProfileId == profile.id {
            showBanner("Disconnect before removing the active node.", isError: true)
            return
        }
        profiles.removeAll { $0.id == profile.id }
        recentProfileIds.removeAll { $0 == profile.id }
        latencies.removeValue(forKey: profile.id)
        if selectedProfileId == profile.id {
            selectedProfileId = profiles.first?.id
            AppGroup.selectedProfileId = selectedProfileId
        }
        AppGroup.recentProfileIds = recentProfileIds
        AppGroup.saveProfiles(profiles)
    }

    func setSortByPing(_ enabled: Bool) {
        sortByPing = enabled
        AppGroup.sortByPing = enabled
    }

    func updateDns(_ newDns: String) {
        AppGroup.vpnDns = newDns
        vpnDns = AppGroup.vpnDns
    }

    private func recordRecent(_ profile: Profile) {
        recentProfileIds.removeAll { $0 == profile.id }
        recentProfileIds.insert(profile.id, at: 0)
        if recentProfileIds.count > 6 {
            recentProfileIds = Array(recentProfileIds.prefix(6))
        }
        AppGroup.recentProfileIds = recentProfileIds
    }

    // MARK: - Import & Links

    func importLink(_ raw: String) {
        do {
            let parsed = try Profile.parse(raw)
            if profiles.contains(where: { $0.canonicalSignature == parsed.canonicalSignature }) {
                showBanner("Those nodes are already saved.")
                return
            }
            saveProfile(parsed, replacing: nil)
            showBanner("1 node imported.")
        } catch {
            showBanner(error.localizedDescription, isError: true)
        }
    }

    func importFromClipboard() {
        guard let raw = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            showBanner("Copy a node link first.", isError: true)
            return
        }
        let lines = raw.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard lines.count <= 250 else {
            showBanner("Copy up to 250 node links at a time.", isError: true)
            return
        }

        if lines.count == 1 {
            importLink(lines[0])
            return
        }

        var existing = Set(profiles.map(\.canonicalSignature))
        var added = 0
        for (idx, line) in lines.enumerated() {
            do {
                let p = try Profile.parse(line)
                if existing.insert(p.canonicalSignature).inserted {
                    profiles.append(p)
                    added += 1
                    if selectedProfileId == nil {
                        selectedProfileId = p.id
                    }
                }
            } catch {
                if added == 0 && idx == 0 {
                    showBanner("Invalid node link at entry \(idx + 1).", isError: true)
                    return
                }
            }
        }
        if added > 0 {
            AppGroup.selectedProfileId = selectedProfileId
            AppGroup.saveProfiles(profiles)
            showBanner(added == 1 ? "1 node imported." : "\(added) nodes imported.")
        } else {
            showBanner("Those nodes are already saved.")
        }
    }

    func importSubscription(urlString: String) async {
        do {
            let incoming = try await NodeTransfers.downloadSubscription(urlString: urlString)
            var existing = Set(profiles.map(\.canonicalSignature))
            var added = 0
            for p in incoming {
                if existing.insert(p.canonicalSignature).inserted {
                    profiles.append(p)
                    added += 1
                    if selectedProfileId == nil {
                        selectedProfileId = p.id
                    }
                }
            }
            if added > 0 {
                AppGroup.selectedProfileId = selectedProfileId
                AppGroup.saveProfiles(profiles)
                showBanner(added == 1 ? "1 node imported." : "\(added) nodes imported.")
            } else {
                showBanner("Those nodes are already saved.")
            }
        } catch {
            showBanner(error.localizedDescription, isError: true)
        }
    }

    func importCustomJSON(name: String, jsonText: String) {
        do {
            let p = try Profile.custom(name: name, jsonText: jsonText)
            saveProfile(p, replacing: nil)
            showBanner("1 node imported.")
        } catch {
            showBanner(error.localizedDescription, isError: true)
        }
    }

    // MARK: - Latency Probing

    func pingProfile(_ profile: Profile) async {
        testingProfileIds.insert(profile.id)
        defer { testingProfileIds.remove(profile.id) }
        guard profile.hasTcpProbe else {
            latencies[profile.id] = Latency.unavailable
            return
        }
        let ms = await Latency.tcpPing(host: profile.host, port: profile.port)
        latencies[profile.id] = ms
        if selectedProfileId == profile.id {
            activeLatencyMs = ms
        }
    }

    func pingAll() async {
        guard !isTestingPings else { return }
        isTestingPings = true
        let targets = profiles
        for p in targets {
            testingProfileIds.insert(p.id)
        }
        defer {
            isTestingPings = false
            for p in targets {
                testingProfileIds.remove(p.id)
            }
        }

        await withTaskGroup(of: (UUID, Int).self) { group in
            for p in targets {
                group.addTask {
                    guard p.hasTcpProbe else { return (p.id, Latency.unavailable) }
                    let ms = await Latency.tcpPing(host: p.host, port: p.port)
                    return (p.id, ms)
                }
            }
            for await (id, ms) in group {
                testingProfileIds.remove(id)
                latencies[id] = ms
                if selectedProfileId == id {
                    activeLatencyMs = ms
                }
            }
        }
    }

    // MARK: - VPN Lifecycle

    func toggleConnection() {
        if isConnected || isBusy {
            stopVPN()
            return
        }
        guard let profile = selectedProfile else {
            showBanner("Add or import a node to connect.", isError: true)
            return
        }
        if profile.isSsh {
            pendingSshProfile = profile
            return
        }
        Task {
            await startVPN(profile: profile, sshPassword: "")
        }
    }

    func connectWithSshPassword(_ password: String) {
        guard let profile = pendingSshProfile else { return }
        pendingSshProfile = nil
        Task {
            await startVPN(profile: profile, sshPassword: password)
        }
    }

    func stopVPN() {
        manager?.connection.stopVPNTunnel()
    }

    private func loadTunnelManager() async {
        do {
            let managers = try await NETunnelProviderManager.loadAllFromPreferences()
            if let existing = managers.first(where: {
                ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == AppGroup.tunnelBundleId
            }) {
                self.manager = existing
                self.updateFromManager(existing)
            }
        } catch {
            // Ignored on fresh launch before first save
        }
    }

    private func ensureTunnelManager(for profile: Profile, sshPassword: String) async throws -> NETunnelProviderManager {
        let managers = try await NETunnelProviderManager.loadAllFromPreferences()
        let mgr = managers.first(where: {
            ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == AppGroup.tunnelBundleId
        }) ?? NETunnelProviderManager()

        let proto = (mgr.protocolConfiguration as? NETunnelProviderProtocol) ?? NETunnelProviderProtocol()
        proto.providerBundleIdentifier = AppGroup.tunnelBundleId
        proto.serverAddress = "\(profile.host):\(profile.port)"

        let encodedData = try JSONEncoder().encode(profile)
        let profileJSON = String(data: encodedData, encoding: .utf8) ?? "{}"
        proto.providerConfiguration = [
            "profileJSON": profileJSON,
            "vpnDns": vpnDns
        ]

        mgr.protocolConfiguration = proto
        mgr.localizedDescription = "LanunVPN \u{00B7} \(profile.name)"
        mgr.isEnabled = true

        try await mgr.saveToPreferences()
        try await mgr.loadFromPreferences()
        self.manager = mgr
        return mgr
    }

    private func startVPN(profile: Profile, sshPassword: String) async {
        clearBanner()
        AppGroup.saveActiveProfile(profile)
        recordRecent(profile)

        do {
            let mgr = try await ensureTunnelManager(for: profile, sshPassword: sshPassword)
            let encodedData = try JSONEncoder().encode(profile)
            let profileJSON = String(data: encodedData, encoding: .utf8) ?? "{}"

            let options: [String: NSObject] = [
                "profileJSON": profileJSON as NSString,
                "sshPassword": sshPassword as NSString,
                "vpnDns": vpnDns as NSString
            ]

            lastRxBytes = 0
            lastTxBytes = 0
            lastSampleTime = nil
            tunnelStartedAt = Date().timeIntervalSince1970
            exitCountry = ""
            durationText = "00:00:00"
            downRateText = "0 B/s"
            upRateText = "0 B/s"
            downRateBytes = 0
            upRateBytes = 0
            downTotalText = "0 B"
            upTotalText = "0 B"

            try mgr.connection.startVPNTunnel(options: options)
            if profile.hasTcpProbe {
                Task { await pingProfile(profile) }
            }
        } catch {
            showBanner(error.localizedDescription, isError: true)
        }
    }

    private func observeVPNStatus() {
        statusObserver = NotificationCenter.default.addObserver(
            forName: .NEVPNStatusDidChange,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self,
                  let conn = note.object as? NEVPNConnection else { return }
            Task { @MainActor in
                self.applyStatus(conn.status)
            }
        }
    }

    private func updateFromManager(_ mgr: NETunnelProviderManager) {
        applyStatus(mgr.connection.status)
    }

    private func applyStatus(_ status: NEVPNStatus) {
        vpnStatus = status
        if status == .connected {
            startPollingStats()
        } else {
            stopPollingStats()
            if status == .disconnected || status == .invalid {
                statusDetail = ""
                exitCountry = ""
                durationText = "00:00:00"
                downRateText = "0 B/s"
                upRateText = "0 B/s"
                downRateBytes = 0
                upRateBytes = 0
            }
        }
    }

    private func startPollingStats() {
        pollTimer?.invalidate()
        pollTunnelOnce()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.pollTunnelOnce()
            }
        }
    }

    private func stopPollingStats() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    private func pollTunnelOnce() {
        guard let session = manager?.connection as? NETunnelProviderSession else { return }
        let query = Data("status".utf8)
        try? session.sendProviderMessage(query) { [weak self] resp in
            guard let self, let resp,
                  let obj = try? JSONSerialization.jsonObject(with: resp) as? [String: Any] else { return }
            Task { @MainActor in
                let rx = obj["rxBytes"] as? Int ?? 0
                let tx = obj["txBytes"] as? Int ?? 0
                let country = obj["country"] as? String ?? ""
                let detail = obj["detail"] as? String ?? ""
                let started = obj["startedAt"] as? TimeInterval ?? self.tunnelStartedAt

                if !country.isEmpty { self.exitCountry = country }
                if !detail.isEmpty { self.statusDetail = detail }

                let now = Date()
                if let prevTime = self.lastSampleTime {
                    let dt = max(0.5, now.timeIntervalSince(prevTime))
                    let dRx = max(0, rx - self.lastRxBytes)
                    let dTx = max(0, tx - self.lastTxBytes)
                    let downBps = Double(dRx) / dt
                    let upBps = Double(dTx) / dt
                    self.downRateBytes = downBps
                    self.upRateBytes = upBps
                    self.downRateText = "\(Self.formatBytes(downBps))/s"
                    self.upRateText = "\(Self.formatBytes(upBps))/s"
                } else {
                    self.downRateBytes = 0
                    self.upRateBytes = 0
                }
                self.lastRxBytes = rx
                self.lastTxBytes = tx
                self.lastSampleTime = now
                self.downTotalText = Self.formatBytes(Double(rx))
                self.upTotalText = Self.formatBytes(Double(tx))

                let elapsed = max(0, Int(now.timeIntervalSince1970 - started))
                let h = elapsed / 3600
                let m = (elapsed % 3600) / 60
                let s = elapsed % 60
                self.durationText = String(format: "%02d:%02d:%02d", h, m, s)
            }
        }
    }

    private static func formatBytes(_ bytes: Double) -> String {
        if bytes < 1024 { return String(format: "%.0f B", bytes) }
        if bytes < 1024 * 1024 { return String(format: "%.1f KiB", bytes / 1024) }
        if bytes < 1024 * 1024 * 1024 { return String(format: "%.1f MiB", bytes / (1024 * 1024)) }
        return String(format: "%.1f GiB", bytes / (1024 * 1024 * 1024))
    }
}
