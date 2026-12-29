import XCTest
@testable import PocketXRCore

/// Build 12's additions to the host render test: the fitted turn rate, its fade, and the per-frame record.
final class PoseTimingTests: XCTestCase {
    /// [q] turned at a constant [rate] (head axes) for [seconds], the fusion's own step.
    private func turned(_ q: Quat, _ rate: SIMD3<Double>, _ seconds: Double) -> Quat {
        PoseTiming.predict(q, rate: rate, seconds: seconds)
    }

    private func length(_ v: SIMD3<Double>) -> Double { (v * v).sum().squareRoot() }

    func testAConstantTurnIsFittedExactly() throws {
        var fit = PoseTiming.RateFit()
        let rate = SIMD3<Double>(0.3, -1.2, 0.5)
        let start = Quat(0.9, 0.1, 0.3, -0.2).normalized
        for i in 0..<40 { fit.add(turned(start, rate, Double(i) / 1000), ns: 5_000_000_000 + UInt64(i) * 1_000_000) }
        let w = try XCTUnwrap(fit.rate(windowNs: 20_000_000))
        XCTAssertLessThan(length(w - rate), 1e-6)
    }

    func testOneNoisyReadingMovesTheFitByAFraction() throws {
        var fit = PoseTiming.RateFit()
        let rate = SIMD3<Double>(0, 1, 0)
        var q = Quat.identity
        // 20 samples at 1 rad/s, the newest one turned 0.1 rad/s too far for its millisecond (a noisy gyro reading).
        for i in 0..<20 {
            let r = i == 19 ? SIMD3<Double>(0, 1.1, 0) : rate
            q = turned(q, r, 0.001)
            fit.add(q, ns: 1_000_000_000 + UInt64(i) * 1_000_000)
        }
        let w = try XCTUnwrap(fit.rate(windowNs: 20_000_000))
        XCTAssertLessThan(abs(w.y - 1), 0.02, "a one-sample lead would be off by the full 0.1 rad/s")
    }

    func testTooFewPointsGiveNoFit() {
        var fit = PoseTiming.RateFit()
        XCTAssertNil(fit.rate(windowNs: 10_000_000))
        fit.add(.identity, ns: 1_000_000_000)
        fit.add(.identity, ns: 1_001_000_000)
        XCTAssertNil(fit.rate(windowNs: 10_000_000))
        XCTAssertNil(fit.rate(windowNs: 0))
    }

    func testOldPointsAndBackwardStepsAreHandled() throws {
        var fit = PoseTiming.RateFit()
        for i in 0..<100 { fit.add(.identity, ns: 1_000_000_000 + UInt64(i) * 1_000_000) }
        // A duplicate and a small step back are skipped; the fit still sees a still head.
        fit.add(Quat.aboutY(1), ns: 1_099_000_000)
        fit.add(Quat.aboutY(1), ns: 1_098_000_000)
        let w = try XCTUnwrap(fit.rate(windowNs: 30_000_000))
        XCTAssertLessThan(length(w), 1e-9)
        // A restart (the clock more than a second back) starts again.
        fit.add(.identity, ns: 10_000_000)
        XCTAssertNil(fit.rate(windowNs: 30_000_000))
    }

    func testTheFadeKeepsRealTurnsAndDropsNoise() {
        let still = PoseTiming.RateFit.fade(SIMD3(0.005, 0, 0))
        XCTAssertLessThan(length(still), 0.0001)
        let half = PoseTiming.RateFit.fade(SIMD3(0, PoseTiming.RateFit.fadeBelow, 0))
        XCTAssertEqual(half.y, PoseTiming.RateFit.fadeBelow / 2, accuracy: 1e-12)
        let turn = PoseTiming.RateFit.fade(SIMD3(0, 0.5, 0))
        XCTAssertGreaterThan(turn.y, 0.49)
        XCTAssertEqual(PoseTiming.RateFit.fade(SIMD3(0, 0, 0)), SIMD3(0, 0, 0))
        XCTAssertEqual(PoseTiming.RateFit.fade(SIMD3(.nan, 0, 0)), SIMD3(0, 0, 0))
    }

