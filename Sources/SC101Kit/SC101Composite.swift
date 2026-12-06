import Foundation

/// Volumes made of several partitions, as Netgear's Storage Central Manager builds them
/// (reverse-engineered from ZSANAPI.dll 2.10.9, name builder fcn.1000d3b0 and parser fcn.1000dcb0).
///
/// The SC101 itself only knows partitions. A plain volume is one partition whose unique name is a
/// UUID. "Add capacity" adds partitions named `<uuid>.s1`, `<uuid>.s2`, … with the same label and
/// passwords, and sets the MORE_SPANS flag on every partition but the last; the client joins them
/// end to end. A mirror is a second copy named `<uuid>.m1` (`.m1.s1`, … for each span); the client
/// writes to both copies and reads from either. Name parts are `.`-separated and can come in any
/// order: `.m<N>` mirror (1…32767), `.s<N>` span (1…999), `.r<a>,<b>` stripe.
public struct SC101PartitionName: Sendable, Equatable {
    public let base: String
    public let mirror: Int
    public let span: Int
    public let stripe: Int?

    public init(_ uniqueName: String) {
        let parts = uniqueName.split(separator: ".", omittingEmptySubsequences: false)
        base = String(parts.first ?? "")
        var m = 0, s = 0, r: Int?
        for p in parts.dropFirst() {
            guard let tag = p.first?.lowercased() else { continue }
            let rest = p.dropFirst()
            switch tag {
            case "m": m = Int(rest) ?? 0
            case "s": s = Int(rest) ?? 0
            case "r": r = rest.split(separator: ",").last.flatMap { Int($0) }
            default: break
            }
        }
        mirror = m; span = s; stripe = r
    }

    /// The unique name of a piece: `<base>[.m<mirror>][.s<span>]`.
    public static func make(base: String, mirror: Int = 0, span: Int = 0) -> String {
        base + (mirror > 0 ? ".m\(mirror)" : "") + (span > 0 ? ".s\(span)" : "")
    }
}

/// One contiguous piece of a logical volume: a partition plus its mirror copies.
public struct SC101Segment: Sendable, Equatable {
    public let ip: String
    public let sizeBytes: UInt64
    public let mirrorIPs: [String]
    public init(ip: String, sizeBytes: UInt64, mirrorIPs: [String] = []) {
        self.ip = ip; self.sizeBytes = sizeBytes; self.mirrorIPs = mirrorIPs
    }
}

/// A volume as the user sees it: one or more partitions joined end to end, maybe mirrored.
public struct SC101Volume: Sendable {
    public struct Part: Sendable {
        public let info: SC101Client.VolumeInfo
        public let ip: String?
        public var name: SC101PartitionName { SC101PartitionName(info.volumeID) }
    }

    /// The pieces of the main copy in order (`<uuid>`, `<uuid>.s1`, …).
    public let spans: [Part]
    /// Every mirror copy, each with its pieces in the same order.
    public let mirrors: [[Part]]

    public var primary: Part { spans[0] }
    public var id: String { primary.name.base }
    public var label: String { primary.info.label }
    public var sizeBytes: UInt64 { spans.reduce(0) { $0 + $1.info.sizeBytes } }
    public var isSpanned: Bool { spans.count > 1 }
    public var isMirrored: Bool { !mirrors.isEmpty }
    /// Every partition of this volume (main copy and mirrors).
    public var allParts: [Part] { spans + mirrors.flatMap { $0 } }

    /// The volume's info with the total size, under the main partition's id and IP.
    public var info: SC101Client.VolumeInfo {
        SC101Client.VolumeInfo(index: primary.info.index, label: label, sizeBytes: sizeBytes, volumeID: primary.info.volumeID)
    }
    public var ip: String? { primary.ip }

    /// Usable only when the pieces are 0, 1, 2, … with no gap and every piece answers.
    public var isComplete: Bool {
        spans.enumerated().allSatisfy { $0.offset == $0.element.name.span && $0.element.ip != nil }
    }

    /// The pieces to join, each with the IPs of its mirror copies that answer and have the same size.
    public var segments: [SC101Segment]? {
        guard isComplete else { return nil }
        return spans.map { part in
            let copies = mirrors.compactMap { m in m.first { $0.name.span == part.name.span && $0.info.sizeBytes == part.info.sizeBytes }?.ip }
            return SC101Segment(ip: part.ip!, sizeBytes: part.info.sizeBytes, mirrorIPs: copies)
        }
    }

