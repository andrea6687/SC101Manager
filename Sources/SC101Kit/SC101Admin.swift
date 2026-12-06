import Foundation

/// Administration commands of the Netgear Storage Central Manager (z-SAN API), verified against a
/// real SC101 (firmware 4.23.0) on 2026-11-28: admin password, disk label, standby time, and the
/// per-volume record holding the name and the read/write passwords.
///
/// Every command here carries the root's admin password as the header token. The factory admin
/// password is "password"; holding the reset button for more than 8 seconds restores it.

/// A volume's 512-byte record on the root.
public struct SC101VolumeRecord: Sendable, Equatable {
    public static let size = 512
    /// Attribute flags at byte 0x1de.
    public enum Flag {
        public static let owned: UInt8 = 0x01
        public static let shared: UInt8 = 0x02
        public static let moreSpans: UInt8 = 0x04
        public static let written: UInt8 = 0x08
        public static let moreStripes: UInt8 = 0x10
    }
    /// Longest name the volume list shows (GET reply field 6..<34).
    public static let maxNameBytes = 28

    public var raw: [UInt8]

    public init(raw: [UInt8]) throws {
        guard raw.count >= Self.size else { throw SC101Error.malformedReply("volume record is \(raw.count) bytes") }
        self.raw = Array(raw.prefix(Self.size))
    }

    public var name: String {
        get { utf8Field(0, 0x80) }
        set { setField(0, 0x80, Array(newValue.utf8.prefix(0x80))) }
    }

    public var volumeID: String { utf8Field(0x80, 64) }

    public var readPassword: String { token(at: 0xc3) }

    public var writePassword: String { token(at: 0x143) }

    public mutating func setReadPassword(_ password: String) throws {
        setToken(at: 0xc3, try SC101Token(password))
    }

    public mutating func setWritePassword(_ password: String) throws {
        setToken(at: 0x143, try SC101Token(password))
    }

    public var flags: UInt8 {
        get { raw[0x1de] }
        set { raw[0x1de] = newValue }
    }

    public var isShared: Bool {
        get { flags & Flag.shared != 0 }
        set { flags = newValue ? flags | Flag.shared : flags & ~Flag.shared }
    }

    private func utf8Field(_ at: Int, _ len: Int) -> String {
        let f = raw[at..<(at + len)]
        let end = f.firstIndex(of: 0) ?? f.endIndex
        return String(decoding: f[f.startIndex..<end], as: UTF8.self)
    }

    private mutating func setField(_ at: Int, _ len: Int, _ bytes: [UInt8]) {
        for i in 0..<len { raw[at + i] = i < bytes.count ? bytes[i] : 0 }
    }

    /// Length byte (low 5 bits = length in 4-byte words), then up to `SC101Token.maxBytes` bytes of token.
    private func token(at off: Int) -> String {
        let n = min(Int(raw[off] & 0x1f) * 4, SC101Token.maxBytes)
        return utf8Field(off + 1, n)
    }

    private mutating func setToken(at off: Int, _ token: SC101Token) {
        raw[off] = (raw[off] & 0xe0) | token.wordCount
        setField(off + 1, SC101Token.maxBytes, token.bytes)
    }
}

extension SC101Client {
    // MARK: - Passwords

    /// Checks a password with command 0x26. On a root's IP it checks the admin password, on a
    /// volume's IP the volume's write password. Returns false when the device says it is wrong.
    public func checkPassword(ip: String, password: String, timeout: TimeInterval = 1.5, retries: Int = 2) throws -> Bool {
        guard let addr = ipv4ToUInt32(ip) else { throw SC101Error.invalidArgument("bad ip \(ip)") }
        let seq = nextSeq()
        let pkt = SC101Header(cmd: SC101Command.authenticate, lenPower: 0, seq: seq, targetIP: addr, sector: 0,
                              token: try SC101Token(password)).encode()
        let reply = try sendAndWait(pkt, to: ip, expectedCmd: SC101Command.putReply, alsoAccept: SC101Command.errorReply,
                                    seq: seq, timeout: timeout, retries: retries)
        return reply[0] == SC101Command.putReply
    }

    /// The 512-byte SetDiskInfo (0x28) payload. Only the parts that are not nil are changed.
    public static func diskInfoPayload(label: String? = nil, newAdminPassword: String? = nil, standbyMinutes: Int? = nil) throws -> [UInt8] {
        var r = [UInt8](repeating: 0, count: 512)
        if let label {
            guard label.count <= 32 else { throw SC101Error.invalidArgument("disk name longer than 32 characters") }
            r[3] = 1
            for (i, u) in label.utf16.enumerated() {
                r[4 + 2 * i] = UInt8(u & 0xff)
                r[5 + 2 * i] = UInt8(u >> 8)
            }
        }
        if let newAdminPassword {
            let t = try SC101Token(newAdminPassword)
            guard !t.isEmpty else { throw SC101Error.invalidArgument("the admin password cannot be empty") }
            r[0x85] = 1
            r[0x87] = t.wordCount
            for (i, b) in t.bytes.enumerated() { r[0x88 + i] = b }
        }
        if let m = standbyMinutes {
            guard m == 0 || (10...480).contains(m) else {
                throw SC101Error.invalidArgument("standby must be 0 (never) or 10-480 minutes")
            }
            r[0x107] = 1
            r[0x10a] = UInt8(m >> 8)
            r[0x10b] = UInt8(m & 0xff)
        }
        return r
    }

