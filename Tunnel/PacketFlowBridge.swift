import Foundation
import NetworkExtension
import Darwin

/// Bridges iOS NEPacketTunnelFlow packet I/O to a POSIX AF_UNIX datagram socketpair
/// expected by hev-socks5-tunnel (4-byte network-order AF_INET/AF_INET6 prefix + IP packet).
final class PacketFlowBridge {
    private static let maxDatagramPayload = 2040

    private let packetFlow: NEPacketTunnelFlow
    private let ioQueue = DispatchQueue(label: "my.ghostroute.ios.tunnel.flow", qos: .userInitiated)
    private let lock = NSLock()

    private var _tunnelFd: Int32
    private var appFd: Int32
    private var readSource: DispatchSourceRead?
    private var started = false
    private var stopped = false

    var tunnelFd: Int32 {
        lock.lock()
        defer { lock.unlock() }
        return _tunnelFd
    }

    init?(packetFlow: NEPacketTunnelFlow) {
        var fds: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_DGRAM, 0, &fds) == 0 else {
            return nil
        }

        Self.configureSocket(fds[0])
        Self.configureSocket(fds[1])

        let flags = fcntl(fds[1], F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(fds[1], F_SETFL, flags | O_NONBLOCK)
        }

        self.packetFlow = packetFlow
        self._tunnelFd = fds[0]
        self.appFd = fds[1]
    }

    deinit {
        stop()
        closeTunnelFd()
    }

    func start() {
        lock.lock()
        if started || stopped || appFd < 0 {
            lock.unlock()
            return
        }
        started = true
        let fd = appFd
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: ioQueue)
        readSource = source
        lock.unlock()

        source.setEventHandler { [weak self] in
            self?.drainSocketToPacketFlow(fd: fd)
        }
        source.setCancelHandler { [weak self] in
            Darwin.close(fd)
            self?.lock.lock()
            if self?.appFd == fd {
                self?.appFd = -1
            }
            self?.lock.unlock()
        }
        source.resume()

        schedulePacketFlowRead()
    }

    func stop() {
        lock.lock()
        if stopped {
            lock.unlock()
            return
        }
        stopped = true
        let source = readSource
        readSource = nil
        let fd = appFd
        if source == nil && fd >= 0 {
            appFd = -1
        }
        lock.unlock()

        if let source {
            source.cancel()
        } else if fd >= 0 {
            Darwin.close(fd)
        }
    }

    func closeTunnelFd() {
        lock.lock()
        let fd = _tunnelFd
        _tunnelFd = -1
        lock.unlock()
        if fd >= 0 {
            Darwin.close(fd)
        }
    }

    private func schedulePacketFlowRead() {
        lock.lock()
        let isStopped = stopped || appFd < 0
        lock.unlock()
        guard !isStopped else { return }

        packetFlow.readPackets { [weak self] packets, protocols in
            guard let self else { return }
            self.forwardPacketsToTunnel(packets, protocols: protocols)
            self.schedulePacketFlowRead()
        }
    }

    private func forwardPacketsToTunnel(_ packets: [Data], protocols: [NSNumber]) {
        guard !packets.isEmpty else { return }

        lock.lock()
        let fd = appFd
        let isStopped = stopped
        lock.unlock()
        guard !isStopped, fd >= 0 else { return }

        let count = min(packets.count, protocols.count)
        for idx in 0..<count {
            let packet = packets[idx]
            guard !packet.isEmpty, packet.count <= Self.maxDatagramPayload else {
                continue
            }

            let rawFamily = protocols[idx].int32Value
            let family: UInt32
            if rawFamily == AF_INET || rawFamily == AF_INET6 {
                family = UInt32(bitPattern: rawFamily)
            } else {
                let ipVersion = (packet[packet.startIndex] >> 4) & 0x0F
                family = UInt32(ipVersion == 6 ? AF_INET6 : AF_INET)
            }

            var mutableProto = family.bigEndian
            for attempt in 0..<2 {
                let rc = withUnsafeBytes(of: &mutableProto) { protoRaw -> ssize_t in
                    guard let protoBase = protoRaw.baseAddress else { return -1 }
                    return packet.withUnsafeBytes { pktRaw -> ssize_t in
                        guard let pktBase = pktRaw.baseAddress else { return -1 }
                        var iov = (
                            iovec(
                                iov_base: UnsafeMutableRawPointer(mutating: protoBase),
                                iov_len: MemoryLayout<UInt32>.size
                            ),
                            iovec(
                                iov_base: UnsafeMutableRawPointer(mutating: pktBase),
                                iov_len: packet.count
                            )
                        )
                        return withUnsafeMutablePointer(to: &iov) { tuplePtr in
                            tuplePtr.withMemoryRebound(to: iovec.self, capacity: 2) { iovPtr in
                                Darwin.writev(fd, iovPtr, 2)
                            }
                        }
                    }
                }
                if rc >= 0 {
                    break
                }
                let err = errno
                if err == EINTR && attempt == 0 {
                    continue
                }
                if err == EAGAIN || err == EWOULDBLOCK || err == ENOBUFS {
                    break
                }
                if err == EBADF || err == EPIPE || err == ENOTCONN {
                    return
                }
                break
            }
        }
    }

    private func drainSocketToPacketFlow(fd: Int32) {
        var batchPackets: [Data] = []
        var batchProtos: [NSNumber] = []
        batchPackets.reserveCapacity(32)
        batchProtos.reserveCapacity(32)

        var buf = [UInt8](repeating: 0, count: 4096)
        for _ in 0..<64 {
            lock.lock()
            let active = !stopped && appFd == fd
            lock.unlock()
            guard active else { break }

            let n = Darwin.read(fd, &buf, buf.count)
            if n < 0 {
                let err = errno
                if err == EINTR {
                    continue
                }
                break
            }
            if n == 0 {
                break
            }
            if n <= 4 {
                continue
            }

            let rawFamily = (UInt32(buf[0]) << 24)
                | (UInt32(buf[1]) << 16)
                | (UInt32(buf[2]) << 8)
                | UInt32(buf[3])
            let family: Int32
            if rawFamily == UInt32(AF_INET) || rawFamily == UInt32(AF_INET6) {
                family = Int32(bitPattern: rawFamily)
            } else {
                let ipVersion = (buf[4] >> 4) & 0x0F
                family = (ipVersion == 6) ? AF_INET6 : AF_INET
            }

            batchPackets.append(Data(buf[4..<n]))
            batchProtos.append(NSNumber(value: family))
        }

        if !batchPackets.isEmpty {
            packetFlow.writePackets(batchPackets, withProtocols: batchProtos)
        }
    }

    private static func configureSocket(_ fd: Int32) {
        var yes: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))

        for size: Int32 in [262_144, 131_072, 65_536] {
            var val = size
            if setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &val, socklen_t(MemoryLayout<Int32>.size)) == 0 {
                break
            }
        }
        for size: Int32 in [262_144, 131_072, 65_536] {
            var val = size
            if setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &val, socklen_t(MemoryLayout<Int32>.size)) == 0 {
                break
            }
        }
    }
}
