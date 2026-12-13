import Foundation
import NetworkExtension
import Darwin

final class PacketTunnelProvider: NEPacketTunnelProvider {
    private struct UtunStatsParam {
        var packets: UInt64
        var bytes: UInt64
        var errors: UInt64
    }

    private static let sysprotoControl: Int32 = 2
    private static let utunOptIfname: Int32 = 2
    private static let utunOptIncIfdataStatsIn: Int32 = 4
    private static let utunOptIncIfdataStatsOut: Int32 = 5

    private var tunnelThread: Thread?
    private var packetFlowBridge: PacketFlowBridge?
    private var isStoppingTunnel: Bool = false
    private var statsTimer: DispatchSourceTimer?
    private let telemetryQueue = DispatchQueue(label: "my.ghostroute.ios.tunnel.telemetry", qos: .utility)
    private var telemetryReadSource: DispatchSourceRead?
    private var activeTunFd: Int32 = -1
    private var telemetryFd: Int32 = -1
    private var activeUtunName: String = ""
    private var pushedRxPkts: UInt64 = 0
    private var pushedRxBytes: UInt64 = 0
    private var pushedTxPkts: UInt64 = 0
    private var pushedTxBytes: UInt64 = 0
    private var startedAt: TimeInterval = 0
    var exitCountry: String = ""
    var activeNodeName: String = ""
    var activeDetail: String = ""
    var isUnencryptedVless: Bool = false
    let stateLock = NSLock()
    var currentProfile: Profile?
    var activeSocksPort: Int = 0
    var activeSocksPassword: String = ""
    var activeVpnDns: String = "1.1.1.1"
    var healthTimer: DispatchSourceTimer?
    var healthMisses: Int = 0
    var isSwitchingNode: Bool = false
    var healthEpoch: Int = 0

    var resolvedHostCache: [UUID: String] = [:]

    override func startTunnel(options: [String: NSObject]?, completionHandler: @escaping (Error?) -> Void) {
        let config = (protocolConfiguration as? NETunnelProviderProtocol)?.providerConfiguration ?? [:]

        let profile: Profile
        if let json = options?["profileJSON"] as? String ?? config["profileJSON"] as? String,
           let data = json.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(Profile.self, from: data) {
            profile = decoded
        } else if let saved = AppGroup.loadActiveProfile() {
            profile = saved
        } else {
            completionHandler(NSError(domain: "my.ghostroute.ios.tunnel", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "No active VPN node was selected."
            ]))
            return
        }

        let sshPassword = (options?["sshPassword"] as? String) ?? (config["sshPassword"] as? String) ?? ""
        let vpnDns = ((options?["vpnDns"] as? String) ?? (config["vpnDns"] as? String)) ?? AppGroup.vpnDns
        let proxyPass = UUID().uuidString

        stateLock.lock()
        isStoppingTunnel = false
        activeTunFd = -1
        activeUtunName = ""
        pushedRxPkts = 0
        pushedRxBytes = 0
        pushedTxPkts = 0
        pushedTxBytes = 0
        activeNodeName = profile.name
        isUnencryptedVless = profile.isUnencryptedVless
        exitCountry = ""
        startedAt = Date().timeIntervalSince1970
        activeDetail = profile.isSsh ? "SSH tunnel running \u{00B7} TCP" : "VPN tunnel running"
        stateLock.unlock()

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let candidateHosts = ([profile.host] + LanunXrayConfig.extractOutboundHosts(from: profile))
                    .reduce(into: [String]()) { acc, raw in
                        let clean = Self.unbracketHost(raw)
                        if !clean.isEmpty,
                           clean.caseInsensitiveCompare("localhost") != .orderedSame,
                           !acc.contains(where: { $0.caseInsensitiveCompare(clean) == .orderedSame }) {
                            acc.append(clean)
                        }
                    }

                var resolvedHostMap: [String: String] = [:]
                var excludedServerIPs: [String] = []
                for host in candidateHosts {
                    if Self.isIPLiteral(host) {
                        if !excludedServerIPs.contains(host) {
                            excludedServerIPs.append(host)
                        }
                    } else if let ip = Self.resolveHostBeforeTunnel(host) {
                        resolvedHostMap[host.lowercased()] = ip
                        if !excludedServerIPs.contains(ip) {
                            excludedServerIPs.append(ip)
                        }
                    }
                }

