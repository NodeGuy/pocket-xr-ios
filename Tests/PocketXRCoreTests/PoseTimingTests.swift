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
