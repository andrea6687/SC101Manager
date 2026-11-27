import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Thin BSD-socket wrapper. Needed instead of Network.framework because broadcast UDP bound to a
/// specific interface (IP_BOUND_IF, required so FIND/RESOLVE go out on the LAN interface and not
/// a VPN/utun) isn't exposed by NWConnection.
final class UDPSocket: @unchecked Sendable {
    private let fd: Int32
    let port: UInt16

    /// IPPROTO_IP / IP_BOUND_IF on Darwin. Not in the public Darwin module.
    private static let IP_BOUND_IF: Int32 = 25

    init(boundInterface: String?, port: UInt16 = 0, broadcast: Bool = false) throws {
        self.port = port
        fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else {
            throw SC101Error.socketError("socket() failed: \(String(cString: strerror(errno)))")
        }

        if broadcast {
            var one: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &one, socklen_t(MemoryLayout<Int32>.size))
        }
        // Default UDP send buffer on macOS is 9216 bytes: too small for 16 KB PUTs.
        var bufSize: Int32 = 2 * 1024 * 1024
        setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &bufSize, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &bufSize, socklen_t(MemoryLayout<Int32>.size))
        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        if let ifname = boundInterface {
            var idx = if_nametoindex(ifname)
            if idx != 0 {
                setsockopt(fd, IPPROTO_IP, UDPSocket.IP_BOUND_IF, &idx, socklen_t(MemoryLayout<UInt32>.size))
            }
        }

        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = INADDR_ANY
        let bindResult = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sp in
                bind(fd, sp, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            Darwin.close(fd)
            throw SC101Error.socketError("bind() failed: \(String(cString: strerror(errno)))")
        }
    }

    func send(_ data: Data, to host: String, port: UInt16) throws {
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_aton(host, &addr.sin_addr) != 0 else {
            throw SC101Error.socketError("bad address \(host)")
        }
        let sent = data.withUnsafeBytes { buf -> Int in
            withUnsafePointer(to: &addr) { ptr -> Int in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sp in
                    sendto(fd, buf.baseAddress, buf.count, 0, sp, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        guard sent == data.count else {
            throw SC101Error.socketError("sendto() failed: \(String(cString: strerror(errno)))")
        }
    }

    /// Receives one datagram within `timeout` seconds; returns nil on timeout.
    func receive(timeout: TimeInterval, maxSize: Int = 65536) throws -> (data: Data, from: String)? {
        let clamped = max(0.001, timeout)
        var tv = timeval(tv_sec: Int(clamped), tv_usec: Int32((clamped - Double(Int(clamped))) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var buffer = [UInt8](repeating: 0, count: maxSize)
        var fromAddr = sockaddr_in()
        var fromLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let n = withUnsafeMutablePointer(to: &fromAddr) { ptr -> Int in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sp in
                recvfrom(fd, &buffer, buffer.count, 0, sp, &fromLen)
            }
        }
        if n < 0 {
            if errno == EAGAIN || errno == EWOULDBLOCK { return nil }
            throw SC101Error.socketError("recvfrom() failed: \(String(cString: strerror(errno)))")
        }
        let fromIP = String(cString: inet_ntoa(fromAddr.sin_addr))
        return (Data(buffer[0..<n]), fromIP)
    }

    func close() {
        Darwin.close(fd)
    }

    deinit { Darwin.close(fd) }
}
