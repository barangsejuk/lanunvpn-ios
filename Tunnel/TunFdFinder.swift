import Foundation
import NetworkExtension
import Darwin

enum TunFdFinder {
    private struct CtlInfo {
        var ctl_id: UInt32 = 0
        var ctl_name: (
            CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar,
            CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar,
            CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar,
            CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar,
            CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar,
            CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar,
            CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar,
            CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar,
            CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar,
            CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar,
            CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar,
            CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar
        ) = (
            0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
            0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
            0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
            0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
            0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
            0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0
        )
    }

    private struct SockaddrCtl {
        var sc_len: UInt8 = 0
        var sc_family: UInt8 = 0
        var ss_sysaddr: UInt16 = 0
        var sc_id: UInt32 = 0
        var sc_unit: UInt32 = 0
        var sc_reserved: (UInt32, UInt32, UInt32, UInt32, UInt32) = (0, 0, 0, 0, 0)
    }

    static func findActiveUtun(matchingAddress targetIPv4: String = "198.18.0.1") -> (fd: Int32, name: String)? {
        let targetIfName = interfaceName(matchingIPv4: targetIPv4)
        guard let ctlId = queryUtunControlId() else {
            return nil
        }

        var fallback: (fd: Int32, name: String)?
        for fd: Int32 in 0..<1024 {
            var addr = SockaddrCtl()
            var len = socklen_t(MemoryLayout<SockaddrCtl>.size)
            let rc = withUnsafeMutablePointer(to: &addr) { ptr -> Int32 in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                    getpeername(fd, saPtr, &len)
                }
            }
            if rc == 0,
               len == socklen_t(MemoryLayout<SockaddrCtl>.size),
               addr.sc_family == UInt8(AF_SYSTEM),
               addr.ss_sysaddr == 2,
               addr.sc_id == ctlId {
                let name = utunIfName(fd: fd)
                if let targetIfName, name == targetIfName {
                    return (fd, name)
                }
                fallback = (fd, name)
            }
        }
        return fallback
    }

    static func findUtunFileDescriptor(packetFlow: NEPacketTunnelFlow) -> Int32? {
        if let active = findActiveUtun() {
            return active.fd
        }

        // Legacy fallback for older iOS releases
        if let fd = packetFlow.value(forKeyPath: "socket.fileDescriptor") as? Int32, fd >= 0 {
            return fd
        }
        return nil
    }

    private static func utunIfName(fd: Int32) -> String {
        var buf = [CChar](repeating: 0, count: 32)
        var len = socklen_t(buf.count)
        let rc = buf.withUnsafeMutableBufferPointer { ptr in
            getsockopt(fd, 2, 2, ptr.baseAddress, &len) // SYSPROTO_CONTROL = 2, UTUN_OPT_IFNAME = 2
        }
        guard rc == 0 else { return "" }
        buf[buf.count - 1] = 0
        return String(cString: buf)
    }

    private static func interfaceName(matchingIPv4 targetIPv4: String) -> String? {
        var targetAddr = in_addr()
        guard inet_pton(AF_INET, targetIPv4, &targetAddr) == 1 else {
            return nil
        }
        var ifaddrsPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrsPtr) == 0, let head = ifaddrsPtr else {
            return nil
        }
        defer { freeifaddrs(head) }

        var cursor: UnsafeMutablePointer<ifaddrs>? = head
        while let ifa = cursor {
            if let sa = ifa.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) {
                var sin = sockaddr_in()
                memcpy(&sin, sa, MemoryLayout<sockaddr_in>.size)
                if sin.sin_addr.s_addr == targetAddr.s_addr, let cName = ifa.pointee.ifa_name {
                    return String(cString: cName)
                }
            }
            cursor = ifa.pointee.ifa_next
        }
        return nil
    }

    private static func queryUtunControlId() -> UInt32? {
        let ctlSock = socket(AF_SYSTEM, SOCK_DGRAM, 2) // SYSPROTO_CONTROL = 2
        guard ctlSock >= 0 else { return nil }
        defer { close(ctlSock) }

        var info = CtlInfo()
        let name = "com.apple.net.utun_control"
        _ = name.withCString { cStr in
            withUnsafeMutablePointer(to: &info.ctl_name) { tupPtr in
                tupPtr.withMemoryRebound(to: CChar.self, capacity: 96) { dst in
                    strncpy(dst, cStr, 95)
                }
            }
        }

        // CTLIOCGINFO = _IOWR('N', 3, struct ctl_info) = 0xc0644e03
        let ctliocginfo: UInt = 0xc0644e03
        guard ioctl(ctlSock, ctliocginfo, &info) == 0 else {
            return nil
        }
        return info.ctl_id
    }
}
