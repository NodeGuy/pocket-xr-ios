import XCTest
@testable import PocketXRCore

/// Build 18: which record fields vary per frame, and the glasses' log over a link that came up unbound.
final class Build18Tests: XCTestCase {
    func testRecordVariesFields() {
        typealias V = PoseTiming.RecordVaries
        XCTAssertEqual(PoseTiming.Options().recordVaries, .all, "default keeps builds 12-17's per-frame record")
        XCTAssertTrue(V.all.pose && V.all.time && V.all.frame)
        XCTAssertTrue(V.pose.pose && !V.pose.time && !V.pose.frame)
        XCTAssertTrue(V.poseFrame.pose && !V.poseFrame.time && V.poseFrame.frame)
        XCTAssertTrue(V.poseTime.pose && V.poseTime.time && !V.poseTime.frame)
        XCTAssertTrue(!V.frameOnly.pose && !V.frameOnly.time && V.frameOnly.frame)
    }

    func testFrameOnlyRecordDiffersFromFixedOnlyInFrame() {
        let fixed = HostRenderTestPlan.record()
        let same = HostRenderTestPlan.frameRecord(head: .identity, poseNs: 0, frame: HostRenderTestPlan.frame)
        XCTAssertEqual(fixed, same, "identity, time 0, frame 1 is exactly the fixed record")
        let next = HostRenderTestPlan.frameRecord(head: .identity, poseNs: 0, frame: 2)
        XCTAssertEqual(next.count, fixed.count, "small frame numbers keep the record's length")
        XCTAssertNotEqual(next, fixed)
    }

    func testUnboundLinkFindsTheRoute() {
        let routes = [(local: "169.254.2.10", glasses: "169.254.2.1"), (local: "169.254.1.10", glasses: "169.254.1.1")]
        XCTAssertEqual(GlassesNetLog.unbound("169.254.1.1, unbound", routes: routes)?.local, "169.254.1.10")
        XCTAssertEqual(GlassesNetLog.unbound("169.254.2.1, unbound", routes: routes)?.local, "169.254.2.10")
        XCTAssertNil(GlassesNetLog.unbound("169.254.1.1, unbound", routes: []))
        XCTAssertNil(GlassesNetLog.unbound("en3 (169.254.2.10 -> 169.254.2.1)", routes: routes))
        XCTAssertEqual(GlassesNetLog.addresses(via: "en3 (169.254.2.10 -> 169.254.2.1)")?.local, "169.254.2.10")
    }
}

final class Build18InForceTests: XCTestCase {
    func testInForce() {
        typealias V = PoseTiming.RecordVaries
        XCTAssertEqual(V.frameOnly.inForce(perFrame: true), .poseFrame, "the pose varies whenever frames are drawn per frame")
        XCTAssertEqual(V.frameOnly.inForce(perFrame: false), .frameOnly)
        XCTAssertNil(V.pose.inForce(perFrame: false), "per-frame choices with fixed frames: the fixed record")
        XCTAssertEqual(V.poseTime.inForce(perFrame: true), .poseTime)
        XCTAssertNil(GlassesNetLog.addresses(via: "169.254.1.1, unbound"), "outside the test an unbound link opens no log")
    }
}

/// Build 19: the small record on both eyes is an option, off by default, and named in the description.
final class Build19Tests: XCTestCase {
    func testSmallRecordBothEyes() {
        XCTAssertFalse(PoseTiming.Options().smallRecordBothEyes)
        var o = PoseTiming.Options(frameInfo: true)
        XCTAssertTrue(o.description.contains("small record on the left eye only"))
        o.smallRecordBothEyes = true
        XCTAssertTrue(o.description.contains("small record on both eyes"))
        XCTAssertFalse(PoseTiming.Options().description.contains("small record"), "not mentioned with the record in the picture")
    }
}

/// Build 20: the row decoder reads back exactly what row() wrote, and catches a flipped pixel.
final class Build20Tests: XCTestCase {
    func testDecodeRowRoundTrip() {
        let head = Quat(0.92, 0.1, -0.37, 0.05)
        for frame: UInt64 in [1, 127, 128, 70_000] {
            let record = HostRenderTestPlan.frameRecord(head: head, poseNs: 123_456_789_012, frame: frame)
            guard let row = HostRenderTestPlan.eyeRow(record) else { return XCTFail("doesn't fit") }
            let width = HostRenderTestPlan.pictureWidth / 2
            XCTAssertEqual(HostRender.decodeRow(row, width: width).payload, record, "frame \(frame)")
            var bad = row
            bad[(3 * 9 + 2) * 4] ^= 255
            XCTAssertNil(HostRender.decodeRow(bad, width: width).payload, "one flipped pixel fails")
        }
        let simple = HostRender.simpleRecord(frame: 5, timeNs: 42)
        XCTAssertEqual(HostRender.decodeRow(HostRenderTestPlan.eyeRow(simple)!, width: HostRenderTestPlan.pictureWidth / 2).payload, simple)
    }
}

/// Build 22: the glasses' own words for a refused record, missing frame details and a frame not shown are kept.
final class Build22Tests: XCTestCase {
    func testKeepsTheGlassesReasons() {
        for line in ["[Flinger] bw_decode first failure", "[Flinger] bw decode error on vo callback", "[Flinger] Wrong magic number.",
                     "[Flinger] Failed to deserialize simple embedded info.", "[Flinger] Failed to get metadata for frame number: 12",
                     "[Flinger] populate metadata error on vo callback", "[Flinger] usb_transfer_time too long: 30ms frame_number:7",
                     "[Flinger] Get frame meta data too close.", "[Flinger] use padding color reason: 0x1 (dummy_metadatas=1)",
                     "[Flinger] stop using padding color.", "[Flinger] RenderFrame not shown reason: 2",
                     "[Flinger] src frame_id inconsistent", "[Flinger] BytesToFrameEmbeddedInfoTwin error with frame_buffer_mode: 1"] {
            XCTAssertTrue(GlassesNetLog.keeps(line), line)
        }
        XCTAssertFalse(GlassesNetLog.keeps("[Leopard] Call NRDisplayGetScreenEnableBsp start,"))
    }

    func testNetworkDescriptionLeavesOutRecordVaries() {
        var o = PoseTiming.Options()
        XCTAssertTrue(o.description.contains("record varies"))
        o.frameInfo = true
        XCTAssertFalse(o.description.contains("record varies"))
        XCTAssertTrue(o.description.contains("small record on the left eye only"))
    }
}

final class Build23Tests: XCTestCase {
    func testDescriptionSaysSceneModeIsNotSent() {
        var o = PoseTiming.Options()
        XCTAssertFalse(o.noSceneMode)
        XCTAssertTrue(o.description.contains("scene mode before the poses"))
        XCTAssertTrue(o.description.contains("re-enter for 90 Hz on"))
        o.noSceneMode = true
        XCTAssertTrue(o.description.contains("scene mode 1 not sent (the glasses' own display rate)"))
        XCTAssertFalse(o.description.contains("re-enter for 90 Hz"))
        XCTAssertFalse(o.description.contains("the poses"))
        XCTAssertNotEqual(o, PoseTiming.Options())
    }

    func testSummarySaysWhySceneModeWasNotSent() {
        let seen = HostRenderTestPlan.Seen()
        let plain = HostRenderTestPlan.summary(seen, sceneAnswer: nil, sceneSent: false, confirmed3D: true, why: "x")
        XCTAssertTrue(plain.contains("scene mode 1 not sent;"))
        let own = HostRenderTestPlan.summary(seen, sceneAnswer: nil, sceneSent: false, confirmed3D: true, why: "x", noSceneMode: true)
        XCTAssertTrue(own.contains("scene mode 1 not sent (the glasses' own display rate);"))
        // Sent after all (the 90 Hz choice): the answer wins.
        let sent = HostRenderTestPlan.summary(seen, sceneAnswer: 0, sceneSent: true, confirmed3D: true, why: "x", noSceneMode: true)
        XCTAssertTrue(sent.contains("scene mode 1 accepted;"))
    }

    func testTheRunIsThreeMinutes() {
        XCTAssertEqual(HostRenderTestPlan.runS, 180)
    }
}

/// Build 24: the roll of our pose across a quick turn, and the kinds of line in the glasses' log.
final class Build24Tests: XCTestCase {
    /// A head rolled [deg] about its forward axis (z back), then nothing else.
    private func rolled(_ deg: Double) -> Quat {
        let h = deg * .pi / 360
        return Quat(cos(h), 0, 0, sin(h))
    }

    func testRollReadsTheTurnAboutTheViewAxis() {
        XCTAssertEqual(TurnWatch.rollDeg(.identity), 0, accuracy: 1e-9)
        XCTAssertEqual(abs(TurnWatch.rollDeg(rolled(5))), 5, accuracy: 1e-6)
        XCTAssertEqual(TurnWatch.rollDeg(rolled(5)), -TurnWatch.rollDeg(rolled(-5)), accuracy: 1e-9)
        XCTAssertEqual(TurnWatch.rollDeg(Quat.aboutY(1.0)), 0, accuracy: 1e-9, "a heading alone is no roll")
    }

    func testAQuickTurnThatLeavesTheRollMovedIsReported() {
        var w = TurnWatch()
        XCTAssertNil(w.add(.identity, degS: 0, t: 0))
        XCTAssertNil(w.add(rolled(2), degS: 150, t: 0.1))
        XCTAssertNil(w.add(rolled(5), degS: 5, t: 0.3))
        XCTAssertNil(w.add(rolled(5), degS: 5, t: 0.8), "not settled yet")
        XCTAssertNil(w.add(rolled(5), degS: 50, t: 1.0), "still moving: the calm starts again")
        XCTAssertNil(w.add(rolled(5), degS: 5, t: 1.2))
        XCTAssertNil(w.add(rolled(5), degS: 5, t: 2.5), "calm since 1.0 s, not 0.3 s")
        XCTAssertEqual(w.begun, 1)
        XCTAssertEqual(w.turns, 0)
        XCTAssertTrue(w.summary.contains("none measured"))
        let line = w.add(rolled(5), degS: 5, t: 3.5)
        XCTAssertNotNil(line)
        XCTAssertTrue(line?.contains("quick turn 1") == true)
        XCTAssertEqual(w.turns, 1)
        XCTAssertEqual(w.largestChangeDeg, 5, accuracy: 1e-6)
        XCTAssertNil(w.add(rolled(5), degS: 5, t: 3.6), "one line a turn")
    }

