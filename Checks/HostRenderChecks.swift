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
          + "src full size no (src 1760x1100) in 1 status lines; scene 1 to 0 0 times (the test's own included)",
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
          == "x; 3D confirmed no; scene mode 1 not sent; scene:1 percep:100 seen no (no scene 1 seen); src full size unknown (src none) in 0 status lines; "
             + "scene 1 to 0 0 times (the test's own included)",
          "nothing sent, nothing seen")
    check(HostRenderTestPlan.summary(seen, sceneAnswer: 5004, sceneSent: true, confirmed3D: true, why: "x").contains("refused (result 5004)"),
          "a refusal is said with its result")
    // The whole 3840x1080 input less the record's rows, per eye or both; anything smaller is shrunk.
    check(HostRenderTestPlan.srcFull("1920x1078") == true && HostRenderTestPlan.srcFull("3840x1078") == true, "full size per eye or both")
    check(HostRenderTestPlan.srcFull("1840x1152") == false && HostRenderTestPlan.srcFull("1760x1100") == false
          && HostRenderTestPlan.srcFull("1920x1000") == false, "a shrunk picture is not full size")
    check(HostRenderTestPlan.srcFull("odd") == nil, "an unreadable size is unknown")

    // The test sends only ids on the allow list, nothing forbidden. Build 27 added Frame Rate Boost's pair to the list.
    for id in [ControlWire.stereoSet, ControlWire.stereoGet, ControlWire.sizeGet, ControlWire.distanceGet, ControlWire.netLog, ControlWire.sceneMode,
               ControlWire.boostGet, ControlWire.boostSet] {
        check(ControlWire.sendable.contains(id) && !ControlWire.forbidden.contains(id), "the test's \(id) is sendable")
    }
    check(ControlWire.forbidden == [10079, 10325, 10326, 10327, 10328], "the forbidden ids are unchanged")

    // Build 34, "Glasses hold the Space" (HostRenderLivePlan): reads 3D, Spatial Anchor and Ultrawide as it starts and
    // sends scene mode 0 as it ends, all sent by the test too; Spatial Anchor is never set.
    for id in [ControlWire.stereoGet, ControlWire.anchorGet, ControlWire.ultrawideGet, ControlWire.sceneMode] {
        check(ControlWire.sendable.contains(id) && !ControlWire.forbidden.contains(id), "the live mode's \(id) is sendable")
    }
    var live = HostRenderLivePlan.Conditions()
    live.switchOn = true
    live.oneFamily = true
    live.linkUp = true
    live.linkOpenS = 12
    live.sensorStreaming = true
    live.screenConnected = true
    live.screenWidth = 3840
    live.screenHeight = 1080
    check(HostRenderLivePlan.block(live) == .linkGuard(left: 18), "the live mode waits for the link's 30 s")
    check(HostRenderLivePlan.status(.linkGuard(left: 18)).text == "Waiting for the link: 18 s", "and says how long")
    live.linkOpenS = 31
    check(HostRenderLivePlan.block(live) == nil, "then runs")
    live.screenWidth = 1920
    check(HostRenderLivePlan.block(live) == .not3D(width: 1920, height: 1080, picked: false), "only in 3D side by side")
    let proven = PoseTiming.Options.proven
    check(proven.perFrame && proven.frameInfo && proven.noSceneMode && proven.rollByWarp && proven.holdTilt && proven.gentleTilt
          && proven.leadMs == 0 && !proven.smallRecordBothEyes, "the live mode runs the test's build 33 defaults")
}

