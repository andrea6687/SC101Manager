import XCTest
@testable import SC101Kit

/// Spanned and mirrored volumes. Names and packet layout from ZSANAPI.dll; span and mirror
/// behaviour checked on a scratch volume of a real SC101 (firmware 4.23.0) on 2026-11-28.
final class CompositeTests: XCTestCase {
    let id = "99b51093-3628-4cd3-82f6-edc5233cc60a"

    func testPartitionNames() {
        let plain = SC101PartitionName(id)
        XCTAssertEqual(plain.base, id); XCTAssertEqual(plain.span, 0); XCTAssertEqual(plain.mirror, 0)
        let span = SC101PartitionName(id + ".s2")
        XCTAssertEqual(span.base, id); XCTAssertEqual(span.span, 2)
        let both = SC101PartitionName(id + ".M3.s1")
        XCTAssertEqual(both.mirror, 3); XCTAssertEqual(both.span, 1)
        XCTAssertEqual(SC101PartitionName(id + ".r0,4").stripe, 4)
        XCTAssertEqual(SC101PartitionName.make(base: id, span: 1), id + ".s1")
        XCTAssertEqual(SC101PartitionName.make(base: id, mirror: 1, span: 2), id + ".m1.s2")
        XCTAssertEqual(SC101PartitionName.make(base: id), id)
    }

    func info(_ unique: String, _ mb: UInt64, _ i: Int = 1) -> SC101Client.VolumeInfo {
        SC101Client.VolumeInfo(index: i, label: "spantest", sizeBytes: mb << 20, volumeID: unique)
    }

    func testGrouping() {
        let list: [(info: SC101Client.VolumeInfo, ip: String?)] = [
            (info("other", 128), "10.0.0.9"),
            (info(id + ".s1", 64), "10.0.0.2"),
            (info(id + ".m1", 64), "10.0.0.3"),
            (info(id, 64), "10.0.0.1"),
            (info(id + ".m1.s1", 64), "10.0.0.4"),
        ]
        let vols = SC101Volume.group(list)
        XCTAssertEqual(vols.map(\.id), ["other", id])
        let v = vols[1]
        XCTAssertEqual(v.spans.map(\.info.volumeID), [id, id + ".s1"])
        XCTAssertEqual(v.sizeBytes, 128 << 20)
        XCTAssertEqual(v.info.volumeID, id)
        XCTAssertEqual(v.ip, "10.0.0.1")
        XCTAssertTrue(v.isComplete && v.isSpanned && v.isMirrored)
        XCTAssertEqual(v.segments, [SC101Segment(ip: "10.0.0.1", sizeBytes: 64 << 20, mirrorIPs: ["10.0.0.3"]),
                                    SC101Segment(ip: "10.0.0.2", sizeBytes: 64 << 20, mirrorIPs: ["10.0.0.4"])])
        XCTAssertEqual(v.allParts.count, 4)
    }

    func testIncompleteVolumeHasNoSegments() {
        let v = SC101Volume.group([(info(id, 64), "10.0.0.1"), (info(id + ".s2", 64), "10.0.0.2")])[0]
        XCTAssertFalse(v.isComplete)
        XCTAssertNil(v.segments)
        let unresolved = SC101Volume.group([(info(id, 64), "10.0.0.1"), (info(id + ".s1", 64), nil)])[0]
        XCTAssertNil(unresolved.segments)
    }

    func testPiecesAcrossSegments() {
        let segs = [SC101Segment(ip: "a", sizeBytes: 1024), SC101Segment(ip: "b", sizeBytes: 2048)]
        let p = NFSBridge.pieces(of: segs, offset: 1000, length: 100)
        XCTAssertEqual(p.map(\.segment), [0, 1])
        XCTAssertEqual(p.map(\.offset), [1000, 0])
        XCTAssertEqual(p.map(\.length), [24, 76])
        XCTAssertEqual(NFSBridge.pieces(of: segs, offset: 1500, length: 10).map(\.offset), [476])
    }