    func testTurnedTakesTheShorterWay() {
        XCTAssertEqual(TurnWatch.turned(from: 170, to: -170), 20, accuracy: 1e-9)
        XCTAssertEqual(TurnWatch.turned(from: -170, to: 170), -20, accuracy: 1e-9)
        XCTAssertEqual(TurnWatch.turned(from: 10, to: 40), 30, accuracy: 1e-9)
    }

    func testSlowTurnsAndTheLineLimit() {
        var w = TurnWatch()
        XCTAssertNil(w.add(.identity, degS: 60, t: 0))
        XCTAssertNil(w.add(.identity, degS: 5, t: 2))
        XCTAssertEqual(w.turns, 0)
        XCTAssertTrue(w.summary.contains("no quick turns"))
        var t = 10.0
        var lines = 0
        for _ in 0..<(TurnWatch.maxLines + 5) {
            _ = w.add(.identity, degS: 200, t: t)
            _ = w.add(.identity, degS: 0, t: t + 0.1)
            if w.add(.identity, degS: 0, t: t + 0.2 + TurnWatch.settleS) != nil { lines += 1 }
            t += 5
        }
        XCTAssertEqual(w.turns, TurnWatch.maxLines + 5)
        XCTAssertEqual(lines, TurnWatch.maxLines)
    }

    func testLineKinds() {
        let a = "[2027-01-25 00:04:03.923] [908] [DEBUG] [Dove] FlingerInterface::SetPoseGuid 6360284796538585089:1"
        let b = "[2027-01-25 00:06:52.878] [1727] [DEBUG] [Dove] FlingerInterface::SetPoseGuid 0:0"
        XCTAssertEqual(LineKinds.kind(a), "[DEBUG] [Dove] FlingerInterface::SetPoseGuid #:#")
        XCTAssertEqual(LineKinds.kind(a), LineKinds.kind(b))
        XCTAssertEqual(LineKinds.kind("quad:3.09x1.74(-0.0029,-0.0078,-4.00)"), "quad:#x#(#,#,#)")
        XCTAssertEqual(LineKinds.kind("reason: 0x1f at 7f3a9c0012ab"), "reason: # at #")
        XCTAssertEqual(LineKinds.kind("t 0.12345678 n -12345678"), "t # n #", "digits alone are one number")
        XCTAssertEqual(LineKinds.kind(String(repeating: "a b ", count: 60)).count, 100)
        var k = LineKinds()
        XCTAssertTrue(k.add(a))
        XCTAssertFalse(k.add(b))
        XCTAssertTrue(k.add("[x] [1] other 7"))
        XCTAssertFalse(k.add(kind: "other #"))
        XCTAssertEqual(k.lines, 4)
        XCTAssertEqual(k.kinds, 2)
        XCTAssertEqual(k.tally(top: 1), ["2 x [DEBUG] [Dove] FlingerInterface::SetPoseGuid #:#"])
        // Each a different word (letters, so no number is replaced): a, b, ... ba, bb, ...
        for i in 0..<(LineKinds.maxKinds + 10) {
            // "g" on: no hex digit, so no word is taken for a hash.
            var word = ""
            for digit in String(i) {
                let n = UInt8(digit.wholeNumberValue ?? 0)
                word.append(Character(UnicodeScalar(UInt8(103) + n)))
            }
            _ = k.add("kind " + word)
        }
        XCTAssertEqual(k.kinds, LineKinds.maxKinds)
        XCTAssertEqual(k.other, 12)
    }
}

/// Build 25: the head's roll left out of the poses.
final class Build25Tests: XCTestCase {
    private func aboutZ(_ rad: Double) -> Quat { Quat(cos(rad / 2), 0, 0, sin(rad / 2)) }

    private func assertSameTurn(_ a: Quat, _ b: Quat, _ message: String = "", line: UInt = #line) {
        for v in [SIMD3<Double>(1, 0, 0), SIMD3<Double>(0, 1, 0), SIMD3<Double>(0, 0, 1)] {
            let d = a.rotate(v) - b.rotate(v)
            XCTAssertEqual((d * d).sum().squareRoot(), 0, accuracy: 1e-9, message, line: line)
        }
    }

    func testWithoutRollKeepsTheViewAndLevelsTheHead() {
        assertSameTurn(PoseTiming.withoutRoll(.identity), .identity)
        assertSameTurn(PoseTiming.withoutRoll(aboutZ(0.09)), .identity, "a roll alone is taken out whole")
        let level = Quat.aboutY(0.7) * Quat.aboutX(0.3)
        let rolled = (level * aboutZ(0.2)).normalized
        assertSameTurn(PoseTiming.withoutRoll(rolled), level, "heading and pitch stay")
        assertSameTurn(PoseTiming.withoutRoll(level), level, "a level head is left as it is")
        XCTAssertEqual(TurnWatch.rollDeg(PoseTiming.withoutRoll(rolled)), 0, accuracy: 1e-9)
    }

    func testWithoutRollKeepsTheQuaternionsSign() {
        for yaw in [-3.1, -1.0, 0.0, 1.0, 3.1] {
            let q = (Quat.aboutY(yaw) * aboutZ(0.1)).normalized
            for sign in [1.0, -1.0] {
                let s = Quat(sign * q.w, sign * q.x, sign * q.y, sign * q.z)
                let r = PoseTiming.withoutRoll(s)
                XCTAssertGreaterThan(r.w * s.w + r.x * s.x + r.y * s.y + r.z * s.z, 0.9, "yaw \(yaw), sign \(sign)")
            }
        }
    }

    func testStraightUpIsLeftAsItIs() {
        let up = (Quat.aboutX(.pi / 2) * aboutZ(0.3)).normalized
        XCTAssertEqual(PoseTiming.withoutRoll(up), up)
    }

    func testThePoseSentLeavesTheRollOut() {
        let rolled = (Quat.aboutY(0.4) * aboutZ(0.2)).normalized
        let s = HeadSample(orientation: rolled, rate: .zero, hostTime: 1, recentres: 0, deviceNs: 1_000_000)
        var o = PoseTiming.Options()
        var a = PoseTiming.Stamper()
        var b = PoseTiming.Stamper()
        let with = PoseTiming.pose(s, leadNs: 0, options: o, stamper: &a)
        o.noRoll = true
        let without = PoseTiming.pose(s, leadNs: 0, options: o, stamper: &b)
        XCTAssertEqual(with, HostRender.poseFrame(rolled, deviceNs: 1_000_000))
        XCTAssertEqual(without, HostRender.poseFrame(PoseTiming.withoutRoll(rolled), deviceNs: 1_000_000))
        XCTAssertNotEqual(with, without)
        XCTAssertTrue(o.description.contains("roll left out"))
        XCTAssertFalse(PoseTiming.Options().description.contains("roll left out"))
    }
}

/// Build 26: the tilt hold.
final class Build26Tests: XCTestCase {
    /// A level head on a One (raw y down: gravity's reaction reads -9.8 on y) that turns about its up axis at
    /// [turnDegS] for [turnS] while the sensor is pushed sideways by [sideways] m/s2, then rests for [restS]. The
    /// roll against the level after it, degrees.
    private func rollAfterTurn(hold: Double, turnDegS: Double = 200, turnS: Double = 0.3, sideways: Double = 3,
                               restS: Double = 0.05) -> (roll: Double, fusion: HeadFusion) {
        let f = HeadFusion(axes: .one)
        f.setTiltHold(rateDegS: hold)
        var t: UInt64 = 1_000_000
        func feed(_ seconds: Double, gyroY: Double, accelX: Double) {
            for _ in 0..<Int((seconds * 1000).rounded()) {
                f.report(ImuSample(timestampNs: t, gyro: SIMD3(0, gyroY, 0), accel: SIMD3(accelX, -9.8, 0)), arrived: Double(t) / 1e9)
                t += 1_000_000
            }
        }
        feed(1, gyroY: 0, accelX: 0)
        feed(turnS, gyroY: turnDegS * .pi / 180, accelX: sideways)
        feed(restS, gyroY: 0, accelX: 0)
        let level = (f.recentreTilt * f.view()).normalized
        return (TurnWatch.rollDeg(level), f)
    }

    func testAQuickTurnsSidewaysPushLeansTheTiltOnlyWithoutTheHold() {
        let before = rollAfterTurn(hold: 0)
        let held = rollAfterTurn(hold: PoseTiming.tiltHoldDegS)
        XCTAssertGreaterThan(abs(before.roll), 1, "as always: the push reads as a lean and the tilt follows it")
        XCTAssertLessThan(abs(held.roll), 0.05, "held: gyro alone through the turn and just after")
        XCTAssertEqual(before.fusion.tiltHold.held, 0)
        // The turn's 300 steps and the 50 of rest after, all within the hold.
        XCTAssertEqual(held.fusion.tiltHold.held, 350)
    }

    func testTheHoldEndsAndTheTiltFollowsGravityAgain() {
        // A slow turn is under the hold's rate: the accelerometer is followed all the way.
        let slow = rollAfterTurn(hold: PoseTiming.tiltHoldDegS, turnDegS: 10, turnS: 0.3, sideways: 3)
        XCTAssertEqual(slow.fusion.tiltHold.held, 0)
        XCTAssertGreaterThan(abs(slow.roll), 0.5)
        // After a quick turn the hold lasts tiltHoldAfterNs past its last fast sample: the turn's 300 steps and the
        // 299 that end before it does.
        let f = rollAfterTurn(hold: PoseTiming.tiltHoldDegS, restS: 1).fusion
        XCTAssertEqual(f.tiltHold.held, 300 + Int(HeadFusion.tiltHoldAfterNs / 1_000_000) - 1)
        // Off again: a fast sample is not held. The run fed 2300 samples a millisecond apart from 1 ms on.
        f.setTiltHold(rateDegS: 0)
        let was = f.tiltHold
        f.report(ImuSample(timestampNs: 2_301_000_000, gyro: SIMD3(0, 5, 0), accel: SIMD3(0, -9.8, 0)), arrived: 2.301)
        XCTAssertEqual(f.tiltHold.held, was.held)
        XCTAssertEqual(f.tiltHold.steps, was.steps + 1, "the sample was used")
    }