    /// Changes the disk name, the admin password and/or the standby time (command 0x28).
    public func setDiskInfo(rootIP: String, adminPassword: String, label: String? = nil, newAdminPassword: String? = nil,
                            standbyMinutes: Int? = nil, timeout: TimeInterval = 2.0, retries: Int = 2) throws {
        guard let ip = ipv4ToUInt32(rootIP) else { throw SC101Error.invalidArgument("bad ip \(rootIP)") }
        let payload = try Self.diskInfoPayload(label: label, newAdminPassword: newAdminPassword, standbyMinutes: standbyMinutes)
        let seq = nextSeq()
        var pkt = SC101Header(cmd: SC101Command.setDiskInfo, lenPower: 9, seq: seq, targetIP: ip, sector: 0,
                              token: try SC101Token(adminPassword)).encode()
        pkt.append(contentsOf: payload)
        let reply = try sendAndWait(pkt, to: rootIP, expectedCmd: SC101Command.putReply, alsoAccept: SC101Command.errorReply,
                                    seq: seq, timeout: timeout, retries: retries)
        guard reply[0] == SC101Command.putReply else { throw SC101Error.invalidArgument("the device refused the change (wrong admin password?)") }
    }

    // MARK: - Volume record

    /// Reads a volume's record (command 0x14, or 0x17 to lock it for a write). A wrong admin
    /// password gets no reply at all, so it surfaces as a timeout.
    public func readVolumeRecord(rootIP: String, volumeIP: String, adminPassword: String, lock: Bool = false,
                                 timeout: TimeInterval = 1.5, retries: Int = 2) throws -> SC101VolumeRecord {
        guard ipv4ToUInt32(rootIP) != nil, let vip = ipv4ToUInt32(volumeIP) else { throw SC101Error.invalidArgument("bad ip") }
        let seq = nextSeq()
        let pkt = SC101Header(cmd: lock ? SC101Command.lockRecord : SC101Command.readRecord, lenPower: 0, seq: seq,
                              targetIP: vip, sector: 0, token: try SC101Token(adminPassword)).encode()
        let reply = try sendAndWait(pkt, to: rootIP, expectedCmd: SC101Command.recordReply, seq: seq, timeout: timeout, retries: retries)
        let at = replyPayloadOffset(reply)
        guard reply.count >= at + SC101VolumeRecord.size else { throw SC101Error.malformedReply("record reply is \(reply.count) bytes") }
        return try SC101VolumeRecord(raw: Array(reply[at..<(at + SC101VolumeRecord.size)]))
    }

    /// Changes a volume's record: locks and reads it, checks it is the expected volume, applies
    /// `change`, then writes it back (command 0x15). Name and passwords take effect at once.
    @discardableResult
    public func updateVolumeRecord(rootIP: String, volumeIP: String, volumeID: String, adminPassword: String,
                                   timeout: TimeInterval = 1.5, retries: Int = 2,
                                   _ change: (inout SC101VolumeRecord) throws -> Void) throws -> SC101VolumeRecord {
        guard let vip = ipv4ToUInt32(volumeIP) else { throw SC101Error.invalidArgument("bad ip \(volumeIP)") }
        var record = try readVolumeRecord(rootIP: rootIP, volumeIP: volumeIP, adminPassword: adminPassword, lock: true,
                                          timeout: timeout, retries: retries)
        guard record.volumeID == volumeID else {
            throw SC101Error.invalidArgument("\(volumeIP) is volume \(record.volumeID), not \(volumeID)")
        }
        try change(&record)
        guard Array(record.name.utf8).count <= SC101VolumeRecord.maxNameBytes else {
            throw SC101Error.invalidArgument("volume name longer than \(SC101VolumeRecord.maxNameBytes) bytes")
        }
        let seq = nextSeq()
        var pkt = SC101Header(cmd: SC101Command.writeRecord, lenPower: 9, seq: seq, targetIP: vip, sector: 0,
                              token: try SC101Token(adminPassword)).encode()
        pkt.append(contentsOf: record.raw)
        let reply = try sendAndWait(pkt, to: rootIP, expectedCmd: SC101Command.putReply, alsoAccept: SC101Command.errorReply,
                                    seq: seq, timeout: timeout, retries: retries)
        guard reply[0] == SC101Command.putReply else { throw SC101Error.invalidArgument("the device refused the new volume settings") }
        return record
    }
}
