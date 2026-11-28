import Foundation

/// Moves a GPT's backup header and entries to the end of a disk that has grown (after "add
/// capacity"), so macOS can then grow the last partition. `read`/`write` work in 512-byte sectors.
public enum SC101GPT {
    static let sector = 512

    static func u32(_ b: [UInt8], _ o: Int) -> UInt32 { (0..<4).reduce(0) { $0 | UInt32(b[o + $1]) << (8 * $1) } }
    static func u64(_ b: [UInt8], _ o: Int) -> UInt64 { (0..<8).reduce(0) { $0 | UInt64(b[o + $1]) << (8 * $1) } }
    static func put32(_ b: inout [UInt8], _ o: Int, _ v: UInt32) { for i in 0..<4 { b[o + i] = UInt8((v >> (8 * i)) & 0xff) } }
    static func put64(_ b: inout [UInt8], _ o: Int, _ v: UInt64) { for i in 0..<8 { b[o + i] = UInt8((v >> (8 * i)) & 0xff) } }

    static let crcTable: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xedb8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    public static func crc32<C: Collection>(_ data: C) -> UInt32 where C.Element == UInt8 {
        ~data.reduce(~UInt32(0)) { crcTable[Int(($0 ^ UInt32($1)) & 0xff)] ^ ($0 >> 8) }
    }

    /// Header with a fresh CRC.
    static func sealed(_ h: [UInt8]) -> [UInt8] {
        var h = h
        let size = Int(u32(h, 12))
        put32(&h, 16, 0)
        put32(&h, 16, crc32(h[0..<size]))
        return h
    }

    /// Returns false when the disk has no GPT or the backup is already at the end.
    @discardableResult
    public static func relocateBackup(totalSectors n: UInt64,
                                      read: (UInt64, Int) throws -> [UInt8],
                                      write: (UInt64, [UInt8]) throws -> Void) throws -> Bool {
        var primary = try read(1, 1)
        guard primary.count >= sector, primary[0..<8].elementsEqual(Array("EFI PART".utf8)) else { return false }
        let oldBackup = u64(primary, 32)
        guard oldBackup != n - 1 else { return false }
        guard oldBackup < n - 1 else { throw SC101Error.invalidArgument("the disk is smaller than its partition map") }
        let entries = UInt64(u32(primary, 80)), entrySize = UInt64(u32(primary, 84))
        let entrySectors = (entries * entrySize + 511) / 512
        let entryData = try read(u64(primary, 72), Int(entrySectors))
        guard crc32(entryData.prefix(Int(entries * entrySize))) == u32(primary, 88) else {
            throw SC101Error.malformedReply("the partition table is damaged (entries CRC)")
        }
        let backupEntriesLBA = n - 1 - entrySectors
        put64(&primary, 32, n - 1)
        put64(&primary, 48, backupEntriesLBA - 1)
        primary = sealed(primary)
        var backup = primary
        put64(&backup, 24, n - 1)
        put64(&backup, 32, 1)
        put64(&backup, 72, backupEntriesLBA)
        backup = sealed(backup)

        try write(backupEntriesLBA, entryData)
        try write(n - 1, Array(backup.prefix(sector)))
        try write(1, Array(primary.prefix(sector)))
        try write(oldBackup, [UInt8](repeating: 0, count: sector)) // stale header in the middle of the disk
        // Protective MBR: its one partition covers the whole disk.
        var mbr = try read(0, 1)
        if mbr[0x1fe] == 0x55, mbr[0x1ff] == 0xaa, mbr[0x1c2] == 0xee {
            put32(&mbr, 0x1ca, UInt32(min(n - 1, 0xffff_ffff)))
            try write(0, mbr)
        }
        return true
    }
}