    func testAHeadThatNeverSlowsIsCorrectedAgainAfterTwoSeconds() {
        // Three seconds of turning: held from the first fast sample for tiltHoldMaxNs (2001 samples a millisecond
        // apart), then the accelerometer again although the head still turns, and not held in the rest after either.
        let long = rollAfterTurn(hold: PoseTiming.tiltHoldDegS, turnS: 3, restS: 0.2)
        XCTAssertEqual(long.fusion.tiltHold.held, Int(HeadFusion.tiltHoldMaxNs / 1_000_000) + 1)
        XCTAssertGreaterThan(abs(long.roll), 0.3, "the push is followed in the turn's last second")
        // Slow for tiltHoldAfterNs, and the next turn is held from its start again.
        let f = rollAfterTurn(hold: PoseTiming.tiltHoldDegS, turnS: 3, restS: 1).fusion
        let was = f.tiltHold.held
        var t: UInt64 = 5_001_000_000
        for _ in 0..<100 {
            f.report(ImuSample(timestampNs: t, gyro: SIMD3(0, 3, 0), accel: SIMD3(0, -9.8, 0)), arrived: Double(t) / 1e9)
            t += 1_000_000
        }
        XCTAssertEqual(f.tiltHold.held, was + 100)
    }

    func testTheSameRateAgainLeavesAHoldAsItIsAndAClockThatBeginsAgainStartsOne() {
        let f = HeadFusion(axes: .one)
        f.setTiltHold(rateDegS: 25)
        var t: UInt64 = 10_000_000_000
        func feed(_ n: Int, gyroY: Double) {
            for _ in 0..<n {
                f.report(ImuSample(timestampNs: t, gyro: SIMD3(0, gyroY, 0), accel: SIMD3(0, -9.8, 0)), arrived: Double(t) / 1e9)
                t += 1_000_000
            }
        }
        feed(101, gyroY: 3) // the first sample only levels; 100 steps, all fast
        XCTAssertEqual(f.tiltHold.held, 100)
        f.setTiltHold(rateDegS: 25)
        feed(100, gyroY: 0) // inside the 300 ms after: still held
        XCTAssertEqual(f.tiltHold.held, 200)
        // The glasses' clock begins again: one step is dropped (a step back in time), then the turn is held afresh.
        t = 1_000_000
        feed(101, gyroY: 3)
        XCTAssertEqual(f.tiltHold.held, 300)
    }

    func testTheOptionsSaySo() {
        var o = PoseTiming.Options()
        XCTAssertFalse(o.description.contains("tilt held"))
        XCTAssertFalse(o.description.contains("roll"))
        o.holdTilt = true
        o.rollByWarp = true
        XCTAssertTrue(o.description.contains("tilt held in a turn"))
        XCTAssertTrue(o.description.contains("roll by the glasses' warp"))
        o.noRoll = true
        XCTAssertTrue(o.description.contains("roll left out"))
        XCTAssertFalse(o.description.contains("roll by the glasses' warp"), "left out wins")
        XCTAssertFalse(PoseTiming.Options.baseline.holdTilt)
        XCTAssertFalse(PoseTiming.Options.baseline.rollByWarp)
    }

    func testThePosesKeepTheRollWhenTheWarpDoesIt() {
        // rollByWarp changes the drawing only: the pose sent is byte for byte the one without it.
        let q = (Quat.aboutY(0.4) * Quat.aboutX(0.1) * Quat(cos(0.05), 0, 0, sin(0.05))).normalized
        let s = HeadSample(orientation: q, rate: .zero, hostTime: 1, recentres: 0, deviceNs: 1_000_000)
        var o = PoseTiming.Options()
        var first = PoseTiming.Stamper()
        var second = PoseTiming.Stamper()
        let plain = PoseTiming.pose(s, leadNs: 0, options: o, stamper: &first)
        o.rollByWarp = true
        XCTAssertNotNil(plain)
        XCTAssertEqual(PoseTiming.pose(s, leadNs: 0, options: o, stamper: &second), plain)
        XCTAssertEqual(plain, HostRender.poseFrame(q, deviceNs: 1_000_000))
    }
}

/// Build 27: Frame Rate Boost's pair.
final class Build27Tests: XCTestCase {
    func testFrameRateBoostsFramesAreTheLibrarysBodies() throws {
        XCTAssertEqual(ControlWire.boostGet, 0x2870)
        XCTAssertEqual(ControlWire.boostSet, 0x2871)
        let id: UInt32 = 0x8000_0005
        // The read: an empty request in field 3.
        XCTAssertEqual(try ControlWire.rpc(ControlWire.boostGet, id), [0x28, 0x70, 0, 0, 0, 6, 0x80, 0, 0, 5, 0x1A, 0x00])
        // On: field 3 holding field 1 = 1. Off: an empty request, as the read's.
        XCTAssertEqual(try ControlWire.boostSetFrame(id, on: true), [0x28, 0x71, 0, 0, 0, 8, 0x80, 0, 0, 5, 0x1A, 0x02, 0x08, 0x01])
        XCTAssertEqual(try ControlWire.boostSetFrame(id, on: false), [0x28, 0x71, 0, 0, 0, 6, 0x80, 0, 0, 5, 0x1A, 0x00])
    }

    func testTheSetIsASetAndNothingForbiddenIsSendable() {
        XCTAssertTrue(ControlWire.sendable.contains(ControlWire.boostGet))
        XCTAssertTrue(ControlWire.sendable.contains(ControlWire.boostSet))
        XCTAssertTrue(ControlWire.sets.contains(ControlWire.boostSet))
        XCTAssertFalse(ControlWire.sets.contains(ControlWire.boostGet))
        XCTAssertTrue(ControlWire.sendable.isDisjoint(with: ControlWire.forbidden))
        XCTAssertEqual(ControlWire.forbidden, [10079, 10110, 10112, 10325, 10326, 10327, 10328])
    }

    /// One answer to request [id] (top bit clear in the answer) whose bytes after the id are [rest].
    private func answer(_ type: Int, _ rest: [UInt8]) -> ControlWire.Answer? {
        let frame = ControlWire.header(type, 4 + rest.count) + [0, 0, 0, 5] + rest
        return ControlWire.Framer().feed(frame).first
    }

    func testOnlyAPlainFlagCountsAsOffOrOn() throws {
        // Off: the response (field 4) there and empty. On: its field 2 = 1.
        let off = try XCTUnwrap(answer(ControlWire.boostGet, [0x22, 0x00]))
        XCTAssertTrue(off.shaped)
        XCTAssertEqual(SettingsControl.plainFlag(off), 0)
        let on = try XCTUnwrap(answer(ControlWire.boostGet, [0x22, 0x02, 0x10, 0x01]))
        XCTAssertEqual(SettingsControl.plainFlag(on), 1)
        // No response at all, or one that does not parse: result 0 and no value, but not a plain off.
        let none = try XCTUnwrap(answer(ControlWire.boostGet, []))
        XCTAssertEqual(none.result, 0)
        XCTAssertNil(none.value)
        XCTAssertFalse(none.shaped)
        XCTAssertNil(SettingsControl.plainFlag(none))
        let cut = try XCTUnwrap(answer(ControlWire.boostGet, [0x22, 0x01, 0x10]))
        XCTAssertFalse(cut.shaped)
        XCTAssertNil(SettingsControl.plainFlag(cut))
        // A text or message where the flag would be, a refusal, another number, a second value.
        XCTAssertNil(SettingsControl.plainFlag(try XCTUnwrap(answer(ControlWire.boostGet, [0x22, 0x03, 0x12, 0x01, 0x41]))))
        XCTAssertNil(SettingsControl.plainFlag(try XCTUnwrap(answer(ControlWire.boostGet, [0x22, 0x02, 0x08, 0x05]))))
        XCTAssertNil(SettingsControl.plainFlag(try XCTUnwrap(answer(ControlWire.boostGet, [0x22, 0x02, 0x10, 0x02]))))
        XCTAssertNil(SettingsControl.plainFlag(try XCTUnwrap(answer(ControlWire.boostGet, [0x22, 0x04, 0x10, 0x01, 0x18, 0x01]))))
        // Every other answer keeps reading as it did.
        XCTAssertEqual(off.flag, 0)
        XCTAssertEqual(on.flag, 1)
    }

    func testTheGlassesLinesAboutBoostAreKept() {
        XCTAssertTrue(GlassesNetLog.keeps("[DEBUG] [Leopard] [29.719] Call NRDpGetFrameRateBoostEnable end, value=0,"))
        XCTAssertFalse(GlassesNetLog.keeps("[DEBUG] [Dove] Sample temperature"))
    }

    /// The lines that say who ordered an exit from host render, and what came just before, are kept.
    func testTheLinesAroundAnExitAreKept() {
        XCTAssertTrue(GlassesNetLog.keeps("[2027-01-25 00:00:35.850] [912] [DEBUG] [Dove] FlingerCtrl::SetSceneMode 1"))
        XCTAssertTrue(GlassesNetLog.keeps("[DEBUG] [Dove] GlassesExecuteInterface::SetGlassesSceneMode 0"))
        XCTAssertTrue(GlassesNetLog.keeps("[INFO] [Flinger] StopDpRender"))
        XCTAssertTrue(GlassesNetLog.keeps("[INFO] [Flinger] StartDpRender 3840x1080@60fps"))
        XCTAssertTrue(GlassesNetLog.keeps("[Dove] PerceptionRecenter error: 4"))
        XCTAssertTrue(GlassesNetLog.keeps("[INFO] [Leopard] check keepalive 3 false"))
        XCTAssertTrue(GlassesNetLog.keeps("[INFO] [Leopard] LeopardServer new connection(3)!"))
        // The usage statistics every 10 s name "boost" too; not kept.
        XCTAssertFalse(GlassesNetLog.keeps("[DEBUG] [Dove] UsageStatsCtrl::UpdateData 2d_to_3d gentle/balanced/strong/boost:0/0/0/0"))
    }

