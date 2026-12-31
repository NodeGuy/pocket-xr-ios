import XCTest
@testable import PocketXRCore

/// Build 42: the Eye video probe: its two commands, the parser of TCP 52995, the numbers it logs, and the Eye's cameras
/// in the factory calibration.
final class Build42Tests: XCTestCase {
    private func le32(_ v: UInt32) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: v >> (8 * UInt32($0))) } }
    private func le64(_ v: UInt64) -> [UInt8] { (0..<8).map { UInt8(truncatingIfNeeded: v >> (8 * UInt64($0))) } }

    private func message(_ magic: Int, _ body: [UInt8]) -> [UInt8] { ControlWire.header(magic, body.count) + body }

    private func body(width: UInt32 = 1280, height: UInt32 = 720, captureNs: UInt64 = 1_000, counter: UInt32 = 1,
                      hevc: [UInt8] = []) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 97)
        b.replaceSubrange(12..<16, with: le32(width))
        b.replaceSubrange(16..<20, with: le32(height))
        b.replaceSubrange(24..<32, with: le64(captureNs))
        b.replaceSubrange(44..<48, with: le32(counter))
        return b + hevc
    }

    /// VPS, SPS, PPS and an IDR slice, as before a key frame; and a trailing slice alone.
    private let key: [UInt8] = [0, 0, 0, 1, 0x40, 1, 9, 0, 0, 0, 1, 0x42, 1, 9, 0, 0, 1, 0x44, 1, 9, 0, 0, 0, 1, 0x26, 1, 7, 7, 7]
    private let delta: [UInt8] = [0, 0, 0, 1, 0x02, 1, 5, 5]

    // MARK: the commands

    func testTheTwoCommandsAreEmptyRequestsAsXrealSpatialDeskSendsThem() throws {
        XCTAssertEqual(ControlWire.eyeVideoStart, 0x2781)
        XCTAssertEqual(ControlWire.eyeVideoStop, 0x2782)
        // xreal.py's transact(command, b"\x1a\x00"): >HII command, len(body) + 4, id with its top bit set, then 1a 00.
        XCTAssertEqual(try ControlWire.eyeVideoFrame(0x8000_0001, on: true), [0x27, 0x81, 0, 0, 0, 6, 0x80, 0, 0, 1, 0x1A, 0x00])
        XCTAssertEqual(try ControlWire.eyeVideoFrame(0x8000_0002, on: false), [0x27, 0x82, 0, 0, 0, 6, 0x80, 0, 0, 2, 0x1A, 0x00])
        XCTAssertEqual(try ControlWire.rpc(10113, 0x8000_0001), try ControlWire.eyeVideoFrame(0x8000_0001, on: true))
        for type in [10113, 10114] {
            XCTAssertTrue(ControlWire.sendable.contains(type))
            XCTAssertTrue(ControlWire.sets.contains(type), "its answer is logged")
            XCTAssertThrowsError(try ControlWire.rpc(type, 0x8000_0001, ControlWire.pbVarint(1, 1)), "never with a value")
        }
    }

    func testWhatRestartedTheGlassesIsRefused() {
        for type in [10110, 10112] {
            XCTAssertTrue(ControlWire.forbidden.contains(type))
            XCTAssertThrowsError(try ControlWire.rpc(type, 0x8000_0001))
            XCTAssertThrowsError(try ControlWire.rpc(type, 0x8000_0001, ControlWire.pbVarint(1, 10)))
        }
        // The grey camera's, and what lies between and beside the two that may be sent.
        for type in [10047, 10053, 10054, 10109, 10111, 10115, 10116, 10117] {
            XCTAssertThrowsError(try ControlWire.rpc(type, 0x8000_0001), "\(type)")
        }
    }

    // MARK: the settings thread's rules (no link: nothing is sent here)

    private func control(_ family: Glasses.Family = .one) -> SettingsControl {
        SettingsControl(glasses: Glasses(name: "test", family: family, vendor: Glasses.xreal, product: 0x0437)) { _ in }
    }

    func testTheProbeStartsOnlyBesideNothing() {
        XCTAssertEqual(control().beginEyeProbe(), 1)
        XCTAssertNil(control(.aura).beginEyeProbe())
        let test = control()
        test.beginTest()
        XCTAssertNil(test.beginEyeProbe())
        test.endTest()
        XCTAssertNil(test.beginEyeProbe(), "the test's scene mode 0 has not run yet")
        let live = control()
        live.beginLive()
        XCTAssertNil(live.beginEyeProbe())
        live.endTest()
        XCTAssertNotNil(live.beginEyeProbe())
        let fov = control()
        fov.beginFovCheck()
        XCTAssertNil(fov.beginEyeProbe())
        fov.endFovCheck()
        XCTAssertNotNil(fov.beginEyeProbe())
        let quitting = control()
        quitting.restore {}
        XCTAssertNil(quitting.beginEyeProbe())
        let stopped = control()
        stopped.stop()
        XCTAssertNil(stopped.beginEyeProbe())
    }

    func testStepsLeftInTheQueueAreAnswered() throws {
        final class Box: @unchecked Sendable { var got = [SettingsControl.EyeVideoSend]() }
        let box = Box()
        let c = control()
        let run = try XCTUnwrap(c.beginEyeProbe())
        c.eyeVideoStart(link: 1, run: run, alive: { true }) { box.got.append($0) }
        c.eyeVideoStop(run: run) { box.got.append($0) }
        c.stop()
        XCTAssertEqual(box.got, [.notSent("the control link was stopped"), .notSent("the control link was stopped")])
    }

    func testTheVideoGoesTheControlLinksWay() {
        let ncm = GlassesNet.Route(interface: "en3", index: 9, local: "169.254.2.10", glasses: "169.254.2.1")
        let ecm = GlassesNet.Route(interface: "en4", index: 10, local: "169.254.1.10", glasses: "169.254.1.1")
        let a = GlassesNet.target(via: "en4 (169.254.1.10 -> 169.254.1.1)", routes: [ncm, ecm])
        XCTAssertEqual(a?.host, "169.254.1.1")
        XCTAssertEqual(a?.route, ecm)
        let b = GlassesNet.target(via: "169.254.2.1, unbound", routes: [ecm])
        XCTAssertEqual(b?.host, "169.254.2.1")
        XCTAssertNil(b?.route ?? nil)
        XCTAssertNil(GlassesNet.target(via: "en3 (169.254.2.11 -> 169.254.2.1)", routes: [ncm, ecm]), "its interface has gone")
        XCTAssertNil(GlassesNet.target(via: "10.0.0.1, unbound", routes: []))
        XCTAssertNil(GlassesNet.target(via: "", routes: [ncm]))
    }

    // MARK: the parser

    func testAFrameIsRead() throws {
        var b = body(width: 1280, height: 720, captureNs: 0x0102_0304_0506_0708, counter: 0xFFFF_FFFE, hevc: key)
        b[0] = 0xAB
        b[95] = 0xCD
        var p = EyeVideoParser()
        let got = p.feed(message(0x2785, b))
        XCTAssertEqual(got.count, 1)
        guard case .frame(let f)? = got.first else { return XCTFail("no frame") }
        XCTAssertEqual(f.width, 1280)
        XCTAssertEqual(f.height, 720)
        XCTAssertEqual(f.captureNs, 0x0102_0304_0506_0708)
        XCTAssertEqual(f.counter, 0xFFFF_FFFE)
        XCTAssertEqual(f.hevcBytes, key.count)
        XCTAssertEqual(f.nalTypes, [32, 33, 34, 19])
        XCTAssertTrue(f.hasVps && f.hasSps && f.hasPps && f.isKeyFrame)
        XCTAssertEqual(f.headerWords.count, 12)
        XCTAssertEqual(f.headerWords[0], 0xAB)
        XCTAssertEqual(f.headerWords[3], f.captureNs)
        XCTAssertEqual(f.headerWords[11], 0xCD << 56)
        XCTAssertEqual(p.held, 0)
    }

    func testTheStreamCutAnywhereReadsTheSame() {
        let stream = message(0x2785, body(counter: 1, hevc: key)) + message(0x1234, [1, 2, 3]) + message(0x2785, [9, 9])
            + message(0x2700, []) + message(0x2785, body(counter: 2, hevc: delta)) + message(0x2785, body(counter: 3))
        var whole = EyeVideoParser()
        let want = whole.feed(stream)
        XCTAssertEqual(want.count, 6)
        XCTAssertEqual(want[1], .other(magic: 0x1234, length: 3))
        XCTAssertEqual(want[2], .other(magic: 0x2785, length: 2), "a frame too short for its header")
        XCTAssertEqual(want[3], .other(magic: 0x2700, length: 0))
        guard case .frame(let bare) = want[5] else { return XCTFail("a frame with a header alone") }
        XCTAssertEqual(bare.hevcBytes, 0)
        XCTAssertEqual(bare.nalTypes, [])
        for cut in 0...stream.count {
            var p = EyeVideoParser()
            XCTAssertEqual(p.feed(Array(stream[..<cut])) + p.feed(Array(stream[cut...])), want, "cut at \(cut)")
        }
        for size in [1, 2, 5, 7, 96, 97, 98] {
            var p = EyeVideoParser()
            var got = [EyeVideo.Message]()
            var i = 0
            while i < stream.count {
                got += p.feed(Array(stream[i..<min(stream.count, i + size)]))
                i += size
            }
            XCTAssertEqual(got, want, "pieces of \(size)")
        }
    }

    func testAShortFrameByOneByteIsSkipped() {
        var p = EyeVideoParser()
        XCTAssertEqual(p.feed(message(0x2785, [UInt8](repeating: 0, count: 96))), [.other(magic: 0x2785, length: 96)])
    }

    func testALengthOverTheLimitStopsItForGood() {
        var p = EyeVideoParser()
        let over = EyeVideo.maxLength + 1
        let good = message(0x2785, body(hevc: key))
        let got = p.feed(good + ControlWire.header(0x2785, over) + good)
        XCTAssertEqual(got.count, 2)
        XCTAssertEqual(got.last, .desync(magic: 0x2785, length: over))
        XCTAssertTrue(p.failed)
        XCTAssertEqual(p.feed(good), [])
        XCTAssertEqual(p.held, 0)
        var q = EyeVideoParser()
        XCTAssertEqual(q.feed([0x27, 0x85, 0xFF, 0xFF, 0xFF, 0xFF]), [.desync(magic: 0x2785, length: 0xFFFF_FFFF)])
        // The limit itself is a message.
        var r = EyeVideoParser()
        XCTAssertEqual(r.feed(ControlWire.header(0x1111, EyeVideo.maxLength)), [.other(magic: 0x1111, length: EyeVideo.maxLength)])
        XCTAssertFalse(r.failed)
    }

    func testABigFrameIsCountedNotKept() {
        let n = 1_000_000
        // A start code past what is scanned isn't seen.
        var hevc = delta + [UInt8](repeating: 0x55, count: n)
        hevc.replaceSubrange(10_000..<10_004, with: [0, 0, 1, 0x26])
        let stream = message(0x2785, body(hevc: hevc))
        var p = EyeVideoParser()
        var got = [EyeVideo.Message]()
        var most = 0
        var i = 0
        while i < stream.count {
            got += p.feed(Array(stream[i..<min(stream.count, i + 65536)]))
            most = max(most, p.held)
            i += 65536
        }
        XCTAssertLessThanOrEqual(most, 6 + EyeVideo.headerBytes + EyeVideo.scanBytes)
        guard case .frame(let f)? = got.first else { return XCTFail("no frame") }
        XCTAssertEqual(f.hevcBytes, hevc.count)
        XCTAssertEqual(f.nalTypes, [1])
        XCTAssertFalse(f.isKeyFrame)
    }

    func testNalUnitsAreFoundByTheirStartCodes() {
        XCTAssertEqual(EyeVideo.nalTypes([]), [])
        XCTAssertEqual(EyeVideo.nalTypes([0, 0, 1]), [], "no byte after it")
        XCTAssertEqual(EyeVideo.nalTypes([0, 0, 1, 0x26]), [19])
        XCTAssertEqual(EyeVideo.nalTypes([0, 0, 0, 1, 0x2A, 1]), [21])
        XCTAssertEqual(EyeVideo.nalTypes([0, 0, 0, 0, 0, 1, 0x81]), [0], "the top bit isn't the type's")
        XCTAssertEqual(EyeVideo.nalTypes([0, 0, 3, 1, 0, 1, 0, 0, 2, 1]), [])
        XCTAssertEqual(EyeVideo.nalTypes([0, 0, 1, 0x40, 0, 0, 1, 0x02]), [32, 1])
        XCTAssertEqual(EyeVideo.nalTypes(key), [32, 33, 34, 19])
    }

    // MARK: the numbers

    private func frame(ns: UInt64, counter: UInt32, bytes: Int = 1000, key: Bool = false, width: Int = 1280) -> EyeVideo.Frame {
        EyeVideo.Frame(width: width, height: 720, captureNs: ns, counter: counter, hevcBytes: bytes,
                       nalTypes: key ? [32, 33, 34, 19] : [1], headerWords: [UInt64](repeating: 0, count: 12))
    }

    func testTheNumbersOfARun() throws {
        var s = EyeVideoStats()
        // 60 a second for 2 s, a key frame every 30, captured 40 ms before each arrives; the IMU's clock 100 s behind.
        let step: UInt64 = 16_666_667
        for i in 0..<120 {
            let ns = 5_000_000_000 + UInt64(i) * step
            // One arrives 20 ms later than the rest.
            let at = Double(ns) / 1e9 + 100 + 0.04 + (i == 50 ? 0.02 : 0)
            s.add(frame(ns: ns, counter: 10 + UInt32(i) + (i >= 60 ? 3 : 0), key: i % 30 == 0), at: at, clockOffset: 100)
        }
        XCTAssertEqual(s.frames, 120)
        XCTAssertEqual(try XCTUnwrap(s.firstDelay(since: 104.44)), 0.6, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(s.fps), 60, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(s.bytesPerSecond), 60_000, accuracy: 100)
        XCTAssertEqual(s.sizes, [EyeVideoStats.Size(width: 1280, height: 720)])
        XCTAssertEqual(s.keyFrames, 4)
        XCTAssertEqual(try XCTUnwrap(s.keyInterval).frames, 30)
        XCTAssertEqual(try XCTUnwrap(s.keyInterval).seconds, 0.5, accuracy: 1e-6)
        XCTAssertEqual(s.gaps, 1)
        XCTAssertEqual(s.dropped, 3)
        XCTAssertEqual(s.counterBack, 0)
        let l = try XCTUnwrap(s.latency)
        XCTAssertEqual(l.min, 0.04, accuracy: 1e-6)
        XCTAssertEqual(l.median, 0.04, accuracy: 1e-6)
        XCTAssertEqual(l.max, 0.06, accuracy: 1e-6)
        XCTAssertEqual(s.onImuClock, true)
        XCTAssertTrue(s.line.hasPrefix("120 frames, 1280x720, 60.0 fps by the capture times, 60 KB/s, 4 key frames (every 30 frames, 0.50 s); "
                                       + "counter 10 to 132, 1 gaps (3 frames missing); capture to here 40.0 / 40.0 / 60.0 ms"), s.line)
    }

    func testNumbersThereAreNotEnoughFramesFor() {
        var s = EyeVideoStats()
        XCTAssertEqual(s.line, "no frames")
        XCTAssertNil(s.firstDelay(since: 0))
        XCTAssertNil(s.latency)
        XCTAssertNil(s.onImuClock)
        s.add(frame(ns: 1, counter: 5), at: 10)
        XCTAssertNil(s.fps)
        XCTAssertNil(s.bytesPerSecond)
        XCTAssertNil(s.keyInterval)
        XCTAssertTrue(s.line.contains("no latency"), s.line)
        // The same capture time and counter again: no rate, and a step that isn't forward.
        s.add(frame(ns: 1, counter: 5, width: 640), at: 11)
        XCTAssertNil(s.fps)
        XCTAssertEqual(s.counterBack, 1)
        XCTAssertEqual(s.sizes.count, 2)
    }

    func testTheCounterMayWrap() {
        var s = EyeVideoStats()
        s.add(frame(ns: 1, counter: .max), at: 1)
        s.add(frame(ns: 2, counter: 0), at: 2)
        XCTAssertEqual(s.gaps, 0)
        XCTAssertEqual(s.counterBack, 0)
    }

    func testCaptureTimesOnAnotherClockAreSaidSo() {
        for off in [-3.0, 0.6] {
            var s = EyeVideoStats()
            s.add(frame(ns: 1_000_000_000, counter: 1), at: 1 + off, clockOffset: 0)
            XCTAssertEqual(s.onImuClock, false)
            XCTAssertTrue(s.line.contains("do not look to be on the IMU's clock"), s.line)
        }
    }

    func testAWildCaptureTimeIsTaken() {
        var s = EyeVideoStats()
        for (i, ns) in [UInt64.max, 0, 1 << 63, 7].enumerated() {
            s.add(frame(ns: ns, counter: UInt32(truncatingIfNeeded: ns), key: true), at: Double(i), clockOffset: 0)
        }
        XCTAssertEqual(s.frames, 4)
        XCTAssertFalse(s.line.isEmpty)
    }

    func testTheFirstFramesLine() {
        let line = EyeProbePlan.firstFrameLine(frame(ns: 1, counter: 1, key: true), delayS: 0.6)
        XCTAssertTrue(line.hasPrefix("first frame 600 ms after Start was sent: 1280x720, 1000 bytes of HEVC, NAL types 32 33 34 19 "
                                     + "(VPS SPS PPS; a key frame)"), line)
        XCTAssertTrue(EyeProbePlan.firstFrameLine(frame(ns: 1, counter: 1), delayS: nil).contains("(no parameter sets; not a key frame)"))
    }

    // MARK: the factory calibration with the Eye on

    func testTheEyesCamerasAreLogged() throws {
        let json = """
        {"FSN":"SECRET1","IMU":{"device_1":{"accel_bias":[1,2,3]}},"display":{},"RGB_camera":{"num_of_cameras":1,"device_1":{\
        "camera_model":"radial","resolution":[2016,1512],"fc":[956.71,956.7],"cc":[1009.52,757.31],"kc":[0.1,0.2,0.3,0.4,0.5],\
        "FSN":"SECRET2","camera_sn":"SECRET3","serial_number":"SECRET4","cameraId":"SECRET5","module_no":"SECRET6",\
        "extra":{"vendor":"SECRET7"},"lut":[1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17]}},\
        "SLAM_camera":{"device_1":{"resolution":[504,378],"imu_p_cam":[-0.025,0.0143,0.0038],"rolling_shutter_time":0.001789}}}
        """
        let c = try XCTUnwrap(FactoryCalibration.parse(text: json))
        let all = c.lines.joined(separator: "\n")
        XCTAssertTrue(all.contains("RGB_camera.device_1: "), all)
        XCTAssertTrue(all.contains("fc = [956.71, 956.7]"), all)
        XCTAssertTrue(all.contains("camera_model = \"radial\""), all)
        XCTAssertTrue(all.contains("lut = (17 entries)"), all)
        XCTAssertTrue(all.contains("SLAM_camera.device_1: "), all)
        XCTAssertTrue(all.contains("imu_p_cam = [-0.025, 0.0143, 0.0038]"), all)
        XCTAssertTrue(all.contains("rolling_shutter_time = 0.001789"), all)
        XCTAssertFalse(all.contains("SECRET"), all)
        XCTAssertTrue(all.contains("camera_sn = (left out)"), all)
        // Review: no text from the Eye's sections but the model's name, whatever the key.
        XCTAssertTrue(all.contains("cameraId = (text left out)"), all)
        XCTAssertTrue(all.contains("module_no = (text left out)"), all)
        XCTAssertTrue(all.contains("extra.vendor = (text left out)"), all)
        let without = try XCTUnwrap(FactoryCalibration.parse(text: "{\"display\":{}}"))
        XCTAssertTrue(without.lines.contains("no RGB_camera.device_1 (there with the XREAL Eye clipped on)"))
        XCTAssertTrue(without.lines.contains("no SLAM_camera.device_1 (there with the XREAL Eye clipped on)"))
    }
}
