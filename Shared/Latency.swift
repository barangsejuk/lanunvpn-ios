import Foundation
import Darwin

enum Latency {
    static let unavailable = -1

    static func tcpPing(host: String, port: Int, timeoutMs: Int = 3000) async -> Int {
        guard !host.isEmpty, (1...65535).contains(port) else { return unavailable }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let ms = measureConnect(host: host, port: port, timeoutMs: timeoutMs)
                continuation.resume(returning: ms)
            }
        }
    }

    private static func measureConnect(host: String, port: Int, timeoutMs: Int) -> Int {
        var hints = addrinfo(
            ai_flags: 0,
            ai_family: AF_UNSPEC,
            ai_socktype: SOCK_STREAM,
            ai_protocol: IPPROTO_TCP,
            ai_addrlen: 0,
            ai_canonname: nil,
            ai_addr: nil,
            ai_next: nil
        )
        var res: UnsafeMutablePointer<addrinfo>?
        let portStr = String(port)
        guard getaddrinfo(host, portStr, &hints, &res) == 0, let first = res else {
            return unavailable
        }
        defer { freeaddrinfo(res) }

        var ptr: UnsafeMutablePointer<addrinfo>? = first
        while let cur = ptr {
            let fd = socket(cur.pointee.ai_family, cur.pointee.ai_socktype, cur.pointee.ai_protocol)
            if fd >= 0 {
                let flags = fcntl(fd, F_GETFL, 0)
                _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

                let start = DispatchTime.now().uptimeNanoseconds
                let rc = Darwin.connect(fd, cur.pointee.ai_addr, cur.pointee.ai_addrlen)
                if rc == 0 {
                    let elapsed = Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
                    close(fd)
                    return max(1, elapsed)
                }
                if errno == EINPROGRESS {
                    var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    let pollRc = poll(&pfd, 1, Int32(timeoutMs))
                    if pollRc > 0 && (pfd.revents & Int16(POLLOUT)) != 0 {
                        var soErr: Int32 = 0
                        var len = socklen_t(MemoryLayout<Int32>.size)
                        if getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &len) == 0 && soErr == 0 {
                            let elapsed = Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
                            close(fd)
                            return max(1, elapsed)
                        }
                    }
                }
                close(fd)
            }
            ptr = cur.pointee.ai_next
        }
        return unavailable
    }
}
