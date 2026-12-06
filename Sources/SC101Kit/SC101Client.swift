import Foundation

/// A client for the Netgear SC101 (Zetera PSAN / Z-SAN) UDP storage protocol.
///
/// Not thread-safe for concurrent calls on the same instance beyond the sequence-number
/// counter, which is lock-protected; each call opens its own short-lived socket.
public final class SC101Client: @unchecked Sendable {
    public let interfaceName: String
    public let port: UInt16 = 20001

    private var seqCounter: UInt16
    private let seqLock = NSLock()

    public init(interfaceName: String = SC101Client.primaryInterface() ?? "en0") {
        self.interfaceName = interfaceName
        self.seqCounter = UInt16.random(in: 1...0x7ffe)
    }

    func nextSeq() -> UInt16 {
        seqLock.lock(); defer { seqLock.unlock() }
        seqCounter = (seqCounter + 1) & 0x7fff
        if seqCounter == 0 { seqCounter = 1 }
        return seqCounter
    }

    public struct RootDevice: Sendable, Hashable {
        public let ip: String
    }

    public struct DiskInfo: Sendable {
        public let firmwareVersion: String
        public let totalBytes: UInt64
        public let freeBytes: UInt64
        public let volumeCount: Int
        public let label: String
        /// Minutes of inactivity before the disk spins down; 0 = never.
        public let standbyMinutes: Int?
    }

    public struct VolumeInfo: Sendable {
        public let index: Int
        public let label: String
        public let sizeBytes: UInt64
        public let volumeID: String
    }

    // MARK: - Discovery

