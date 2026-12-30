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
