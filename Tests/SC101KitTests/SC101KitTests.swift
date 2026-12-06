import XCTest
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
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

    func testIPv4Conversion() {
        XCTAssertEqual(ipv4ToUInt32("192.0.2.73"), 0xC000_0249)
        XCTAssertEqual(uint32ToIPv4(0xC000_0249), "192.0.2.73")
        XCTAssertNil(ipv4ToUInt32("192.0.2"))
        XCTAssertNil(ipv4ToUInt32("192.0.2.256"))
        XCTAssertNil(ipv4ToUInt32("a.b.c.d"))
    }

    func testU48BigEndian() {
        XCTAssertEqual(u48([0xff, 0, 0, 0, 1, 0, 2], 1), 0x0000_0001_0002)
        XCTAssertEqual(u48([0x12, 0x34, 0x56, 0x78, 0x9a, 0xbc], 0), 0x1234_5678_9abc)
    }

    func testLabelStringBothEncodings() {
        // UTF-16LE "128gb" + NUL, as the device stores labels written by the Netgear tool.
        let utf16: [UInt8] = [0x31, 0, 0x32, 0, 0x38, 0, 0x67, 0, 0x62, 0, 0, 0, 0x41, 0]
        XCTAssertEqual(labelString(utf16, 0..<utf16.count), "128gb")
        // Plain Latin-1 "test" + NUL + garbage.
        let latin: [UInt8] = [0x74, 0x65, 0x73, 0x74, 0, 0x58, 0x58]
        XCTAssertEqual(labelString(latin, 0..<latin.count), "test")
        XCTAssertEqual(labelString([0, 0, 0, 0], 0..<4), "")
    }

    func testChunkingEdgeCases() {
        XCTAssertTrue(splitIntoPowerOfTwoChunks(start: 0, count: 0, maxSectors: 8).isEmpty)
        XCTAssertEqual(splitIntoPowerOfTwoChunks(start: 5, count: 1, maxSectors: 8).map(\.sectors), [1])
        let big = splitIntoPowerOfTwoChunks(start: 0, count: 1000, maxSectors: 128)
        XCTAssertEqual(big.reduce(0) { $0 + $1.sectors }, 1000)
        XCTAssertTrue(big.allSatisfy { $0.sectors <= 128 && $0.sectors & ($0.sectors - 1) == 0 })
        for (a, b) in zip(big, big.dropFirst()) { XCTAssertEqual(a.sector + a.sectors, b.sector) }
    }

    func testChunking() {
        let c = splitIntoPowerOfTwoChunks(start: 10, count: 21, maxSectors: 8)
        XCTAssertEqual(c.map(\.sectors), [8, 8, 4, 1])
        XCTAssertEqual(c.map(\.sector), [10, 18, 26, 30])
    }

    func testUDPSocketCloseAndDeinitDoNotDoubleCloseFD() throws {
        var sock: UDPSocket? = try UDPSocket(boundInterface: nil)
        sock?.close()
        var fds: [Int32] = [-1, -1]
        XCTAssertEqual(pipe(&fds), 0)
        defer {
            if fds[0] >= 0 { close(fds[0]) }
            if fds[1] >= 0 { close(fds[1]) }
        }
        sock?.close()
        sock = nil
        XCTAssertNotEqual(fcntl(fds[0], F_GETFD), -1, "UDPSocket double-closed a recycled file descriptor")
        XCTAssertNotEqual(fcntl(fds[1], F_GETFD), -1, "UDPSocket double-closed a recycled file descriptor")
    }

    func testUDPSocketRejectsIOAfterClose() throws {
        let sock = try UDPSocket(boundInterface: nil)
        sock.close()
        XCTAssertThrowsError(try sock.send(Data([0]), to: "127.0.0.1", port: 9))
        XCTAssertThrowsError(try sock.receive(timeout: 0.01))
    }
}

/// Live tests against the real device. Run with SC101_LIVE=1.
/// Write tests touch ONLY a 1 GiB volume labelled "test" (SC101_TEST_VOL_LABEL), found by name at run time,
/// never by a fixed IP (a deleted volume's IP can be reused by another volume). No such volume = skipped.
final class LiveTests: XCTestCase {
    let root = ProcessInfo.processInfo.environment["SC101_ROOT_IP"] ?? "192.0.2.73"
    var vol = ""

    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SC101_LIVE"] == "1", "set SC101_LIVE=1 for device tests")
        let label = ProcessInfo.processInfo.environment["SC101_TEST_VOL_LABEL"] ?? "test"
        let match = try SC101Client().listVolumes(rootIP: root).first { $0.info.label == label && $0.info.sizeBytes == 1 << 30 }
        guard let ip = match?.ip else { throw XCTSkip("no 1 GiB volume labelled '\(label)' on the device") }
        vol = ip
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