/// The host render test's pose timing (PoseTiming): each velocity field option's bytes (expected values from a Python
/// copy of xreal-spatial-desk's pose encoder, whose baseline is HostRenderTests' desk bytes), rising stamps as the lead
/// changes live, and the orientation turned forward by rate times lead.
func poseTimingChecks() {
    func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined() }
    let q = Quat(0.8125, 0.25, -0.5, 0.125) // exact in a float
    let rate = SIMD3<Double>(0.5, -0.25, 1.0)
    let bias = SIMD3<Double>(0.0625, -0.125, 0.03125)
    let ns: UInt64 = 987_654_321_012
    let sample = HeadSample(orientation: q, rate: rate, hostTime: 1, recentres: 0, deviceNs: ns, bias: bias)
    func frame(_ s: HeadSample, _ o: PoseTiming.Options, lead: UInt64 = 0) -> String {
        var st = PoseTiming.Stamper()
        return PoseTiming.pose(s, leadNs: lead, options: o, stamper: &st).map(hex) ?? "nil"
    }
    let head = "2af8000000"
    let tail = "6e725f70657263657074696f6e5f686561645f747261636b696e675f72656d6f74650a0c0881808080b0aa91a2581001180122"
    let pose = "0a180a0012140d0000803e15000000bf1d0000003e250000503f10f4e6a3a6df1c"
    let zeros = "10000000000000000000000000000000220000000000000000000000"

    // The baseline is exactly what the stream has always sent (HostRenderTests' desk bytes).
    check(frame(sample, .baseline) == hex(HostRender.poseFrame(q, deviceNs: ns)), "the baseline pose is the old pose, byte for byte")
    check(frame(sample, .baseline) == head + "75" + zeros + "33000000" + tail + "21" + pose, "the baseline pose bytes")
    // Field 7 or 6, head frame: the rate as it is, a Vector3f {1 x, 2 y, 3 z}.
    check(frame(sample, PoseTiming.Options(velocity: .field7Head)) == head + "86" + zeros + "44000000" + tail + "32" + pose
          + "3a0f0d0000003f15000080be1d0000803f", "field 7, head frame")
    check(frame(sample, PoseTiming.Options(velocity: .field6Head)) == head + "86" + zeros + "44000000" + tail + "32" + pose
          + "320f0d0000003f15000080be1d0000803f", "field 6, head frame")
    // The bias in field 9, after the velocity.
    check(frame(sample, PoseTiming.Options(velocity: .field7Head, bias: true)) == head + "97" + zeros + "55000000" + tail + "43" + pose
          + "3a0f0d0000003f15000080be1d0000803f4a0f0d0000803d15000000be1d0000003d", "field 7 then the bias in field 9")
    check(frame(sample, PoseTiming.Options(bias: true)) == head + "86" + zeros + "44000000" + tail + "32" + pose
          + "4a0f0d0000803d15000000be1d0000003d", "the bias alone in field 9")
    // World frame: the rate turned by the pose. A half turn about up takes (x, y, z) to (-x, y, -z), exactly.
    let half = HeadSample(orientation: Quat(0, 0, 1, 0), rate: rate, hostTime: 1, recentres: 0, deviceNs: ns)
    let halfPose = "0a090a001205150000803f10f4e6a3a6df1c"
    check(frame(half, PoseTiming.Options(velocity: .field7World)) == head + "77" + zeros + "35000000" + tail + "23" + halfPose
          + "3a0f0d000000bf15000080be1d000080bf", "field 7, world frame: the rate turned by the pose")
    check(frame(half, PoseTiming.Options(velocity: .field6World)) == head + "77" + zeros + "35000000" + tail + "23" + halfPose
          + "320f0d000000bf15000080be1d000080bf", "field 6, world frame")
    check(frame(half, PoseTiming.Options(velocity: .field7Head)) != frame(half, PoseTiming.Options(velocity: .field7World)),
          "head and world frames differ for a turned head")
    check(PoseTiming.Velocity.off.field == nil && PoseTiming.Velocity.field7World.field == 7 && PoseTiming.Velocity.field6Head.field == 6,
          "the velocity options' fields")

    // Rising stamps, the lead lowered live from 20 ms to 0: never a stamp at or before the last.
    var st = PoseTiming.Stamper()
    var last: UInt64 = 0
    var rising = true
    for k in 0..<60 {
        let lead: UInt64 = k < 30 ? 20_000_000 : 0
        let device = 1_000_000_000 + UInt64(k) * 1_000_000
        let s = st.stamp(device + lead, device: device)
        if s <= last { rising = false }
        last = s
    }
    check(rising, "stamps keep rising when the lead is lowered")
    check(last == 1_000_000_000 + 59 * 1_000_000, "and catch up with the samples' own once past the old lead")
    var reset = PoseTiming.Stamper()
    _ = reset.stamp(50_000_000_000, device: 50_000_000_000)
    check(reset.stamp(1_000_000, device: 1_000_000) == 1_000_000, "the glasses' clock starting again is taken as it is")
    var plain = PoseTiming.Stamper()
    check([10, 11, 12].map { plain.stamp($0, device: $0) } == [10, 11, 12], "rising stamps pass unchanged (the baseline)")
    // A duplicate or backward sample from the glasses passes through as it is (as the plain stream always sent it),
    // never pushed past the last stamp and so never turned forward; the next real sample carries on as before.
    var glitch = PoseTiming.Stamper()
    check([100, 105, 105, 103, 106].map { glitch.stamp($0, device: $0) } == [100, 105, 105, 103, 106],
          "a duplicate or backward stamp passes through unchanged")
    check(glitch.last == 106 && glitch.sent == 106, "and the stamps after it carry on from the newest")
    var ledGlitch = PoseTiming.Stamper()
    _ = ledGlitch.stamp(1_000_000_000 + 20_000_000, device: 1_000_000_000)
    check(ledGlitch.stamp(999_000_000 + 20_000_000, device: 999_000_000) == 1_019_000_000,
          "a backward sample with a lead keeps just its lead, not the gap to the last stamp")
    var dup = PoseTiming.Stamper()
    _ = PoseTiming.pose(sample, leadNs: 0, options: .baseline, stamper: &dup)
    check(PoseTiming.pose(sample, leadNs: 0, options: .baseline, stamper: &dup).map(hex) == hex(HostRender.poseFrame(q, deviceNs: ns)),
          "a duplicate sample in the baseline is sent exactly as before, its own stamp and no turn")

    // The orientation turned forward by rate x lead, in the head's own axes (the fusion's q * exp(w t / 2)).
    let turned = PoseTiming.predict(.identity, rate: SIMD3(0, 1, 0), seconds: 0.02)
    let want = Quat.aboutY(0.02)
    check(near(turned.w, want.w, 1e-12) && near(turned.y, want.y, 1e-12) && near(turned.x, 0, 1e-12), "1 rad/s for 20 ms is 0.02 rad")
    let body = PoseTiming.predict(q.normalized, rate: SIMD3(0, 2, 0), seconds: 0.01)
    let bodyWant = (q.normalized * Quat.aboutY(0.02)).normalized
    check(near(body.w, bodyWant.w, 1e-12) && near(body.x, bodyWant.x, 1e-12) && near(body.y, bodyWant.y, 1e-12)
          && near(body.z, bodyWant.z, 1e-12), "the turn is about the head's own axes")
    check(PoseTiming.predict(q, rate: rate, seconds: 0) == q, "no lead, no turn")
    // A pose with a 20 ms lead: stamped 20 ms on, the orientation turned by what the stamp gives.
    let led = frame(sample, PoseTiming.Options(leadMs: 20), lead: 20_000_000)
    check(led == hex(HostRender.poseFrame(PoseTiming.predict(q, rate: rate, seconds: 0.02), deviceNs: ns + 20_000_000)),
          "a led pose is stamped and turned to the same moment")

    // The timing statistics: sample ages, the longest gap, the most in 100 ms.
    var stats = PoseTiming.Stats()
    for k in 0..<10 { stats.add(time: 10.0 + Double(k) * 0.001, sampleTime: 10.0 + Double(k) * 0.001 - 0.004) }
    stats.add(time: 10.05, sampleTime: 10.03)
    check(stats.sends == 11 && near(stats.ageQuantile(0.5) ?? 0, 0.004, 1e-9) && near(stats.ageQuantile(1) ?? 0, 0.02, 1e-9),
          "sample ages: median 4 ms, the oldest 20 ms")
    check(near(stats.maxGap, 0.041, 1e-9) && stats.maxPer100ms == 11, "longest gap 41 ms; 11 in one 100 ms")
    check(PoseTiming.Stats().ageQuantile(0.5) == nil, "no sends, no ages")
}