    /// Frame Rate Boost can no longer be asked for (asked for with Anchor off it blacked the picture), and the
    /// options never mention it.
    func testTheOptionsNeverAskForBoost() {
        XCTAssertFalse(PoseTiming.Options().description.contains("Boost"))
        XCTAssertFalse(PoseTiming.Options.baseline.description.contains("Boost"))
    }
}

/// Build 28: what the gyro alone left the tilt off by over a tilt hold, measured as the hold ends.
final class Build28Tests: XCTestCase {
    /// A level One at rest for 1 s, then a turn about its up axis at 200 deg/s for [turnS] whose gyro also reads
    /// [cross] of that rate about its z (a sensor not square in the frame), then rest for 1 s. Gravity never moves.
    private func releases(hold: Double, cross: Double, turnS: Double = 0.3) -> (all: Int, kept: [HeadFusion.TiltRelease]) {
        let f = HeadFusion(axes: .one)
        f.setTiltHold(rateDegS: hold)
        var t: UInt64 = 1_000_000
        func feed(_ seconds: Double, gyroY: Double) {
            for _ in 0..<Int((seconds * 1000).rounded()) {
                f.report(ImuSample(timestampNs: t, gyro: SIMD3(0, gyroY, cross * gyroY), accel: SIMD3(0, -9.8, 0)), arrived: Double(t) / 1e9)
                t += 1_000_000
            }
        }
        feed(1, gyroY: 0)
        feed(turnS, gyroY: 200 * .pi / 180)
        feed(1, gyroY: 0)
        return f.tiltReleases
    }

    func testAHoldsEndIsMeasuredAgainstTheAccelerometer() throws {
        let r = releases(hold: PoseTiming.tiltHoldDegS, cross: 0.05)
        XCTAssertEqual(r.all, 1)
        let one = try XCTUnwrap(r.kept.first)
        // The turn's 300 ms and the 300 ms after it.
        XCTAssertEqual(one.heldS, 0.599, accuracy: 0.002)
        XCTAssertEqual(one.peakDegS, 200.25, accuracy: 0.1)
        XCTAssertEqual(abs(one.turnedDeg.y), 60, accuracy: 0.1)
        XCTAssertEqual(abs(one.turnedDeg.z), 3, accuracy: 0.05)
        XCTAssertFalse(one.capped)
        // 5 percent of a 60 degree turn read about the wrong axis: the tilt ends 2.9 degrees off, less what the first
        // 50 ms of levelling takes back, and none of it about the head's up.
        let off = (one.offDeg.x * one.offDeg.x + one.offDeg.z * one.offDeg.z).squareRoot()
        XCTAssertEqual(off, 2.8, accuracy: 0.15)
        XCTAssertEqual(one.offDeg.y, 0, accuracy: 0.01)
        // The sign is the turn's: the gyro read 3 degrees of roll that never were, and the tracking has them too much.
        XCTAssertEqual(one.turnedDeg.z, -3, accuracy: 0.05)
        XCTAssertEqual(one.offDeg.z, -2.42, accuracy: 0.1)
        XCTAssertEqual(one.offDeg.x, -1.4, accuracy: 0.1)
        // Level and at rest before it, and a steady reading after.
        XCTAssertEqual(one.beforeDeg.x, 0, accuracy: 0.01)
        XCTAssertEqual(one.beforeDeg.z, 0, accuracy: 0.01)
        XCTAssertLessThan(one.spreadDeg, 0.1)
    }

    func testAGyroThatReadsTrueLeavesNothingOff() throws {
        let one = try XCTUnwrap(releases(hold: PoseTiming.tiltHoldDegS, cross: 0).kept.first)
        XCTAssertEqual(one.offDeg.x, 0, accuracy: 0.01)
        XCTAssertEqual(one.offDeg.z, 0, accuracy: 0.01)
    }

    func testNoHoldNothingMeasuredAndALongTurnIsMarked() throws {
        XCTAssertEqual(releases(hold: 0, cross: 0.05).all, 0)
        // 3 s of turning: the hold ends at its 2 s, the head still turning.
        let long = try XCTUnwrap(releases(hold: PoseTiming.tiltHoldDegS, cross: 0.05, turnS: 3).kept.first)
        XCTAssertTrue(long.capped)
        XCTAssertEqual(long.heldS, 2.001, accuracy: 0.002)
    }

    func testTheLineSaysWhereTheTiltStoodAroundEachTurn() {
        XCTAssertTrue(HostRenderTestPlan.tiltReleasesLine([], all: 0).contains("none measured"))
        XCTAssertTrue(HostRenderTestPlan.tiltReleasesLine([], all: 3).contains("3 measured, none kept"))
        let quick = HeadFusion.TiltRelease(heldS: 0.6, peakDegS: 279, turnedDeg: SIMD3(-2, 61.5, 3), beforeDeg: SIMD3(0, 0, 0.1),
                                           offDeg: SIMD3(-0.4, 0, 2.1), spreadDeg: 0.24, capped: false)
        var glance = quick
        glance.peakDegS = 40
        glance.offDeg = SIMD3(0, 0, 9)
        var long = quick
        long.peakDegS = 300
        long.capped = true
        long.offDeg = SIMD3(7, 0, 0)
        let line = HostRenderTestPlan.tiltReleasesLine([glance, quick, long], all: 5, shown: 2)
        // The two fastest, in the order they came, under their own numbers; the glance is left out of the list.
        XCTAssertTrue(line.contains("2: turned yaw +61.5 pitch -2.0 roll +3.0 deg in 0.60 s, peak 279 deg/s: before roll +0.1 pitch +0.0, "
            + "after roll +2.1 pitch -0.4, spread 0.2 deg; 3: turned"), line)
        XCTAssertFalse(line.contains("1: turned"), line)
        XCTAssertTrue(line.contains("(the hold ended at its limit, not by the head going calm)"), line)
        // The largest is over all the kept that ended calm, shown or not.
        XCTAssertTrue(line.contains("; 5 measured in all, 3 kept, the 2 fastest shown; the largest after, of the kept that ended with the head calm: "
            + "roll 9.0, pitch 0.4 deg"), line)
        XCTAssertTrue(HostRenderTestPlan.tiltReleasesLine([long], all: 1).contains("none of the kept ended with the head calm"))
    }
}

/// Build 29: the glasses' factory calibration read (10015), its gyro matrix in the fusion, and the gyro's offset
/// started from a saved one.
final class Build29Tests: XCTestCase {
    private static let json = """
    {"FSN":"ABC123","glasses_version":7,"last_modified_time":"2026-01-02","IMU":{"device_1":{"imu_intrinsics":{"gyro_calib_mat":[1.001,0.002,-0.003,0.0,0.999,0.01,0.0,-0.02,1.0],"accel_bias":[0.1,0.2,0.3]},"gyro_bias_temp_data":[{"temp":24,"bias":[0,0,0]},{"temp":25,"bias":[0,0,0]}],"imu_noises":[1,2,3,4]}},"display":{"target_type":"IMU","target_q_left_display":[0.1,0,0,0.99498744],"target_q_right_display":[0.1,0,0,0.99498744],"resolution":[1920,1080]}}
    """

    func testTheCalibrationReadMayBeSentAndSetsNothing() throws {
        XCTAssertEqual(ControlWire.calibrationGet, 10015)
        XCTAssertTrue(ControlWire.sendable.contains(ControlWire.calibrationGet))
        XCTAssertFalse(ControlWire.sets.contains(ControlWire.calibrationGet))
        XCTAssertTrue(ControlWire.sendable.isDisjoint(with: ControlWire.forbidden))
        // An empty request, as Android's calibrationGet: type, length 6, the id, field 3 empty.
        XCTAssertEqual(try ControlWire.rpc(ControlWire.calibrationGet, 0x8000_0001), [0x27, 0x1F, 0, 0, 0, 6, 0x80, 0, 0, 1, 0x1A, 0x00])
    }

    func testTheFactoryCalibrationIsRead() throws {
        let c = try XCTUnwrap(FactoryCalibration.parse(text: Self.json))
        XCTAssertEqual(c.gyroMatrix?.count, 9)
        XCTAssertEqual(c.gyroMatrix?[7] ?? 0, -0.02, accuracy: 1e-12)
        XCTAssertEqual(c.targetType, "IMU")
        XCTAssertEqual(c.displayLeft?[0] ?? 0, 0.1, accuracy: 1e-6)
        XCTAssertEqual(c.displayRight?[3] ?? 0, 0.99498744, accuracy: 1e-6)
        XCTAssertTrue(c.hasParts)
        let all = c.lines.joined(separator: "\n")
        XCTAssertFalse(all.contains("ABC123"), "the serial is left out")
        XCTAssertTrue(all.contains("version 7, 2026-01-02; top level: FSN, IMU, display, glasses_version, last_modified_time"), all)
        XCTAssertTrue(all.contains("imu_intrinsics.accel_bias = [0.1, 0.2, 0.3]"), all)
        XCTAssertTrue(all.contains("gyro_bias_temp_data = (2 entries, each with bias, temp)"), all)
        XCTAssertTrue(all.contains("imu_noises = [1, 2, 3, 4]"), all)
        XCTAssertTrue(all.contains("target_type = \"IMU\""), all)
        XCTAssertTrue(all.contains("resolution = [1920, 1080]"), all)
        XCTAssertTrue(all.contains("a turn of 11.48 deg: +11.48 about x, +0.00 about y, +0.00 about z"), all)
        XCTAssertTrue(all.contains("the two displays are 0.00 deg apart"), all)
        XCTAssertTrue(all.contains("scale x +0.10 %, y -0.10 %, z +0.00 %"), all)
        XCTAssertTrue(all.contains("z reads +0.00 of x and -1.15 of y"), all)
        XCTAssertTrue(all.contains("; usable (every term"), all)
        for line in c.lines { XCTAssertLessThanOrEqual(line.count, FactoryCalibration.lineLength) }
    }

