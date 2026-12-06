import Foundation
#if canImport(Darwin)
import Darwin
#endif

// A minimal NFSv3 + MOUNTv3 server (ONC RPC over TCP, RFC 1813 / RFC 5531) on 127.0.0.1 that
// exports one file, `volume.img`, whose bytes are the sectors of one SC101 volume. macOS's built-in
// NFS client mounts it (no kext), and `hdiutil attach` turns the file into a real /dev/disk.

struct XDRWriter {
    var d: [UInt8] = []
    init() { d.reserveCapacity(256) }
    mutating func u32(_ v: UInt32) {
        d.append(UInt8(v >> 24)); d.append(UInt8((v >> 16) & 0xff)); d.append(UInt8((v >> 8) & 0xff)); d.append(UInt8(v & 0xff))
    }
    mutating func u64(_ v: UInt64) { u32(UInt32(v >> 32)); u32(UInt32(v & 0xffff_ffff)) }
    mutating func bool(_ b: Bool) { u32(b ? 1 : 0) }
    mutating func opaque<C: Collection>(_ b: C) where C.Element == UInt8 {
        u32(UInt32(b.count)); d.append(contentsOf: b)
        let pad = (4 - b.count % 4) % 4
        if pad > 0 { d.append(contentsOf: [UInt8](repeating: 0, count: pad)) }
    }
    mutating func fixed(_ b: [UInt8]) { d.append(contentsOf: b) }
    mutating func string(_ s: String) { opaque(Array(s.utf8)) }
}

struct XDRReader {
    let b: [UInt8]
    var p = 0
    init(_ b: [UInt8]) { self.b = b }
    struct Short: Error {}
    mutating func u32() throws -> UInt32 {
        guard p + 4 <= b.count else { throw Short() }
        defer { p += 4 }
        return (UInt32(b[p]) << 24) | (UInt32(b[p + 1]) << 16) | (UInt32(b[p + 2]) << 8) | UInt32(b[p + 3])
    }
    mutating func u64() throws -> UInt64 { (UInt64(try u32()) << 32) | UInt64(try u32()) }
    mutating func opaque() throws -> ArraySlice<UInt8> {
        let n = Int(try u32())
        guard n >= 0, p + n <= b.count else { throw Short() }
        let out = b[p..<(p + n)]
        p += n + (4 - n % 4) % 4
        return out
    }
    mutating func fixed(_ n: Int) throws -> ArraySlice<UInt8> {
        guard p + n <= b.count else { throw Short() }
        defer { p += n }
        return b[p..<(p + n)]
    }
}

public final class NFSBridge: @unchecked Sendable {
    public let client: SC101Client
    /// The volume's pieces joined end to end (one for a plain volume).
    public let segments: [SC101Segment]
    public var volumeIP: String { segments[0].ip }
    public let sizeBytes: UInt64
    public static let fileName = "volume.img"
    public private(set) var port: UInt16 = 0

    private var listenFD: OwnedFD?
    private let listenLock = NSLock()
    private let writeLock = NSLock()
    private let ioSlots = DispatchSemaphore(value: 8)
    private let startTime = UInt32(Date().timeIntervalSince1970)
    private let uid = getuid(), gid = getgid()
    private let writeVerf: [UInt8] = (0..<8).map { _ in UInt8.random(in: 0...255) }

    private let rootFH = Array("SC101-ROOT-0001".utf8) + [0]
    private let imgFH = Array("SC101-IMAGE-001".utf8) + [0]

    /// Called with a short line for every I/O error, for logging.
    public var onError: (@Sendable (String) -> Void)?

    /// The volume's read and write passwords ("" when it has none).
    private let readPassword: String
    private let writePassword: String

    public convenience init(client: SC101Client, volumeIP: String, sizeBytes: UInt64, readPassword: String = "", writePassword: String = "") {
        self.init(client: client, segments: [SC101Segment(ip: volumeIP, sizeBytes: sizeBytes)],
                  readPassword: readPassword, writePassword: writePassword)
    }