    /// Groups a root's partitions into volumes, in the order the root lists them.
    public static func group(_ list: [(info: SC101Client.VolumeInfo, ip: String?)]) -> [SC101Volume] {
        var order: [String] = []
        var byBase: [String: [Part]] = [:]
        for (info, ip) in list {
            let base = SC101PartitionName(info.volumeID).base
            if byBase[base] == nil { order.append(base) }
            byBase[base, default: []].append(Part(info: info, ip: ip))
        }
        return order.map { base in
            let parts = byBase[base]!
            let main = parts.filter { $0.name.mirror == 0 }.sorted { $0.name.span < $1.name.span }
            let mirrorIndexes = Set(parts.map(\.name.mirror)).filter { $0 > 0 }.sorted()
            let mirrors = mirrorIndexes.map { k in parts.filter { $0.name.mirror == k }.sorted { $0.name.span < $1.name.span } }
            // A volume whose main copy is gone still shows up, through its first mirror.
            if main.isEmpty, let first = mirrors.first { return SC101Volume(spans: first, mirrors: Array(mirrors.dropFirst())) }
            return SC101Volume(spans: main, mirrors: mirrors)
        }
    }
}

extension SC101Client {
    /// Default attribute block of a fresh partition (seen on firmware 4.23.0).
    static let defaultAttributes: [UInt8] = [0, 0, 0, 0, 0, 0, 0xff, 0, 0, 0, 0, 0, 0, 0, 0, 0]

    /// Lists the root's volumes with their spans and mirrors joined.
    public func listLogicalVolumes(rootIP: String) throws -> [SC101Volume] {
        SC101Volume.group(try listVolumes(rootIP: rootIP))
    }

    /// Packet for SetAttributes (0x12), as ZSANAPI.dll's CreateSetAttributesPacket builds it:
    /// header, the partition's write token, then the 16-byte attribute block (record bytes 0x1d0…0x1df).
    public static func setAttributesPacket(seq: UInt16, token: SC101Token = .empty, attributes: [UInt8]) throws -> Data {
        guard attributes.count == 16 else { throw SC101Error.invalidArgument("attribute block must be 16 bytes") }
        let flags = attributes[0xe]
        guard !(flags & SC101VolumeRecord.Flag.owned != 0 && flags & SC101VolumeRecord.Flag.shared != 0) else {
            throw SC101Error.invalidArgument("a partition cannot be both owned and shared")
        }
        var pkt = SC101Header(cmd: SC101Command.setAttributes, lenPower: 0, seq: seq, targetIP: 0, sector: 0, token: token).encode()
        pkt.append(contentsOf: attributes)
        return pkt
    }

    /// Writes a partition's attribute block. Sent to the partition's own IP with its write password;
    /// the device acks with 0x04. Verified on a scratch volume 2026-11-28 (MORE_SPANS set and read back).
    public func setAttributes(partitionIP: String, writePassword: String, attributes: [UInt8],
                              timeout: TimeInterval = 1.5, retries: Int = 2) throws {
        let seq = nextSeq()
        let pkt = try Self.setAttributesPacket(seq: seq, token: try SC101Token(writePassword), attributes: attributes)
        let reply = try sendAndWait(pkt, to: partitionIP, expectedCmd: SC101Command.putReply, alsoAccept: SC101Command.errorReply,
                                    seq: seq, timeout: timeout, retries: retries)
        guard reply[0] == SC101Command.putReply else { throw SC101Error.invalidArgument("the device refused the attributes (wrong write password?)") }
    }

    /// The attribute block of a partition, read from its record with the admin password;
    /// the default block when the record cannot be read.
    func attributes(rootIP: String, partitionIP: String, adminPassword: String?) -> [UInt8] {
        guard let adminPassword, let r = try? readVolumeRecord(rootIP: rootIP, volumeIP: partitionIP, adminPassword: adminPassword)
        else { return Self.defaultAttributes }
        return Array(r.raw[0x1d0..<0x1e0])
    }

    /// Waits until a newly created partition answers RESOLVE and returns its IP.
    func waitForPartition(_ uniqueName: String, attempts: Int = 10) throws -> String {
        for _ in 0..<attempts {
            if let ip = try? resolveVolume(volumeID: uniqueName) { return ip }
            Thread.sleep(forTimeInterval: 1.0)
        }
        throw SC101Error.notFound("the new partition \(uniqueName) did not appear")
    }

