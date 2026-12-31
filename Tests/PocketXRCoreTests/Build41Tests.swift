import XCTest
@testable import PocketXRCore

/// Build 41: leaving Desktop mode puts back the head tracking's straight ahead from before Desktop mode's recentre.
final class Build41Tests: XCTestCase {
    private func feeder(_ f: HeadFusion) -> (Double, Double) -> Void {
        var t: UInt64 = 1_000_000
        return { seconds, gyroY in
            for _ in 0..<Int((seconds * 1000).rounded()) {
                f.report(ImuSample(timestampNs: t, gyro: SIMD3(0, gyroY, 0), accel: SIMD3(0, -9.8, 0)), arrived: Double(t) / 1e9)
                t += 1_000_000
            }
        }
    }

    private func yawDeg(_ q: Quat) -> Double {
        let f = q.rotate(SIMD3(0, 0, -1))
        return atan2(-f.x, -f.z) * 180 / .pi
    }

    func testRestorePutsBackTheStraightAheadAndCancelsAPendingRecentre() {
        let f = HeadFusion(axes: .one)
        let feed = feeder(f)
        feed(1, 0)
        let before = f.reference
        let seen0 = f.latest()?.recentres ?? 0
        // Turn 40 degrees one way, recentre there (Desktop mode on).
        feed(0.4, 100 * .pi / 180)
        feed(0.2, 0)
        let turned = yawDeg(f.view())
        XCTAssertGreaterThan(abs(turned), 30)
        f.recentre(yawDeg: 0, followTilt: true)
        feed(0.05, 0)
        XCTAssertLessThan(abs(yawDeg(f.view())), 0.5, "recentred where the head points")
        XCTAssertNotEqual(f.reference, before)
        // Leaving Desktop mode: a recentre asked for but not yet made is cancelled by the restore.
        f.recentre(yawDeg: 0, followTilt: true)
        f.restore(before)
        feed(0.05, 0)
        XCTAssertEqual(f.reference, before)
        XCTAssertEqual(yawDeg(f.view()), turned, accuracy: 0.5, "the head reads its turn from the Space's straight ahead again")
        XCTAssertGreaterThan(f.latest()?.recentres ?? 0, seen0 + 1, "the restore counts as a recentre")
    }

    func testANonFiniteReferenceIsNotPutBack() {
        let f = HeadFusion(axes: .one)
        let feed = feeder(f)
        feed(1, 0)
        let kept = f.reference
        let bad = HeadFusion.Reference(ref: Quat(.nan, 0, 0, 0), refPitch: 0, tilt: .identity, flipped: nil)
        f.restore(bad)
        XCTAssertEqual(f.reference, kept)
    }
}