    /// Broadcasts FIND on `interfaceName` and collects root replies for `timeout` seconds.
    public func discover(timeout: TimeInterval = 1.5) throws -> [RootDevice] {
        let sock = try UDPSocket(boundInterface: interfaceName, port: 0, broadcast: true)
        defer { sock.close() }
        let seq = nextSeq()
        let pkt = Data([SC101Command.find, 0, UInt8(seq >> 8), UInt8(seq & 0xff)])
        try sock.send(pkt, to: "255.255.255.255", port: port)

        var found: Set<RootDevice> = []
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            guard let (data, from) = try sock.receive(timeout: deadline.timeIntervalSinceNow) else { break }
            let bytes = [UInt8](data)
            guard bytes.count >= 20, bytes[0] == SC101Command.findReply else { continue }
            let rseq = (UInt16(bytes[2]) << 8) | UInt16(bytes[3])
            guard rseq == seq else { continue }
            let ip = uint32ToIPv4((UInt32(bytes[16]) << 24) | (UInt32(bytes[17]) << 16) | (UInt32(bytes[18]) << 8) | UInt32(bytes[19]))
            found.insert(RootDevice(ip: ip == "0.0.0.0" ? from : ip))
        }
        return Array(found)
    }

    // MARK: - Request/reply helper for single-packet commands

    func sendAndWait(_ packet: Data, to host: String, expectedCmd: UInt8, alsoAccept: UInt8? = nil, seq: UInt16, timeout: TimeInterval, retries: Int) throws -> [UInt8] {
        var lastError: Error = SC101Error.timeout
        for _ in 0...retries {
            let sock = try UDPSocket(boundInterface: interfaceName, port: 0, broadcast: host == "255.255.255.255")
            defer { sock.close() }
            do {
                try sock.send(packet, to: host, port: port)
            } catch {
                lastError = error
                continue
            }
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                guard let (data, _) = try sock.receive(timeout: deadline.timeIntervalSinceNow) else { break }
                let bytes = [UInt8](data)
                guard bytes.count >= 4 else { continue }
                let rseq = (UInt16(bytes[2]) << 8) | UInt16(bytes[3])
                if rseq == seq, bytes[0] == expectedCmd || bytes[0] == alsoAccept {
                    return bytes
                }
            }
            lastError = SC101Error.timeout
        }
        throw lastError
    }

    // MARK: - Disk / volume info

    public func getDiskInfo(rootIP: String, timeout: TimeInterval = 2.0, retries: Int = 2) throws -> DiskInfo {
        guard let ip = ipv4ToUInt32(rootIP) else { throw SC101Error.invalidArgument("bad ip \(rootIP)") }
        let seq = nextSeq()
        let hdr = SC101Header(cmd: SC101Command.get, lenPower: 9, seq: seq, targetIP: ip, sector: 0, info: 0)
        let reply = try sendAndWait(hdr.encode(), to: rootIP, expectedCmd: SC101Command.getReply, seq: seq, timeout: timeout, retries: retries)
        guard reply.count >= 28 + 102 else { throw SC101Error.malformedReply("disk info reply too short (\(reply.count) bytes)") }
        let b = Array(reply[28...])
        let fw = cString(b, 0..<16)
        let total = u48(b, 24) << 9
        let free = u48(b, 30) << 9
        let count = Int(b[41])
        let label = labelString(b, 46..<102)
        let standby = b.count >= 0xc2 ? Int(b[0xc0]) << 8 | Int(b[0xc1]) : nil
        return DiskInfo(firmwareVersion: fw, totalBytes: total, freeBytes: free, volumeCount: count, label: label, standbyMinutes: standby)
    }

    public func getVolumeInfo(rootIP: String, index: Int, timeout: TimeInterval = 2.0, retries: Int = 2) throws -> VolumeInfo {
        guard let ip = ipv4ToUInt32(rootIP) else { throw SC101Error.invalidArgument("bad ip \(rootIP)") }
        let seq = nextSeq()
        let hdr = SC101Header(cmd: SC101Command.get, lenPower: 9, seq: seq, targetIP: ip, sector: UInt64(index), info: 0)
        let reply = try sendAndWait(hdr.encode(), to: rootIP, expectedCmd: SC101Command.getReply, seq: seq, timeout: timeout, retries: retries)
        guard reply.count >= 28 + 242 else { throw SC101Error.malformedReply("volume info reply too short (\(reply.count) bytes)") }
        let b = Array(reply[28...])
        let label = labelString(b, 6..<34)
        let size = u48(b, 134) << 9
        let volumeID = cString(b, 178..<242)
        return VolumeInfo(index: index, label: label, sizeBytes: size, volumeID: volumeID)
    }

    /// Broadcasts RESOLVE for a volume id and returns its current IP.
    public func resolveVolume(volumeID: String, timeout: TimeInterval = 1.5) throws -> String {
        let sock = try UDPSocket(boundInterface: interfaceName, port: 0, broadcast: true)
        defer { sock.close() }
        let seq = nextSeq()
        var pkt = Data([SC101Command.resolve, 0, UInt8(seq >> 8), UInt8(seq & 0xff)])
        var idBytes = Array(volumeID.utf8.prefix(64))
        idBytes.append(contentsOf: [UInt8](repeating: 0, count: 64 - idBytes.count))
        pkt.append(contentsOf: idBytes)
        try sock.send(pkt, to: "255.255.255.255", port: port)

        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            guard let (data, _) = try sock.receive(timeout: deadline.timeIntervalSinceNow) else { break }
            let bytes = [UInt8](data)
            guard bytes.count >= 84, bytes[0] == SC101Command.resolveReply else { continue }
            let rseq = (UInt16(bytes[2]) << 8) | UInt16(bytes[3])
            guard rseq == seq else { continue }
            return uint32ToIPv4((UInt32(bytes[80]) << 24) | (UInt32(bytes[81]) << 16) | (UInt32(bytes[82]) << 8) | UInt32(bytes[83]))
        }
        throw SC101Error.notFound("volume \(volumeID) did not resolve")
    }

    /// 1-based volume indices for `count` volumes; half-open so `count <= 0` is safely empty.
    static func volumeIndices(count: Int) -> Range<Int> {
        1..<(max(count, 0) + 1)
    }

    /// Lists `count` volumes on a root (1-based indices), each resolved to its current IP.
    /// Use this overload when `getDiskInfo(rootIP:)` has already been fetched.
    public func listVolumes(rootIP: String, count: Int) throws -> [(info: VolumeInfo, ip: String?)] {
        var out: [(info: VolumeInfo, ip: String?)] = []
        for i in Self.volumeIndices(count: count) {
            let v = try getVolumeInfo(rootIP: rootIP, index: i)
            let ip = try? resolveVolume(volumeID: v.volumeID)
            out.append((v, ip))
        }
        return out
    }

    /// Lists every volume on a root, each resolved to its current IP.
    public func listVolumes(rootIP: String) throws -> [(info: VolumeInfo, ip: String?)] {
        let disk = try getDiskInfo(rootIP: rootIP)
        return try listVolumes(rootIP: rootIP, count: disk.volumeCount)
    }

    // MARK: - Create volume

    /// Creates a volume on the root, as Zetera z-scan's "makepart" does: a single PUT to sector 0
    /// of the root with a 512-byte descriptor payload. The device does not ack this command; the
    /// volume appears roughly 4 seconds later with its own DHCP address. Size is rounded down to
    /// a power-of-two number of MB, matching z-scan's own behaviour.
    @discardableResult
    public func createVolume(rootIP: String, name: String, sizeMB: Int, readPassword: String = "", writePassword: String = "",
                             waitForSettle: Bool = true) throws -> String {
        let volumeID = UUID().uuidString.lowercased()
        try createPartition(rootIP: rootIP, uniqueName: volumeID, name: name, sizeMB: sizeMB,
                            readPassword: readPassword, writePassword: writePassword, waitForSettle: waitForSettle)
        return volumeID
    }

    /// Creates one partition with an explicit unique name. A plain volume is a single partition named
    /// with a UUID; the extra pieces of a spanned or mirrored volume are partitions named
    /// `<uuid>.s<N>` / `<uuid>.m<N>` (see `SC101Partition`), as Netgear's ZSANAPI.dll builds them.
    public func createPartition(rootIP: String, uniqueName volumeID: String, name: String, sizeMB: Int,
                                readPassword: String = "", writePassword: String = "", waitForSettle: Bool = true) throws {
        guard sizeMB >= 1 else { throw SC101Error.invalidArgument("size must be >= 1 MB") }
        guard volumeID.utf8.count <= 63 else { throw SC101Error.invalidArgument("unique name too long") }
        guard let ip = ipv4ToUInt32(rootIP) else { throw SC101Error.invalidArgument("bad ip \(rootIP)") }

        let readToken = try sc101Token(readPassword), writeToken = try sc101Token(writePassword)
        let log2MB = Int(log2(Double(sizeMB)))
        let sectors: UInt64 = 1 << (log2MB + 11) // 2^(log2(MB)+11) 512-byte sectors == power-of-two MB

        var payload = [UInt8](repeating: 0, count: 512)
        for (i, byte) in Array(volumeID.utf8.prefix(64)).enumerated() { payload[i] = byte }
        let sectorBytes = withUnsafeBytes(of: sectors.bigEndian) { Array($0) } // 8 bytes; low 6 used
        for i in 0..<6 { payload[0x40 + i] = sectorBytes[2 + i] }
        // Token lengths are in 4-byte words (verified 2026-11-28; a byte count is refused with 0x05).
        payload[0x5c] = UInt8(readToken.count / 4)
        for (i, byte) in readToken.enumerated() { payload[0x5d + i] = byte }
        payload[0xdd] = UInt8(writeToken.count / 4)
        for (i, byte) in writeToken.enumerated() { payload[0xde + i] = byte }
        for (i, byte) in Array(name.utf8.prefix(64)).enumerated() { payload[0x15e + i] = byte }

        let seq = nextSeq()
        let hdr = SC101Header(cmd: SC101Command.put, lenPower: 9, seq: seq, targetIP: ip, sector: 0, info: 0)
        var pkt = hdr.encode()
        pkt.append(contentsOf: payload)

        let sock = try UDPSocket(boundInterface: interfaceName, port: 0, broadcast: false)
        defer { sock.close() }
        try sock.send(pkt, to: rootIP, port: port)
        _ = try? sock.receive(timeout: 1.0) // best-effort; z-scan doesn't wait for a reply either

        if waitForSettle {
            Thread.sleep(forTimeInterval: 4.0)
        }
    }

    /// Packet that deletes a volume, as built by Zetera z-scan.exe `removePartition` (fcn 0x40ae30 / 0x404080):
    /// a bare 28-byte header, cmd 0x0c, everything else zero, info low 5 bits = token length / 4,
    /// followed by the volume's write token (empty when the volume has no password).
    public static func removeVolumePacket(token: [UInt8] = []) -> Data {
        SC101Header(cmd: SC101Command.removeVolume, lenPower: 0, seq: 0, targetIP: 0, sector: 0, token: token).encode()
    }

    /// Deletes a volume and ALL its data. Sent to the volume's own IP (not the root), port 20001.
    /// Success = reply 0x04 whose header IP (offset 16) is the volume IP; 0x05 = error ack. 5 tries, 1 s each, like z-scan.
    /// Verified 2026-11-27: deleted the 1 GiB test volume, acked at once.
    public func deleteVolume(volumeIP: String, writePassword: String = "") throws {
        guard let ip = ipv4ToUInt32(volumeIP) else { throw SC101Error.invalidArgument("bad ip \(volumeIP)") }
        let pkt = Self.removeVolumePacket(token: try sc101Token(writePassword))
        let sock = try UDPSocket(boundInterface: interfaceName, port: 0, broadcast: false)
        defer { sock.close() }
        var sawError = false
        for _ in 0..<5 {
            try sock.send(pkt, to: volumeIP, port: port)
            let deadline = Date().addingTimeInterval(1.0)
            while Date() < deadline, let r = try sock.receive(timeout: max(0.05, deadline.timeIntervalSinceNow)) {
                let b = [UInt8](r.data)
                guard b.count >= 20 else { continue }
                let replyIP = UInt32(b[16]) << 24 | UInt32(b[17]) << 16 | UInt32(b[18]) << 8 | UInt32(b[19])
                if b[0] == SC101Command.putReply && replyIP == ip { return }
                if b[0] == SC101Command.errorReply { sawError = true; Thread.sleep(forTimeInterval: 1.0); break }
            }
        }
        throw sawError ? SC101Error.malformedReply("device refused to delete \(volumeIP)") : SC101Error.timeout
    }

    // MARK: - Pipelined sector I/O

    private struct Inflight {
        let sector: UInt64
        let sectors: UInt64
        var tries: Int
        var sentAt: Date
    }

    /// Reads `sectorCount` 512-byte sectors starting at `startSector` from a volume's own IP,
    /// pipelining up to `window` outstanding requests (stop-and-wait alone measures ~0.6 MB/s).
    /// The device answers at most 16 KB per request (32 sectors, len_power 14); 32 KB times out.
    public func readSectors(
        volumeIP: String,
        startSector: UInt64,
        sectorCount: UInt64,
        password: String = "",
        maxChunkSectors: UInt64 = 32,
        window: Int = 16,
        timeout: TimeInterval = 0.4,
        maxRetries: Int = 6
    ) throws -> Data {
        guard sectorCount > 0 else { return Data() }
        guard let ip = ipv4ToUInt32(volumeIP) else { throw SC101Error.invalidArgument("bad ip \(volumeIP)") }

        let token = try sc101Token(password)
        let chunks = splitIntoPowerOfTwoChunks(start: startSector, count: sectorCount, maxSectors: maxChunkSectors)
        var results = [UInt64: Data](minimumCapacity: chunks.count)

        let sock = try UDPSocket(boundInterface: interfaceName, port: 0, broadcast: false)
        defer { sock.close() }

        func send(sector: UInt64, sectors: UInt64, seq: UInt16) throws {
            let length = Int(sectors) * 512
            let lenPower = UInt8(log2(Double(length)))
            let hdr = SC101Header(cmd: SC101Command.get, lenPower: lenPower, seq: seq, targetIP: ip, sector: sector, token: token)
            try sock.send(hdr.encode(), to: volumeIP, port: port)
        }

        var pending = chunks
        var inflight: [UInt16: Inflight] = [:]

        while inflight.count < window, !pending.isEmpty {
            let c = pending.removeFirst()
            let seq = nextSeq()
            try send(sector: c.sector, sectors: c.sectors, seq: seq)
            inflight[seq] = Inflight(sector: c.sector, sectors: c.sectors, tries: 1, sentAt: Date())
        }

        while !inflight.isEmpty {
            guard let (data, _) = try sock.receive(timeout: timeout) else {
                let now = Date()
                let expired = inflight.filter { now.timeIntervalSince($0.value.sentAt) >= timeout }.map(\.key)
                for seq in expired {
                    guard var info = inflight[seq] else { continue }
                    if info.tries >= maxRetries {
                        throw SC101Error.timeout
                    }
                    try send(sector: info.sector, sectors: info.sectors, seq: seq)
                    info.tries += 1
                    info.sentAt = now
                    inflight[seq] = info
                }
                continue
            }
            let bytes = [UInt8](data)
            guard bytes.count >= 28, bytes[0] == SC101Command.getReply else { continue }
            let rseq = (UInt16(bytes[2]) << 8) | UInt16(bytes[3])
            guard let info = inflight[rseq] else { continue }
            let expectedLength = Int(info.sectors) * 512
            let at = replyPayloadOffset(bytes) // the device echoes our token before the data
            guard bytes.count >= at + expectedLength else { continue }
            results[info.sector] = Data(bytes[at..<(at + expectedLength)])
            inflight.removeValue(forKey: rseq)
            if !pending.isEmpty {
                let c = pending.removeFirst()
                let seq = nextSeq()
                try send(sector: c.sector, sectors: c.sectors, seq: seq)
                inflight[seq] = Inflight(sector: c.sector, sectors: c.sectors, tries: 1, sentAt: Date())
            }
        }

        var out = Data(capacity: Int(sectorCount) * 512)
        for c in chunks { out.append(results[c.sector] ?? Data(repeating: 0, count: Int(c.sectors) * 512)) }
        return out
    }

    /// Writes `data` (a multiple of 512 bytes) to a volume starting at `startSector`, pipelined
    /// the same way as `readSectors`. Only ever call this against a volume you intend to modify.
    public func writeSectors(
        volumeIP: String,
        startSector: UInt64,
        data: Data,
        password: String = "",
        maxChunkSectors: UInt64 = 8,
        window: Int = 8,
        timeout: TimeInterval = 0.4,
        maxRetries: Int = 6
    ) throws {
        guard data.count % 512 == 0 else { throw SC101Error.invalidArgument("data length must be a multiple of 512 bytes") }
        guard !data.isEmpty else { return }
        guard let ip = ipv4ToUInt32(volumeIP) else { throw SC101Error.invalidArgument("bad ip \(volumeIP)") }

        let token = try sc101Token(password)
        let bytes = [UInt8](data)
        let totalSectors = UInt64(bytes.count / 512)
        let chunks = splitIntoPowerOfTwoChunks(start: startSector, count: totalSectors, maxSectors: maxChunkSectors)

        var byteOffset: [UInt64: Int] = [:]
        var offset = 0
        for c in chunks { byteOffset[c.sector] = offset; offset += Int(c.sectors) * 512 }

        let sock = try UDPSocket(boundInterface: interfaceName, port: 0, broadcast: false)
        defer { sock.close() }

        func send(sector: UInt64, sectors: UInt64, seq: UInt16) throws {
            let length = Int(sectors) * 512
            let lenPower = UInt8(log2(Double(length)))
            let hdr = SC101Header(cmd: SC101Command.put, lenPower: lenPower, seq: seq, targetIP: ip, sector: sector, token: token)
            let off = byteOffset[sector]!
            var pkt = hdr.encode()
            pkt.append(contentsOf: bytes[off..<(off + length)])
            try sock.send(pkt, to: volumeIP, port: port)
        }

        var pending = chunks
        var inflight: [UInt16: Inflight] = [:]

        while inflight.count < window, !pending.isEmpty {
            let c = pending.removeFirst()
            let seq = nextSeq()
            try send(sector: c.sector, sectors: c.sectors, seq: seq)
            inflight[seq] = Inflight(sector: c.sector, sectors: c.sectors, tries: 1, sentAt: Date())
        }

        while !inflight.isEmpty {
            guard let (data, _) = try sock.receive(timeout: timeout) else {
                let now = Date()
                let expired = inflight.filter { now.timeIntervalSince($0.value.sentAt) >= timeout }.map(\.key)
                for seq in expired {
                    guard var info = inflight[seq] else { continue }
                    if info.tries >= maxRetries {
                        throw SC101Error.timeout
                    }
                    try send(sector: info.sector, sectors: info.sectors, seq: seq)
                    info.tries += 1
                    info.sentAt = now
                    inflight[seq] = info
                }
                continue
            }
            let replyBytes = [UInt8](data)
            guard replyBytes.count >= 4, replyBytes[0] == SC101Command.putReply else { continue }
            let rseq = (UInt16(replyBytes[2]) << 8) | UInt16(replyBytes[3])
            guard inflight[rseq] != nil else { continue }
            inflight.removeValue(forKey: rseq)
            if !pending.isEmpty {
                let c = pending.removeFirst()
                let seq = nextSeq()
                try send(sector: c.sector, sectors: c.sectors, seq: seq)
                inflight[seq] = Inflight(sector: c.sector, sectors: c.sectors, tries: 1, sentAt: Date())
            }
        }
    }
}
