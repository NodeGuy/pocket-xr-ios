import XCTest
@testable import PocketXRCore

/// Build 39: the field of view check: the two new reads (10425, 10424) and their answers, the compositor's status
/// line, the model of the glasses' own picture, the check's log, and host render paused while it runs.
final class Build39Tests: XCTestCase {
    // MARK: The two reads

    func testTheTwoReadsMaySendAndSetNothing() throws {
        XCTAssertEqual(ControlWire.diagonalInchesGet, 0x28B9)
        XCTAssertEqual(ControlWire.diagonalRangeGet, 0x28B8)
        for type in [ControlWire.diagonalInchesGet, ControlWire.diagonalRangeGet] {
            XCTAssertTrue(ControlWire.sendable.contains(type))
            XCTAssertFalse(ControlWire.sets.contains(type), "read only")
            XCTAssertFalse(ControlWire.forbidden.contains(type))
        }
        XCTAssertTrue(ControlWire.sendable.isDisjoint(with: ControlWire.forbidden))
        XCTAssertEqual(ControlWire.forbidden, [10079, 10110, 10112, 10325, 10326, 10327, 10328])
        XCTAssertThrowsError(try ControlWire.rpc(10079, 0x8000_0001), "EDID stays refused")
        // Empty requests: type, length 6, the id, field 3 empty.
        XCTAssertEqual(try ControlWire.rpc(ControlWire.diagonalInchesGet, 0x8000_0001), [0x28, 0xB9, 0, 0, 0, 6, 0x80, 0, 0, 1, 0x1A, 0x00])
        XCTAssertEqual(try ControlWire.rpc(ControlWire.diagonalRangeGet, 0x8000_0002), [0x28, 0xB8, 0, 0, 0, 6, 0x80, 0, 0, 2, 0x1A, 0x00])
        // The only other id near them, not added.
        XCTAssertFalse(ControlWire.sendable.contains(10426))
        XCTAssertFalse(ControlWire.sendable.contains(10423))
    }

    /// One answer to request 5 whose bytes after the id are [rest].
    private func answer(_ type: Int, _ rest: [UInt8]) -> ControlWire.Answer? {
        let frame = ControlWire.header(type, 4 + rest.count) + [0, 0, 0, 5] + rest
        return ControlWire.Framer().feed(frame).first
    }

    func testFloatsInFieldsTwoAndThreeAreRead() throws {
        // 154.0f in field 2 (fixed32, tag 0x15): 15 00 00 1a 43.
        let diagonal = try XCTUnwrap(answer(ControlWire.diagonalInchesGet, [0x22, 0x05, 0x15, 0x00, 0x00, 0x1A, 0x43]))
        XCTAssertEqual(diagonal.type, ControlWire.diagonalInchesGet)
        XCTAssertEqual(diagonal.result, 0)
        XCTAssertTrue(diagonal.shaped)
        XCTAssertNil(diagonal.text)
        XCTAssertEqual(diagonal.value, 154)
        XCTAssertNil(diagonal.value2)
        XCTAssertEqual(SettingsControl.plainFloat(diagonal), 154)
        // 128.0f in field 2, 190.0f in field 3 (tag 0x1d).
        let range = try XCTUnwrap(answer(ControlWire.diagonalRangeGet,
                                         [0x22, 0x0A, 0x15, 0x00, 0x00, 0x00, 0x43, 0x1D, 0x00, 0x00, 0x3E, 0x43]))
        XCTAssertEqual(range.value, 128)
        XCTAssertEqual(range.value2, 190)
        let r = try XCTUnwrap(SettingsControl.plainRange(range))
        XCTAssertEqual(r.min, 128)
        XCTAssertEqual(r.max, 190)
        XCTAssertNil(SettingsControl.plainFloat(range), "two values are not one float")
        // 10400's distance, 4.0f, and result 0 written out (08 00).
        let distance = try XCTUnwrap(answer(ControlWire.distanceGet, [0x22, 0x07, 0x08, 0x00, 0x15, 0x00, 0x00, 0x80, 0x40]))
        XCTAssertEqual(SettingsControl.plainFloat(distance), 4)
        // 0.95f as 10397's size factor.
        let size = try XCTUnwrap(answer(ControlWire.sizeGet, [0x22, 0x05, 0x15] + bytes(0.95)))
        XCTAssertEqual(SettingsControl.plainFloat(size) ?? 0, 0.95, accuracy: 1e-6)
    }