    func testWhatIsNotACalibrationIsNotTaken() {
        XCTAssertNil(FactoryCalibration.parse(text: nil))
        XCTAssertNil(FactoryCalibration.parse(text: ""))
        XCTAssertNil(FactoryCalibration.parse(text: "nope"))
        XCTAssertNil(FactoryCalibration.parse(text: "[1, 2]"))
        // An object without the parts: taken, with nothing in it.
        let bare = FactoryCalibration.parse(text: "{\"IMU\":{\"device_1\":{\"imu_intrinsics\":{\"gyro_calib_mat\":[1,0,0]}}},\"display\":{\"target_q_left_display\":[0,0,0,0]}}")
        XCTAssertNotNil(bare)
        XCTAssertEqual(bare?.hasParts, false, "logged, but not kept")
        XCTAssertNil(bare?.gyroMatrix, "three numbers are not a matrix")
        XCTAssertNil(bare?.displayLeft, "a zero quaternion is not a turn")
        XCTAssertTrue(bare?.lines.contains { $0.hasPrefix("no gyro matrix") } ?? false)
        XCTAssertTrue(bare?.lines.contains { $0.hasPrefix("no display orientation") } ?? false)
    }

    func testAnAnswerOfTwoHundredKilobytesComesThroughTheFramer() throws {
        // The calibration padded to the size the glasses send, in an answer to 10015 fed in pieces.
        let padded = String(Self.json.dropLast()) + ",\"pad\":\"" + String(repeating: "x", count: 200_000) + "\"}"
        let inner = ControlWire.pbMessage(2, Array(padded.utf8))
        let pb = ControlWire.pbMessage(4, inner)
        let n = 4 + pb.count
        var frame: [UInt8] = [0x27, 0x1F, UInt8(n >> 24 & 0xFF), UInt8(n >> 16 & 0xFF), UInt8(n >> 8 & 0xFF), UInt8(n & 0xFF), 0, 0, 0, 9]
        frame += pb
        let framer = ControlWire.Framer()
        var got = [ControlWire.Answer]()
        var i = 0
        while i < frame.count {
            let end = min(frame.count, i + 65536)
            got += framer.feed(Array(frame[i..<end]))
            i = end
        }
        XCTAssertEqual(got.count, 1)
        let a = try XCTUnwrap(got.first)
        XCTAssertEqual(a.type, ControlWire.calibrationGet)
        XCTAssertEqual(a.id, 9)
        XCTAssertEqual(a.result, 0)
        XCTAssertTrue(a.shaped)
        XCTAssertEqual(a.text?.utf8.count, padded.utf8.count)
        let c = try XCTUnwrap(FactoryCalibration.parse(text: a.text))
        XCTAssertEqual(c.gyroMatrix?.count, 9)
        XCTAssertTrue(c.lines.joined().contains("pad"), "named at the top level")
        XCTAssertFalse(c.lines.joined().contains("xxxxxxxx"), "but not written out")
    }

    func testASavedOffsetStartsTheGyroUntilItIsMeasured() {
        let f = HeadFusion(axes: .one)
        XCTAssertEqual(f.biasState, HeadFusion.BiasState(ready: false, seeded: false, radS: SIMD3(0, 0, 0), rests: 0))
        // More than the still check itself would take (3 deg/s on a One), or not a number: not taken.
        XCTAssertFalse(f.seedBias(SIMD3(0.06, 0, 0)))
        XCTAssertFalse(f.seedBias(SIMD3(0, .nan, 0)))
        XCTAssertFalse(f.biasState.seeded)
        let saved = SIMD3<Double>(0.01, -0.02, 0.005)
        XCTAssertTrue(f.seedBias(saved))
        XCTAssertEqual(f.biasState, HeadFusion.BiasState(ready: false, seeded: true, radS: saved, rests: 0))
        // Still for 8.2 s with another offset on the raw gyro, further from the saved one than biasTrust: the first
        // static window (four still seconds, build 33) is held, and replaces the saved one once a second that shares
        // no time with it agrees (their mean; the same here).
        var t: UInt64 = 1_000_000
        for _ in 0..<8200 {
            f.report(ImuSample(timestampNs: t, gyro: SIMD3(0.02, 0.01, -0.01), accel: SIMD3(0, -9.8, 0)), arrived: Double(t) / 1e9)
            t += 1_000_000
        }
        let b = f.biasState
        XCTAssertTrue(b.ready)
        XCTAssertFalse(b.seeded)
        XCTAssertEqual(b.rests, 1)
        // The One's axes: raw y and z change sign.
        XCTAssertEqual(b.radS.x, 0.02, accuracy: 1e-9)
        XCTAssertEqual(b.radS.y, -0.01, accuracy: 1e-9)
        XCTAssertEqual(b.radS.z, 0.01, accuracy: 1e-9)
        XCTAssertTrue(f.biasReady)
        XCTAssertFalse(f.seedBias(saved), "not once it has been measured")
        XCTAssertEqual(f.biasState.radS.x, 0.02, accuracy: 1e-9)
    }

    func testTheFactoryGyroMatrixIsAppliedToTheRawGyro() {
        let identity: [Double] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
        XCTAssertTrue(HeadFusion.usableGyroMatrix(identity))
        XCTAssertFalse(HeadFusion.usableGyroMatrix([1, 0, 0, 0, 1, 0, 0, 0]))
        XCTAssertFalse(HeadFusion.usableGyroMatrix([1.06, 0, 0, 0, 1, 0, 0, 0, 1]))
        XCTAssertFalse(HeadFusion.usableGyroMatrix([1, 0, 0, 0, .nan, 0, 0, 0, 1]))
        let w = 200 * Double.pi / 180
        func lastGyro(_ m: [Double]?, expectInUse: Bool) -> SIMD3<Double> {
            let f = HeadFusion(axes: .one)
            XCTAssertEqual(f.setGyroMatrix(m), expectInUse)
            var t: UInt64 = 1_000_000
            for _ in 0..<100 {
                // A turn about the raw y that the raw z also reads 4 percent of.
                f.report(ImuSample(timestampNs: t, gyro: SIMD3(0, w, 0.04 * w), accel: SIMD3(0, -9.8, 0)), arrived: Double(t) / 1e9)
                t += 1_000_000
            }
            return f.lastGyro
        }
        // As it reads: the One's axes only (raw y and z change sign).
        let plain = lastGyro(nil, expectInUse: false)
        XCTAssertEqual(plain.y, -w, accuracy: 1e-12)
        XCTAssertEqual(plain.z, -0.04 * w, accuracy: 1e-12)
        // The matrix's third row takes the 4 percent of y back off z, before the axes.
        let fixed = lastGyro([1, 0, 0, 0, 1, 0, 0, -0.04, 1], expectInUse: true)
        XCTAssertEqual(fixed.x, 0, accuracy: 1e-12)
        XCTAssertEqual(fixed.y, -w, accuracy: 1e-12)
        XCTAssertEqual(fixed.z, 0, accuracy: 1e-12)
        // One that is not near the identity is not used, and none is then in use.
        let refused = lastGyro([2, 0, 0, 0, 1, 0, 0, 0, 1], expectInUse: false)
        XCTAssertEqual(refused.z, -0.04 * w, accuracy: 1e-12)
    }

    func testTheOffsetsLineSaysWhereItCameFrom() {
        let measured = HeadFusion.BiasState(ready: true, seeded: false, radS: SIMD3(0.01, 0, -0.01), rests: 3)
        let m = HostRenderTestPlan.biasLine(measured, sinceOpen: 1, when: "as the poses start")
        XCTAssertEqual(m, "host render test: the gyro's offset as the poses start: x +0.573, y +0.000, z -0.573 deg/s; "
                       + "measured in 3 still spells of four seconds, 1 of them since the sensor stream last opened")
        let once = HeadFusion.BiasState(ready: true, seeded: false, radS: SIMD3(0, 0, 0), rests: 1)
        XCTAssertTrue(HostRenderTestPlan.biasLine(once, sinceOpen: 0, when: "now").contains("measured in 1 still spell of four seconds, 0 of them since"))
        let seeded = HeadFusion.BiasState(ready: false, seeded: true, radS: SIMD3(0.01, 0, -0.01), rests: 0)
        XCTAssertTrue(HostRenderTestPlan.biasLine(seeded, sinceOpen: 0, when: "as the test ends").contains("z -0.573 deg/s, the one saved last time; not measured yet"))
        let none = HeadFusion.BiasState(ready: false, seeded: false, radS: SIMD3(0, 0, 0), rests: 0)
        XCTAssertTrue(HostRenderTestPlan.biasLine(none, sinceOpen: 0, when: "as the test ends").contains("as the test ends: not known"))
    }

    func testTheOptionSaysSoAndIsOffUnlessAsked() {
        var o = PoseTiming.Options()
        XCTAssertFalse(o.factoryGyro)
        XCTAssertFalse(PoseTiming.Options.baseline.factoryGyro)
        XCTAssertFalse(o.description.contains("gyro matrix"))
        o.factoryGyro = true
        XCTAssertTrue(o.description.hasSuffix(", the factory's gyro matrix"))
    }
}