                let primaryCleanHost = Self.unbracketHost(profile.host).lowercased()
                let resolvedServerIP = resolvedHostMap[primaryCleanHost] ?? Self.resolveHostBeforeTunnel(profile.host)
                var preResolvedMap: [UUID: String] = [:]
                if let resolvedServerIP {
                    preResolvedMap[profile.id] = resolvedServerIP
                }
                if AppGroup.autoSwitchEnabled {
                    let extras = self.preResolveBackupHosts(excluding: profile.id)
                    for (k, v) in extras where preResolvedMap[k] == nil {
                        preResolvedMap[k] = v
                    }
                }
                self.stateLock.lock()
                self.resolvedHostCache = preResolvedMap
                self.stateLock.unlock()

                let localPort: Int
                if profile.isSsh {
                    let hostKey = "\(profile.host.lowercased()):\(profile.port)"
                    let expectedPin = profile.sshPin.isEmpty ? (AppGroup.getSshKnownHost(for: hostKey) ?? "") : profile.sshPin
                    let dialHost = resolvedServerIP ?? profile.host
                    let cHost = strdup(dialHost)!
                    let cUser = strdup(profile.sshUsername)!
                    let cPass = strdup(sshPassword)!
                    let cPin = strdup(expectedPin)!
                    let cProxyPass = strdup(proxyPass)!
                    defer {
                        free(cHost); free(cUser); free(cPass); free(cPin); free(cProxyPass)
                    }
                    let resPtr = LanunStartSSH(
                        cHost,
                        Int32(profile.port),
                        cUser,
                        cPass,
                        cPin,
                        cProxyPass
                    )
                    guard let resPtr else {
                        throw ProfileError.message("SSH engine returned an empty response.")
                    }
                    let jsonStr = String(cString: resPtr)
                    LanunFreeString(resPtr)
                    guard let data = jsonStr.data(using: .utf8),
                          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                        throw ProfileError.message("SSH startup returned invalid state.")
                    }
                    if let errMsg = obj["error"] as? String, !errMsg.isEmpty {
                        throw ProfileError.message(errMsg)
                    }
                    guard let p = obj["port"] as? Int, p > 0 else {
                        throw ProfileError.message("SSH local proxy port was unavailable.")
                    }
                    if let fp = obj["fingerprint"] as? String, !fp.isEmpty, expectedPin.isEmpty {
                        AppGroup.saveSshKnownHost(fp, for: hostKey)
                    }
                    localPort = p
                } else {
                    localPort = try Self.allocateLoopbackPort()
                    let xrayJSON = try LanunXrayConfig.build(
                        profile: profile,
                        socksPort: localPort,
                        socksPassword: proxyPass,
                        vpnDns: vpnDns,
                        resolvedAddress: resolvedServerIP,
                        resolvedHosts: resolvedHostMap
                    )
                    let assetPath = AppGroup.xrayAssetsURL.path
                    let cCfg = strdup(xrayJSON)!
                    let cAssets = strdup(assetPath)!
                    defer {
                        free(cCfg); free(cAssets)
                    }
                    if let errPtr = LanunStartXray(cCfg, cAssets) {
                        let rawErr = String(cString: errPtr)
                        LanunFreeString(errPtr)
                        throw ProfileError.message(LanunXrayConfig.friendlyStartupError(rawErr))
                    }
                    guard Self.waitForLocalProxy(port: localPort, password: proxyPass, timeoutSeconds: 5.0) else {
                        LanunStopXray()
                        throw ProfileError.message("Xray started but its local VPN listener did not become ready.")
                    }
                }

                let settings = Self.buildNetworkSettings(
                    dnsServer: profile.isSsh ? "198.18.0.2" : vpnDns,
                    excludedServerIPs: excludedServerIPs
                )
                self.setTunnelNetworkSettings(settings) { err in
                    if let err {
                        LanunStopXray()
                        LanunStopSSH()
                        completionHandler(err)
                        return
                    }

                    guard let bridge = PacketFlowBridge(packetFlow: self.packetFlow), bridge.tunnelFd >= 0 else {
                        LanunStopXray()
                        LanunStopSSH()
                        completionHandler(NSError(domain: "my.ghostroute.ios.tunnel", code: 2, userInfo: [
                            NSLocalizedDescriptionKey: "Could not create packet flow socket bridge."
                        ]))
                        return
                    }

                    let activeUtun = TunFdFinder.findActiveUtun(matchingAddress: "198.18.0.1")
                    let utunFd = activeUtun?.fd ?? -1
                    let utunName = (activeUtun?.name.isEmpty == false) ? activeUtun!.name : "flow"
                    let yaml = LanunXrayConfig.tunnelYAML(socksPort: localPort, socksPassword: proxyPass, isSsh: profile.isSsh)
                    let worker = Thread {
                        let bytes = Array(yaml.utf8)
                        let rc = bytes.withUnsafeBufferPointer { buf -> Int32 in
                            guard let base = buf.baseAddress else { return -1 }
                            return hev_socks5_tunnel_main_from_str(base, UInt32(buf.count), bridge.tunnelFd)
                        }
                        bridge.closeTunnelFd()
                        self.stateLock.lock()
                        let stopping = self.isStoppingTunnel
                        if !stopping && rc != 0 {
                            self.activeDetail = "Packet tunnel engine exited (\(rc))"
                        }
                        self.stateLock.unlock()
                    }
                    worker.name = "LanunVPN-HevTunnel"

                    self.stateLock.lock()
                    self.packetFlowBridge = bridge
                    self.tunnelThread = worker
                    self.activeTunFd = utunFd
                    self.activeUtunName = utunName
                    self.stateLock.unlock()

                    worker.start()
                    bridge.start()

                    self.startTelemetryServer()
                    self.startStatsTimer()
                    self.configureFeaturesForTunnelStart(
                        profile: profile,
                        socksPort: localPort,
                        socksPass: proxyPass,
                        vpnDns: vpnDns
                    )
                    self.probeConnectivityAndCountry(
                        profileId: profile.id,
                        port: localPort,
                        password: proxyPass,
                        isSsh: profile.isSsh,
                        attemptsLeft: 2
                    )
                    completionHandler(nil)
                }
            } catch {
                LanunStopXray()
                LanunStopSSH()
                completionHandler(error)
            }
        }
    }

    override func stopTunnel(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        stopAllFeatures()
        stopStatsTimer()
        stopTelemetryServer()
        stateLock.lock()
        isStoppingTunnel = true
        let bridge = packetFlowBridge
        packetFlowBridge = nil
        activeTunFd = -1
        activeUtunName = ""
        pushedRxPkts = 0
        pushedRxBytes = 0
        pushedTxPkts = 0
        pushedTxBytes = 0
        stateLock.unlock()
        bridge?.stop()
        AppGroup.clearTelemetrySnapshot()
        hev_socks5_tunnel_quit()
        DispatchQueue.global(qos: .userInitiated).async {
            let deadline = Date().addingTimeInterval(2.0)
            while Date() < deadline {
                self.stateLock.lock()
                let alive = self.tunnelThread?.isExecuting ?? false
                self.stateLock.unlock()
                if !alive { break }
                Thread.sleep(forTimeInterval: 0.05)
            }
            bridge?.closeTunnelFd()
            LanunStopXray()
            LanunStopSSH()
            self.stateLock.lock()
            self.tunnelThread = nil
            self.exitCountry = ""
            self.stateLock.unlock()
            completionHandler()
        }
    }

    override func handleAppMessage(_ messageData: Data, completionHandler: ((Data?) -> Void)?) {
        handleFeatureAppMessage(messageData, completionHandler: completionHandler)
    }

    private func startTelemetryServer() {
        stopTelemetryServer()
        for port in AppGroup.telemetryPorts {
            let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
            guard fd >= 0 else { continue }

            var yes: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

            let flags = fcntl(fd, F_GETFL, 0)
            if flags >= 0 {
                _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
            }

            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = port.bigEndian
            addr.sin_addr = in_addr(s_addr: UInt32(0x7F00_0001).bigEndian)

            let bindRc = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                    Darwin.bind(fd, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard bindRc == 0 else {
                close(fd)
                continue
            }

            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: telemetryQueue)
            source.setEventHandler { [weak self] in
                guard let self else { return }
                for _ in 0..<8 {
                    var clientAddr = sockaddr_in()
                    var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                    var reqBuf = [UInt8](repeating: 0, count: 2048)
                    let n = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                            recvfrom(fd, &reqBuf, reqBuf.count, 0, saPtr, &clientLen)
                        }
                    }
                    if n <= 0 {
                        break
                    }
                    let reqData = Data(reqBuf[0..<Int(n)])
                    if reqData.first == UInt8(ascii: "{") {
                        let capturedAddr = clientAddr
                        let capturedLen = clientLen
                        self.handleFeatureAppMessage(reqData) { [weak self] respData in
                            guard let self, let respData else { return }
                            self.sendTelemetryReply(respData, to: capturedAddr, addrLen: capturedLen, expectedFd: fd)
                        }
                        continue
                    }
                    let payload = self.captureAndPersistStats()
                    guard let respData = try? JSONSerialization.data(withJSONObject: payload, options: []) else {
                        continue
                    }
                    self.sendTelemetryReply(respData, to: clientAddr, addrLen: clientLen, expectedFd: fd)
                }
            }
            source.setCancelHandler {
                close(fd)
            }

            stateLock.lock()
            telemetryFd = fd
            telemetryReadSource = source
            stateLock.unlock()
            source.resume()
            return
        }
    }

    private func sendTelemetryReply(_ data: Data, to addr: sockaddr_in, addrLen: socklen_t, expectedFd: Int32) {
        stateLock.lock()
        let activeFd = telemetryFd
        stateLock.unlock()
        guard activeFd == expectedFd, activeFd >= 0 else { return }

        var mutableAddr = addr
        _ = data.withUnsafeBytes { raw in
            withUnsafePointer(to: &mutableAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                    sendto(activeFd, raw.baseAddress, raw.count, 0, saPtr, addrLen)
                }
            }
        }
    }

    private func stopTelemetryServer() {
        stateLock.lock()
        telemetryFd = -1
        let source = telemetryReadSource
        telemetryReadSource = nil
        stateLock.unlock()
        source?.cancel()
    }

    private func startStatsTimer() {
        stopStatsTimer()
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + 0.5, repeating: 1.0)
        timer.setEventHandler { [weak self] in
            _ = self?.captureAndPersistStats()
        }
        stateLock.lock()
        statsTimer = timer
        stateLock.unlock()
        timer.resume()
    }

    private func stopStatsTimer() {
        stateLock.lock()
        let timer = statsTimer
        statsTimer = nil
        stateLock.unlock()
        timer?.cancel()
    }

    func captureAndPersistStats() -> [String: Any] {
        var txPkts: Int = 0
        var txBytes: Int = 0
        var rxPkts: Int = 0
        var rxBytes: Int = 0
        hev_socks5_tunnel_stats(&txPkts, &txBytes, &rxPkts, &rxBytes)

        let safeTxPkts = UInt64(max(0, txPkts))
        let safeTx = UInt64(max(0, txBytes))
        let safeRxPkts = UInt64(max(0, rxPkts))
        let safeRx = UInt64(max(0, rxBytes))

        stateLock.lock()
        let dRxPkts = safeRxPkts >= pushedRxPkts ? (safeRxPkts - pushedRxPkts) : safeRxPkts
        let dRxBytes = safeRx >= pushedRxBytes ? (safeRx - pushedRxBytes) : safeRx
        let dTxPkts = safeTxPkts >= pushedTxPkts ? (safeTxPkts - pushedTxPkts) : safeTxPkts
        let dTxBytes = safeTx >= pushedTxBytes ? (safeTx - pushedTxBytes) : safeTx
        pushedRxPkts = safeRxPkts
        pushedRxBytes = safeRx
        pushedTxPkts = safeTxPkts
        pushedTxBytes = safeTx

        let fd = activeTunFd
        let utunName = activeUtunName
        let country = exitCountry
        let nodeName = activeNodeName
        let detail = activeDetail
        let started = startedAt
        let unencrypted = isUnencryptedVless
        let activeProfileId = currentProfile?.id.uuidString ?? ""
        stateLock.unlock()

        if fd >= 0 {
            if dRxPkts > 0 || dRxBytes > 0 {
                var statIn = UtunStatsParam(packets: dRxPkts, bytes: dRxBytes, errors: 0)
                withUnsafePointer(to: &statIn) { ptr in
                    _ = setsockopt(fd, Self.sysprotoControl, Self.utunOptIncIfdataStatsIn, ptr, socklen_t(MemoryLayout<UtunStatsParam>.size))
                }
            }
            if dTxPkts > 0 || dTxBytes > 0 {
                var statOut = UtunStatsParam(packets: dTxPkts, bytes: dTxBytes, errors: 0)
                withUnsafePointer(to: &statOut) { ptr in
                    _ = setsockopt(fd, Self.sysprotoControl, Self.utunOptIncIfdataStatsOut, ptr, socklen_t(MemoryLayout<UtunStatsParam>.size))
                }
            }
        }

        let snapshot = AppGroup.TelemetrySnapshot(
            rxBytes: safeRx,
            txBytes: safeTx,
            country: country,
            detail: detail,
            startedAt: started,
            updatedAt: Date().timeIntervalSince1970,
            utunName: utunName
        )
        AppGroup.saveTelemetrySnapshot(snapshot)

        return [
            "running": true,
            "txBytes": NSNumber(value: safeTx),
            "rxBytes": NSNumber(value: safeRx),
            "country": country,
            "nodeName": nodeName,
            "detail": detail,
            "startedAt": NSNumber(value: started),
            "utunName": utunName,
            "unencryptedVless": unencrypted,
            "profileId": activeProfileId
        ]
    }

    private static func resolveUtunName(fd: Int32) -> String {
        var buf = [CChar](repeating: 0, count: 32)
        var len = socklen_t(buf.count)
        let rc = buf.withUnsafeMutableBufferPointer { ptr in
            getsockopt(fd, sysprotoControl, utunOptIfname, ptr.baseAddress, &len)
        }
        guard rc == 0 else { return "" }
        buf[buf.count - 1] = 0
        return String(cString: buf)
    }

    func probeConnectivityAndCountry(profileId: UUID, port: Int, password: String, isSsh: Bool, attemptsLeft: Int) {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.35) {
            let cPass = strdup(password)!
            let latencyMs = LanunProbeConnectivity(Int32(port), cPass)
            free(cPass)

            self.stateLock.lock()
            let sameSession = !self.isStoppingTunnel
                && !self.isSwitchingNode
                && self.currentProfile?.id == profileId
                && !self.activeDetail.hasPrefix("Packet tunnel engine exited")
            if sameSession {
                if latencyMs >= 0 {
                    self.activeDetail = isSsh ? "SSH connected \u{00B7} \(latencyMs) ms" : "VPN connected \u{00B7} \(latencyMs) ms"
                } else if attemptsLeft <= 0 {
                    self.activeDetail = "Connected to tunnel \u{00B7} proxy unreachable"
                }
            }
            self.stateLock.unlock()

            if latencyMs < 0 && sameSession && attemptsLeft > 0 {
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2.5) {
                    self.probeConnectivityAndCountry(
                        profileId: profileId,
                        port: port,
                        password: password,
                        isSsh: isSsh,
                        attemptsLeft: attemptsLeft - 1
                    )
                }
            }
        }
        probeCountry(port: port, password: password, attemptsLeft: 2)
    }

    func probeCountry(port: Int, password: String, attemptsLeft: Int) {
        DispatchQueue.global(qos: .utility).async {
            let cPass = strdup(password)!
            let ptr = LanunDetectCountry(Int32(port), cPass)
            free(cPass)
            if let ptr {
                let code = String(cString: ptr)
                LanunFreeString(ptr)
                if !code.isEmpty {
                    self.stateLock.lock()
                    self.exitCountry = code
                    self.stateLock.unlock()
                    return
                }
            }
            if attemptsLeft > 0 {
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3.0) {
                    self.probeCountry(port: port, password: password, attemptsLeft: attemptsLeft - 1)
                }
            }
        }
    }

    static func unbracketHost(_ host: String) -> String {
        var clean = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.hasPrefix("[") && clean.hasSuffix("]") && clean.count >= 2 {
            clean = String(clean.dropFirst().dropLast())
        }
        return clean
    }

    static func isIPLiteral(_ host: String) -> Bool {
        let clean = unbracketHost(host)
        var v4 = in_addr()
        if inet_pton(AF_INET, clean, &v4) == 1 {
            return true
        }
        var v6 = in6_addr()
        return inet_pton(AF_INET6, clean, &v6) == 1
    }

    static func resolveHostBeforeTunnel(_ host: String) -> String? {
        let clean = unbracketHost(host)
        guard !clean.isEmpty, clean.caseInsensitiveCompare("localhost") != .orderedSame, !isIPLiteral(clean) else {
            return nil
        }

        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM

        var resPtr: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(clean, nil, &hints, &resPtr) == 0, let head = resPtr else {
            return nil
        }
        defer { freeaddrinfo(head) }

        var firstV6: String?
        var cursor: UnsafeMutablePointer<addrinfo>? = head
        while let cur = cursor {
            if let sa = cur.pointee.ai_addr {
                if cur.pointee.ai_family == AF_INET {
                    var addr = sockaddr_in()
                    memcpy(&addr, sa, MemoryLayout<sockaddr_in>.size)
                    var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                    var sin = addr.sin_addr
                    if inet_ntop(AF_INET, &sin, &buf, socklen_t(INET_ADDRSTRLEN)) != nil {
                        return String(cString: buf)
                    }
                } else if cur.pointee.ai_family == AF_INET6 && firstV6 == nil {
                    var addr = sockaddr_in6()
                    memcpy(&addr, sa, MemoryLayout<sockaddr_in6>.size)
                    var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
                    var sin6 = addr.sin6_addr
                    if inet_ntop(AF_INET6, &sin6, &buf, socklen_t(INET6_ADDRSTRLEN)) != nil {
                        firstV6 = String(cString: buf)
                    }
                }
            }
            cursor = cur.pointee.ai_next
        }
        return firstV6
    }

    private func preResolveBackupHosts(excluding primaryId: UUID) -> [UUID: String] {
        let allProfiles = AppGroup.loadProfiles()
        var byId: [UUID: Profile] = [:]
        for p in allProfiles where p.supportsAutoSwitchFallback && p.id != primaryId {
            byId[p.id] = p
        }
        let targets = AppGroup.fallbackProfileIds.compactMap { byId[$0] }.prefix(4)
        guard !targets.isEmpty else { return [:] }

        let lock = NSLock()
        var resolved: [UUID: String] = [:]
        let group = DispatchGroup()
        for target in targets {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                if let ip = Self.resolveHostBeforeTunnel(target.host) {
                    lock.lock()
                    resolved[target.id] = ip
                    lock.unlock()
                }
                group.leave()
            }
        }
        _ = group.wait(timeout: .now() + 0.8)
        return resolved
    }

    static func buildNetworkSettings(dnsServer: String, excludedServerIP: String? = nil) -> NEPacketTunnelNetworkSettings {
        let extras = excludedServerIP.map { [$0] } ?? []
        return buildNetworkSettings(dnsServer: dnsServer, excludedServerIPs: extras)
    }

    static func buildNetworkSettings(dnsServer: String, excludedServerIPs: [String]) -> NEPacketTunnelNetworkSettings {
        var cleanIPs: [String] = []
        for raw in excludedServerIPs {
            let ex = unbracketHost(raw)
            if !ex.isEmpty, ex != "127.0.0.1", ex != "::1", !cleanIPs.contains(ex) {
                cleanIPs.append(ex)
            }
        }

        let remoteAddr = cleanIPs.first(where: { !$0.contains(":") }) ?? "198.18.0.10"
        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: remoteAddr)
        settings.mtu = 1400

        let ipv4 = NEIPv4Settings(addresses: ["198.18.0.1"], subnetMasks: ["255.255.255.252"])
        ipv4.includedRoutes = [NEIPv4Route.default()]
        var excludedV4: [NEIPv4Route] = [
            NEIPv4Route(destinationAddress: "127.0.0.0", subnetMask: "255.0.0.0"),
            NEIPv4Route(destinationAddress: "10.0.0.0", subnetMask: "255.0.0.0"),
            NEIPv4Route(destinationAddress: "172.16.0.0", subnetMask: "255.240.0.0"),
            NEIPv4Route(destinationAddress: "192.168.0.0", subnetMask: "255.255.0.0"),
            NEIPv4Route(destinationAddress: "169.254.0.0", subnetMask: "255.255.0.0"),
            NEIPv4Route(destinationAddress: "224.0.0.0", subnetMask: "240.0.0.0"),
            NEIPv4Route(destinationAddress: "255.255.255.255", subnetMask: "255.255.255.255")
        ]
        for ex in cleanIPs where !ex.contains(":") {
            excludedV4.append(NEIPv4Route(destinationAddress: ex, subnetMask: "255.255.255.255"))
        }
        ipv4.excludedRoutes = excludedV4
        settings.ipv4Settings = ipv4

        let ipv6 = NEIPv6Settings(addresses: ["fd00:198:18::1"], networkPrefixLengths: [126])
        ipv6.includedRoutes = [NEIPv6Route.default()]
        var excludedV6: [NEIPv6Route] = [
            NEIPv6Route(destinationAddress: "::1", networkPrefixLength: NSNumber(value: 128)),
            NEIPv6Route(destinationAddress: "fe80::", networkPrefixLength: NSNumber(value: 10)),
            NEIPv6Route(destinationAddress: "fc00::", networkPrefixLength: NSNumber(value: 7)),
            NEIPv6Route(destinationAddress: "ff00::", networkPrefixLength: NSNumber(value: 8))
        ]
        for ex in cleanIPs where ex.contains(":") {
            excludedV6.append(NEIPv6Route(destinationAddress: ex, networkPrefixLength: NSNumber(value: 128)))
        }
        ipv6.excludedRoutes = excludedV6
        settings.ipv6Settings = ipv6

        let dns = NEDNSSettings(servers: [dnsServer])
        dns.matchDomains = [""]
        settings.dnsSettings = dns
        return settings
    }

    private static func allocateLoopbackPort() throws -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw ProfileError.message("Failed to allocate local loopback socket.")
        }
        defer { close(fd) }

        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bindRc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.bind(fd, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindRc == 0 else {
            throw ProfileError.message("Failed to bind local loopback port.")
        }

        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameRc = withUnsafeMutablePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                getsockname(fd, saPtr, &len)
            }
        }
        guard nameRc == 0 else {
            throw ProfileError.message("Failed to read assigned local port.")
        }
        return Int(UInt16(bigEndian: addr.sin_port))
    }

    static func waitForLocalProxy(port: Int, password: String, timeoutSeconds: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if checkSocksAuth(port: port, password: password) {
                return true
            }
            Thread.sleep(forTimeInterval: 0.08)
        }
        return false
    }

    private static func checkSocksAuth(port: Int, password: String) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }

        var tv = timeval(tv_sec: 0, tv_usec: 400_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(port).bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.connect(fd, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard rc == 0 else { return false }

        let greet: [UInt8] = [0x05, 0x01, 0x02]
        guard greet.withUnsafeBytes({ send(fd, $0.baseAddress, $0.count, 0) }) == 3 else { return false }
        var resp: [UInt8] = [0, 0]
        guard recv(fd, &resp, 2, 0) == 2, resp[0] == 0x05, resp[1] == 0x02 else { return false }

        let userBytes = Array("lanun".utf8)
        let passBytes = Array(password.utf8)
        var authPkt: [UInt8] = [0x01, UInt8(userBytes.count)]
        authPkt.append(contentsOf: userBytes)
        authPkt.append(UInt8(passBytes.count))
        authPkt.append(contentsOf: passBytes)
        guard authPkt.withUnsafeBytes({ send(fd, $0.baseAddress, $0.count, 0) }) == authPkt.count else { return false }
        var authResp: [UInt8] = [0, 0]
        guard recv(fd, &authResp, 2, 0) == 2 else { return false }
        return authResp[0] == 0x01 && authResp[1] == 0x00
    }
}
