import Foundation
import NetworkExtension

extension PacketTunnelProvider {
    func configureFeaturesForTunnelStart(profile: Profile, socksPort: Int, socksPass: String, vpnDns: String) {
        AppGroup.fallbackTriedIds = []
        stateLock.lock()
        currentProfile = profile
        activeSocksPort = socksPort
        activeSocksPassword = socksPass
        activeVpnDns = vpnDns
        healthMisses = 0
        isSwitchingNode = false
        healthEpoch &+= 1
        stateLock.unlock()

        scheduleHealthCheckIfNeeded()
    }

    func stopAllFeatures() {
        stopHealthCheckTimer()
        stateLock.lock()
        healthEpoch &+= 1
        activeSocksPort = 0
        activeSocksPassword = ""
        currentProfile = nil
        isSwitchingNode = false
        stateLock.unlock()

        LanunStopHotspot()
        AppGroup.saveHotspotStatusJSON("")
    }

    func scheduleHealthCheckIfNeeded() {
        stopHealthCheckTimer()

        guard AppGroup.autoSwitchEnabled else { return }
        guard nextBackupProfile() != nil else { return }

        stateLock.lock()
        guard activeSocksPort > 0 else {
            stateLock.unlock()
            return
        }
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + .seconds(30), repeating: .seconds(30), leeway: .seconds(2))
        timer.setEventHandler { [weak self] in
            self?.runHealthCheckTick()
        }
        healthTimer = timer
        stateLock.unlock()
        timer.resume()
    }

    private func stopHealthCheckTimer() {
        stateLock.lock()
        let timer = healthTimer
        healthTimer = nil
        healthMisses = 0
        stateLock.unlock()
        timer?.cancel()
    }

    private func runHealthCheckTick() {
        guard AppGroup.autoSwitchEnabled else {
            stopHealthCheckTimer()
            return
        }
        guard self.defaultPath?.status == .satisfied else {
            return
        }
        guard nextBackupProfile() != nil else {
            return
        }

        stateLock.lock()
        let port = activeSocksPort
        let pass = activeSocksPassword
        let epoch = healthEpoch
        let switching = isSwitchingNode
        stateLock.unlock()

        guard port > 0, !switching else { return }

        let cPass = strdup(pass)!
        let latencyMs = LanunProbeConnectivity(Int32(port), cPass)
        free(cPass)

        guard self.defaultPath?.status == .satisfied else { return }

        var shouldSwitch = false
        stateLock.lock()
        guard epoch == healthEpoch, !isSwitchingNode else {
            stateLock.unlock()
            return
        }
        if latencyMs > 0 {
            healthMisses = 0
        } else {
            healthMisses += 1
            if healthMisses >= 3 {
                shouldSwitch = true
                isSwitchingNode = true
            }
        }
        stateLock.unlock()

        if shouldSwitch {
            performAutoSwitchFailover(expectedEpoch: epoch)
        }
    }

    private func nextBackupProfile() -> Profile? {
        let allProfiles = AppGroup.loadProfiles()
        var byId: [UUID: Profile] = [:]
        for profile in allProfiles where profile.supportsAutoSwitchFallback {
            byId[profile.id] = profile
        }

        stateLock.lock()
        let activeId = currentProfile?.id
        stateLock.unlock()

        let tried = Set(AppGroup.fallbackTriedIds)
        for pid in AppGroup.fallbackProfileIds {
            guard pid != activeId, !tried.contains(pid), let candidate = byId[pid] else {
                continue
            }
            return candidate
        }
        return nil
    }

    private func performAutoSwitchFailover(expectedEpoch: Int) {
        stateLock.lock()
        let current = currentProfile
        let port = activeSocksPort
        let pass = activeSocksPassword
        let vpnDns = activeVpnDns.isEmpty ? AppGroup.vpnDns : activeVpnDns
        let cachedResolved = resolvedHostCache
        stateLock.unlock()

        guard let next = nextBackupProfile(), port > 0 else {
            stateLock.lock()
            if healthEpoch == expectedEpoch {
                isSwitchingNode = false
                healthMisses = 0
            }
            stateLock.unlock()
            return
        }

        var tried = Set(AppGroup.fallbackTriedIds)
        if let current {
            tried.insert(current.id)
        }
        tried.insert(next.id)
        AppGroup.fallbackTriedIds = Array(tried)

        let wasSsh = current?.isSsh == true
        if wasSsh {
            LanunStopSSH()
        }

        let resolvedBackup = cachedResolved[next.id]
        let backupHosts = LanunXrayConfig.extractOutboundHosts(from: next)
        var backupResolvedMap: [String: String] = [:]
        var backupExcludedIPs: [String] = []
        if let resolvedBackup, !resolvedBackup.isEmpty {
            let cleanPrimary = Self.unbracketHost(next.host).lowercased()
            if !cleanPrimary.isEmpty {
                backupResolvedMap[cleanPrimary] = resolvedBackup
            }
            backupExcludedIPs.append(resolvedBackup)
        }
        for host in backupHosts {
            let clean = Self.unbracketHost(host)
            if Self.isIPLiteral(clean) {
                if !backupExcludedIPs.contains(clean) {
                    backupExcludedIPs.append(clean)
                }
            } else if let mapped = backupResolvedMap[clean.lowercased()] {
                if !backupExcludedIPs.contains(mapped) {
                    backupExcludedIPs.append(mapped)
                }
            }
        }

        let switched: Bool
        let failureDetail: String
        do {
            let xrayJSON = try LanunXrayConfig.build(
                profile: next,
                socksPort: port,
                socksPassword: pass,
                vpnDns: vpnDns,
                resolvedAddress: resolvedBackup,
                resolvedHosts: backupResolvedMap
            )
            let assetPath = AppGroup.xrayAssetsURL.path
            let cCfg = strdup(xrayJSON)!
            let cAssets = strdup(assetPath)!
            defer {
                free(cCfg)
                free(cAssets)
            }
            if let errPtr = LanunStartXray(cCfg, cAssets) {
                let rawErr = String(cString: errPtr)
                LanunFreeString(errPtr)
                switched = false
                failureDetail = LanunXrayConfig.friendlyStartupError(rawErr)
            } else if Self.waitForLocalProxy(port: port, password: pass, timeoutSeconds: 5.0) {
                switched = true
                failureDetail = ""
            } else {
                LanunStopXray()
                switched = false
                failureDetail = "Auto Switch timed out starting \(next.name)."
            }
        } catch {
            switched = false
            failureDetail = error.localizedDescription
        }

        guard switched else {
            if nextBackupProfile() != nil {
                performAutoSwitchFailover(expectedEpoch: expectedEpoch)
                return
            }
            stateLock.lock()
            if healthEpoch == expectedEpoch {
                activeDetail = failureDetail
                isSwitchingNode = false
                healthMisses = 0
            }
            stateLock.unlock()
            return
        }

        if wasSsh || !backupExcludedIPs.isEmpty {
            let updatedSettings = Self.buildNetworkSettings(dnsServer: vpnDns, excludedServerIPs: backupExcludedIPs)
            setTunnelNetworkSettings(updatedSettings, completionHandler: nil)
        }

        AppGroup.saveActiveProfile(next)
        AppGroup.selectedProfileId = next.id

        stateLock.lock()
        guard healthEpoch == expectedEpoch else {
            stateLock.unlock()
            return
        }
        currentProfile = next
        activeNodeName = next.name
        activeDetail = "Auto switched · \(next.typeLabel)"
        exitCountry = ""
        isUnencryptedVless = next.isUnencryptedVless
        healthMisses = 0
        isSwitchingNode = false
        stateLock.unlock()

        probeCountry(port: port, password: pass, attemptsLeft: 3)
        scheduleHealthCheckIfNeeded()
    }

    func handleFeatureAppMessage(_ messageData: Data, completionHandler: ((Data?) -> Void)?) {
        guard !messageData.isEmpty,
              let json = (try? JSONSerialization.jsonObject(with: messageData)) as? [String: Any],
              let cmd = json["cmd"] as? String else {
            let payload = captureAndPersistStats()
            let out = try? JSONSerialization.data(withJSONObject: payload, options: [])
            completionHandler?(out)
            return
        }

        switch cmd {
        case "reloadAutoSwitch":
            stateLock.lock()
            healthMisses = 0
            stateLock.unlock()
            scheduleHealthCheckIfNeeded()
            let payload = captureAndPersistStats()
            let out = try? JSONSerialization.data(withJSONObject: payload, options: [])
            completionHandler?(out)

        case "startHotspot":
            let bindIP = (json["bindIP"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let bindDevice = (json["bindDevice"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            DispatchQueue.global(qos: .userInitiated).async {
                self.stateLock.lock()
                let port = self.activeSocksPort
                let pass = self.activeSocksPassword
                self.stateLock.unlock()

                guard port > 0 else {
                    let errData = try? JSONSerialization.data(withJSONObject: ["error": "VPN tunnel is not running."], options: [])
                    completionHandler?(errData)
                    return
                }

                let logDir = AppGroup.xrayAssetsURL.path
                let cBind = strdup(bindIP)!
                let cPass = strdup(pass)!
                let cDir = strdup(logDir)!
                defer {
                    free(cBind)
                    free(cPass)
                    free(cDir)
                }

                let startPtr = LanunStartHotspot(cBind, Int32(port), cPass, cDir)
                let startJSON = startPtr.map { ptr -> String in
                    let s = String(cString: ptr)
                    LanunFreeString(ptr)
                    return s
                } ?? "{}"

                if let parsed = (try? JSONSerialization.jsonObject(with: Data(startJSON.utf8))) as? [String: Any],
                   let errMsg = parsed["error"] as? String, !errMsg.isEmpty {
                    let out = try? JSONSerialization.data(withJSONObject: ["active": false, "error": errMsg], options: [])
                    completionHandler?(out)
                    return
                }

                AppGroup.hotspotBindIP = bindIP
                AppGroup.hotspotBindDevice = bindDevice
                AppGroup.hotspotStoppedHere = false

                let statusPtr = LanunHotspotStatus()
                let statusJSON = statusPtr.map { ptr -> String in
                    let s = String(cString: ptr)
                    LanunFreeString(ptr)
                    return s
                } ?? "{}"
                AppGroup.saveHotspotStatusJSON(statusJSON)
                completionHandler?(Data(statusJSON.utf8))
            }

        case "stopHotspot":
            DispatchQueue.global(qos: .userInitiated).async {
                LanunStopHotspot()
                AppGroup.saveHotspotStatusJSON("")
                let out = try? JSONSerialization.data(withJSONObject: ["active": false], options: [])
                completionHandler?(out)
            }

        case "hotspotStatus":
            DispatchQueue.global(qos: .utility).async {
                let statusPtr = LanunHotspotStatus()
                let statusJSON = statusPtr.map { ptr -> String in
                    let s = String(cString: ptr)
                    LanunFreeString(ptr)
                    return s
                } ?? "{}"
                AppGroup.saveHotspotStatusJSON(statusJSON)
                completionHandler?(Data(statusJSON.utf8))
            }

        default:
            let payload = captureAndPersistStats()
            let out = try? JSONSerialization.data(withJSONObject: payload, options: [])
            completionHandler?(out)
        }
    }
}