    private func bytes(_ f: Float) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: f.bitPattern >> (8 * UInt32($0))) } }

    func testOnlyAPlainAnswerGivesANumber() throws {
        typealias A = ControlWire.Answer
        XCTAssertNil(SettingsControl.plainFloat(nil), "no answer")
        // Refused: result 5004 (varint 8c 27), no value.
        let refused = try XCTUnwrap(answer(ControlWire.diagonalInchesGet, [0x22, 0x03, 0x08, 0x8C, 0x27]))
        XCTAssertEqual(refused.result, 5004)
        XCTAssertNil(SettingsControl.plainFloat(refused))
        XCTAssertNil(SettingsControl.plainFloat(A(type: 0, id: 5, result: 3, value: 154)), "refused, with a value")
        // Empty: proto3's 0, which none of these is.
        XCTAssertNil(SettingsControl.plainFloat(try XCTUnwrap(answer(ControlWire.diagonalInchesGet, [0x22, 0x00]))))
        // Not a number: NaN and infinity.
        XCTAssertNil(SettingsControl.plainFloat(try XCTUnwrap(answer(ControlWire.diagonalInchesGet, [0x22, 0x05, 0x15, 0x00, 0x00, 0xC0, 0x7F]))))
        XCTAssertNil(SettingsControl.plainFloat(try XCTUnwrap(answer(ControlWire.diagonalInchesGet, [0x22, 0x05, 0x15, 0x00, 0x00, 0x80, 0x7F]))))
        // A text where the number would be, an answer that doesn't parse, no response at all.
        XCTAssertNil(SettingsControl.plainFloat(try XCTUnwrap(answer(ControlWire.diagonalInchesGet, [0x22, 0x05, 0x12, 0x03, 0x31, 0x35, 0x34]))))
        XCTAssertNil(SettingsControl.plainFloat(try XCTUnwrap(answer(ControlWire.diagonalInchesGet, [0x22, 0x03, 0x15, 0x00, 0x00]))))
        XCTAssertNil(SettingsControl.plainFloat(try XCTUnwrap(answer(ControlWire.diagonalInchesGet, []))))
        XCTAssertNil(SettingsControl.plainFloat(A(type: 0, id: 5, result: 0, value: 154, shaped: false)))
        // The range: both ends, finite, plain.
        XCTAssertNil(SettingsControl.plainRange(nil))
        XCTAssertNil(SettingsControl.plainRange(A(type: 0, id: 5, result: 0, value: 128)), "no largest")
        XCTAssertNil(SettingsControl.plainRange(A(type: 0, id: 5, result: 0, value2: 190)), "no smallest")
        XCTAssertNil(SettingsControl.plainRange(A(type: 0, id: 5, result: 0, value: 128, value2: .nan)))
        XCTAssertNil(SettingsControl.plainRange(A(type: 0, id: 5, result: 1, value: 128, value2: 190)))
        XCTAssertNil(SettingsControl.plainRange(A(type: 0, id: 5, result: 0, value: 128, value2: 190, text: "x")))
        XCTAssertNotNil(SettingsControl.plainRange(A(type: 0, id: 5, result: 0, value: 128, value2: 190)))
    }

    func testThePictureLogTexts() {
        typealias A = ControlWire.Answer
        let show: (Double) -> String = { String(format: "%.0f in", $0) }
        XCTAssertEqual(SettingsControl.pictureText(nil, nil, show), "no answer")
        XCTAssertEqual(SettingsControl.pictureText(A(type: 0, id: 5, result: 5004), nil, show), "not read (result 5004)")
        XCTAssertEqual(SettingsControl.pictureText(A(type: 0, id: 5, result: 0), nil, show), "not a plain answer")
        XCTAssertEqual(SettingsControl.pictureText(A(type: 0, id: 5, result: 0, value: 154), 154, show), "154 in")
    }

    // MARK: The compositor's status line

    static let line2D = "[Flinger] space:1 scene:0 plane:0 percep:2 dp_in:0 fps:119_120 duty:0.90 src/read_2979/2999:1840x1152 "
        + "quad:2.91x1.82(-0.0027,-0.0143,-4.00) fov:(0.95,0.95,0.95)"
    static let line3D = "[Flinger] space:1 scene:0 plane:0 percep:2 dp_in:0 fps:119_120 duty:0.90 src/read_2979/2999:3840x1080 "
        + "quad:5.87x1.65(-0.0029,-0.0078,-4.00) fov:(0.95,0.95,0.95)"

    func testTheStatusLineIsRead() throws {
        let s = try XCTUnwrap(FovCheckPlan.flingerStatus(Self.line2D))
        XCTAssertEqual(s.scene, 0)
        XCTAssertEqual(s.percep, 2)
        XCTAssertEqual(s.fps, "119_120")
        XCTAssertEqual(s.srcWidth, 1840)
        XCTAssertEqual(s.srcHeight, 1152)
        XCTAssertEqual(s.quadWidth, 2.91)
        XCTAssertEqual(s.quadHeight, 1.82)
        XCTAssertEqual(s.centreX, -0.0027)
        XCTAssertEqual(s.centreY, -0.0143)
        XCTAssertEqual(s.centreZ, -4.00)
        XCTAssertEqual(s.fov, [0.95, 0.95, 0.95])
        // Host render's, with a prefix as the glasses' log writes it.
        let h = try XCTUnwrap(FovCheckPlan.flingerStatus("12-30 10:00:00.123 I [Flinger] space:1 scene:1 plane:0 percep:100 dp_in:0 "
            + "fps:60_120 duty:0.50 src/read_0/0:3840x1078 quad:3.09x1.74(0.0000,0.0000,-4.00) fov:(1.00,1.00,1.00)"))
        XCTAssertEqual(h.scene, 1)
        XCTAssertEqual(h.percep, 100)
        XCTAssertEqual(h.srcWidth, 3840)
        XCTAssertEqual(h.srcHeight, 1078)
        XCTAssertEqual(h.fov, [1, 1, 1])
    }

    func testAStatusLineWithFieldsMissing() throws {
        // No quad centre, no fov.
        let a = try XCTUnwrap(FovCheckPlan.flingerStatus("[Flinger] space:1 scene:0 percep:2 fps:60_60 src/read_1/2:1920x1200 quad:3.00x1.90"))
        XCTAssertEqual(a.quadWidth, 3.00)
        XCTAssertEqual(a.quadHeight, 1.90)
        XCTAssertNil(a.centreZ)
        XCTAssertNil(a.centreX)
        XCTAssertNil(a.fov)
        // Review, build 39: a scene alone isn't a status line; with a src it is, and an unusable src is left out.
        XCTAssertNil(FovCheckPlan.flingerStatus("[Flinger] space:1 scene:0"), "no src or quad: not a status line")
        XCTAssertNil(FovCheckPlan.flingerStatus("[Dove] SetGlassesSceneMode scene:1"), "a scene alone (review, build 39)")
        let b = try XCTUnwrap(FovCheckPlan.flingerStatus("[Flinger] space:1 scene:0 src/read_1/2:0x0"))
        XCTAssertEqual(b.scene, 0)
        XCTAssertNil(b.percep)
        XCTAssertNil(b.srcWidth)
        XCTAssertNil(b.quadHeight)
        XCTAssertNil(b.fov)
        // A fov of two numbers, a centre of two: not taken.
        let c = try XCTUnwrap(FovCheckPlan.flingerStatus("scene:0 quad:2.91x1.82(-0.0027,-4.00) fov:(0.95,0.95)"))
        XCTAssertEqual(c.quadHeight, 1.82)
        XCTAssertNil(c.centreZ)
        XCTAssertNil(c.fov)
        // Spaces inside the brackets, a plus sign, and negative numbers everywhere.
        let d = try XCTUnwrap(FovCheckPlan.flingerStatus("scene:0 quad:2.5x1.5( +0.1 , -0.2 , -3.5 ) fov:( -0.9, 1.0 ,1e0)"))
        XCTAssertEqual(d.centreX, 0.1)
        XCTAssertEqual(d.centreY, -0.2)
        XCTAssertEqual(d.centreZ, -3.5)
        XCTAssertEqual(d.fov, [-0.9, 1.0, 1.0])
        // A src with a zero side is not a src.
        XCTAssertNil(try XCTUnwrap(FovCheckPlan.flingerStatus("scene:0 src/read_1/2:0x1080")).srcWidth)
    }

    func testWhatIsNotAStatusLine() {
        XCTAssertNil(FovCheckPlan.flingerStatus(""))
        XCTAssertNil(FovCheckPlan.flingerStatus("garbage quad:2.91x1.82(-0.0027,-0.0143,-4.00) fov:(0.95,0.95,0.95)"), "no scene")
        XCTAssertNil(FovCheckPlan.flingerStatus("[Flinger] scene_mode changed from: 1 to 0"))
        XCTAssertNil(FovCheckPlan.flingerStatus("\u{0}\u{1}\u{FFFD}scene:"))
        let junk = FovCheckPlan.flingerStatus("scene:7 quad:axb(c,d,e) fov:(x,y,z) src/read_a/b:WxH")
        XCTAssertEqual(junk?.scene, 7)
        XCTAssertNil(junk?.quadWidth)
        XCTAssertNil(junk?.fov)
        XCTAssertNil(junk?.srcWidth)
    }

    // MARK: The model

    func testTheModelFitsTheThreeLines() throws {
        let fx = GlassesOptics.monitorFallbackFx
        // 2D 1840x1152 at 0.95: 2.91 x 1.82.
        let a = try XCTUnwrap(GlassesOptics.monitorQuad(srcWidth: 1840, srcHeight: 1152, sideBySide: false, scale: 0.95, distance: 4, fx: fx))
        XCTAssertEqual(a.quadWidth, 2.91, accuracy: 0.01)
        XCTAssertEqual(a.eyeWidth, 2.91, accuracy: 0.01)
        XCTAssertEqual(a.height, 1.82, accuracy: 0.01)
        // 3D side by side 3840x1080 at 0.95: 5.87 x 1.65, both eyes.
        let b = try XCTUnwrap(GlassesOptics.monitorQuad(srcWidth: 3840, srcHeight: 1080, sideBySide: true, scale: 0.95, distance: 4, fx: fx))
        XCTAssertEqual(b.quadWidth, 5.87, accuracy: 0.01)
        XCTAssertEqual(b.height, 1.65, accuracy: 0.01)
        XCTAssertEqual(b.fovYDeg, 23.3, accuracy: 0.05)
        // Host render 3840x1078 at 1.00: 3.09 x 1.74, one eye's width.
        let c = try XCTUnwrap(GlassesOptics.monitorQuad(srcWidth: 3840, srcHeight: 1078, sideBySide: true, scale: 1, distance: 4, fx: fx))
        XCTAssertEqual(c.eyeWidth, 3.09, accuracy: 0.01)
        XCTAssertEqual(c.height, 1.74, accuracy: 0.01)
        // At 1.00 the 3D picture is 24.5 degrees tall; the app draws 25.8.
        let full = try XCTUnwrap(GlassesOptics.monitorQuad(srcWidth: 3840, srcHeight: 1080, sideBySide: true, scale: 1, distance: 4, fx: fx))
        XCTAssertEqual(full.fovYDeg, 24.5, accuracy: 0.05)
        XCTAssertEqual(GlassesOptics.fovYDeg(diagonalDeg: GlassesOptics.oneDiagonalDeg), 25.8, accuracy: 0.05)
    }

    func testTheModelsAngleDoesNotDependOnTheDistance() throws {
        let fx = GlassesOptics.monitorFallbackFx
        let near = try XCTUnwrap(GlassesOptics.monitorQuad(srcWidth: 1840, srcHeight: 1152, sideBySide: false, scale: 0.95, distance: 2, fx: fx))
        let far = try XCTUnwrap(GlassesOptics.monitorQuad(srcWidth: 1840, srcHeight: 1152, sideBySide: false, scale: 0.95, distance: 4, fx: fx))
        XCTAssertEqual(near.fovYDeg, far.fovYDeg, accuracy: 1e-9)
        XCTAssertEqual(near.height * 2, far.height, accuracy: 1e-9)
    }

    func testTheModelRefusesWhatIsNoPicture() {
        let fx = GlassesOptics.monitorFallbackFx
        XCTAssertNil(GlassesOptics.monitorQuad(srcWidth: 0, srcHeight: 1080, sideBySide: false, scale: 1, distance: 4, fx: fx))
        XCTAssertNil(GlassesOptics.monitorQuad(srcWidth: 1920, srcHeight: -1, sideBySide: false, scale: 1, distance: 4, fx: fx))
        XCTAssertNil(GlassesOptics.monitorQuad(srcWidth: 1920, srcHeight: 1080, sideBySide: false, scale: 0, distance: 4, fx: fx))
        XCTAssertNil(GlassesOptics.monitorQuad(srcWidth: 1920, srcHeight: 1080, sideBySide: false, scale: .nan, distance: 4, fx: fx))
        XCTAssertNil(GlassesOptics.monitorQuad(srcWidth: 1920, srcHeight: 1080, sideBySide: false, scale: 1, distance: 0, fx: fx))
        XCTAssertNil(GlassesOptics.monitorQuad(srcWidth: 1920, srcHeight: 1080, sideBySide: false, scale: 1, distance: 4, fx: .infinity))
        XCTAssertNil(GlassesOptics.fovYDeg(height: 0, distance: 4))
        XCTAssertNil(GlassesOptics.fovYDeg(height: 1, distance: 0))
        XCTAssertEqual(GlassesOptics.fovYDeg(height: 1.65, distance: -4) ?? 0, 23.31, accuracy: 0.01, "the sign of z ignored")
    }

    func testTheFactoryCalibrationsFx() throws {
        let json = """
        {"IMU":{"device_1":{"imu_intrinsics":{"gyro_calib_mat":[1,0,0,0,1,0,0,0,1]}}},"display":{"k_left_display":[2486.95,2465.77,963.4,600.1],"k_right_display":[2482.02,2465.89,955.0,601.2]}}
        """
        let c = try XCTUnwrap(FactoryCalibration.parse(text: json))
        XCTAssertEqual(c.displayFx ?? 0, 2484.485, accuracy: 1e-9)
        XCTAssertTrue(c.lines.contains { $0.contains("2486.95, 2482.02; 2484.48 used by the field of view check") }, "\(c.lines)")
        let one = try XCTUnwrap(FactoryCalibration.parse(text: "{\"display\":{\"k_right_display\":[2482.02,1,2,3]}}"))
        XCTAssertEqual(one.displayFx, 2482.02)
        XCTAssertNil(FactoryCalibration.parse(text: "{\"display\":{\"k_left_display\":[2,1,2,3]}}")?.displayFx, "not believable")
        XCTAssertNil(FactoryCalibration.parse(text: "{\"display\":{\"k_left_display\":[\"2484\"]}}")?.displayFx, "not a number")
        XCTAssertNil(FactoryCalibration.parse(text: "{\"display\":{}}")?.displayFx)
    }

    // MARK: The check's log

    func context(_ r: FovCheckPlan.Readings = FovCheckPlan.Readings(diagonalInches: 154, distance: 4)) -> FovCheckPlan.Context {
        FovCheckPlan.Context(fx: GlassesOptics.monitorFallbackFx, fxFromCalibration: true, appFovYDeg: 25.8,
                             screenWidth: 3840, screenHeight: 1080, readings: r)
    }

    func testAStatusLineForTheLog() throws {
        let s = try XCTUnwrap(FovCheckPlan.flingerStatus(Self.line3D))
        let line = FovCheckPlan.line(s, elapsed: 12.34, context: context())
        XCTAssertTrue(line.hasPrefix("fov check (12.3 s): glasses src 3840x1080 (side by side), quad 5.87x1.65 at 4.00 m (-0.0029, -0.0078), "
                                     + "fov (0.95,0.95,0.95), scene 0, percep 2 → measured 23.3° tall per eye; "), line)
        XCTAssertTrue(line.contains("model 23.3° (quad 5.87x1.65) at the fov factor, 24.5° (quad 6.18x1.74) at 1.00"), line)
        XCTAssertTrue(line.contains("app draws 25.8°; screen 3840x1080, 154 in, 4.0 m"), line)
        XCTAssertTrue(line.contains("fx 2484.5;"), line)
        XCTAssertFalse(line.contains("[Flinger]"), "never the raw line")
        // The 2D line: 2.91 x 1.82 measured, the model the same.
        let flat = FovCheckPlan.line(try XCTUnwrap(FovCheckPlan.flingerStatus(Self.line2D)), elapsed: 1, context: context())
        XCTAssertTrue(flat.contains("src 1840x1152, quad 2.91x1.82"), flat)
        XCTAssertTrue(flat.contains("measured 25.6° tall per eye"), flat)
        XCTAssertTrue(flat.contains("model 25.7° (quad 2.91x1.82) at the fov factor"), flat)
        // With nothing but the scene, and nothing read.
        var none = context(FovCheckPlan.Readings())
        none.fxFromCalibration = false
        none.screenWidth = 0
        let bare = FovCheckPlan.line(try XCTUnwrap(FovCheckPlan.flingerStatus("scene:0 src/read_1/2:0x0")), elapsed: 0, context: none)
        XCTAssertTrue(bare.contains("src not given, quad not given, fov not given"), bare)
        XCTAssertTrue(bare.contains("measured: not known"), bare)
        XCTAssertTrue(bare.contains("no model (no src)"), bare)
        XCTAssertTrue(bare.contains("not read from the glasses"), bare)
        XCTAssertTrue(bare.contains("screen not connected, diagonal not read, distance not read"), bare)
        // No centre: the angle from 10400's distance, said so.
        let noZ = FovCheckPlan.line(try XCTUnwrap(FovCheckPlan.flingerStatus("scene:0 src/read_1/1:3840x1080 quad:5.87x1.65")),
                                    elapsed: 0, context: context())
        XCTAssertTrue(noZ.contains("measured 23.3° tall per eye (at 10400's distance)"), noZ)
        XCTAssertTrue(noZ.contains("model 24.5°"), "no fov factor: the model at 1.00 only; " + noZ)
    }

    func testTheLogSaysEachChangeOnce() {
        var log = FovCheckLog(start: 100)
        let c = context()
        XCTAssertEqual(log.take(Self.line2D, now: 101, context: c).count, 1, "the first")
        XCTAssertEqual(log.take(Self.line2D, now: 109, context: c).count, 0, "the same again")
        XCTAssertEqual(log.take(Self.line2D.replacingOccurrences(of: "fps:119_120", with: "fps:118_120"), now: 110, context: c).count, 0,
                       "the frames coming in don't count")
        XCTAssertEqual(log.take(Self.line2D.replacingOccurrences(of: "-0.0027", with: "-0.0031"), now: 111, context: c).count, 0,
                       "nor the centre's x")
        XCTAssertEqual(log.take("[Flinger] scene_mode changed from: 0 to 1", now: 112, context: c).count, 0, "not a status line")
        XCTAssertEqual(log.take("random words", now: 112, context: c).count, 0)
        XCTAssertEqual(log.take(Self.line3D, now: 117, context: c).count, 1, "3D: src and quad")
        XCTAssertEqual(log.take(Self.line3D.replacingOccurrences(of: "fov:(0.95,0.95,0.95)", with: "fov:(1.00,1.00,1.00)"), now: 118,
                                context: c).count, 1, "the fov factor")
        XCTAssertEqual(log.take(Self.line3D.replacingOccurrences(of: "-4.00)", with: "-3.00)"), now: 119, context: c).count, 1, "the distance")
        XCTAssertEqual(log.take(Self.line3D.replacingOccurrences(of: "percep:2", with: "percep:100"), now: 120, context: c).count, 1, "the tracker")
        XCTAssertEqual(log.statusLines, 8)
        XCTAssertEqual(log.statusChanges, 4)
        XCTAssertEqual(log.statusLogged, 5)
        // Readings: the first, then each change.
        let r = FovCheckPlan.Readings(diagonalInches: 154, size: 0.95, distance: 4, spaceMode: 0, ultrawide: 0, stereo: 1)
        let first = log.readings(r, now: 100.5)
        XCTAssertEqual(first, ["fov check (0.5 s): the glasses read at the start: diagonal 154 in (10425), size factor 0.95 (10397), "
                               + "distance 4.0 m (10400), space mode 0 (10421), Ultrawide 0 (10277), 3D 1 (10273)"])
        XCTAssertEqual(log.readings(r, now: 103.5), [])
        var bigger = r
        bigger.diagonalInches = 190
        XCTAssertEqual(log.readings(bigger, now: 106.5).first?.hasPrefix("fov check (6.5 s): the glasses read now: diagonal 190 in"), true)
        var refused = bigger
        refused.diagonalInches = nil
        XCTAssertTrue(log.readings(refused, now: 109.5).first?.contains("diagonal not read (10425)") ?? false)
        XCTAssertEqual(log.settingChanges, 2)
        XCTAssertEqual(log.summary(now: 160, why: "the 60 s ended"),
                       "fov check: done after 60.0 s (the 60 s ended): 8 status lines from the glasses, 4 changes among them (5 logged); "
                       + "2 changes in what the control link read")
    }

    func testTheLogIsCapped() {
        var log = FovCheckLog(start: 0)
        var lines = 0
        for i in 0..<200 {
            lines += log.take("scene:0 quad:\(i).00x1.00(0,0,-4.00)", now: Double(i), context: context()).count
            var r = FovCheckPlan.Readings()
            r.diagonalInches = Double(i)
            lines += log.readings(r, now: Double(i)).count
        }
        XCTAssertEqual(lines, FovCheckPlan.maxStatusLines + FovCheckPlan.maxReadingLines)
        XCTAssertEqual(log.statusChanges, 199, "still counted")
        XCTAssertEqual(log.settingChanges, 199)
    }

    // MARK: Host render pauses

    func testHostRenderPausesForTheCheck() {
        var c = HostRenderLivePlan.Conditions()
        c.switchOn = true
        c.oneFamily = true
        c.linkUp = true
        c.sensorStreaming = true
        c.screenConnected = true
        c.screenWidth = 3840
        c.screenHeight = 1080
        c.ultrawide = 0
        XCTAssertNil(HostRenderLivePlan.block(c))
        c.fovCheck = true
        XCTAssertEqual(HostRenderLivePlan.block(c), .fovCheck)
        XCTAssertEqual(HostRenderLivePlan.status(.fovCheck).text, "Paused for the field of view check")
        XCTAssertEqual(HostRenderLivePlan.Block.fovCheck.reason, "the field of view check runs")
        c.foreground = false
        XCTAssertEqual(HostRenderLivePlan.block(c), .fovCheck, "right after the test")
        c.testRunning = true
        XCTAssertEqual(HostRenderLivePlan.block(c), .testRunning, "the test first")
        c.switchOn = false
        XCTAssertEqual(HostRenderLivePlan.block(c), .switchOff)
        // A run under way stops for it, and starts again after it.
        var m = HostRenderLivePlan.Machine()
        var d = c
        d.switchOn = true
        d.testRunning = false
        d.foreground = true
        d.fovCheck = false
        XCTAssertEqual(m.update(d, now: 0), .start)
        m.began()
        d.fovCheck = true
        XCTAssertEqual(m.update(d, now: 1), .stop("the field of view check runs"))
        m.stopped(now: 2)
        XCTAssertEqual(m.update(d, now: 3), .none)
        XCTAssertEqual(m.status.text, "Paused for the field of view check")
        d.fovCheck = false
        XCTAssertEqual(m.update(d, now: 4), .start)
    }
}