/// Build 30: the tilt follows the accelerometer gently (Android's pull) once the gyro's offset is known.
final class Build30Tests: XCTestCase {
    /// A level head on a One that turns about its up axis at 200 deg/s for 2.4 seconds, 0.4 longer than the tilt hold
    /// lasts, while the sensor is pushed sideways by 3 m/s2 (17 degrees of false lean). The roll against the level
    /// as the turn ends, degrees. (No longer: the head goes on turning, which carries the lean from roll into pitch.)
    private func rollAfterALongTurn(gentle: Bool, offsetKnown: Bool) -> (roll: Double, fusion: HeadFusion) {
        let f = HeadFusion(axes: .one)
        if offsetKnown { XCTAssertTrue(f.seedBias(SIMD3(0, 0, 0))) }
        f.setTiltHold(rateDegS: PoseTiming.tiltHoldDegS)
        f.setGentlePull(gentle)
        var t: UInt64 = 1_000_000
        func feed(_ seconds: Double, gyroY: Double, accelX: Double) {
            for _ in 0..<Int((seconds * 1000).rounded()) {
                f.report(ImuSample(timestampNs: t, gyro: SIMD3(0, gyroY, 0), accel: SIMD3(accelX, -9.8, 0)), arrived: Double(t) / 1e9)
                t += 1_000_000
            }
        }
        feed(1, gyroY: 0, accelX: 0)
        feed(2.4, gyroY: 200 * Double.pi / 180, accelX: 3)
        let level = (f.recentreTilt * f.view()).normalized
        return (TurnWatch.rollDeg(level), f)
    }

    func testThePullIsGentleOnlyWithTheOffsetKnown() {
        XCTAssertEqual(HeadFusion.pull(gentle: false, offsetKnown: true, rateRadS: 0), HeadFusion.kp)
        XCTAssertEqual(HeadFusion.pull(gentle: true, offsetKnown: false, rateRadS: 0), HeadFusion.kp)
        XCTAssertEqual(HeadFusion.pull(gentle: true, offsetKnown: false, rateRadS: 3), HeadFusion.kp)
        XCTAssertEqual(HeadFusion.pull(gentle: true, offsetKnown: true, rateRadS: 0), 0.3)
        XCTAssertEqual(HeadFusion.pull(gentle: true, offsetKnown: true, rateRadS: 0.049), 0.3)
        XCTAssertEqual(HeadFusion.pull(gentle: true, offsetKnown: true, rateRadS: 0.05), 0.02)
        XCTAssertEqual(HeadFusion.pull(gentle: true, offsetKnown: true, rateRadS: 5), 0.02)
    }

    func testAHeadKeptMovingPastTheHoldNoLongerTiltsTheScene() {
        let hard = rollAfterALongTurn(gentle: false, offsetKnown: true)
        let gentle = rollAfterALongTurn(gentle: true, offsetKnown: true)
        XCTAssertGreaterThan(abs(hard.roll), 3, "as before: past the hold's two seconds the tilt goes after the false lean")
        XCTAssertLessThan(abs(gentle.roll), 0.3, "gently: 0.4 s of it moves the tilt by a tenth of a degree or so")
        XCTAssertEqual(hard.fusion.pullSteps.gentle, 0)
        XCTAssertGreaterThan(gentle.fusion.pullSteps.followed, 1000)
        XCTAssertEqual(gentle.fusion.pullSteps.gentle, gentle.fusion.pullSteps.followed)
    }

    func testWithoutAnOffsetThePullStaysAsItWas() {
        let unknown = rollAfterALongTurn(gentle: true, offsetKnown: false)
        XCTAssertGreaterThan(abs(unknown.roll), 3)
        XCTAssertEqual(unknown.fusion.pullSteps.gentle, 0)
        XCTAssertGreaterThan(unknown.fusion.pullSteps.followed, 1000)
    }

    func testTheOptionAndTheLineSaySo() {
        var o = PoseTiming.Options()
        XCTAssertFalse(o.gentleTilt)
        XCTAssertFalse(PoseTiming.Options.baseline.gentleTilt)
        XCTAssertFalse(o.description.contains("gently"))
        o.gentleTilt = true
        XCTAssertTrue(o.description.hasSuffix(", tilt levelled gently"))
        XCTAssertEqual(HostRenderTestPlan.pullLine(followed: 2000, gentle: 500, asked: true),
                       "host render test: the tilt followed the accelerometer in 2000 steps while the poses went, 500 of them gently "
                       + "(25%: 0.3 a second with the head quiet and 0.02 with it moving, in place of 1.0)")
        XCTAssertTrue(HostRenderTestPlan.pullLine(followed: 2000, gentle: 0, asked: true).hasSuffix("; asked for but never used: the gyro's offset was not known"))
        XCTAssertTrue(HostRenderTestPlan.pullLine(followed: 2000, gentle: 0, asked: false).hasSuffix("; not asked for"))
    }
}

/// Build 33: the gyro's offset learnt from static windows only (Android's StaticDetector and staticStep), with a far
/// window held until a second agrees.
final class Build33Tests: XCTestCase {
    private static let deg = Double.pi / 180
    /// The 1S's factory gyro_std: rad/s a sample at 1 kHz.
    private static let gyroStd = 0.0011

