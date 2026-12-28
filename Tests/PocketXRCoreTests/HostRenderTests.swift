import XCTest
@testable import PocketXRCore

/// Host render's bytes, checked against xreal-spatial-desk's own encoder (tools/linux/desk/hostrender.c at 2a5f88e,
/// whose formats were checked against the glasses on a 1S): the expected values below are what that C code makes for
/// the same inputs, compiled and run on 28 Dec 2026.
final class HostRenderTests: XCTestCase {
    /// x y z w = 0.25, -0.5, 0.125, 0.8125: exact in a float, so the bytes are too.
    let q = Quat(0.8125, 0.25, -0.5, 0.125)

    static func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined() }

    static func fnv(_ b: [UInt8]) -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for x in b { h ^= UInt64(x); h = h &* 0x100_0000_01b3 }
        return h
    }

    func testANamedRecordIsByteForByteTheDesks() {
        let r = HostRender.record(q, tanX: 0.375, tanY: 0.25, poseNs: 123_456_789, frame: 7, named: true)
        XCTAssertEqual(Self.hex(r), "7b8bf45a00000055e6f8dcb2180238959aef3a2081808080b0aa91a2582801423e12180a0012140d0000803e15000000bf1d0000003e250000503f1a140d0000c0be150000c03e1d0000803e25000080be22051d0050c3c72a051d0000803f4807")
    }

    func testAnUnnamedRecordIsByteForByteTheDesks() {
        let r = HostRender.record(.identity, tanX: 0.375, tanY: 0.25, poseNs: 0, frame: 8, named: false)
        XCTAssertEqual(Self.hex(r), "7b8bf45a00000035e6f8dcb21802422f12090a001205250000803f1a140d0000c0be150000c03e1d0000803e25000080be22051d0050c3c72a051d0000803f4808")
    }

    func testTheRecordsPixelsAreTheDesks() throws {
        let r = HostRender.record(q, tanX: 0.375, tanY: 0.25, poseNs: 123_456_789, frame: 7, named: true)
        let row1920 = try XCTUnwrap(HostRender.row(r, width: 1920))
        XCTAssertEqual(row1920.count, 1920 * 4)
        XCTAssertEqual(Self.fnv(row1920), 0x041f_12dd_6310_e3fc)
        XCTAssertEqual(Self.fnv(try XCTUnwrap(HostRender.row(r, width: 3840))), 0x7470_5304_c652_cffc)
    }

    func testARecordTooLongForTheRowIsRefused() {
        XCTAssertNil(HostRender.row([UInt8](repeating: 1, count: 300), width: 1920))
        XCTAssertNotNil(HostRender.row([UInt8](repeating: 1, count: 209), width: 1920)) // 1920 / 9 - 4 = 209
        XCTAssertNil(HostRender.row([UInt8](repeating: 1, count: 210), width: 1920))
    }

    func testAPoseIsByteForByteTheDesks() {
        let f = HostRender.poseFrame(q, deviceNs: 987_654_321_012)
        XCTAssertEqual(Self.hex(f), "2af80000007510000000000000000000000000000000220000000000000000000000330000006e725f70657263657074696f6e5f686561645f747261636b696e675f72656d6f74650a0c0881808080b0aa91a2581001180122210a180a0012140d0000803e15000000bf1d0000003e250000503f10f4e6a3a6df1c")
    }

    func testTheLateWarpMessageIsTheDesks() {
        // hostrender.py's late_warp: render message 205 (>HI 205, 2, then 0x18 2) after a 32-byte record whose
        // category is 32 and whose message length (at 28) is 8.
        var record = [UInt8](repeating: 0, count: 32)
        record[0] = 32
        record[28] = 8
        let expected = [0x2A, 0xF8, 0, 0, 0, 40] + record + [0x00, 0xCD, 0, 0, 0, 2, 0x18, 0x02]
        XCTAssertEqual(HostRender.lateWarpFrame(), expected)
    }

    func testSceneModeIsSendable() throws {
        let id = ControlWire.rpcId(0)
        // hostrender.py: int_body(1) to enter, EMPTY_SET to leave.
        XCTAssertEqual(try ControlWire.sceneModeFrame(id, on: true), [0x28, 0x29, 0, 0, 0, 8, 0x80, 0, 0, 1, 0x1A, 0x02, 0x08, 0x01])
        XCTAssertEqual(try ControlWire.sceneModeFrame(id, on: false), [0x28, 0x29, 0, 0, 0, 6, 0x80, 0, 0, 1, 0x1A, 0x00])
    }
}
