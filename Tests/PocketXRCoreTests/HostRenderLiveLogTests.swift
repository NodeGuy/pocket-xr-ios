import XCTest
@testable import PocketXRCore

/// Build 35: the glasses' own log in "Glasses hold the Space" (HostRenderLiveLog), filtered so hours of running can't
/// fill Pocket XR's log, and the display rate it gives.
final class HostRenderLiveLogTests: XCTestCase {
    let status = "flinger: space:1 scene:1 plane:0 percep:100 dp_in:0 fps:60_120 src/read_0/0:1920x1078"
    let counts = "not_shown:272 skip:10 addr_mismatch:7 pose_error:15 metadata_size_error:0"

    func testEventsAreLoggedThenCounted() {
        var log = HostRenderLiveLog(start: 100)
        var shown = 0
        for i in 0..<8 { shown += log.take("[Dove] StopDpRender begin", now: 101 + Double(i)).count }
        XCTAssertEqual(shown, HostRenderLiveLog.eventsPerMinute, "the first few a minute, with their text")
        XCTAssertEqual(log.take("[Flinger] Warp error: pose too old", now: 115).count, 0, "the same budget")
        let more = log.flush(now: 161)
        XCTAssertEqual(more.count, 1)
        XCTAssertTrue(more[0].contains("4 more host render events"), more[0])
        XCTAssertTrue(more[0].contains("3 StopDpRender") && more[0].contains("1 Warp error"), more[0])
        XCTAssertEqual(log.flush(now: 170), [], "said once a minute")
        let first = log.take("StartDpRender", now: 170)
        XCTAssertEqual(first.count, 1, "a new minute shows its first again")
        XCTAssertTrue(first[0].hasPrefix("glasses (70.0 s): "), first[0])
    }

    /// Review, build 35: the lines GlassesNetLog keeps that say why a frame's record or details were refused, and who
    /// ordered a change of scene mode, are events too.
    func testTheRefusalsAndSceneOrdersAreEvents() {
        let lines = ["[Flinger] Warp error: invalid pose", "bw.decode Wrong magic 0x0", "EmbeddedInfoTwin: Failed to deserialize",
                     "Failed to get metadata for frame 812", "frame_id inconsistent: 811 vs 812", "meta data too close: 3 ms",
                     "frame 812 not shown reason: late", "[Dove] FlingerCtrl::SetSceneMode 0", "SetGlassesSceneMode 1",
                     "PerceptionRecenter done"]
        for line in lines {
            var log = HostRenderLiveLog(start: 0)
            XCTAssertEqual(log.take(line, now: 1).count, 1, line)
        }
    }

    /// Review, build 35: a burst of padding colour lines can't hide a drop: padding has its own budget, and a scene
    /// mode change is always logged (30 a minute at most).
    func testAPaddingBurstDoesNotHideADrop() {
        var log = HostRenderLiveLog(start: 0)
        var padding = 0
        for i in 0..<50 { padding += log.take("[Flinger] use padding color reason 2", now: 1 + Double(i) * 0.01).count }
        XCTAssertEqual(padding, HostRenderLiveLog.paddingPerMinute)
        XCTAssertEqual(log.take("[Flinger] StopDpRender", now: 2).count, 1, "other events keep their own budget")
        let drop = log.take("[Flinger] scene_mode changed from: 1 to 0", now: 3)
        XCTAssertEqual(drop, ["glasses (3.0 s): [Flinger] scene_mode changed from: 1 to 0"])
        var scenes = 1
        for i in 0..<40 { scenes += log.take("scene_mode changed from: 0 to 1", now: 4 + Double(i) * 0.1).count }
        XCTAssertEqual(scenes, HostRenderLiveLog.sceneChangesPerMinute, "a hard cap a minute")
        let more = log.flush(now: 61)
        XCTAssertTrue(more[0].contains("45 padding colour") && more[0].contains("11 scene mode changed"), more[0])
        let s = log.takeStats()
        XCTAssertEqual(s.drops, 1)
        XCTAssertEqual(s.padding, 50)
    }

    func testTheRunsOwnEndIsNotADrop() {
        var log = HostRenderLiveLog(start: 0)
        _ = log.take("scene_mode changed from: 1 to 0", now: 1, counting: false)
        _ = log.take("scene_mode changed from: 0 to 1", now: 2)
        XCTAssertEqual(log.dropsPending, 0)
        _ = log.take("scene_mode changed from: 1 to 0", now: 3)
        XCTAssertEqual(log.dropsPending, 1)
    }