    func testTheBaselineLeadRateIsTheSamplesOwn() {
        let s = HeadSample(orientation: .identity, rate: SIMD3(0, 1, 0), hostTime: 1, recentres: 0, deviceNs: 1)
        XCTAssertNil(PoseTiming.leadRate(.baseline, fit: PoseTiming.RateFit(), sample: s))
        var o = PoseTiming.Options.baseline
        o.rateWindowMs = 10
        // No fit yet: the sample's own gyro.
        XCTAssertEqual(PoseTiming.leadRate(o, fit: PoseTiming.RateFit(), sample: s), SIMD3(0, 1, 0))
        o.rateWindowMs = 0
        o.fadeTinyTurns = true
        XCTAssertEqual(PoseTiming.leadRate(o, fit: PoseTiming.RateFit(), sample: s)!.y, 1 / (1 + 0.0025), accuracy: 1e-12)
    }

    func testTheBaselineOptionsAreBuild11s() {
        let o = PoseTiming.Options.baseline
        XCTAssertEqual(o.rateWindowMs, 0)
        XCTAssertFalse(o.fadeTinyTurns)
        XCTAssertFalse(o.perFrame)
        XCTAssertFalse(o.fitsRate)
    }

    func testTheWorstCaseFrameRecordFitsTheRow() {
        // Every rotation component and a large pose time and frame number: the longest record the test can make.
        let q = Quat(0.5, -0.5, 0.5, -0.5)
        let r = HostRenderTestPlan.frameRecord(head: q, poseNs: UInt64.max, frame: UInt64.max)
        XCTAssertNotNil(HostRenderTestPlan.eyeRow(r), "\(r.count) bytes")
        let usual = HostRenderTestPlan.frameRecord(head: Quat(0.99, 0.05, -0.1, 0.02).normalized, poseNs: 1_234_567_890_123, frame: 4321)
        XCTAssertNotNil(HostRenderTestPlan.eyeRow(usual))
    }

    func testTheFrameRecordIsTheFixedOneWithAPose() {
        XCTAssertEqual(HostRenderTestPlan.frameRecord(head: .identity, poseNs: 0, frame: 1), HostRenderTestPlan.record())
    }

    func testThePoseTimeMapsOntoTheGlassesClock() {
        let ns = HostRenderTestPlan.deviceNs(atHost: 10.030, sampleHost: 10.0, sampleDeviceNs: 5_000_000_000)
        XCTAssertEqual(Double(ns), 5_030_000_000, accuracy: 1000)
        XCTAssertEqual(HostRenderTestPlan.deviceNs(atHost: 10, sampleHost: .nan, sampleDeviceNs: 5), 0)
        XCTAssertEqual(HostRenderTestPlan.deviceNs(atHost: 10, sampleHost: 9, sampleDeviceNs: 0), 0)
        XCTAssertEqual(HostRenderTestPlan.deviceNs(atHost: 20, sampleHost: 9, sampleDeviceNs: 5), 0, "over a second apart")
        XCTAssertEqual(HostRenderTestPlan.deviceNs(atHost: 9.5, sampleHost: 10, sampleDeviceNs: 100), 0, "before the clock's start")
    }
}

/// Frame details over the network: frame info (render message 102) and the small in-picture record.
final class FrameInfoTests: XCTestCase {
    private func ints(_ pb: [Int: [ControlWire.PbValue]], _ f: Int) -> [Int] {
        (pb[f] ?? []).compactMap { if case .int(let v) = $0 { return v } else { return nil } }
    }

    private func bytes(_ pb: [Int: [ControlWire.PbValue]], _ f: Int) -> [[UInt8]] {
        (pb[f] ?? []).compactMap { if case .bytes(let b) = $0 { return b } else { return nil } }
    }