    public init(client: SC101Client, segments: [SC101Segment], readPassword: String = "", writePassword: String = "") {
        precondition(!segments.isEmpty)
        self.client = client
        self.segments = segments
        self.sizeBytes = segments.reduce(0) { $0 + $1.sizeBytes }
        self.readPassword = readPassword
        self.writePassword = writePassword
    }

    // MARK: TCP listener

    public func start(port requested: UInt16 = 0) throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SC101Error.socketError("socket: \(String(cString: strerror(errno)))") }
        let owned = OwnedFD(fd)
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = requested.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let rc = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard rc == 0, listen(fd, 16) == 0 else {
            throw SC101Error.socketError("bind/listen: \(String(cString: strerror(errno)))")
        }
        var bound = sockaddr_in(); var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &bound) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
        port = UInt16(bigEndian: bound.sin_port)
        listenLock.lock()
        let previous = listenFD
        listenFD = owned
        listenLock.unlock()
        previous?.close { shutdown($0, SHUT_RDWR) }
        let t = Thread { [weak self] in self?.acceptLoop(owned) }
        t.name = "sc101-nfs-accept"
        t.start()
    }

    public func stop() {
        listenLock.lock()
        let owned = listenFD
        listenFD = nil
        listenLock.unlock()
        owned?.close { shutdown($0, SHUT_RDWR) }
    }

    deinit { stop() }

    private func acceptLoop(_ owned: OwnedFD) {
        while true {
            let fd = owned.raw
            guard fd >= 0 else { return }
            let c = accept(fd, nil, nil)
            if c < 0 { if errno == EINTR { continue }; return }
            var one: Int32 = 1
            setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(c, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
            let t = Thread { [weak self] in self?.serve(connection: c) }
            t.name = "sc101-nfs-conn"
            t.start()
        }
    }

    private func readFully(_ fd: Int32, _ n: Int) -> [UInt8]? {
        var buf = [UInt8](repeating: 0, count: n)
        var got = 0
        while got < n {
            let r = buf.withUnsafeMutableBytes { recv(fd, $0.baseAddress! + got, n - got, 0) }
            if r <= 0 { if r < 0 && errno == EINTR { continue }; return nil }
            got += r
        }
        return buf
    }

    private func serve(connection fd: Int32) {
        let sendLock = NSLock()
        let group = DispatchGroup()
        defer { group.wait(); Darwin.close(fd) }
        while true {
            var message: [UInt8] = []
            var last = false
            while !last {
                guard let h = readFully(fd, 4) else { return }
                let mark = (UInt32(h[0]) << 24) | (UInt32(h[1]) << 16) | (UInt32(h[2]) << 8) | UInt32(h[3])
                last = mark & 0x8000_0000 != 0
                let len = Int(mark & 0x7fff_ffff)
                guard len <= 4 << 20, let body = readFully(fd, len) else { return }
                message += body
            }
            // Requests run concurrently (the NFS client pipelines reads); replies are tagged by xid.
            let request = message
            ioSlots.wait()
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                defer { ioSlots.signal(); group.leave() }
                guard let reply = handle(request) else { return }
                var out = [UInt8]()
                out.reserveCapacity(reply.count + 4)
                let mark = UInt32(reply.count) | 0x8000_0000
                out += [UInt8(mark >> 24), UInt8((mark >> 16) & 0xff), UInt8((mark >> 8) & 0xff), UInt8(mark & 0xff)]
                out += reply
                sendLock.lock(); defer { sendLock.unlock() }
                var sent = 0
                while sent < out.count {
                    let r = out.withUnsafeBytes { send(fd, $0.baseAddress! + sent, out.count - sent, 0) }
                    if r <= 0 { if r < 0 && errno == EINTR { continue }; return }
                    sent += r
                }
            }
        }
    }

    // MARK: RPC dispatch

    private func handle(_ msg: [UInt8]) -> [UInt8]? {
        var r = XDRReader(msg)
        do {
            let xid = try r.u32()
            guard try r.u32() == 0 else { return nil } // CALL
            _ = try r.u32() // rpcvers
            let prog = try r.u32(), vers = try r.u32(), proc = try r.u32()
            _ = try r.u32(); _ = try r.opaque() // cred
            _ = try r.u32(); _ = try r.opaque() // verf
            var w = XDRWriter()
            w.u32(xid); w.u32(1); w.u32(0) // REPLY, MSG_ACCEPTED
            w.u32(0); w.u32(0)             // verf AUTH_NONE
            switch prog {
            case 100005:
                if vers != 3 { w.u32(2); w.u32(3); w.u32(3) } else { mountProc(proc, &r, &w) }
            case 100003:
                if vers != 3 { w.u32(2); w.u32(3); w.u32(3) } else { nfsProc(proc, &r, &w) }
            default:
                w.u32(1) // PROG_UNAVAIL
            }
            return w.d
        } catch {
            return nil
        }
    }

    private func mountProc(_ proc: UInt32, _ r: inout XDRReader, _ w: inout XDRWriter) {
        switch proc {
        case 0, 3, 4: w.u32(0) // NULL, UMNT, UMNTALL
        case 1: // MNT
            w.u32(0); w.u32(0); w.opaque(rootFH)
            w.u32(1); w.u32(1) // auth flavors: AUTH_UNIX
        case 2: w.u32(0); w.bool(false) // DUMP: empty
        case 5: // EXPORT
            w.u32(0); w.bool(true); w.string("/"); w.bool(false); w.bool(false)
        default: w.u32(3) // PROC_UNAVAIL
        }
    }

    // MARK: NFSv3

    private enum Obj { case root, image, bad }
    private func obj(_ fh: ArraySlice<UInt8>) -> Obj {
        if fh.elementsEqual(rootFH) { return .root }
        if fh.elementsEqual(imgFH) { return .image }
        return .bad
    }

    private func fattr(_ w: inout XDRWriter, _ o: Obj) {
        let dir = o == .root
        w.u32(dir ? 2 : 1)
        w.u32(dir ? 0o755 : 0o644)
        w.u32(dir ? 2 : 1)
        w.u32(uid); w.u32(gid)
        let size = dir ? 4096 : sizeBytes
        w.u64(size); w.u64(size)
        w.u32(0); w.u32(0)            // rdev
        w.u64(0x5C101)                 // fsid
        w.u64(dir ? 1 : 2)             // fileid
        for _ in 0..<3 { w.u32(startTime); w.u32(0) } // atime, mtime, ctime
    }
    private func postOp(_ w: inout XDRWriter, _ o: Obj) {
        if o == .bad { w.bool(false) } else { w.bool(true); fattr(&w, o) }
    }
    private func wcc(_ w: inout XDRWriter, _ o: Obj) { w.bool(false); postOp(&w, o) }

    private static let OK: UInt32 = 0, NOENT: UInt32 = 2, IO: UInt32 = 5, ACCES: UInt32 = 13,
                       ISDIR: UInt32 = 21, INVAL: UInt32 = 22, FBIG: UInt32 = 27, NOTSUPP: UInt32 = 10004,
                       BADHANDLE: UInt32 = 10001
    private static let maxIO: UInt32 = 65536

    private func nfsProc(_ proc: UInt32, _ r: inout XDRReader, _ w: inout XDRWriter) {
        do {
            if proc == 0 { w.u32(0); return } // NULL
            let fh = try r.opaque()
            let o = obj(fh)
            switch proc {
            case 1: // GETATTR
                w.u32(0)
                if o == .bad { w.u32(Self.BADHANDLE) } else { w.u32(Self.OK); fattr(&w, o) }
            case 2: // SETATTR: accepted and ignored (size is fixed by the device)
                w.u32(0); w.u32(o == .bad ? Self.BADHANDLE : Self.OK); wcc(&w, o)
            case 3: // LOOKUP
                let name = String(decoding: try r.opaque(), as: UTF8.self)
                w.u32(0)
                if o == .root, name == Self.fileName || name == "." || name == ".." {
                    let target: Obj = name == Self.fileName ? .image : .root
                    w.u32(Self.OK); w.opaque(target == .image ? imgFH : rootFH); postOp(&w, target); postOp(&w, .root)
                } else {
                    w.u32(o == .bad ? Self.BADHANDLE : Self.NOENT); postOp(&w, o)
                }
            case 4: // ACCESS: grant what is asked
                let mask = try r.u32()
                w.u32(0); w.u32(Self.OK); postOp(&w, o); w.u32(mask)
            case 6: // READ
                let offset = try r.u64(), count = min(try r.u32(), Self.maxIO)
                w.u32(0)
                guard o == .image else { w.u32(o == .root ? Self.ISDIR : Self.BADHANDLE); postOp(&w, o); return }
                let n = offset >= sizeBytes ? 0 : Int(min(UInt64(count), sizeBytes - offset))
                do {
                    let data = try readBytes(offset: offset, length: n)
                    w.u32(Self.OK); postOp(&w, o); w.u32(UInt32(n)); w.bool(offset + UInt64(n) >= sizeBytes); w.opaque(data)
                } catch {
                    onError?("read @\(offset) +\(n): \(error)")
                    w.u32(Self.IO); postOp(&w, o)
                }
            case 7: // WRITE
                let offset = try r.u64(); _ = try r.u32(); _ = try r.u32()
                let data = try r.opaque()
                w.u32(0)
                guard o == .image else { w.u32(o == .root ? Self.ISDIR : Self.BADHANDLE); wcc(&w, o); return }
                guard offset + UInt64(data.count) <= sizeBytes else { w.u32(Self.FBIG); wcc(&w, o); return }
                do {
                    try writeBytes(offset: offset, data: data)
                    w.u32(Self.OK); wcc(&w, o); w.u32(UInt32(data.count)); w.u32(2); w.fixed(writeVerf) // FILE_SYNC
                } catch {
                    onError?("write @\(offset) +\(data.count): \(error)")
                    w.u32(Self.IO); wcc(&w, o)
                }
            case 8, 9, 10, 11, 12, 13: // CREATE MKDIR SYMLINK MKNOD REMOVE RMDIR
                w.u32(0); w.u32(Self.ACCES); wcc(&w, o)
            case 14: w.u32(0); w.u32(Self.ACCES); wcc(&w, o); wcc(&w, o) // RENAME
            case 15: w.u32(0); w.u32(Self.ACCES); postOp(&w, o); wcc(&w, .root) // LINK
            case 16, 17: // READDIR, READDIRPLUS
                let cookie = try r.u64(); _ = try r.fixed(8)
                w.u32(0)
                guard o == .root else { w.u32(o == .image ? 20 : Self.BADHANDLE); postOp(&w, o); return } // NOTDIR
                w.u32(Self.OK); postOp(&w, .root); w.fixed([UInt8](repeating: 0, count: 8))
                let entries: [(String, UInt64, Obj)] = [(".", 1, .root), ("..", 1, .root), (Self.fileName, 2, .image)]
                for (i, e) in entries.enumerated() where UInt64(i + 1) > cookie {
                    w.bool(true); w.u64(e.1); w.string(e.0); w.u64(UInt64(i + 1))
                    if proc == 17 { postOp(&w, e.2); w.bool(true); w.opaque(e.2 == .image ? imgFH : rootFH) }
                }
                w.bool(false); w.bool(true) // end, eof
            case 18: // FSSTAT
                w.u32(0); w.u32(Self.OK); postOp(&w, o)
                w.u64(sizeBytes); w.u64(0); w.u64(0); w.u64(2); w.u64(0); w.u64(0); w.u32(0)
            case 19: // FSINFO
                w.u32(0); w.u32(Self.OK); postOp(&w, o)
                w.u32(Self.maxIO); w.u32(Self.maxIO); w.u32(512)
                w.u32(Self.maxIO); w.u32(Self.maxIO); w.u32(512)
                w.u32(4096); w.u64(sizeBytes); w.u32(1); w.u32(0); w.u32(0x18)
            case 20: // PATHCONF
                w.u32(0); w.u32(Self.OK); postOp(&w, o)
                w.u32(1); w.u32(255); w.bool(true); w.bool(true); w.bool(false); w.bool(true)
            case 21: // COMMIT: every WRITE is already FILE_SYNC
                w.u32(0); w.u32(Self.OK); wcc(&w, o); w.fixed(writeVerf)
            default:
                w.u32(3) // PROC_UNAVAIL
            }
        } catch {
            if w.d.count > 20 { w.d.removeSubrange(20...) } // keep only the RPC reply header
            w.u32(4) // GARBAGE_ARGS
        }
    }

    // MARK: byte <-> sector mapping

    /// Splits a byte range of the joined volume into (segment, offset inside it, length) pieces.
    static func pieces(of segments: [SC101Segment], offset: UInt64, length: Int) -> [(segment: Int, offset: UInt64, length: Int)] {
        var out: [(Int, UInt64, Int)] = []
        var start: UInt64 = 0, pos = offset, left = UInt64(length)
        for (i, seg) in segments.enumerated() where left > 0 {
            let end = start + seg.sizeBytes
            if pos < end {
                let n = min(left, end - pos)
                out.append((i, pos - start, Int(n)))
                pos += n; left -= n
            }
            start = end
        }
        return out
    }

    func readBytes(offset: UInt64, length: Int) throws -> [UInt8] {
        guard length > 0 else { return [] }
        var out: [UInt8] = []
        out.reserveCapacity(length)
        for p in Self.pieces(of: segments, offset: offset, length: length) {
            out += try readSegment(segments[p.segment], offset: p.offset, length: p.length)
        }
        return out
    }

    /// Reads from the main copy, or from a mirror copy when the main one fails.
    private func readSegment(_ seg: SC101Segment, offset: UInt64, length: Int) throws -> [UInt8] {
        let first = offset / 512, last = (offset + UInt64(length) + 511) / 512
        var lastError: Error?
        for ip in [seg.ip] + seg.mirrorIPs {
            do {
                let data = try client.readSectors(volumeIP: ip, startSector: first, sectorCount: last - first, password: readPassword, window: 8)
                let skip = Int(offset - first * 512)
                return Array(data[(data.startIndex + skip)..<(data.startIndex + skip + length)])
            } catch { lastError = error }
        }
        throw lastError!
    }

    func writeBytes(offset: UInt64, data: ArraySlice<UInt8>) throws {
        guard !data.isEmpty else { return }
        writeLock.lock(); defer { writeLock.unlock() }
        var at = data.startIndex
        for p in Self.pieces(of: segments, offset: offset, length: data.count) {
            try writeSegment(segments[p.segment], offset: p.offset, data: data[at..<(at + p.length)])
            at += p.length
        }
    }

    /// Writes to the main copy and to every mirror copy.
    private func writeSegment(_ seg: SC101Segment, offset: UInt64, data: ArraySlice<UInt8>) throws {
        let first = offset / 512, last = (offset + UInt64(data.count) + 511) / 512
        let skip = Int(offset - first * 512)
        var buf: [UInt8]
        if skip != 0 || (offset + UInt64(data.count)) % 512 != 0 {
            buf = try readSegment(seg, offset: first * 512, length: Int(last - first) * 512)
        } else {
            buf = [UInt8](repeating: 0, count: Int(last - first) * 512)
        }
        buf.replaceSubrange(skip..<(skip + data.count), with: data)
        for ip in [seg.ip] + seg.mirrorIPs {
            try client.writeSectors(volumeIP: ip, startSector: first, data: Data(buf), password: writePassword, maxChunkSectors: 32, window: 16)
        }
    }
}
