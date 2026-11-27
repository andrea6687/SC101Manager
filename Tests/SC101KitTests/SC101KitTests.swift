import XCTest
@testable import SC101Kit

final class WireTests: XCTestCase {
    func testRemoveVolumePacket() {
        let p = [UInt8](SC101Client.removeVolumePacket())
        XCTAssertEqual(p.count, 28)
        XCTAssertEqual(p[0], 0x0c)
        XCTAssertTrue(p[1...].allSatisfy { $0 == 0 })
        let t = [UInt8](SC101Client.removeVolumePacket(token: [1, 2, 3, 4, 5, 6, 7, 8]))
        XCTAssertEqual(t.count, 36)
        XCTAssertEqual(t[27], 2)
        XCTAssertEqual(Array(t[28...]), [1, 2, 3, 4, 5, 6, 7, 8])
    }

    func testHeaderLayout() {
        let h = SC101Header(cmd: 0x00, lenPower: 12, seq: 0x1234, targetIP: ipv4ToUInt32("192.0.2.174")!, sector: 0x0001_0000_0002, info: 0)
        let b = [UInt8](h.encode())
        XCTAssertEqual(b.count, 28)
        XCTAssertEqual(b[0], 0x00); XCTAssertEqual(b[1], 12)
        XCTAssertEqual(b[2], 0x12); XCTAssertEqual(b[3], 0x34)
        XCTAssertEqual(Array(b[16..<20]), [192, 0, 2, 174])
        XCTAssertEqual(Array(b[20..<26]), [0, 1, 0, 0, 0, 2])
        XCTAssertEqual(b[27], 0)
    }

    func testChunking() {
        let c = splitIntoPowerOfTwoChunks(start: 10, count: 21, maxSectors: 8)
        XCTAssertEqual(c.map(\.sectors), [8, 8, 4, 1])
        XCTAssertEqual(c.map(\.sector), [10, 18, 26, 30])
    }
}

/// Live tests against the real device. Run with SC101_LIVE=1.
/// Write tests touch ONLY the test volume (SC101_TEST_VOL_IP, default 192.0.2.174).
final class LiveTests: XCTestCase {
    let root = ProcessInfo.processInfo.environment["SC101_ROOT_IP"] ?? "192.0.2.73"
    let vol = ProcessInfo.processInfo.environment["SC101_TEST_VOL_IP"] ?? "192.0.2.174"

    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SC101_LIVE"] == "1", "set SC101_LIVE=1 for device tests")
    }

    func testDiskInfo() throws {
        let d = try SC101Client().getDiskInfo(rootIP: root)
        XCTAssertGreaterThan(d.totalBytes, 0)
    }

    func testWriteReadBackOnTestVolume() throws {
        let c = SC101Client()
        // Last 64 sectors of the 1 GiB test volume, to avoid any filesystem header at the start.
        let start: UInt64 = (1 << 21) - 64
        let original = try c.readSectors(volumeIP: vol, startSector: start, sectorCount: 64)
        var pattern = Data(count: 64 * 512)
        for i in 0..<pattern.count { pattern[i] = UInt8(truncatingIfNeeded: i &* 31 &+ 7) }
        try c.writeSectors(volumeIP: vol, startSector: start, data: pattern)
        let back = try c.readSectors(volumeIP: vol, startSector: start, sectorCount: 64)
        try c.writeSectors(volumeIP: vol, startSector: start, data: original)
        XCTAssertEqual(back, pattern)
    }

    func testWriteThroughputOnTestVolume() throws {
        let c = SC101Client()
        let n: UInt64 = 8192 // 4 MB at the end of the 1 GiB test volume
        let start: UInt64 = (1 << 21) - 64 - n
        let original = try c.readSectors(volumeIP: vol, startSector: start, sectorCount: n)
        var pattern = Data(count: Int(n) * 512)
        for i in 0..<pattern.count { pattern[i] = UInt8(truncatingIfNeeded: i &* 13 &+ 1) }
        for chunk: UInt64 in [8, 32] {
            let t0 = Date()
            try c.writeSectors(volumeIP: vol, startSector: start, data: pattern, maxChunkSectors: chunk, window: 16)
            let dt = Date().timeIntervalSince(t0)
            print(String(format: "WRITE chunk %d KB: %.2f MB/s", Int(chunk) / 2, Double(pattern.count) / 1e6 / dt))
            XCTAssertEqual(try c.readSectors(volumeIP: vol, startSector: start, sectorCount: n), pattern)
        }
        try c.writeSectors(volumeIP: vol, startSector: start, data: original)
        XCTAssertEqual(try c.readSectors(volumeIP: vol, startSector: start, sectorCount: n), original)
    }

    func testCreateVolume() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SC101_ALLOW_CREATE"] == "1",
                          "creates a real volume on the device; skipped by default")
        try SC101Client().createVolume(rootIP: root, name: "unittest", sizeMB: 64)
    }
}
