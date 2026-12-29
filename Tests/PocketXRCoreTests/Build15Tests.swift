import XCTest
@testable import PocketXRCore

/// Build 15: the glasses' display rate and error counts read from their log, the sensor check, the lead cap and the
/// read-only display mode command.
final class Build15Tests: XCTestCase {
    func testTheDisplayRateIsReadFromABrightnessLine() throws {
        let host = "[2027-01-25 00:21:40.639] [881] [DEBUG] [Dove] Current brightness perception_type:100 oled_resolution:1 key 0:60:0"
        let own = "[DEBUG] [Dove] Current brightness perception_type:2 oled_resolution:3 key 1:90:0"
        XCTAssertEqual(HostRenderTestPlan.displayRate(host), .init(perception: 100, oled: 1, hz: 60))
        XCTAssertEqual(HostRenderTestPlan.displayRate(own), .init(perception: 2, oled: 3, hz: 90))
        XCTAssertNil(HostRenderTestPlan.displayRate("[Dove] Switch perception type from 2 to 100 with open_display:true"))
        XCTAssertNil(HostRenderTestPlan.displayRate("perception_type:2 oled_resolution:3 key 1:0:0"), "no rate")
    }

    func testTheDisplayRateIsReadFromAStatusLinesFps() {
        XCTAssertEqual(HostRenderTestPlan.displayHz(fps: "60_90"), 90)
        XCTAssertEqual(HostRenderTestPlan.displayHz(fps: "119_120"), 120)
        XCTAssertNil(HostRenderTestPlan.displayHz(fps: "60"))
        XCTAssertNil(HostRenderTestPlan.displayHz(fps: nil))
    }

    func testTheRunsOwnErrorCountsAreTheChange() throws {
        let a = "[Flinger] not_shown:269 skip:16 addr_mismatch:8 pose_error:24 metadata_size_error:0"
        let b = "[Flinger] not_shown:281 skip:16 addr_mismatch:9 pose_error:42 metadata_size_error:0"
        XCTAssertEqual(HostRenderTestPlan.counts(a), .init(notShown: 269, skip: 16, addrMismatch: 8, poseError: 24, metadataSize: 0))
        var seen = HostRenderTestPlan.Seen()
        XCTAssertNil(seen.runCounts)
        seen.take(a)
        seen.take(b)
        XCTAssertEqual(seen.runCounts, .init(notShown: 12, skip: 0, addrMismatch: 1, poseError: 18, metadataSize: 0))
        // A count that went down (the glasses restarted) counts from 0.
        let restarted = HostRenderTestPlan.Counts(notShown: 5).since(.init(notShown: 281))
        XCTAssertEqual(restarted.notShown, 5)
    }

    func testDropsAndHostRatesAreCounted() {
        var seen = HostRenderTestPlan.Seen()
        seen.take("[Flinger] scene_mode changed from: 0 to 1")
        seen.take("[Dove] Current brightness perception_type:100 oled_resolution:1 key 0:60:0")
        seen.take("[Flinger] scene_mode changed from: 1 to 0")
        seen.take("[Dove] Current brightness perception_type:2 oled_resolution:3 key 1:90:0")
        seen.take("[Flinger] scene_mode changed from: 0 to 1")
        seen.take("[Flinger] space:1 scene:1 plane:0 percep:100 dp_in:1 fps:60_90 duty:0.27 src/read_587/6997:3840x1078")
        XCTAssertEqual(seen.sceneDrops, 1)
        XCTAssertEqual(seen.hostRates, [60, 90], "only rates under host render (tracker 100), each once")
        XCTAssertEqual(HostRenderTestPlan.sceneChangeFrom("scene_mode changed from: 1 to 0"), 1)
    }

    func testImpossibleSensorReadingsAreNotPlausible() {
        let still = ImuSample(timestampNs: 1, gyro: SIMD3(0.01, 0, 0), accel: SIMD3(0, 9.8, 0))
        XCTAssertTrue(still.plausible)
        XCTAssertFalse(ImuSample(timestampNs: 1, gyro: SIMD3(.nan, 0, 0), accel: SIMD3(0, 9.8, 0)).plausible)
        XCTAssertFalse(ImuSample(timestampNs: 1, gyro: SIMD3(0, 0, .infinity), accel: SIMD3(0, 9.8, 0)).plausible)
        XCTAssertFalse(ImuSample(timestampNs: 1, gyro: SIMD3(50, 0, 0), accel: SIMD3(0, 9.8, 0)).plausible)
        XCTAssertFalse(ImuSample(timestampNs: 1, gyro: SIMD3(0, 0, 0), accel: SIMD3(0, 400, 0)).plausible)
        XCTAssertFalse(ImuSample(timestampNs: 1, gyro: .zero, accel: .zero).plausible)
        XCTAssertTrue(ImuSample(timestampNs: 1, gyro: SIMD3(30, 0, 0), accel: SIMD3(0, 9.8, 0)).plausible, "a fast real turn")
    }

    func testTheLeadNeverTurnsMoreThanTheCap() {
        let cap = PoseTiming.maxLeadDeg * .pi / 180
        // 10 rad/s for 40 ms would be 23 degrees.
        let r = PoseTiming.capped(SIMD3(10, 0, 0), seconds: 0.04)
        XCTAssertEqual((r * r).sum().squareRoot() * 0.04, cap, accuracy: 1e-9)
        // Under the cap: unchanged.
        XCTAssertEqual(PoseTiming.capped(SIMD3(1, 0, 0), seconds: 0.04), SIMD3(1, 0, 0))
        XCTAssertEqual(PoseTiming.capped(SIMD3(.nan, 0, 0), seconds: 0.04), SIMD3(0, 0, 0))
        // Lead 0 (the baseline): nothing turned, whatever the rate.
        XCTAssertEqual(PoseTiming.capped(SIMD3(100, 0, 0), seconds: 0), SIMD3(100, 0, 0))
    }

    func testTheDisplayModeIsReadOnlyAndItsSetStaysRefused() {
        XCTAssertTrue(ControlWire.sendable.contains(ControlWire.displayModeGet))
        XCTAssertFalse(ControlWire.sets.contains(ControlWire.displayModeGet))
        XCTAssertFalse(ControlWire.sendable.contains(10079))
        XCTAssertTrue(ControlWire.forbidden.contains(10079))
    }

    func testTheBuild15DefaultsAreTheNewestPoseAndReentry() {
        let o = PoseTiming.Options()
        XCTAssertEqual(o.framePose, .newest)
        XCTAssertTrue(o.reenterFor90)
        XCTAssertTrue(o.sceneFirst, "build 17: scene mode 1 before the poses")
        XCTAssertEqual(o.leadMs, 0)
    }

    func testDisplayRateLinesAreKept() {
        XCTAssertTrue(GlassesNetLog.keeps("[Dove] Change from vo info resolution:1 format:0 1 vi format:0 to new vo info resolution:3"))
        XCTAssertTrue(GlassesNetLog.keeps("[Dove] GetDpCurrentEdid end with result:0 edid:29"))
        XCTAssertTrue(GlassesNetLog.keeps("[Dove] UpdateDisplayPipelineInfo low_delay_config enable:true force_update:true"))
        XCTAssertFalse(GlassesNetLog.keeps("[Leopard] Call NRDisplayGetScreenEnableBsp start,"))
    }
}
