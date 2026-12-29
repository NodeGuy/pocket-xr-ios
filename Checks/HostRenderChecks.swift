import Foundation

/// The host render test's record and places (HostRenderTestPlan), checked against xreal-spatial-desk's own encoder for
/// the glasses' 3D input: lsrcard.c's `payload` and `encode` (tools/linux/lsr, at 2a5f88e), compiled and run on
/// 29 Dec 2026 with the identity, the plane at 100 km, no pose time, frame 1, two eyes, the GUID named.
func hostRenderChecks() {
    func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined() }
    func fnv(_ b: [UInt8]) -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for x in b { h ^= UInt64(x); h = h &* 0x100_0000_01b3 }
        return h
    }

    // Exact tangents (0.375 x 0.25), so the bytes are exact too.
    let exact = HostRender.record(.identity, tanX: 0.375, tanY: 0.25, poseNs: 0, frame: 1, named: true, eyes: 2)
    check(hex(exact) == "7b8bf45a00000076e6f8dcb2180230012081808080b0aa91a2582801422f12090a001205250000803f1a140d0000c0be150000c03e1d0000803e25000080be22051d0050c3c72a051d0000803f4231080112090a001205250000803f1a140d0000c0be150000c03e1d0000803e25000080be22051d0050c3c72a051d0000803f4801",
          "the two eye record is byte for byte lsrcard's (buffer mode 1, eyes 0 and 1)")
    check(HostRender.row(exact, width: 1920).map { fnv($0) } == 0xde03_79e9_0d99_d2d5, "its 1920 pixel row is lsrcard's")
    // One eye still gives exactly the one picture record (the 2D switch's, HostRenderTests).
    let one = HostRender.record(.identity, tanX: 0.375, tanY: 0.25, poseNs: 0, frame: 8, named: false)
    check(hex(one) == "7b8bf45a00000035e6f8dcb21802422f12090a001205250000803f1a140d0000c0be150000c03e1d0000803e25000080be22051d0050c3c72a051d0000803f4808",
          "the one picture record is unchanged")

    // The test's own record: a 1S's tangents (0.3855 across one eye's 1920, up for its 1080).
    let t = HostRenderTestPlan.tangents(eyeWidth: 1920, eyeHeight: 1080)
    let tx: Double = GlassesOptics.oneHostRenderTanX
    check(t.x == Float(tx) && t.y == Float(tx * 1080 / 1920), "the tangents are the 1S's for one eye's half")
    let record = HostRenderTestPlan.record()
    check(hex(record) == "7b8bf45a00000076e6f8dcb2180230012081808080b0aa91a2582801422f12090a001205250000803f1a140d4260c5be154260c53e1d4a0c5e3e254a0c5ebe22051d0050c3c72a051d0000803f4231080112090a001205250000803f1a140d4260c5be154260c53e1d4a0c5e3e254a0c5ebe22051d0050c3c72a051d0000803f4801",
          "the test's record is byte for byte lsrcard's")
    check(record.count == 130, "the test's record is 130 bytes")
    check(record.count <= 1920 / 9 - 4, "it fits one eye's 1920 pixel row (209 bytes)")
    check(HostRenderTestPlan.record() == record, "the record is fixed: the same bytes every time")
    let row = HostRenderTestPlan.eyeRow(record)
    check(row?.count == 1920 * 4, "each copy is one eye's half wide")
    check(row.map { fnv($0) } == 0xeea2_4137_0258_90bd, "the test's row is lsrcard's")
    check(HostRenderTestPlan.usedPixels(record) == (130 + 4) * 9, "the record takes 1206 pixels of each copy")
    if let row {
        // Pure black and white, opaque; black after the record.
        var pure = true
        for i in 0..<1920 {
            let p = Array(row[(i * 4)..<(i * 4 + 4)])
            if !(p == [0, 0, 0, 255] || p == [255, 255, 255, 255]) { pure = false }
        }
        check(pure, "the row is only opaque black and white")
        check((1206..<1920).allSatisfy { row[$0 * 4] == 0 }, "black after the record")
    }
    check(HostRenderTestPlan.eyeRow(record, width: 3841) == nil, "no row for an odd width")

    // The places: x = 0 and x = 1920, the top two rows, 1920 wide each.
    let rects = HostRenderTestPlan.rects()
    check(rects == [HostRenderTestPlan.PixelRect(x: 0, y: 0, width: 1920, height: 2),
                    HostRenderTestPlan.PixelRect(x: 1920, y: 0, width: 1920, height: 2)], "a copy at x = 0 of each eye's half")
    check(rects.allSatisfy { $0.x + $0.width <= 3840 && ($0.x == 0 || $0.x >= 1920) }, "each copy stays inside its own half")
    check(HostRenderTestPlan.rects(width: 3841).isEmpty && HostRenderTestPlan.rects(width: 0).isEmpty, "no places for an odd or empty width")
    check(rects.first?.description == "x 0 y 0 1920x2", "a place reads as pixels")
    check(HostRenderTestPlan.isSideBySide(width: 3840, height: 1080), "3840x1080 is the 3D input")
    check(!HostRenderTestPlan.isSideBySide(width: 1920, height: 1200) && !HostRenderTestPlan.isSideBySide(width: 1920, height: 1080),
          "2D is not")
    check(HostRenderTestPlan.hex([0x7b, 0x8b, 0xf4], count: 2) == "7b 8b", "the record's first bytes as hex")

    // Android's 30 s guard, from the control link's age.
    check(near(HostRenderTestPlan.guardWaitS(linkOpenS: 12), 18), "open 12 s: 18 s more")
    check(HostRenderTestPlan.guardWaitS(linkOpenS: 45) == 0, "open 45 s: no wait")
    check(HostRenderTestPlan.guardWaitS(linkOpenS: -3) == 30 && HostRenderTestPlan.guardWaitS(linkOpenS: .nan) == 30,
          "a link age that can't be right waits the whole 30 s")

    // The glasses' status lines (xreal-spatial-desk's notes, the 1S's log).
    let held = "[00:15:54.120] [flinger] [I] [nr_flinger] space:1 scene:1 plane:0 percep:100 dp_in:0 fps:60_60 duty:0.90 src/read_0/0:1920x1078"
    check(HostRenderTestPlan.status(held) == HostRenderTestPlan.Status(scene: 1, percep: 100, fps: "60_60", src: "1920x1078"),
          "a status line in host render reads as scene 1, tracker 100")
    let off = "space:1 scene:0 plane:0 percep:2 dp_in:0 duty:0.90 src/read_0/0:1760x1100"
    check(HostRenderTestPlan.status(off) == HostRenderTestPlan.Status(scene: 0, percep: 2, fps: nil, src: "1760x1100"),
          "a status line out of host render reads as scene 0, tracker 2")
    check(HostRenderTestPlan.status("scene_mode changed from: 0 to 1") == nil, "a scene mode change is not a status line")
    check(HostRenderTestPlan.sceneChange("[I] [nr_flinger] scene_mode changed from: 0 to 1") == 1, "the change to 1 is read")
    check(HostRenderTestPlan.sceneChange("space:1 scene:1") == nil, "a status line is not a change")

    var seen = HostRenderTestPlan.Seen()
    seen.take(off)
    check(!seen.scene1 && seen.statusLines == 1 && seen.srcSizes == ["1760x1100"], "scene 0 alone is not host render")
    check(HostRenderTestPlan.summary(seen, sceneAnswer: 0, sceneSent: true, confirmed3D: true, why: "the 60 s ended")
          == "the 60 s ended; 3D confirmed yes; scene mode 1 accepted; scene:1 percep:100 seen no (no scene 1 seen); "
          + "src full size no (src 1760x1100) in 1 status lines",
          "the summary says no scene 1, 3D confirmed and the shrunk size read")
    seen.take("scene_mode changed from: 0 to 1")
    check(seen.scene1 && !seen.held, "a change to scene 1 counts as scene 1 seen")
    seen.take(held)
    seen.take(held)
    check(seen.held && seen.statusLines == 3 && seen.srcSizes == ["1760x1100", "1920x1078"] && seen.fps == ["60_60"],
          "scene 1 with tracker 100 is held; each size once")
    check(HostRenderTestPlan.srcVerdict(seen) == "mixed", "a full and a shrunk size read are mixed")
    let both = HostRenderTestPlan.summary(seen, sceneAnswer: nil, sceneSent: true, confirmed3D: true, why: "stopped")
    check(both.contains("scene mode 1 not answered") && both.contains("scene:1 percep:100 seen yes"), "an unanswered scene mode 1 and the hold are said")
    check(HostRenderTestPlan.summary(HostRenderTestPlan.Seen(), sceneAnswer: nil, sceneSent: false, confirmed3D: false, why: "x")
          == "x; 3D confirmed no; scene mode 1 not sent; scene:1 percep:100 seen no (no scene 1 seen); src full size unknown (src none) in 0 status lines",
          "nothing sent, nothing seen")
    check(HostRenderTestPlan.summary(seen, sceneAnswer: 5004, sceneSent: true, confirmed3D: true, why: "x").contains("refused (result 5004)"),
          "a refusal is said with its result")
    // The whole 3840x1080 input less the record's rows, per eye or both; anything smaller is shrunk.
    check(HostRenderTestPlan.srcFull("1920x1078") == true && HostRenderTestPlan.srcFull("3840x1078") == true, "full size per eye or both")
    check(HostRenderTestPlan.srcFull("1840x1152") == false && HostRenderTestPlan.srcFull("1760x1100") == false
          && HostRenderTestPlan.srcFull("1920x1000") == false, "a shrunk picture is not full size")
    check(HostRenderTestPlan.srcFull("odd") == nil, "an unreadable size is unknown")

    // The test sends only ids already on the allow list; nothing new, nothing forbidden.
    for id in [ControlWire.stereoSet, ControlWire.stereoGet, ControlWire.sizeGet, ControlWire.distanceGet, ControlWire.netLog, ControlWire.sceneMode] {
        check(ControlWire.sendable.contains(id) && !ControlWire.forbidden.contains(id), "the test's \(id) is sendable")
    }
    check(ControlWire.forbidden == [10079, 10325, 10326, 10327, 10328], "the forbidden ids are unchanged")
}