    func testFrameInfoIsRenderMessage102InADeviceMessage() throws {
        let q = Quat(0.99, 0.05, -0.1, 0.02).normalized
        let f = HostRender.frameInfo(q, tanX: 0.3855, tanY: 0.2168, frame: 5086, poseNs: 161_726_636_954,
                                     poseHostNs: 13_187_597_253_875, dataNs: 161_671_169_162, clockOffsetNs: -13_025_870_616_921)
        // Control frame: type 11000, then the length.
        XCTAssertEqual(Array(f[0..<2]), [0x2A, 0xF8])
        let body = Array(f[6...])
        XCTAssertEqual(body.count, Int(f[2]) << 24 | Int(f[3]) << 16 | Int(f[4]) << 8 | Int(f[5]))
        // Device header: category 32, no description, the message's length at 28.
        XCTAssertEqual(body[0], 32)
        XCTAssertEqual(Array(body[16..<20]), [0, 0, 0, 0])
        let msg = Array(body[32...])
        XCTAssertEqual(msg.count, Int(body[28]) | Int(body[29]) << 8 | Int(body[30]) << 16 | Int(body[31]) << 24)
        // Render message: u16 id 102, u32 length, the protobuf.
        XCTAssertEqual(Array(msg[0..<2]), [0, 102])
        let pbBytes = Array(msg[6...])
        XCTAssertEqual(pbBytes.count, Int(msg[5]) | Int(msg[4]) << 8)
        let pb = try XCTUnwrap(ControlWire.pbParse(pbBytes))
        XCTAssertEqual(ints(pb, 3), [5086])
        XCTAssertEqual(ints(pb, 4), [2])
        XCTAssertEqual(ints(pb, 5), [Int(HostRender.guidHigh)])
        XCTAssertEqual(ints(pb, 6), [1])
        XCTAssertEqual(ints(pb, 7), [1])
        XCTAssertEqual(ints(pb, 8), [161_726_636_954])
        XCTAssertEqual(ints(pb, 9), [13_187_597_253_875])
        XCTAssertEqual(ints(pb, 10), [161_671_169_162])
        XCTAssertEqual(ints(pb, 12), [161_671_169_162])
        XCTAssertEqual(ints(pb, 13), [-13_025_870_616_921])
        let eyes = bytes(pb, 11)
        XCTAssertEqual(eyes.count, 2)
        // Each eye's entry is the record's.
        XCTAssertEqual(eyes[0], HostRender.eyeEntry(0, q, tanX: 0.3855, tanY: 0.2168))
        XCTAssertEqual(eyes[1], HostRender.eyeEntry(1, q, tanX: 0.3855, tanY: 0.2168))
        XCTAssertEqual(ints(try XCTUnwrap(ControlWire.pbParse(eyes[1])), 1), [1])
        XCTAssertEqual(ints(try XCTUnwrap(ControlWire.pbParse(eyes[0])), 1), [], "eye 0's number is left out")
    }

    func testTheSimpleRecordIsFramedAndFitsTheRow() throws {
        let r = HostRender.simpleRecord(frame: 5086, timeNs: 161_726_636_954)
        XCTAssertEqual(Array(r[0..<4]), [0xBB, 0x0E, 0x63, 0x7B])
        XCTAssertEqual(Array(r[8..<12]), [0x10, 0x74, 0xD4, 0xB8])
        let body = Array(r[12...])
        XCTAssertEqual(body.count, Int(r[4]) << 24 | Int(r[5]) << 16 | Int(r[6]) << 8 | Int(r[7]))
        let pb = try XCTUnwrap(ControlWire.pbParse(body))
        XCTAssertEqual(ints(pb, 3), [5086])
        XCTAssertEqual(ints(pb, 4), [161_726_636_954])
        XCTAssertNotNil(HostRenderTestPlan.eyeRow(HostRender.simpleRecord(frame: .max, timeNs: .max)))
    }
}

final class HostRenderSeenTests: XCTestCase {
    let held = "[2027-01-25 00:08:20.925] [1076] [DEBUG] [Flinger] space:1 scene:1 plane:0 percep:100 dp_in:1 fps:59_60 duty:0.27 src/read_28752/30000:3840x1078 quad:3.09x1.74(-0.0029,-0.0078,-4.00) fov:(1.00,1.00,1.00)"
    let lost = "[2027-01-25 00:08:37.591] [1076] [DEBUG] [Flinger] space:1 scene:0 plane:0 percep:2 dp_in:1 fps:59_60 duty:0.27 src/read_29752/31000:3840x1078 quad:3.09x1.74(-0.0029,-0.0078,-4.00) fov:(1.00,1.00,1.00)"

    func testHoldingNowFollowsTheNewestStatusLine() {
        var s = HostRenderTestPlan.Seen()
        XCTAssertFalse(s.holdingNow)
        s.take(held)
        XCTAssertTrue(s.holdingNow)
        XCTAssertTrue(s.held)
        s.take(lost)
        XCTAssertFalse(s.holdingNow)
        XCTAssertTrue(s.held, "held stays: it was seen")
        s.take(held)
        XCTAssertTrue(s.holdingNow)
    }
}