    /// A seeded normal source, so each run reads the same.
    private struct Gauss {
        var state: UInt64
        mutating func uniform() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return (Double(state >> 11) + 0.5) / 9007199254740992.0
        }
        mutating func next() -> Double { (-2 * log(uniform())).squareRoot() * cos(2 * Double.pi * uniform()) }
        mutating func vector(_ sd: Double) -> SIMD3<Double> { SIMD3(next(), next(), next()) * sd }
    }

    /// Glasses reporting at 1 kHz: the gyro is given in the fusion's axes (x right, y up, z back) and turned into the
    /// glasses' raw axes (y and z negated on a One); the accelerometer reads gravity, [accelExtra] and noise.
    private final class Rig {
        let f: HeadFusion
        let sign: SIMD3<Double>
        var t: UInt64 = 1_000_000
        var noise = Gauss(state: 33)
        var gyroSd = Build33Tests.gyroStd
        var accelSd = 0.01
        var accelExtra: (Double) -> SIMD3<Double> = { _ in .zero }
        private var n = 0
        var seconds: Double { Double(n) / 1000 }

        init(axes: HeadFusion.Axes = .one) {
            f = HeadFusion(axes: axes)
            sign = axes == .one ? SIMD3(1, -1, -1) : SIMD3(1, 1, 1)
        }

        /// [s] seconds of reports whose rate at time [tS] (since the rig began) is [rate](tS) plus noise.
        func run(_ s: Double, rate: (Double) -> SIMD3<Double>) {
            for _ in 0..<Int((s * 1000).rounded()) {
                let g = (rate(seconds) + noise.vector(gyroSd)) * sign
                let a = (SIMD3<Double>(0, 9.81, 0) + accelExtra(seconds) + noise.vector(accelSd)) * sign
                f.report(ImuSample(timestampNs: t, gyro: g, accel: a), arrived: Double(t) / 1e9)
                t += 1_000_000
                n += 1
            }
        }
    }

    /// The offset the 1S had saved before build 32's run, deg/s in the fusion's axes.
    private static let saved = SIMD3<Double>(0.208, -0.032, -0.056) * deg

    private static func length(_ v: SIMD3<Double>) -> Double { (v * v).sum().squareRoot() }

    private func assertNear(_ a: SIMD3<Double>, _ b: SIMD3<Double>, degS: Double, _ why: String = "",
                            file: StaticString = #filePath, line: UInt = #line) {
        for i in 0..<3 {
            XCTAssertEqual(a[i] / Self.deg, b[i] / Self.deg, accuracy: degS, why, file: file, line: line)
        }
    }

    func testTrueStillnessIsLearntInFourSecondsAndRecentresOnce() {
        let rig = Rig()
        let b = Self.saved
        rig.run(3.9) { _ in b }
        XCTAssertFalse(rig.f.biasReady, "no window of four seconds yet")
        XCTAssertEqual(rig.f.recentres, 1, "only the first sample's")
        rig.run(0.2) { _ in b }
        let s = rig.f.biasState
        XCTAssertTrue(s.ready)
        XCTAssertFalse(s.seeded)
        XCTAssertEqual(s.rests, 1)
        // The window's mean of 4000 samples: 0.0011 / sqrt(4000) rad/s, 0.001 deg/s, of noise.
        assertNear(s.radS, b, degS: 0.005)
        XCTAssertEqual(rig.f.recentres, 2, "the first offset, inside firstRecentreS, recentres")
        // Ten more still seconds: windows that share no time count once each (at 8 and 12 s), and it stays put.
        rig.run(10) { _ in b }
        let later = rig.f.biasState
        XCTAssertEqual(later.rests, 3)
        XCTAssertEqual(later.remeasures, 0)
        XCTAssertFalse(later.pending)
        assertNear(later.radS, b, degS: 0.005)
        XCTAssertEqual(rig.f.recentres, 2, "only the first offset recentres")
    }

    func testASlowSteadyTurnIsNotLearntUnlessItHoldsForTwoSeparateWindows() {
        let rig = Rig()
        let b = Self.saved
        rig.run(4.2) { _ in b }
        let known = rig.f.biasState
        XCTAssertTrue(known.ready)
        // A head turning steadily at 0.4 deg/s about its up axis: every window is static by the gyro's peak to peak,
        // the accelerometer and its parts, but 0.007 rad/s from the offset (biasTrust 0.002). The windows that end
        // just as the turn begins hold a sample or two of it and may still nudge it (a 600th of almost nothing).
        let turn: (Double) -> SIMD3<Double> = { _ in b + SIMD3(0, 0.4 * Self.deg, 0) }
        rig.run(1, rate: turn)
        let turning = rig.f.biasState
        XCTAssertLessThan(Self.length(turning.radS - known.radS), 1e-6)
        // For 7.5 s in all: its windows overlap the first one held, so none confirms it.
        rig.run(6.5, rate: turn)
        let after = rig.f.biasState
        XCTAssertEqual(after.radS, turning.radS, "the offset does not move at all")
        XCTAssertEqual(after.remeasures, 0)
        XCTAssertTrue(after.pending)
        XCTAssertEqual(rig.f.view().yaw / Self.deg, 3, accuracy: 0.1, "so the turn is drawn")
        // Still again: windows that agree with the offset drop the held one.
        rig.run(4.2) { _ in b }
        XCTAssertFalse(rig.f.biasState.pending)
        assertNear(rig.f.biasState.radS, b, degS: 0.005)
        // A turn held steady to a hundredth of a degree a second for eight seconds reads, to the gyro alone, as an
        // offset that changed: two windows that share no time agree, and are taken afresh (no recentre for it).
        let recentres = rig.f.recentres
        rig.run(8.5, rate: turn)
        let taken = rig.f.biasState
        XCTAssertEqual(taken.remeasures, 1)
        assertNear(taken.radS, turn(0), degS: 0.005)
        XCTAssertEqual(rig.f.recentres, recentres)
    }

    func testASwayIsNotStatic() {
        // 0.5 deg/s at 0.3 Hz about the up axis: peak to peak 1.0 deg/s and the noise, just under the gate, and the
        // accelerometer untouched; Android's two halves agree on it now and then, the four parts never.
        for phase in [0.0, 1.3, 2.6, 3.9, 5.2] {
            let rig = Rig()
            rig.noise = Gauss(state: 33 + UInt64(phase * 10))
            let sway: (Double) -> SIMD3<Double> = { tS in
                Self.saved + SIMD3(0, 0.5 * Self.deg * sin(2 * Double.pi * 0.3 * tS + phase), 0)
            }
            rig.run(30, rate: sway)
            XCTAssertFalse(rig.f.biasReady, "phase \(phase): never taken as the offset")
            XCTAssertFalse(rig.f.biasState.pending, "phase \(phase): not even held")
            // With the offset known, the sway moves it not at all either.
            let known = Rig()
            known.run(4.2) { _ in Self.saved }
            let was = known.f.biasState
            known.run(1) { tS in sway(tS - 4.2) }
            let swaying = known.f.biasState
            // Windows that end as the sway begins hold only its first tenths and may nudge it (by a 600th of their
            // small difference each).
            XCTAssertLessThan(Self.length(swaying.radS - was.radS), 1e-6, "phase \(phase)")
            known.run(29) { tS in sway(tS - 4.2) }
            XCTAssertEqual(known.f.biasState.radS, swaying.radS, "phase \(phase)")
        }
        // Twice as large, 1 deg/s: over the gate by the peak to peak alone.
        var d = StaticDetector()
        var verdicts = 0
        for i in 0..<20_000 {
            let tS = Double(i) / 1000
            if d.add(gyro: SIMD3(0, 1.0 * Self.deg * sin(2 * Double.pi * 0.3 * tS), 0), accel: SIMD3(0, 9.81, 0), dt: 0.001) != nil {
                verdicts += 1
            }
        }
        XCTAssertEqual(verdicts, 0)
        XCTAssertFalse(d.isStatic)
        XCTAssertGreaterThan(d.lastPeakToPeak, StaticDetector.peakToPeak)
    }

    func testAVerySlowSwayDoesNotReplaceAGoodSavedOffset() {
        // 0.5 deg/s at 0.03 Hz: near each peak the rate is all but constant for four seconds, and in some phases a
        // window there passes the detector, its mean up to 0.5 deg/s out. Held, never confirmed: a confirming window
        // must come from the same unbroken still spell, four seconds on, and the sway's slopes either side of a crest
        // are not static (testAPeriodicSlowSwayIsNotConfirmedCrestToCrest has the crest a period later).
        var held = 0
        for phase in [0.0, 1.0, 2.0, 3.0, 4.0, 5.0] {
            let rig = Rig()
            rig.noise = Gauss(state: 300 + UInt64(phase * 10))
            XCTAssertTrue(rig.f.seedBias(Self.saved))
            var wasPending = false
            for _ in 0..<70 {
                rig.run(1) { tS in Self.saved + SIMD3(0, 0.5 * Self.deg * sin(2 * Double.pi * 0.03 * tS + phase), 0) }
                if rig.f.biasState.pending { wasPending = true }
            }
            let s = rig.f.biasState
            if wasPending { held += 1 }
            assertNear(s.radS, Self.saved, degS: 0.02, "phase \(phase)")
        }
        XCTAssertGreaterThan(held, 0, "some phase did pass the detector: the unbroken-spell confirmation is what kept it out")
    }

    func testAPeriodicSlowSwayIsNotConfirmedCrestToCrest() {
        // The review's case: a good saved offset, the 1S's noise, a 0.3 deg/s yaw sway at 0.05 Hz for five minutes.
        // A window near one crest can pass the detector; so can one near the next crest the same way, a whole period
        // (20 s, 200 chunks) later, agreeing with it. The stillness between them is broken (the sway's slopes are not
        // static), so the held window is dropped there and the two never confirm each other.
        var heldEver = 0
        for phase in [0.0, 1.6, 3.2, 4.8] {
            let rig = Rig()
            rig.noise = Gauss(state: 500 + UInt64(phase * 10))
            XCTAssertTrue(rig.f.seedBias(Self.saved))
            var wasPending = false
            for _ in 0..<300 {
                rig.run(1) { tS in Self.saved + SIMD3(0, 0.3 * Self.deg * sin(2 * Double.pi * 0.05 * tS + phase), 0) }
                if rig.f.biasState.pending { wasPending = true }
            }
            if wasPending { heldEver += 1 }
            let s = rig.f.biasState
            assertNear(s.radS, Self.saved, degS: 0.02, "phase \(phase)")
            XCTAssertEqual(s.remeasures, 0, "phase \(phase)")
            // Whatever went in (a window near the saved offset, if any) is the saved offset again: nothing for the
            // app to save that differs from it.
            if s.ready { XCTAssertGreaterThan(s.rests, 0) }
        }
        XCTAssertGreaterThan(heldEver, 0, "crests did pass the detector: the held window is what had to be dropped")
    }

    func testOnlyOneContinuousStillSpellConfirmsAFarWindow() {
        let far = SIMD3<Double>(0.278, -0.2, -0.044) * Self.deg
        let quick: (Double) -> SIMD3<Double> = { _ in far + SIMD3(0, 30 * Self.deg, 0) }
        // Saved offset 0.17 deg/s from the truth: two spells of 4.5 s with a quick turn between do not confirm.
        let rig = Rig()
        XCTAssertTrue(rig.f.seedBias(Self.saved))
        rig.run(4.5) { _ in far }
        XCTAssertTrue(rig.f.biasState.pending)
        rig.run(1, rate: quick)
        XCTAssertFalse(rig.f.biasState.pending, "the turn broke the stillness: the held window is gone")
        rig.run(4.5) { _ in far }
        XCTAssertEqual(rig.f.biasState, HeadFusion.BiasState(ready: false, seeded: true, radS: Self.saved, rests: 0,
                                                             pending: true))
        // The second spell going on to 8.5 s does.
        rig.run(4) { _ in far }
        XCTAssertTrue(rig.f.biasReady)
        assertNear(rig.f.biasState.radS, far, degS: 0.005)
        // The way out of a wrong measured offset follows the same rule.
        let wrong = Rig()
        wrong.run(4.2) { _ in far + SIMD3(0, 0.4 * Self.deg, 0) }
        let bad = wrong.f.biasState.radS
        wrong.run(1, rate: quick)
        wrong.run(4.5) { _ in far }
        wrong.run(1, rate: quick)
        wrong.run(4.5) { _ in far }
        XCTAssertEqual(wrong.f.biasState.remeasures, 0)
        XCTAssertEqual(wrong.f.biasState.radS, bad)
        wrong.run(4) { _ in far }
        XCTAssertEqual(wrong.f.biasState.remeasures, 1)
        assertNear(wrong.f.biasState.radS, far, degS: 0.005)
    }

    func testALaterStillWindowMovesTheOffsetOnlyByItsSmallStep() {
        let rig = Rig()
        rig.gyroSd = 0
        rig.accelSd = 0
        let b = Self.saved
        rig.run(4.2) { _ in b }
        let known = rig.f.biasState.radS
        XCTAssertEqual(known.x, b.x, accuracy: 1e-12)
        // Still again, the gyro now 0.05 deg/s higher on x (within biasTrust): for ten seconds.
        let off = 0.05 * Self.deg
        rig.run(10) { _ in b + SIMD3(off, 0, 0) }
        let moved = rig.f.biasState.radS - known
        // Windows that mix the two readings fail the parts' test, but for the last few whose first part holds under
        // about half of the old one; each window wholly of the new one (60 in the last six seconds) moves the offset
        // a 600th of the way (chunkS / biasTauS), well under biasStepPerS's cap.
        let tau = StaticDetector.chunkS / HeadFusion.biasTauS
        XCTAssertGreaterThan(moved.x, off * (1 - pow(1 - tau, 58)))
        XCTAssertLessThan(moved.x, off * (1 - pow(1 - tau, 68)))
        XCTAssertLessThan(moved.x, 68 * HeadFusion.biasStepPerS * StaticDetector.chunkS)
        XCTAssertEqual(moved.y, 0, accuracy: 1e-15)
        XCTAssertEqual(moved.z, 0, accuracy: 1e-15)
        XCTAssertEqual(rig.f.biasState.remeasures, 0)
        // The step's cap on its own: a tenth of a second moves it by biasStepPerS / 10 at most.
        XCTAssertEqual(HeadFusion.biasStepPerS * StaticDetector.chunkS, 0.00005, accuracy: 1e-12)
    }

    func testAWindowNearASavedOffsetReplacesItAndAFarOneWaitsForASecond() {
        // Near: the saved offset is the truth to 0.05 deg/s; a still window replaces it at once.
        let near = Rig()
        let truth = Self.saved + SIMD3(0.05 * Self.deg, 0, 0)
        XCTAssertTrue(near.f.seedBias(Self.saved))
        near.run(4.2) { _ in truth }
        XCTAssertTrue(near.f.biasReady)
        assertNear(near.f.biasState.radS, truth, degS: 0.005)
        XCTAssertEqual(near.f.recentres, 2, "the first measured offset recentres, inside firstRecentreS")

        // Far: after a turn of 1.5 s, still with an offset 0.17 deg/s from the saved one on y (more than biasTrust).
        let rig = Rig()
        XCTAssertTrue(rig.f.seedBias(Self.saved))
        let far = SIMD3<Double>(0.278, -0.2, -0.044) * Self.deg
        rig.run(1.5) { _ in far + SIMD3(0, 30 * Self.deg, 0) }
        rig.run(4.2) { _ in far }
        // The first window is held: the saved offset stays in use.
        XCTAssertEqual(rig.f.biasState, HeadFusion.BiasState(ready: false, seeded: true, radS: Self.saved, rests: 0,
                                                             pending: true))
        rig.run(3.7) { _ in far }
        XCTAssertFalse(rig.f.biasReady, "its windows still overlap the held one")
        // A window that shares no time with it agrees: their mean replaces the saved one.
        rig.run(0.3) { _ in far }
        let s = rig.f.biasState
        XCTAssertTrue(s.ready)
        XCTAssertFalse(s.seeded)
        XCTAssertFalse(s.pending)
        XCTAssertEqual(s.rests, 1)
        XCTAssertEqual(s.remeasures, 0, "a first measurement, not a fresh one")
        assertNear(s.radS, far, degS: 0.005)
        XCTAssertEqual(rig.f.recentres, 1, "past firstRecentreS: no recentre for it")
    }

    func testABadFirstWindowDoesNotReplaceAGoodSavedOffset() {
        let rig = Rig()
        let truth = Self.saved
        XCTAssertTrue(rig.f.seedBias(truth))
        // A steady 0.3 deg/s turn long enough for one window: it reads 0.3 deg/s off the saved offset, and is held.
        rig.run(4.5) { _ in truth + SIMD3(0, 0.3 * Self.deg, 0) }
        XCTAssertEqual(rig.f.biasState, HeadFusion.BiasState(ready: false, seeded: true, radS: truth, rests: 0, pending: true))
        // A quick turn, then still: the first still window agrees with the saved offset and is taken.
        rig.run(1) { _ in truth + SIMD3(0, 30 * Self.deg, 0) }
        rig.run(4.3) { _ in truth }
        let s = rig.f.biasState
        XCTAssertTrue(s.ready)
        XCTAssertFalse(s.pending)
        assertNear(s.radS, truth, degS: 0.005)
    }

    func testTwoAgreeingWindowsFarFromAWrongOffsetReplaceIt() {
        let rig = Rig()
        let truth = Self.saved
        // Nothing saved: the first window is taken whole, here a steady 0.3 deg/s turn's.
        rig.run(4.2) { _ in truth + SIMD3(0, 0.3 * Self.deg, 0) }
        let wrong = rig.f.biasState
        XCTAssertTrue(wrong.ready)
        assertNear(wrong.radS, truth + SIMD3(0, 0.3 * Self.deg, 0), degS: 0.005)
        let recentres = rig.f.recentres
        // A quick turn, then still for 7.5 s: its windows read the truth, 0.3 deg/s from the offset, but all overlap
        // the first of them: one window alone does not move it.
        rig.run(1) { _ in truth + SIMD3(0, 30 * Self.deg, 0) }
        rig.run(7.5) { _ in truth }
        let held = rig.f.biasState
        XCTAssertEqual(held.radS, wrong.radS)
        XCTAssertEqual(held.remeasures, 0)
        XCTAssertTrue(held.pending)
        // A second later a window that shares no time with the held one agrees with it: taken afresh.
        rig.run(1) { _ in truth }
        let fixed = rig.f.biasState
        XCTAssertEqual(fixed.remeasures, 1)
        XCTAssertEqual(fixed.rests, wrong.rests + 1)
        XCTAssertFalse(fixed.pending)
        assertNear(fixed.radS, truth, degS: 0.005)
        XCTAssertEqual(rig.f.recentres, recentres, "a fresh measurement does not recentre")
    }

    func testANoisyGyroOnATableIsFoundStillByTheMeasuredGate() {
        // A gyro whose own ripple (20 Hz, 0.0125 rad/s) keeps the window's peak to peak at about 0.025 rad/s, over
        // peakToPeak, with the accelerometer steady: after gateWindows such windows the gate is measured (1.5 times
        // their 99th percentile, never above gateMax) and the glasses are still. The ripple averages out of each part.
        let b = Self.saved
        var noise = Gauss(state: 7)
        var d = StaticDetector()
        var first: (i: Int, mean: SIMD3<Double>)?
        for i in 0..<8000 {
            let tS = Double(i) / 1000
            let g = b + SIMD3(0, 0.0125 * sin(2 * Double.pi * 20 * tS), 0) + noise.vector(Self.gyroStd)
            if let m = d.add(gyro: g, accel: SIMD3(0, 9.81, 0) + noise.vector(0.01), dt: 0.001), first == nil { first = (i, m) }
        }
        XCTAssertEqual(d.gate, StaticDetector.gateMax, accuracy: 1e-12)
        XCTAssertGreaterThan(d.lastPeakToPeak, StaticDetector.peakToPeak)
        let got = try? XCTUnwrap(first)
        XCTAssertNotNil(got)
        if let got {
            // The first window closes at 4 s; the tenth over the gate, at 4.9 s, measures it.
            XCTAssertEqual(Double(got.i + 1) / 1000, 4.9, accuracy: 0.02)
            assertNear(got.mean, b, degS: 0.005)
        }
        // And through the fusion.
        let rig = Rig()
        rig.run(5.5) { tS in b + SIMD3(0, 0.0125 * sin(2 * Double.pi * 20 * tS), 0) }
        XCTAssertTrue(rig.f.biasReady)
        assertNear(rig.f.biasState.radS, b, degS: 0.005)
    }

    func testAStillGyroIsNotStaticWhileTheAccelerometerSwings() {
        // The gyro still, the accelerometer swinging 0.15 m/s2 on x at 0.5 Hz: 0.3 m/s2 peak to peak, 3 % of gravity
        // (accelShare 1 %). A translation the gyro does not see.
        let rig = Rig()
        rig.accelExtra = { tS in SIMD3(0.15 * sin(2 * Double.pi * 0.5 * tS), 0, 0) }
        rig.run(20) { _ in Self.saved }
        XCTAssertFalse(rig.f.biasReady)
        var d = StaticDetector()
        var verdicts = 0
        for i in 0..<20_000 {
            let tS = Double(i) / 1000
            if d.add(gyro: Self.saved, accel: SIMD3(0.15 * sin(2 * Double.pi * 0.5 * tS), 9.81, 0), dt: 0.001) != nil { verdicts += 1 }
        }
        XCTAssertEqual(verdicts, 0)
        XCTAssertGreaterThan(d.lastAccelSpread, StaticDetector.accelShare)
        XCTAssertEqual(d.gate, StaticDetector.peakToPeak, "the accelerometer not steady: the gate is not measured")
    }

    func testTheFirstWindowIsTakenOnlyUnderRestMaxAndHeldWithinMaxBias() {
        // A One takes up to 3 deg/s, an Aura (calibrated on board) up to 1.
        func ready(_ axes: HeadFusion.Axes, _ xDegS: Double) -> HeadFusion.BiasState {
            let rig = Rig(axes: axes)
            rig.run(5) { _ in SIMD3(xDegS * Self.deg, 0, 0) }
            return rig.f.biasState
        }
        XCTAssertFalse(ready(.one, 3.5).ready)
        XCTAssertTrue(ready(.one, 1.5).ready)
        XCTAssertFalse(ready(.aura, 1.5).ready)
        XCTAssertTrue(ready(.aura, 0.5).ready)
        // Under 3 deg/s but over maxBias (2.86): taken, held to maxBias.
        let big = ready(.one, 2.95)
        XCTAssertTrue(big.ready)
        XCTAssertEqual(big.radS.x, HeadFusion.maxBias, accuracy: 1e-12)
        // A saved offset is held to maxBias too, and one over restMax is not taken.
        let f = HeadFusion(axes: .one)
        XCTAssertFalse(f.seedBias(SIMD3(0.06, 0, 0)))
        XCTAssertTrue(f.seedBias(SIMD3(0.051, -0.052, 0)))
        XCTAssertEqual(f.biasState.radS, SIMD3(0.05, -0.05, 0))
    }

    func testTheOffsetsLineSaysWhereItsSeedCameFromAndWhatWaits() {
        let legacy = HeadFusion.BiasState(ready: false, seeded: true, radS: SIMD3(0.01, 0, -0.01), rests: 0)
        XCTAssertTrue(HostRenderTestPlan.biasLine(legacy, sinceOpen: 0, when: "now", legacySeed: true)
            .contains("z -0.573 deg/s, the one saved last time (saved by build 32 or earlier, by the old still check); not measured yet (no four still seconds so far)"))
        XCTAssertFalse(HostRenderTestPlan.biasLine(legacy, sinceOpen: 0, when: "now").contains("build 32"))
        var waiting = legacy
        waiting.pending = true
        XCTAssertTrue(HostRenderTestPlan.biasLine(waiting, sinceOpen: 0, when: "now")
            .hasSuffix("not measured yet (a still window that read it more than 0.11 deg/s apart waits for four more still seconds to agree)"))
        let afresh = HeadFusion.BiasState(ready: true, seeded: false, radS: SIMD3(0, 0, 0), rests: 4, remeasures: 1)
        XCTAssertTrue(HostRenderTestPlan.biasLine(afresh, sinceOpen: 4, when: "now")
            .hasSuffix("4 of them since the sensor stream last opened; taken afresh 1 time when eight still seconds agreed with each other but not with it"))
    }

    func testTheOffsetIsHeldWithinMaxBias() {
        XCTAssertEqual(HeadFusion.clampBias(SIMD3(0.07, -0.06, 0.01)), SIMD3(0.05, -0.05, 0.01))
        XCTAssertEqual(StaticDetector.windowChunks, 40)
        XCTAssertEqual(StaticDetector.percentile([3, 1, 2], 0.99), 3)
        XCTAssertEqual(StaticDetector.percentile([], 0.99), 0)
    }
}
