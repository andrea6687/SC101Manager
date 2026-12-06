import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Owns a POSIX file descriptor and closes it at most once, even across explicit `close()`,
/// concurrent calls, and `deinit`.
final class OwnedFD: @unchecked Sendable {
    private var fd: Int32
    private let lock = NSLock()

    init(_ fd: Int32) { self.fd = fd }

    var raw: Int32 {
        lock.lock(); defer { lock.unlock() }
        return fd
    }

    func close(beforeClose: ((Int32) -> Void)? = nil) {
        lock.lock()
        let current = fd
        fd = -1
        lock.unlock()
        if current >= 0 {
            beforeClose?(current)
            Darwin.close(current)
        }
    }

    deinit { close() }
}

/// Thin BSD-socket wrapper. Needed instead of Network.framework because broadcast UDP bound to a
/// specific interface (IP_BOUND_IF, required so FIND/RESOLVE go out on the LAN interface and not
/// a VPN/utun) isn't exposed by NWConnection.
final class UDPSocket: @unchecked Sendable {
    private let fd: OwnedFD
    let port: UInt16

    /// IPPROTO_IP / IP_BOUND_IF on Darwin. Not in the public Darwin module.
    private static let IP_BOUND_IF: Int32 = 25

    init(boundInterface: String?, port: UInt16 = 0, broadcast: Bool = false) throws {
        self.port = port
        let rawFD = socket(AF_INET, SOCK_DGRAM, 0)
        guard rawFD >= 0 else {
            throw SC101Error.socketError("socket() failed: \(String(cString: strerror(errno)))")
        }
        let owned = OwnedFD(rawFD)

        if broadcast {
            var one: Int32 = 1
            setsockopt(rawFD, SOL_SOCKET, SO_BROADCAST, &one, socklen_t(MemoryLayout<Int32>.size))
        }
        // Default UDP send buffer on macOS is 9216 bytes: too small for 16 KB PUTs.
        var bufSize: Int32 = 2 * 1024 * 1024
        setsockopt(rawFD, SOL_SOCKET, SO_SNDBUF, &bufSize, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(rawFD, SOL_SOCKET, SO_RCVBUF, &bufSize, socklen_t(MemoryLayout<Int32>.size))
        var reuse: Int32 = 1
        setsockopt(rawFD, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        if let ifname = boundInterface {
            var idx = if_nametoindex(ifname)
            if idx != 0 {
                setsockopt(rawFD, IPPROTO_IP, UDPSocket.IP_BOUND_IF, &idx, socklen_t(MemoryLayout<UInt32>.size))
            }
        }

        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = INADDR_ANY
        let bindResult = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sp in
                bind(rawFD, sp, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            throw SC101Error.socketError("bind() failed: \(String(cString: strerror(errno)))")
        }
        self.fd = owned
    }

    func send(_ data: Data, to host: String, port: UInt16) throws {
        let rawFD = fd.raw
        guard rawFD >= 0 else { throw SC101Error.socketError("socket is closed") }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_aton(host, &addr.sin_addr) != 0 else {
            throw SC101Error.socketError("bad address \(host)")
        }
        let sent = data.withUnsafeBytes { buf -> Int in
            withUnsafePointer(to: &addr) { ptr -> Int in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sp in
                    sendto(rawFD, buf.baseAddress, buf.count, 0, sp, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        guard sent == data.count else {
            throw SC101Error.socketError("sendto() failed: \(String(cString: strerror(errno)))")
        }
    }

    /// Receives one datagram within `timeout` seconds; returns nil on timeout.
    func receive(timeout: TimeInterval, maxSize: Int = 65536) throws -> (data: Data, from: String)? {
        let rawFD = fd.raw
        guard rawFD >= 0 else { throw SC101Error.socketError("socket is closed") }
        let clamped = max(0.001, timeout)
        var tv = timeval(tv_sec: Int(clamped), tv_usec: Int32((clamped - Double(Int(clamped))) * 1_000_000))
        setsockopt(rawFD, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var buffer = [UInt8](repeating: 0, count: maxSize)
        var fromAddr = sockaddr_in()
        var fromLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let n = withUnsafeMutablePointer(to: &fromAddr) { ptr -> Int in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sp in
                recvfrom(rawFD, &buffer, buffer.count, 0, sp, &fromLen)
            }
        }
        if n < 0 {
            if errno == EAGAIN || errno == EWOULDBLOCK { return nil }
            throw SC101Error.socketError("recvfrom() failed: \(String(cString: strerror(errno)))")
        }
        let fromIP = String(cString: inet_ntoa(fromAddr.sin_addr))
        return (Data(buffer[0..<n]), fromIP)
    }

    func close() { fd.close() }
}
