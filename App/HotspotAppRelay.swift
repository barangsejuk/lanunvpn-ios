import Foundation
import Network
import Darwin

final class HotspotAppRelay {
    struct LoopbackPorts: Equatable {
        let socks: UInt16
        let http: UInt16
        let ss: UInt16
        let ssUDP: UInt16
        let pac: UInt16
    }

    static let shared = HotspotAppRelay()

    private final class UDPRelaySession {
        let upFd: Int32
        let peerAddr: sockaddr_in
        let peerIP: String
        var lastUsed: TimeInterval
        var source: DispatchSourceRead?

        init(upFd: Int32, peerAddr: sockaddr_in, peerIP: String, lastUsed: TimeInterval) {
            self.upFd = upFd
            self.peerAddr = peerAddr
            self.peerIP = peerIP
            self.lastUsed = lastUsed
        }
    }

    private static var triggeredLocalNetwork = false
    private static let triggerLock = NSLock()

    static func triggerLocalNetworkAccess() {
        triggerLock.lock()
        let already = triggeredLocalNetwork
        triggeredLocalNetwork = true
        triggerLock.unlock()
        guard !already else { return }

        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjour(type: "_lanun._tcp", domain: nil), using: params)
        browser.start(queue: DispatchQueue.global(qos: .utility))
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2.0) {
            browser.cancel()
        }
    }

    private let lock = NSLock()
    private let acceptQueue = DispatchQueue(label: "my.ghostroute.ios.hotspot.accept", qos: .userInitiated, attributes: .concurrent)
    private let relayQueue = DispatchQueue(label: "my.ghostroute.ios.hotspot.relay", qos: .userInitiated, attributes: .concurrent)
    private let connSem = DispatchSemaphore(value: 64)

    private var active = false
    private var activeBindIP = ""
    private var activePorts: LoopbackPorts?
    private var listenSources: [DispatchSourceRead] = []
    private var udpSource: DispatchSourceRead?
    private var udpListenFd: Int32 = -1
    private var udpSessions: [UInt64: UDPRelaySession] = [:]
    private var activeConns = Set<Int32>()
    private var clientTimestamps: [String: TimeInterval] = [:]

    private init() {}

    func start(bindIP: String, loopbackPorts: LoopbackPorts) throws {
        lock.lock()
        if active && activeBindIP == bindIP && activePorts == loopbackPorts {
            lock.unlock()
            return
        }
        lock.unlock()

        stop()

        do {
            try bindAndServe(listenAddr: "0.0.0.0", bindIP: bindIP, ports: loopbackPorts)
        } catch let firstErr {
            stop()
            do {
                try bindAndServe(listenAddr: bindIP, bindIP: bindIP, ports: loopbackPorts)
            } catch let secondErr {
                stop()
                throw NSError(
                    domain: "my.ghostroute.ios.hotspot.relay",
                    code: 1,
                    userInfo: [
                        NSLocalizedDescriptionKey: "Could not start hotspot listener on \(bindIP) (\(firstErr.localizedDescription); \(secondErr.localizedDescription))."
                    ]
                )
            }
        }
    }

    func stop() {
        lock.lock()
        active = false
        activeBindIP = ""
        activePorts = nil
        let tcpSources = listenSources
        listenSources = []
        let uSrc = udpSource
        udpSource = nil
        udpListenFd = -1
        let sessions = Array(udpSessions.values)
        udpSessions.removeAll()
        let fds = Array(activeConns)
        activeConns.removeAll()
        clientTimestamps.removeAll()
        lock.unlock()

        for src in tcpSources {
            src.cancel()
        }
        uSrc?.cancel()
        for sess in sessions {
            sess.source?.cancel()
        }
        for fd in fds {
            Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
    }

    func activeClients() -> [String] {
        let cutoff = Date().timeIntervalSince1970 - 60.0
        lock.lock()
        clientTimestamps = clientTimestamps.filter { $0.value >= cutoff }
        let sorted = clientTimestamps.keys.sorted()
        lock.unlock()
        return sorted
    }

    private func recordClient(_ ip: String) {
        guard !ip.isEmpty else { return }
        let now = Date().timeIntervalSince1970
        lock.lock()
        if active {
            clientTimestamps[ip] = now
        }
        lock.unlock()
    }

    private func bindAndServe(listenAddr: String, bindIP: String, ports: LoopbackPorts) throws {
        let tcpMappings: [(listenPort: UInt16, targetPort: UInt16, name: String)] = [
            (18080, ports.pac, "PAC"),
            (10808, ports.socks, "SOCKS5"),
            (10809, ports.http, "HTTP"),
            (10810, ports.ss, "Shadowsocks")
        ]

        var openedTCP: [(fd: Int32, target: UInt16)] = []
        do {
            for item in tcpMappings {
                let fd = try createTCPListener(host: listenAddr, port: item.listenPort, label: item.name)
                openedTCP.append((fd, item.targetPort))
            }
            let uFd = try createUDPListener(host: listenAddr, port: 10810)

            lock.lock()
            active = true
            activeBindIP = bindIP
            activePorts = ports
            udpListenFd = uFd

            var toResume: [DispatchSourceRead] = []
            for entry in openedTCP {
                let lfd = entry.fd
                let targetPort = entry.target
                let src = DispatchSource.makeReadSource(fileDescriptor: lfd, queue: acceptQueue)
                src.setEventHandler { [weak self] in
                    self?.acceptAvailableClients(listenFd: lfd, targetPort: targetPort)
                }
                src.setCancelHandler {
                    Darwin.close(lfd)
                }
                listenSources.append(src)
                toResume.append(src)
            }

            let uSrc = DispatchSource.makeReadSource(fileDescriptor: uFd, queue: acceptQueue)
            uSrc.setEventHandler { [weak self] in
                self?.drainShadowsocksUDP(listenFd: uFd, targetPort: ports.ssUDP)
            }
            uSrc.setCancelHandler {
                Darwin.close(uFd)
            }
            udpSource = uSrc
            lock.unlock()

            for src in toResume {
                src.resume()
            }
            uSrc.resume()
        } catch {
            for entry in openedTCP {
                Darwin.close(entry.fd)
            }
            throw error
        }
    }

    private func createTCPListener(host: String, port: UInt16, label: String) throws -> Int32 {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw posixError("socket \(label):\(port)")
        }

        configureCommonSocketOpts(fd, nonBlocking: true)

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &addr.sin_addr) == 1 else {
            Darwin.close(fd)
            throw NSError(domain: "my.ghostroute.ios.hotspot.relay", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Invalid relay IP \(host)"
            ])
        }

        let bindRc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.bind(fd, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindRc == 0 else {
            let err = posixError("bind \(label) \(host):\(port)")
            Darwin.close(fd)
            throw err
        }

        guard Darwin.listen(fd, 128) == 0 else {
            let err = posixError("listen \(label) \(host):\(port)")
            Darwin.close(fd)
            throw err
        }
        return fd
    }

    private func createUDPListener(host: String, port: UInt16) throws -> Int32 {
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else {
            throw posixError("socket Shadowsocks UDP:\(port)")
        }

        configureCommonSocketOpts(fd, nonBlocking: true)

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &addr.sin_addr) == 1 else {
            Darwin.close(fd)
            throw NSError(domain: "my.ghostroute.ios.hotspot.relay", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Invalid relay UDP IP \(host)"
            ])
        }

        let bindRc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.bind(fd, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindRc == 0 else {
            let err = posixError("bind Shadowsocks UDP \(host):\(port)")
            Darwin.close(fd)
            throw err
        }
        return fd
    }

    private func acceptAvailableClients(listenFd: Int32, targetPort: UInt16) {
        while true {
            var peer = sockaddr_in()
            var peerLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFd = withUnsafeMutablePointer(to: &peer) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                    Darwin.accept(listenFd, saPtr, &peerLen)
                }
            }
            if clientFd < 0 {
                break
            }

            guard let peerIP = Self.allowedPrivateIPv4(peer.sin_addr) else {
                Darwin.close(clientFd)
                continue
            }

            guard connSem.wait(timeout: .now()) == .success else {
                Darwin.close(clientFd)
                continue
            }

            configureCommonSocketOpts(clientFd, nonBlocking: false)
            var nodelay: Int32 = 1
            setsockopt(clientFd, IPPROTO_TCP, TCP_NODELAY, &nodelay, socklen_t(MemoryLayout<Int32>.size))
            recordClient(peerIP)

            relayQueue.async { [weak self] in
                defer { self?.connSem.signal() }
                self?.relayTCPConnection(clientFd: clientFd, targetPort: targetPort)
            }
        }
    }

    private func relayTCPConnection(clientFd: Int32, targetPort: UInt16) {
        let upFd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard upFd >= 0 else {
            Darwin.close(clientFd)
            return
        }

        configureCommonSocketOpts(upFd, nonBlocking: false)
        var nodelay: Int32 = 1
        setsockopt(upFd, IPPROTO_TCP, TCP_NODELAY, &nodelay, socklen_t(MemoryLayout<Int32>.size))

        var dst = sockaddr_in()
        dst.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        dst.sin_family = sa_family_t(AF_INET)
        dst.sin_port = targetPort.bigEndian
        dst.sin_addr = in_addr(s_addr: UInt32(0x7F00_0001).bigEndian)

        let rc = withUnsafePointer(to: &dst) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.connect(upFd, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard rc == 0 else {
            Darwin.close(upFd)
            Darwin.close(clientFd)
            return
        }

        lock.lock()
        guard active else {
            lock.unlock()
            Darwin.close(upFd)
            Darwin.close(clientFd)
            return
        }
        activeConns.insert(clientFd)
        activeConns.insert(upFd)
        lock.unlock()

        let group = DispatchGroup()
        group.enter()
        relayQueue.async {
            Self.pumpBlocking(from: clientFd, to: upFd)
            Darwin.shutdown(upFd, SHUT_WR)
            group.leave()
        }
        group.enter()
        relayQueue.async {
            Self.pumpBlocking(from: upFd, to: clientFd)
            Darwin.shutdown(clientFd, SHUT_WR)
            group.leave()
        }
        group.wait()

        lock.lock()
        activeConns.remove(clientFd)
        activeConns.remove(upFd)
        lock.unlock()
        Darwin.close(clientFd)
        Darwin.close(upFd)
    }

    private func drainShadowsocksUDP(listenFd: Int32, targetPort: UInt16) {
        var buf = [UInt8](repeating: 0, count: 64 * 1024)
        for _ in 0..<16 {
            var from = sockaddr_in()
            var fromLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                    Darwin.recvfrom(listenFd, &buf, buf.count, 0, saPtr, &fromLen)
                }
            }
            if n <= 0 {
                break
            }
            guard let peerIP = Self.allowedPrivateIPv4(from.sin_addr) else {
                continue
            }
            recordClient(peerIP)

            guard let upFd = getOrCreateUDPSession(peerAddr: from, peerIP: peerIP, targetPort: targetPort, publicFd: listenFd) else {
                continue
            }
            _ = buf.withUnsafeBytes { raw in
                Darwin.send(upFd, raw.baseAddress, Int(n), 0)
            }
        }
    }

    private func getOrCreateUDPSession(peerAddr: sockaddr_in, peerIP: String, targetPort: UInt16, publicFd: Int32) -> Int32? {
        let key = (UInt64(UInt32(bigEndian: peerAddr.sin_addr.s_addr)) << 16) | UInt64(UInt16(bigEndian: peerAddr.sin_port))
        let now = Date().timeIntervalSince1970

        lock.lock()
        if !active {
            lock.unlock()
            return nil
        }
        if let existing = udpSessions[key] {
            existing.lastUsed = now
            let fd = existing.upFd
            lock.unlock()
            return fd
        }

        let cutoff = now - 60.0
        var expired: [UDPRelaySession] = []
        for (k, v) in udpSessions where v.lastUsed < cutoff || udpSessions.count >= 64 {
            udpSessions.removeValue(forKey: k)
            expired.append(v)
        }
        lock.unlock()

        for old in expired {
            old.source?.cancel()
        }

        let upFd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard upFd >= 0 else { return nil }
        configureCommonSocketOpts(upFd, nonBlocking: true)

        var dst = sockaddr_in()
        dst.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        dst.sin_family = sa_family_t(AF_INET)
        dst.sin_port = targetPort.bigEndian
        dst.sin_addr = in_addr(s_addr: UInt32(0x7F00_0001).bigEndian)

        let rc = withUnsafePointer(to: &dst) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.connect(upFd, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard rc == 0 else {
            Darwin.close(upFd)
            return nil
        }

        let session = UDPRelaySession(upFd: upFd, peerAddr: peerAddr, peerIP: peerIP, lastUsed: now)
        let src = DispatchSource.makeReadSource(fileDescriptor: upFd, queue: relayQueue)
        src.setEventHandler { [weak self, weak session] in
            guard let self, let session else { return }
            var buf = [UInt8](repeating: 0, count: 64 * 1024)
            for _ in 0..<16 {
                let n = Darwin.recv(upFd, &buf, buf.count, 0)
                if n <= 0 {
                    break
                }
                session.lastUsed = Date().timeIntervalSince1970
                self.recordClient(session.peerIP)
                self.lock.lock()
                let canSend = self.active && self.udpListenFd == publicFd
                self.lock.unlock()
                if canSend {
                    var target = session.peerAddr
                    _ = buf.withUnsafeBytes { raw in
                        withUnsafePointer(to: &target) { ptr in
                            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                                Darwin.sendto(publicFd, raw.baseAddress, Int(n), 0, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
                            }
                        }
                    }
                }
            }
        }
        src.setCancelHandler {
            Darwin.close(upFd)
        }
        session.source = src

        lock.lock()
        guard active else {
            lock.unlock()
            src.cancel()
            return nil
        }
        udpSessions[key] = session
        lock.unlock()

        src.resume()
        return upFd
    }

    private func configureCommonSocketOpts(_ fd: Int32, nonBlocking: Bool) {
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))

        let cur = Darwin.fcntl(fd, F_GETFL, 0)
        if cur >= 0 {
            let updated = nonBlocking ? (cur | O_NONBLOCK) : (cur & ~O_NONBLOCK)
            _ = Darwin.fcntl(fd, F_SETFL, updated)
        }
    }

    private static func pumpBlocking(from src: Int32, to dst: Int32) {
        var buf = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let n = Darwin.recv(src, &buf, buf.count, 0)
            if n < 0 {
                if errno == EINTR { continue }
                break
            }
            if n == 0 {
                break
            }
            var offset = 0
            while offset < n {
                let sent = buf.withUnsafeBytes { raw -> Int in
                    guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return -1 }
                    return Darwin.send(dst, base.advanced(by: offset), n - offset, 0)
                }
                if sent <= 0 {
                    if sent < 0 && errno == EINTR { continue }
                    return
                }
                offset += sent
            }
        }
    }

    private static func allowedPrivateIPv4(_ addr: in_addr) -> String? {
        let h = UInt32(bigEndian: addr.s_addr)
        let a = (h >> 24) & 0xFF
        let b = (h >> 16) & 0xFF
        let c = (h >> 8) & 0xFF
        let d = h & 0xFF
        let allowed = (a == 127)
            || (a == 10)
            || (a == 192 && b == 168)
            || (a == 172 && (16...31).contains(b))
            || (a == 169 && b == 254)
        guard allowed else { return nil }
        return "\(a).\(b).\(c).\(d)"
    }

    private func posixError(_ prefix: String) -> NSError {
        let code = errno
        let detail = String(cString: strerror(code))
        return NSError(domain: "my.ghostroute.ios.hotspot.relay", code: Int(code), userInfo: [
            NSLocalizedDescriptionKey: "\(prefix): \(detail)"
        ])
    }
}
