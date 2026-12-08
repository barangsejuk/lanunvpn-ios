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

    static func findUtunFileDescriptor(packetFlow: NEPacketTunnelFlow) -> Int32? {
        if let ctlId = queryUtunControlId() {
            var found: Int32?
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
                    found = fd
                }
            }
            if let found {
                return found
            }
        }

        // Legacy fallback for older iOS releases
        if let fd = packetFlow.value(forKeyPath: "socket.fileDescriptor") as? Int32, fd >= 0 {
            return fd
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
