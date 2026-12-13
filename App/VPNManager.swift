import Foundation
import NetworkExtension
import Combine
import UIKit
import Darwin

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

    @Published var autoSwitchEnabled: Bool = false
    @Published var fallbackProfileIds: [UUID] = []
    @Published var fallbackTriedIds: [UUID] = []

    @Published var hotspotActive: Bool = false
    @Published var hotspotPending: Bool = false
    @Published var hotspotDetecting: Bool = false
    @Published var hotspotOptions: [HotspotInterfaceOption] = []
    @Published var hotspotBindIP: String = ""
    @Published var hotspotBindDevice: String = ""
    @Published var hotspotPassword: String = ""
    @Published var hotspotClients: [String] = []
    @Published var hotspotMode: String = ""
    @Published var hotspotStatusText: String = "Turn on Personal Hotspot on this iPhone and connect the VPN."
    var hotspotLastError: String?

    private var manager: NETunnelProviderManager?
    private var activeSession: NETunnelProviderSession?
    var providerSession: NETunnelProviderSession? {
        activeSession ?? (manager?.connection as? NETunnelProviderSession)
    }
    private var statusObserver: NSObjectProtocol?
    private var foregroundObserver: NSObjectProtocol?
    private var pollTimer: Timer?
    private var providerRxBytes: UInt64 = 0
    private var providerTxBytes: UInt64 = 0
    private var utunInterfaceName: String?
    private var prevRawUtunRx: UInt32?
    private var prevRawUtunTx: UInt32?
    private var utunCumulativeRx: UInt64 = 0
    private var utunCumulativeTx: UInt64 = 0
    private var lastEffectiveRx: UInt64 = 0
    private var lastEffectiveTx: UInt64 = 0
    private var lastSampleTime: Date?
    private var tunnelStartedAt: TimeInterval = 0
    private var isProbingFallbackCountry: Bool = false
    private var fallbackCountryAttempts: Int = 0
    private var connectedSinceSampleCount: Int = 0
    private var isPollingStats: Bool = false
    private var utunBaselineOnly: Bool = false
    private var lastObservedStatus: NEVPNStatus = .disconnected
    private var userRequestedStop: Bool = false

    init() {
        profiles = AppGroup.loadProfiles()
        selectedProfileId = AppGroup.selectedProfileId
        recentProfileIds = AppGroup.recentProfileIds
        sortByPing = AppGroup.sortByPing
        vpnDns = AppGroup.vpnDns
        autoSwitchEnabled = AppGroup.autoSwitchEnabled
        fallbackProfileIds = AppGroup.fallbackProfileIds
        fallbackTriedIds = AppGroup.fallbackTriedIds
        if selectedProfileId == nil || !profiles.contains(where: { $0.id == selectedProfileId }) {
            selectedProfileId = profiles.first?.id
        }
        observeVPNStatus()
        observeAppForeground()
        Task {
            await loadTunnelManager()
        }
    }

    deinit {
        if let obs = statusObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        if let fgObs = foregroundObserver {
            NotificationCenter.default.removeObserver(fgObs)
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
        pruneFallbackProfiles()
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
        pruneFallbackProfiles()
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
            if parsed.name == "LanunVPN-Hotspot" && parsed.protocolType == "shadowsocks" {
                let oldId = profiles.first(where: { $0.name == "LanunVPN-Hotspot" && $0.protocolType == "shadowsocks" })?.id
                saveProfile(parsed, replacing: oldId)
                if !isConnected && !isBusy {
                    showBanner("Connecting to hotspot...")
                    Task {
                        await startVPN(profile: parsed, sshPassword: "")
                    }
                } else {
                    showBanner("Hotspot node updated. Reconnect to switch to it.")
                }
                return
            }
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
        userRequestedStop = true
        (activeSession ?? manager?.connection)?.stopVPNTunnel()
    }

    func refreshProviderSession() async -> NETunnelProviderSession? {
        if let existing = providerSession {
            return existing
        }
        await loadTunnelManager()
        return providerSession
    }

    private func loadTunnelManager() async {
        do {
            let managers = try await NETunnelProviderManager.loadAllFromPreferences()
            let existing = managers.first(where: {
                let st = $0.connection.status
                return st == .connected || st == .connecting || st == .reasserting
            }) ?? managers.first(where: {
                ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == AppGroup.tunnelBundleId
            }) ?? managers.first

            if let existing {
                self.manager = existing
                self.activeSession = existing.connection as? NETunnelProviderSession
                self.updateFromManager(existing)
            }

            let hasConnected = managers.contains(where: { $0.connection.status == .connected })
            if !hasConnected, let udpObj = await Self.queryLoopbackTelemetry() {
                self.ingestProviderPayload(udpObj)
                self.applyStatus(.connected)
            }
        } catch {
            if let udpObj = await Self.queryLoopbackTelemetry() {
                self.ingestProviderPayload(udpObj)
                self.applyStatus(.connected)
            }
        }
    }

    private func ensureTunnelManager(for profile: Profile, sshPassword: String) async throws -> NETunnelProviderManager {
        let managers = try await NETunnelProviderManager.loadAllFromPreferences()
        let mgr = managers.first(where: {
            ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == AppGroup.tunnelBundleId
        }) ?? managers.first ?? NETunnelProviderManager()

        for extra in managers where extra !== mgr {
            let st = extra.connection.status
            if st == .disconnected || st == .invalid {
                try? await extra.removeFromPreferences()
            }
        }

        let proto = (mgr.protocolConfiguration as? NETunnelProviderProtocol) ?? NETunnelProviderProtocol()
        proto.providerBundleIdentifier = AppGroup.tunnelBundleId
        proto.serverAddress = "\(profile.host):\(profile.port)"
        proto.excludeLocalNetworks = true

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
        let refreshed = try await NETunnelProviderManager.loadAllFromPreferences()
        let boundMgr = refreshed.first(where: {
            ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == AppGroup.tunnelBundleId
        }) ?? refreshed.first ?? mgr
        self.manager = boundMgr
        self.activeSession = boundMgr.connection as? NETunnelProviderSession
        return boundMgr
    }

    private func startVPN(profile: Profile, sshPassword: String) async {
        userRequestedStop = false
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

            resetSessionTelemetry()
            fallbackTriedIds = []
            AppGroup.fallbackTriedIds = []
            tunnelStartedAt = Date().timeIntervalSince1970
            exitCountry = ""
            AppGroup.clearTelemetrySnapshot()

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
                if let currentConn = self.manager?.connection, conn !== currentConn {
                    let st = conn.status
                    guard st == .connected || st == .connecting || st == .reasserting else {
                        return
                    }
                }
                if let sess = conn as? NETunnelProviderSession {
                    self.activeSession = sess
                }
                if self.manager == nil {
                    await self.loadTunnelManager()
                }
                self.applyStatus(conn.status, connection: conn)
            }
        }
    }

    private func observeAppForeground() {
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                self.lastSampleTime = nil
                await self.loadTunnelManager()
                if self.isConnected {
                    self.pollTunnelOnce()
                }
            }
        }
    }

    private func updateFromManager(_ mgr: NETunnelProviderManager) {
        applyStatus(mgr.connection.status, connection: mgr.connection)
    }

    private func applyStatus(_ status: NEVPNStatus, connection: NEVPNConnection? = nil) {
        let previousStatus = lastObservedStatus
        lastObservedStatus = status
        vpnStatus = status
        if status == .connected {
            userRequestedStop = false
            if tunnelStartedAt <= 0 {
                tunnelStartedAt = Date().timeIntervalSince1970
            }
            if pollTimer == nil {
                startPollingStats()
            } else {
                pollTunnelOnce()
            }
            if activeLatencyMs == nil, let p = selectedProfile, p.hasTcpProbe {
                Task { await pingProfile(p) }
            }
        } else {
            stopPollingStats()
            if status == .disconnected || status == .invalid {
                let wasTrying = previousStatus == .connecting || previousStatus == .reasserting || previousStatus == .connected
                let shouldReportError = (status == .disconnected && wasTrying && !userRequestedStop)
                userRequestedStop = false
                statusDetail = ""
                exitCountry = ""
                tunnelStartedAt = 0
                hotspotActive = false
                hotspotPending = false
                hotspotBindIP = ""
                hotspotBindDevice = ""
                hotspotPassword = ""
                hotspotClients = []
                hotspotMode = ""
                hotspotLastError = nil
                HotspotAppRelay.shared.stop()
                fallbackTriedIds = []
                AppGroup.saveHotspotStatusJSON("")
                resetSessionTelemetry()

                if shouldReportError, #available(iOS 16.0, *), let conn = connection ?? manager?.connection {
                    conn.fetchLastDisconnectError { [weak self] error in
                        guard let error else { return }
                        let msg = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !msg.isEmpty else { return }
                        Task { @MainActor [weak self] in
                            self?.showBanner(msg, isError: true)
                        }
                    }
                }
            }
        }
    }

    private func resetSessionTelemetry() {
        providerRxBytes = 0
        providerTxBytes = 0
        utunInterfaceName = nil
        prevRawUtunRx = nil
        prevRawUtunTx = nil
        utunCumulativeRx = 0
        utunCumulativeTx = 0
        lastEffectiveRx = 0
        lastEffectiveTx = 0
        lastSampleTime = nil
        connectedSinceSampleCount = 0
        isProbingFallbackCountry = false
        fallbackCountryAttempts = 0
        isPollingStats = false
        utunBaselineOnly = false
        durationText = "00:00:00"
        downRateText = "0 B/s"
        upRateText = "0 B/s"
        downRateBytes = 0
        upRateBytes = 0
        downTotalText = "0 B"
        upTotalText = "0 B"
    }

    private func startPollingStats() {
        pollTimer?.invalidate()
        pollTunnelOnce()
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.pollTunnelOnce()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func stopPollingStats() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    private func pollTunnelOnce() {
        Task { @MainActor in
            await self.refreshTelemetry()
        }
    }

    @MainActor
    private func ingestProviderPayload(_ obj: [String: Any]) {
        let rx = (obj["rxBytes"] as? NSNumber)?.uint64Value ?? UInt64(max(0, obj["rxBytes"] as? Int ?? 0))
        let tx = (obj["txBytes"] as? NSNumber)?.uint64Value ?? UInt64(max(0, obj["txBytes"] as? Int ?? 0))
        providerRxBytes = max(providerRxBytes, rx)
        providerTxBytes = max(providerTxBytes, tx)

        if let country = obj["country"] as? String, !country.isEmpty {
            exitCountry = country
        }
        if let detail = obj["detail"] as? String, !detail.isEmpty {
            statusDetail = detail
        }
        if let started = (obj["startedAt"] as? NSNumber)?.doubleValue, started > 0 {
            tunnelStartedAt = started
        }
        if let uName = obj["utunName"] as? String, !uName.isEmpty {
            if utunInterfaceName == nil || utunBaselineOnly {
                if utunInterfaceName != uName {
                    prevRawUtunRx = nil
                    prevRawUtunTx = nil
                }
                utunInterfaceName = uName
                utunBaselineOnly = false
            }
        }
        syncAutoSwitchFromTunnelPayload(obj)
    }

    @MainActor
    private func refreshTelemetry() async {
        guard isConnected, !isPollingStats else { return }
        isPollingStats = true
        defer { isPollingStats = false }

        let udpObj = await Self.queryLoopbackTelemetry()
        guard isConnected else { return }

        if let udpObj {
            ingestProviderPayload(udpObj)
        } else if let session = activeSession ?? (manager?.connection as? NETunnelProviderSession) {
            let query = Data("status".utf8)
            try? session.sendProviderMessage(query) { [weak self] resp in
                guard let self, let resp,
                      let obj = try? JSONSerialization.jsonObject(with: resp) as? [String: Any] else { return }
                Task { @MainActor in
                    guard self.isConnected else { return }
                    self.ingestProviderPayload(obj)
                }
            }
        }

        let nowDate = Date()
        let nowTs = nowDate.timeIntervalSince1970

        if let snap = AppGroup.loadTelemetrySnapshot(), (nowTs - snap.updatedAt) < 5.0 {
            providerRxBytes = max(providerRxBytes, snap.rxBytes)
            providerTxBytes = max(providerTxBytes, snap.txBytes)
            if !snap.country.isEmpty {
                exitCountry = snap.country
            }
            if !snap.detail.isEmpty {
                statusDetail = snap.detail
            }
            if snap.startedAt > 0 {
                tunnelStartedAt = snap.startedAt
            }
            if !snap.utunName.isEmpty, (utunInterfaceName == nil || utunBaselineOnly) {
                if utunInterfaceName != snap.utunName {
                    prevRawUtunRx = nil
                    prevRawUtunTx = nil
                }
                utunInterfaceName = snap.utunName
                utunBaselineOnly = false
            }
        }

        if let utun = Self.readActiveUtunBytes(preferredInterface: utunInterfaceName) {
            if utunInterfaceName == nil {
                utunInterfaceName = utun.name
                utunBaselineOnly = !utun.exactMatch
                prevRawUtunRx = utun.rx
                prevRawUtunTx = utun.tx
                if utun.exactMatch {
                    utunCumulativeRx = max(utunCumulativeRx, UInt64(utun.rx))
                    utunCumulativeTx = max(utunCumulativeTx, UInt64(utun.tx))
                } else {
                    utunCumulativeRx = 0
                    utunCumulativeTx = 0
                }
            } else if utunInterfaceName != utun.name {
                utunInterfaceName = utun.name
                utunBaselineOnly = !utun.exactMatch
                prevRawUtunRx = utun.rx
                prevRawUtunTx = utun.tx
                if utun.exactMatch {
                    utunCumulativeRx &+= UInt64(utun.rx)
                    utunCumulativeTx &+= UInt64(utun.tx)
                }
            } else if let prevRx = prevRawUtunRx, let prevTx = prevRawUtunTx {
                utunCumulativeRx &+= UInt64(utun.rx &- prevRx)
                utunCumulativeTx &+= UInt64(utun.tx &- prevTx)
                prevRawUtunRx = utun.rx
                prevRawUtunTx = utun.tx
            } else {
                prevRawUtunRx = utun.rx
                prevRawUtunTx = utun.tx
                if utun.exactMatch && !utunBaselineOnly && utunCumulativeRx == 0 && utunCumulativeTx == 0 {
                    utunCumulativeRx = UInt64(utun.rx)
                    utunCumulativeTx = UInt64(utun.tx)
                }
            }
        }

        let effectiveRx = max(providerRxBytes, utunCumulativeRx)
        let effectiveTx = max(providerTxBytes, utunCumulativeTx)

        if let prevTime = lastSampleTime {
            let dt = max(0.5, nowDate.timeIntervalSince(prevTime))
            let dRx = effectiveRx >= lastEffectiveRx ? (effectiveRx - lastEffectiveRx) : 0
            let dTx = effectiveTx >= lastEffectiveTx ? (effectiveTx - lastEffectiveTx) : 0
            let downBps = Double(dRx) / dt
            let upBps = Double(dTx) / dt
            downRateBytes = downBps
            upRateBytes = upBps
            downRateText = "\(Self.formatBytes(downBps))/s"
            upRateText = "\(Self.formatBytes(upBps))/s"
        } else {
            downRateBytes = 0
            upRateBytes = 0
            downRateText = "0 B/s"
            upRateText = "0 B/s"
        }

        lastEffectiveRx = effectiveRx
        lastEffectiveTx = effectiveTx
        lastSampleTime = nowDate
        downTotalText = Self.formatBytes(Double(effectiveRx))
        upTotalText = Self.formatBytes(Double(effectiveTx))

        let started = tunnelStartedAt > 0 ? tunnelStartedAt : nowTs
        let elapsed = max(0, Int(nowTs - started))
        let h = elapsed / 3600
        let m = (elapsed % 3600) / 60
        let s = elapsed % 60
        durationText = String(format: "%02d:%02d:%02d", h, m, s)

        connectedSinceSampleCount += 1
        if connectedSinceSampleCount >= 4,
           connectedSinceSampleCount % 4 == 0,
           exitCountry.isEmpty,
           !isProbingFallbackCountry,
           fallbackCountryAttempts < 2 {
            probeExitCountryFromApp()
        }
    }

    nonisolated private static func queryLoopbackTelemetry() async -> [String: Any]? {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
                guard fd >= 0 else {
                    cont.resume(returning: nil)
                    return
                }
                defer { close(fd) }

                var rcvTv = timeval(tv_sec: 0, tv_usec: 80_000)
                var sndTv = timeval(tv_sec: 0, tv_usec: 50_000)
                setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &rcvTv, socklen_t(MemoryLayout<timeval>.size))
                setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &sndTv, socklen_t(MemoryLayout<timeval>.size))

                let query = Data("status".utf8)
                for port in AppGroup.telemetryPorts {
                    var addr = sockaddr_in()
                    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                    addr.sin_family = sa_family_t(AF_INET)
                    addr.sin_port = port.bigEndian
                    addr.sin_addr = in_addr(s_addr: UInt32(0x7F00_0001).bigEndian)
                    _ = query.withUnsafeBytes { raw in
                        withUnsafePointer(to: &addr) { ptr in
                            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                                sendto(fd, raw.baseAddress, raw.count, 0, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
                            }
                        }
                    }
                }

                var buf = [UInt8](repeating: 0, count: 2048)
                var fromAddr = sockaddr_in()
                var fromLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                let n = withUnsafeMutablePointer(to: &fromAddr) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                        recvfrom(fd, &buf, buf.count, 0, saPtr, &fromLen)
                    }
                }
                guard n > 0 else {
                    cont.resume(returning: nil)
                    return
                }
                let data = Data(buf[0..<Int(n)])
                guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      (obj["running"] as? Bool) == true else {
                    cont.resume(returning: nil)
                    return
                }
                cont.resume(returning: obj)
            }
        }
    }

    private func probeExitCountryFromApp() {
        isProbingFallbackCountry = true
        fallbackCountryAttempts += 1
        Task {
            defer { self.isProbingFallbackCountry = false }
            guard let url = URL(string: "https://1.1.1.1/cdn-cgi/trace") else { return }
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 4.0
            cfg.timeoutIntervalForResource = 5.0
            let session = URLSession(configuration: cfg)
            defer { session.finishTasksAndInvalidate() }
            guard let (data, _) = try? await session.data(from: url),
                  let body = String(data: data, encoding: .utf8) else {
                return
            }
            for line in body.split(separator: "\n") {
                if line.hasPrefix("loc=") {
                    let code = String(line.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                    if code.count == 2 && self.isConnected && self.exitCountry.isEmpty {
                        self.exitCountry = code
                    }
                    break
                }
            }
        }
    }

    private static func utunIndex(_ name: String) -> Int {
        guard name.hasPrefix("utun"), let idx = Int(name.dropFirst(4)) else { return -1 }
        return idx
    }

    private static func readActiveUtunBytes(preferredInterface: String?) -> (name: String, rx: UInt32, tx: UInt32, exactMatch: Bool)? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let head = ifaddr else { return nil }
        defer { freeifaddrs(head) }

        var matchedName: String?
        var linkStats: [String: (rx: UInt32, tx: UInt32)] = [:]
        var cursor: UnsafeMutablePointer<ifaddrs>? = head

        while let ptr = cursor {
            let interface = ptr.pointee
            cursor = interface.ifa_next

            let name = String(cString: interface.ifa_name)
            guard name.hasPrefix("utun"),
                  (interface.ifa_flags & UInt32(IFF_UP)) != 0,
                  let addrPtr = interface.ifa_addr else {
                continue
            }

            let family = addrPtr.pointee.sa_family
            if family == UInt8(AF_INET) {
                var addrIn = sockaddr_in()
                memcpy(&addrIn, addrPtr, MemoryLayout<sockaddr_in>.size)
                if UInt32(bigEndian: addrIn.sin_addr.s_addr) == 0xC612_0001 {
                    matchedName = name
                }
            } else if family == UInt8(AF_INET6) {
                var addrIn6 = sockaddr_in6()
                memcpy(&addrIn6, addrPtr, MemoryLayout<sockaddr_in6>.size)
                let isTunnelV6 = withUnsafeBytes(of: addrIn6.sin6_addr) { raw in
                    raw.count == 16 &&
                        raw[0] == 0xFD && raw[1] == 0x00 &&
                        raw[2] == 0x01 && raw[3] == 0x98 &&
                        raw[4] == 0x00 && raw[5] == 0x18 &&
                        (6...13).allSatisfy { raw[$0] == 0 } &&
                        raw[14] == 0x00 && raw[15] == 0x01
                }
                if isTunnelV6 {
                    matchedName = name
                }
            } else if family == UInt8(AF_LINK), let rawData = interface.ifa_data {
                var data = if_data()
                memcpy(&data, rawData, MemoryLayout<if_data>.size)
                linkStats[name] = (data.ifi_ibytes, data.ifi_obytes)
            }
        }

        if let pref = preferredInterface, let stats = linkStats[pref] {
            return (pref, stats.rx, stats.tx, true)
        }
        if let matched = matchedName, let stats = linkStats[matched] {
            return (matched, stats.rx, stats.tx, true)
        }
        if let fallback = linkStats
            .filter({ $0.value.rx > 0 || $0.value.tx > 0 })
            .max(by: { utunIndex($0.key) < utunIndex($1.key) }) {
            return (fallback.key, fallback.value.rx, fallback.value.tx, false)
        }
        return nil
    }

    private static func formatBytes(_ bytes: Double) -> String {
        if bytes < 1024 { return String(format: "%.0f B", bytes) }
        if bytes < 1024 * 1024 { return String(format: "%.1f KiB", bytes / 1024) }
        if bytes < 1024 * 1024 * 1024 { return String(format: "%.1f MiB", bytes / (1024 * 1024)) }
        return String(format: "%.1f GiB", bytes / (1024 * 1024 * 1024))
    }
}