    func testTheStatusLineOnlyWhenItChanges() {
        var log = HostRenderLiveLog(start: 0)
        XCTAssertNil(log.hz)
        let first = log.take(status, now: 1)
        XCTAssertEqual(first.count, 1)
        XCTAssertTrue(first[0].contains("scene 1, percep 100, fps 60_120 (display 120 Hz), src 1920x1078"), first[0])
        XCTAssertEqual(log.hz, 120, "the display rate from the fps pair")
        XCTAssertEqual(log.take(status, now: 10), [], "the same again: dropped")
        let changed = log.take(status.replacingOccurrences(of: "scene:1", with: "scene:0"), now: 20)
        XCTAssertEqual(changed.count, 1, "the scene changed")
        XCTAssertEqual(log.take(status.replacingOccurrences(of: "scene:1", with: "scene:0"), now: 30), [])
        let again = log.take(status.replacingOccurrences(of: "scene:1", with: "scene:0"), now: 20 + HostRenderLiveLog.statusEveryS)
        XCTAssertEqual(again.count, 1, "once every 5 min anyway")
        XCTAssertTrue(again[0].hasSuffix("(unchanged)"), again[0])
    }

    func testAFlappingStatusIsLimited() {
        var log = HostRenderLiveLog(start: 0)
        var shown = 0
        for i in 0..<20 {
            let fps = i % 2 == 0 ? "fps:60_120" : "fps:60_90"
            shown += log.take(status.replacingOccurrences(of: "fps:60_120", with: fps), now: Double(i)).count
        }
        XCTAssertEqual(shown, HostRenderLiveLog.statusChangesPerMinute)
        XCTAssertEqual(log.hz, 90, "the rate still follows every line")
    }

    func testTheErrorCountsAsIncreases() {
        var log = HostRenderLiveLog(start: 0)
        XCTAssertEqual(log.take(counts, now: 1), [], "the first is only the base (counted since the glasses started)")
        XCTAssertEqual(log.take(counts, now: 30), [], "no change")
        let up = log.take(counts.replacingOccurrences(of: "pose_error:15", with: "pose_error:18"), now: 40)
        XCTAssertEqual(up, ["glasses error counts up at 40.0 s: not shown 0, skipped 0, address mismatch 0, pose error 3, metadata size 0"])
        XCTAssertEqual(log.take(counts.replacingOccurrences(of: "pose_error:15", with: "pose_error:20"), now: 45), [],
                       "at most one line every 20 s")
        let later = log.take(counts.replacingOccurrences(of: "pose_error:15", with: "pose_error:21")
                                .replacingOccurrences(of: "not_shown:272", with: "not_shown:273"), now: 61)
        XCTAssertEqual(later.count, 1)
        XCTAssertTrue(later[0].contains("not shown 1") && later[0].contains("pose error 3"), "the rise since the last line: \(later[0])")
        XCTAssertEqual(log.takeStats().errorTotal, 7, "the stats line takes the rise since the first")
        XCTAssertEqual(log.takeStats().errorTotal, 0)
    }

    func testDpuFpsOnlyWhenItMoves() {
        var log = HostRenderLiveLog(start: 0)
        XCTAssertEqual(log.take("[warp] dp fps:60.00 dpu0 fps:120.00", now: 1), ["glasses dpu0 fps 120.0"])
        XCTAssertNil(log.hz, "not before a status line says host render runs")
        _ = log.take(status, now: 2)
        _ = log.take("[warp] dp fps:60.00 dpu0 fps:120.00", now: 3)
        XCTAssertEqual(log.hz, 120)
        XCTAssertEqual(log.take("[warp] dp fps:60.00 dpu0 fps:119.40", now: 11), [], "within 1")
        XCTAssertEqual(log.take("[warp] dp fps:60.00 dpu0 fps:90.00", now: 21), ["glasses dpu0 fps 90.0 (was 120.0)"])
        XCTAssertEqual(log.hz, 90)
        XCTAssertEqual(HostRenderLiveLog.dpuFps("dpu0 fps:59.94"), 59.94)
        XCTAssertNil(HostRenderLiveLog.dpuFps("dp fps:60.00"))
    }

    func testEverythingElseIsDropped() {
        var log = HostRenderLiveLog(start: 0)
        XCTAssertEqual(log.take("LeopardServer new connection(3)!", now: 1), [])
        XCTAssertEqual(log.take("SetPoseGuid 1234", now: 2), [])
        XCTAssertEqual(log.take("Current brightness perception_type:100 oled_resolution:3 key 0:120:0", now: 3), [])
        XCTAssertEqual(log.hz, 120, "a brightness line still gives the rate")
    }

