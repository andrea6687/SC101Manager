import XCTest
@testable import SC101Kit

/// Layouts verified against a real SC101 (firmware 4.23.0) on 2026-11-28.
final class AdminTests: XCTestCase {
    func testTokenPadding() throws {
        XCTAssertEqual(try SC101Token(""), .empty)
        XCTAssertEqual(try SC101Token("").wordCount, 0)
        let padded = try SC101Token("leggi")
        XCTAssertEqual(padded.bytes, Array("leggi".utf8) + [0, 0, 0])
        XCTAssertEqual(padded.wordCount, 2)
        XCTAssertEqual(try SC101Token("password").bytes.count, 8)
        XCTAssertEqual(try SC101Token("password").wordCount, 2)
        let maxToken = try SC101Token(String(repeating: "x", count: SC101Token.maxBytes))
        XCTAssertEqual(maxToken.wordCount, 31)
        XCTAssertTrue(SC101Token.isValid(String(repeating: "x", count: SC101Token.maxBytes)))
        XCTAssertFalse(SC101Token.isValid(String(repeating: "x", count: SC101Token.maxBytes + 1)))
        XCTAssertThrowsError(try SC101Token(String(repeating: "x", count: SC101Token.maxBytes + 1)))
    }

    func testHeaderCarriesTokenInWords() throws {
        let b = [UInt8](SC101Header(cmd: 0x26, lenPower: 0, seq: 1, targetIP: 0, sector: 0, token: try SC101Token("scrivi")).encode())
        XCTAssertEqual(b.count, 36)
        XCTAssertEqual(b[0x1b], 2)
        XCTAssertEqual(Array(b[28..<34]), Array("scrivi".utf8))
    }

    func testReplyPayloadSkipsEchoedToken() {
        var r = [UInt8](repeating: 0, count: 548)
        r[0x1b] = 2
        XCTAssertEqual(replyPayloadOffset(r), 36)
        XCTAssertEqual(replyPayloadOffset([UInt8](repeating: 0, count: 28)), 28)
    }

    func testDiskInfoPayload() throws {
        let p = try SC101Client.diskInfoPayload(label: "Ab", newAdminPassword: "nuova", standbyMinutes: 30)
        XCTAssertEqual(p.count, 512)
        XCTAssertEqual(Array(p[0..<8]), [0, 0, 0, 1, 0x41, 0, 0x62, 0])
        XCTAssertEqual(Array(p[0x84..<0x88]), [0, 1, 0, 2])
        XCTAssertEqual(Array(p[0x88..<0x90]), Array("nuova".utf8) + [0, 0, 0])
        XCTAssertEqual(Array(p[0x104..<0x10c]), [0, 0, 0, 1, 0, 0, 0, 30])
        let none = try SC101Client.diskInfoPayload()
        XCTAssertTrue(none.allSatisfy { $0 == 0 })
        XCTAssertThrowsError(try SC101Client.diskInfoPayload(standbyMinutes: 5))
        XCTAssertThrowsError(try SC101Client.diskInfoPayload(newAdminPassword: ""))
    }

    func testVolumeRecordFields() throws {
        var raw = [UInt8](repeating: 0, count: 512)
        raw[0xc3] = 0xe0 // high bits must survive a token change
        raw[0x1d6] = 0xff
        for (i, b) in "298d1aa1".utf8.enumerated() { raw[0x80 + i] = b }
        var r = try SC101VolumeRecord(raw: raw)
        r.name = "pwtest3"
        try r.setReadPassword("leggi")
        try r.setWritePassword("scrivi")
        r.isShared = true
        XCTAssertEqual(r.raw[0xc3], 0xe2)
        XCTAssertEqual(r.raw[0x143], 2)
        XCTAssertEqual(r.readPassword, "leggi")
        XCTAssertEqual(r.writePassword, "scrivi")
        XCTAssertEqual(r.name, "pwtest3")
        XCTAssertEqual(r.volumeID, "298d1aa1")
        XCTAssertEqual(r.flags, SC101VolumeRecord.Flag.shared)
        XCTAssertEqual(r.raw[0x1d6], 0xff)
        try r.setReadPassword("")
        XCTAssertEqual(r.raw[0xc3], 0xe0)
        XCTAssertTrue(r.raw[0xc4..<0x140].allSatisfy { $0 == 0 })
        r.isShared = false
        XCTAssertEqual(r.flags, 0)
    }

    func testVolumeRecordRejectsOverlongPasswords() throws {
        var r = try SC101VolumeRecord(raw: [UInt8](repeating: 0, count: 512))
        try r.setReadPassword("keep")
        try r.setWritePassword("also")
        let tooLong = String(repeating: "x", count: SC101Token.maxBytes + 1)
        XCTAssertThrowsError(try r.setReadPassword(tooLong))
        XCTAssertThrowsError(try r.setWritePassword(tooLong))
        XCTAssertEqual(r.readPassword, "keep")
        XCTAssertEqual(r.writePassword, "also")
    }
}