    func testSetAttributesPacket() throws {
        var attrs = SC101Client.defaultAttributes
        attrs[0xe] = SC101VolumeRecord.Flag.moreSpans
        let b = [UInt8](try SC101Client.setAttributesPacket(seq: 7, token: try SC101Token("pw"), attributes: attrs))
        XCTAssertEqual(b.count, 28 + 4 + 16)
        XCTAssertEqual(b[0], 0x12)
        XCTAssertEqual(b[0x1b] & 0x1f, 1)
        XCTAssertEqual(Array(b[32...]), attrs)
        attrs[0xe] = SC101VolumeRecord.Flag.owned | SC101VolumeRecord.Flag.shared
        XCTAssertThrowsError(try SC101Client.setAttributesPacket(seq: 7, token: .empty, attributes: attrs))
    }

    func testCRC32() {
        XCTAssertEqual(SC101GPT.crc32(Array("123456789".utf8)), 0xcbf4_3926)
    }

    /// Builds a minimal GPT on an in-memory disk of `old` sectors, grows the disk, relocates.
    func testGPTRelocation() throws {
        let old: UInt64 = 1000, new: UInt64 = 3000
        var disk = [UInt8](repeating: 0, count: Int(new) * 512)
        // Protective MBR
        disk[0x1c2] = 0xee; SC101GPT.put32(&disk, 0x1ca, UInt32(old - 1)); disk[0x1fe] = 0x55; disk[0x1ff] = 0xaa
        var entries = [UInt8](repeating: 0, count: 128 * 128)
        for i in 0..<16 { entries[i] = UInt8(i + 1) } // a partition type GUID
        SC101GPT.put64(&entries, 32, 40); SC101GPT.put64(&entries, 40, 900)
        var h = [UInt8](repeating: 0, count: 512)
        h.replaceSubrange(0..<8, with: Array("EFI PART".utf8))
        SC101GPT.put32(&h, 8, 0x0001_0000); SC101GPT.put32(&h, 12, 92)
        SC101GPT.put64(&h, 24, 1); SC101GPT.put64(&h, 32, old - 1)
        SC101GPT.put64(&h, 40, 34); SC101GPT.put64(&h, 48, old - 34)
        SC101GPT.put64(&h, 72, 2); SC101GPT.put32(&h, 80, 128); SC101GPT.put32(&h, 84, 128)
        SC101GPT.put32(&h, 88, SC101GPT.crc32(entries))
        h = SC101GPT.sealed(h)
        disk.replaceSubrange(512..<1024, with: h)
        disk.replaceSubrange(1024..<(1024 + entries.count), with: entries)
        disk.replaceSubrange(Int(old - 1) * 512..<Int(old) * 512, with: h) // stand-in old backup

        let read: (UInt64, Int) -> [UInt8] = { Array(disk[Int($0) * 512..<(Int($0) + $1) * 512]) }
        XCTAssertTrue(try SC101GPT.relocateBackup(totalSectors: new, read: read,
                                                  write: { disk.replaceSubrange(Int($0) * 512..<Int($0) * 512 + $1.count, with: $1) }))
        let p = read(1, 1), b = read(new - 1, 1)
        XCTAssertEqual(SC101GPT.u64(p, 32), new - 1)
        XCTAssertEqual(SC101GPT.u64(p, 48), new - 34)
        XCTAssertEqual(SC101GPT.u64(b, 24), new - 1)
        XCTAssertEqual(SC101GPT.u64(b, 32), 1)
        XCTAssertEqual(SC101GPT.u64(b, 72), new - 33)
        XCTAssertEqual(read(new - 33, 32), entries)
        for hdr in [p, b] {
            var z = hdr; SC101GPT.put32(&z, 16, 0)
            XCTAssertEqual(SC101GPT.crc32(z[0..<92]), SC101GPT.u32(hdr, 16))
        }
        XCTAssertEqual(read(old - 1, 1), [UInt8](repeating: 0, count: 512))
        XCTAssertEqual(SC101GPT.u32(read(0, 1), 0x1ca), UInt32(new - 1))
        // Already at the end: nothing to do.
        XCTAssertFalse(try SC101GPT.relocateBackup(totalSectors: new, read: read, write: { _, _ in XCTFail() }))
    }
}