    /// Review, build 35: the status line is compared without the frames coming in (the fps pair's first number), which
    /// jitter, so a steady run logs it once every 5 min, not every 1000 frames.
    func testInputFpsJitterIsNotAChange() {
        var log = HostRenderLiveLog(start: 0)
        XCTAssertEqual(log.take(status, now: 1).count, 1)
        var shown = 0
        for (i, fps) in ["fps:59_120", "fps:58_120", "fps:60_120", "fps:59_119", "fps:60_121"].enumerated() {
            shown += log.take(status.replacingOccurrences(of: "fps:60_120", with: fps), now: 10 + Double(i) * 8).count
        }
        XCTAssertEqual(shown, 0, "the same scene, tracker, rate (nominal) and src")
        XCTAssertEqual(log.take(status.replacingOccurrences(of: "1920x1078", with: "1840x1152"), now: 60).count, 1, "src changed")
    }

    /// Review, build 35: readings snapped to the nominal rates, so 119.4 and 59.94 don't flap against 120 and 60.
    func testRatesSnapToTheNominal() {
        XCTAssertEqual(HostRenderLiveLog.nominalHz(119.4), 120)
        XCTAssertEqual(HostRenderLiveLog.nominalHz(59.94), 60)
        XCTAssertEqual(HostRenderLiveLog.nominalHz(57.5), 60)
        XCTAssertEqual(HostRenderLiveLog.nominalHz(88.9), 90)
        XCTAssertEqual(HostRenderLiveLog.nominalHz(72.2), 72)
        XCTAssertEqual(HostRenderLiveLog.nominalHz(100.4), 100, "far from all: rounded")
        XCTAssertNil(HostRenderLiveLog.nominalHz(0))
        var log = HostRenderLiveLog(start: 0)
        _ = log.take(status.replacingOccurrences(of: "fps:60_120", with: "fps:59_120"), now: 1)
        XCTAssertEqual(log.hz, 120)
        _ = log.take("[warp] dp fps:59.40 dpu0 fps:119.40", now: 2)
        XCTAssertEqual(log.hz, 120, "dpu0 119.4 is 120")
        _ = log.take("[warp] dp fps:59.94 dpu0 fps:59.94", now: 3)
        XCTAssertEqual(log.hz, 60)
    }

    /// Review, build 35: the rate only from lines that say host render runs, not the glasses' own just before the
    /// poses start.
    func testTheRateOnlyFromHostRenderLines() {
        var log = HostRenderLiveLog(start: 0)
        _ = log.take("flinger: space:1 scene:0 plane:0 percep:2 dp_in:0 fps:60_60 src/read_0/0:1920x1080", now: 1)
        XCTAssertNil(log.hz, "scene 0, tracker 2: the glasses' own")
        _ = log.take("Current brightness perception_type:2 oled_resolution:3 key 0:60:0", now: 2)
        XCTAssertNil(log.hz, "a brightness line for tracker 2")
        _ = log.take("[warp] dp fps:60.00 dpu0 fps:60.00", now: 3)
        XCTAssertNil(log.hz, "dpu0 fps before host render is seen")
        _ = log.take("Current brightness perception_type:100 oled_resolution:3 key 0:120:0", now: 4)
        XCTAssertEqual(log.hz, 120, "tracker 100")
        _ = log.take("flinger: space:1 scene:0 plane:0 percep:100 dp_in:0 fps:60_90 src/read_0/0:1920x1078", now: 5)
        XCTAssertEqual(log.hz, 90, "tracker 100 in the status")
    }

    /// Review, build 35: counters that start again (2773 to 0) aren't an all zero rise.
    func testAnErrorCountResetMovesTheBase() {
        var log = HostRenderLiveLog(start: 0)
        _ = log.take("not_shown:2773 skip:10 addr_mismatch:7 pose_error:15 metadata_size_error:0", now: 1)
        XCTAssertEqual(log.take("not_shown:0 skip:0 addr_mismatch:0 pose_error:0 metadata_size_error:0", now: 30),
                       ["glasses error counts reset at 30.0 s"])
        XCTAssertEqual(log.take("not_shown:0 skip:0 addr_mismatch:0 pose_error:0 metadata_size_error:0", now: 60), [])
        let up = log.take("not_shown:2 skip:0 addr_mismatch:0 pose_error:0 metadata_size_error:0", now: 90)
        XCTAssertEqual(up, ["glasses error counts up at 90.0 s: not shown 2, skipped 0, address mismatch 0, pose error 0, metadata size 0"])
        XCTAssertEqual(log.take("not_shown:0 skip:0 addr_mismatch:0 pose_error:0 metadata_size_error:0", now: 120), [], "said once")
    }

    func testPendingForTheLastLine() {
        var log = HostRenderLiveLog(start: 0)
        XCTAssertFalse(log.anyPending)
        _ = log.take("scene_mode changed from: 1 to 0", now: 1)
        XCTAssertTrue(log.anyPending)
        _ = log.takeStats()
        XCTAssertFalse(log.anyPending)
        _ = log.take(counts, now: 2)
        _ = log.take(counts.replacingOccurrences(of: "skip:10", with: "skip:11"), now: 3)
        XCTAssertTrue(log.anyPending, "an error count risen")
    }
}
