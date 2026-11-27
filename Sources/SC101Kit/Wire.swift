import Foundation

/// PSAN (Zetera Z-SAN) command bytes, as used by the Netgear SC101, verified against a real
/// device on 2026-11-27. See SC101_PROTOCOL.md for the full header layout.
public enum SC101Command {
    public static let find: UInt8 = 0x0d
    public static let findReply: UInt8 = 0x0e
    public static let get: UInt8 = 0x00
    public static let getReply: UInt8 = 0x11
    public static let put: UInt8 = 0x01
    public static let putReply: UInt8 = 0x04
    public static let resolve: UInt8 = 0x0f
    public static let resolveReply: UInt8 = 0x10
    public static let identify: UInt8 = 0x13
    /// Deletes the volume the packet is sent to (z-scan "removePartition"). Ack is putReply (0x04), 0x05 = error.
    public static let removeVolume: UInt8 = 0x0c
    public static let errorReply: UInt8 = 0x05
}

public enum SC101Error: Error, CustomStringConvertible {
    case timeout
    case malformedReply(String)
    case socketError(String)
    case notFound(String)
    case invalidArgument(String)

    public var description: String {
        switch self {
        case .timeout: return "timeout waiting for a reply"
        case .malformedReply(let s): return "malformed reply: \(s)"
        case .socketError(let s): return "socket error: \(s)"
        case .notFound(let s): return "not found: \(s)"
        case .invalidArgument(let s): return "invalid argument: \(s)"
        }
    }
}

/// The common 28-byte PSAN header shared by every command.
struct SC101Header {
    var cmd: UInt8
    var lenPower: UInt8
    var seq: UInt16
    var targetIP: UInt32
    var sector: UInt64
    var info: UInt8

    static let size = 28

    func encode() -> Data {
        var b = [UInt8](repeating: 0, count: SC101Header.size)
        b[0] = cmd
        b[1] = lenPower
        b[2] = UInt8((seq >> 8) & 0xff)
        b[3] = UInt8(seq & 0xff)
        b[16] = UInt8((targetIP >> 24) & 0xff)
        b[17] = UInt8((targetIP >> 16) & 0xff)
        b[18] = UInt8((targetIP >> 8) & 0xff)
        b[19] = UInt8(targetIP & 0xff)
        let highSector = UInt16((sector >> 32) & 0xffff)
        b[20] = UInt8((highSector >> 8) & 0xff)
        b[21] = UInt8(highSector & 0xff)
        let lowSector = UInt32(sector & 0xffff_ffff)
        b[22] = UInt8((lowSector >> 24) & 0xff)
        b[23] = UInt8((lowSector >> 16) & 0xff)
        b[24] = UInt8((lowSector >> 8) & 0xff)
        b[25] = UInt8(lowSector & 0xff)
        b[26] = 0
        b[27] = info
        return Data(b)
    }
}

func ipv4ToUInt32(_ ip: String) -> UInt32? {
    let parts = ip.split(separator: ".").compactMap { UInt32($0) }
    guard parts.count == 4, parts.allSatisfy({ $0 <= 255 }) else { return nil }
    return (parts[0] << 24) | (parts[1] << 16) | (parts[2] << 8) | parts[3]
}

func uint32ToIPv4(_ v: UInt32) -> String {
    "\((v >> 24) & 0xff).\((v >> 16) & 0xff).\((v >> 8) & 0xff).\(v & 0xff)"
}

func u48(_ bytes: [UInt8], _ offset: Int) -> UInt64 {
    var v: UInt64 = 0
    for i in 0..<6 { v = (v << 8) | UInt64(bytes[offset + i]) }
    return v
}

/// NUL-terminated ASCII/Latin-1 string, matching the reference Python tools' `decode('latin-1')`.
func cString(_ bytes: [UInt8], _ range: Range<Int>) -> String {
    let slice = Array(bytes[range])
    let end = slice.firstIndex(of: 0) ?? slice.count
    return String(bytes: slice[0..<end], encoding: .isoLatin1) ?? ""
}

/// NUL-terminated UTF-16LE string (disk/volume labels).
func utf16leString(_ bytes: [UInt8], _ range: Range<Int>) -> String {
    let slice = Array(bytes[range])
    var units: [UInt16] = []
    var i = 0
    while i + 1 < slice.count {
        let u = UInt16(slice[i]) | (UInt16(slice[i + 1]) << 8)
        if u == 0 { break }
        units.append(u)
        i += 2
    }
    return String(decoding: units, as: UTF16.self)
}

/// A label field can be UTF-16LE or plain Latin-1 depending on how it was written; try UTF-16LE first.
func labelString(_ bytes: [UInt8], _ range: Range<Int>) -> String {
    // UTF-16LE text of ASCII-range characters has a zero high byte; plain ASCII does not.
    let lo = range.lowerBound
    if range.count >= 2, bytes[lo] != 0, bytes[lo + 1] == 0 {
        return utf16leString(bytes, range)
    }
    return cString(bytes, range)
}

/// Splits a sector range into the largest power-of-two-sized pieces (capped at `maxSectors`),
/// since the wire format can only express a data length as 2^len_power bytes.
func splitIntoPowerOfTwoChunks(start: UInt64, count: UInt64, maxSectors: UInt64) -> [(sector: UInt64, sectors: UInt64)] {
    var chunks: [(UInt64, UInt64)] = []
    var remaining = count
    var sector = start
    while remaining > 0 {
        var n: UInt64 = 1
        while n * 2 <= min(maxSectors, remaining) { n *= 2 }
        chunks.append((sector, n))
        sector += n
        remaining -= n
    }
    return chunks
}