    /// "Add capacity": adds a partition of `sizeMB` (rounded down to a power of two) at the end of
    /// the volume, with the same name and passwords, and marks the previous last piece MORE_SPANS.
    /// The file system on the volume is not grown here (see `SC101Mounter.growFileSystem`).
    /// Returns the new partition's unique name.
    @discardableResult
    public func addCapacity(rootIP: String, volume: SC101Volume, sizeMB: Int, readPassword: String = "",
                            writePassword: String = "", adminPassword: String? = nil) throws -> String {
        guard volume.isComplete, let last = volume.spans.last, let lastIP = last.ip else {
            throw SC101Error.invalidArgument("volume \(volume.label) is incomplete: some of its pieces are missing")
        }
        guard !volume.isMirrored else { throw SC101Error.invalidArgument("remove the mirror before adding capacity") }
        let next = last.name.span + 1
        guard next <= 999 else { throw SC101Error.invalidArgument("too many pieces") }
        let free = try getDiskInfo(rootIP: rootIP).freeBytes
        guard UInt64(sizeMB) << 20 <= free else { throw SC101Error.invalidArgument("not enough free space on the disk") }

        let name = SC101PartitionName.make(base: volume.id, span: next)
        try createPartition(rootIP: rootIP, uniqueName: name, name: volume.label, sizeMB: sizeMB,
                            readPassword: readPassword, writePassword: writePassword)
        _ = try waitForPartition(name)
        var attrs = attributes(rootIP: rootIP, partitionIP: lastIP, adminPassword: adminPassword)
        attrs[0xe] |= SC101VolumeRecord.Flag.moreSpans
        try setAttributes(partitionIP: lastIP, writePassword: writePassword, attributes: attrs)
        return name
    }

    /// "Mirroring": creates a copy of every piece (`<uuid>.m1`, `<uuid>.m1.s1`, …) and copies the data
    /// onto it. NOT TESTED on a device: it needs an SC101 with two disks. With one disk the copy would
    /// sit on the same disk and protect nothing, so the caller should only offer it on two-disk units.
    public func addMirror(rootIP: String, volume: SC101Volume, readPassword: String = "", writePassword: String = "",
                          progress: ((Double) -> Void)? = nil) throws {
        guard let segments = volume.segments else {
            throw SC101Error.invalidArgument("volume \(volume.label) is incomplete: some of its pieces are missing")
        }
        let index = (volume.mirrors.map { $0.first?.name.mirror ?? 0 }.max() ?? 0) + 1
        guard index <= 0x7fff else { throw SC101Error.invalidArgument("too many mirrors") }
        guard volume.sizeBytes <= (try getDiskInfo(rootIP: rootIP)).freeBytes else {
            throw SC101Error.invalidArgument("not enough free space for a mirror")
        }
        var copies: [String] = []
        for part in volume.spans {
            let name = SC101PartitionName.make(base: volume.id, mirror: index, span: part.name.span)
            try createPartition(rootIP: rootIP, uniqueName: name, name: volume.label, sizeMB: Int(part.info.sizeBytes >> 20),
                                readPassword: readPassword, writePassword: writePassword)
            copies.append(try waitForPartition(name))
        }
        // Copy the main data onto the mirror, 1 MiB at a time.
        let total = Double(volume.sizeBytes)
        var done: UInt64 = 0
        let chunk: UInt64 = 2048
        for (seg, copyIP) in zip(segments, copies) {
            let sectors = seg.sizeBytes / 512
            var s: UInt64 = 0
            while s < sectors {
                let n = min(chunk, sectors - s)
                let data = try readSectors(volumeIP: seg.ip, startSector: s, sectorCount: n, password: readPassword, window: 8)
                try writeSectors(volumeIP: copyIP, startSector: s, data: data, password: writePassword, maxChunkSectors: 32, window: 16)
                s += n; done += n * 512
                progress?(Double(done) / total)
            }
        }
    }

    /// Deletes every partition of a volume (mirrors first, then the pieces from the last one).
    public func deleteVolume(_ volume: SC101Volume, writePassword: String = "") throws {
        let parts = volume.mirrors.flatMap { $0.reversed() } + volume.spans.reversed()
        for part in parts {
            guard let ip = part.ip else { throw SC101Error.notFound("piece \(part.info.volumeID) did not resolve") }
            try deleteVolume(volumeIP: ip, writePassword: writePassword)
        }
    }
}
