import XCTest
@testable import PocketXRCore

/// Build 40: the glasses' own picture in their normal (monitor) mode, as measured with the field of view check on a 1S
/// (docs/FIELD-OF-VIEW.md), and the reference diagonal derived from the menu's readings.
final class Build40Tests: XCTestCase {
    /// The 1S's fx from its factory calibration, as the check logged it.
    let fx = 2484.49

    private func fov(_ w: Int, _ h: Int, _ s: Double, fx: Double? = 2484.49, ref: Double? = 154) -> Double? {
        GlassesOptics.monitorFovYDeg(screenWidth: w, screenHeight: h, sizeFactor: s, fx: fx, refDiagonalInches: ref)
    }

    // MARK: The measurements

    func testThreeDSideBySideAtEverySizeFactor() throws {
        // 3840x1080, each eye 16:9: width limited.
        for (s, measured) in [(0.80, 19.7), (0.90, 22.1), (0.95, 23.3), (1.00, 24.5), (1.30, 31.5)] {
            let got = try XCTUnwrap(fov(3840, 1080, s))
            XCTAssertEqual(got, measured, accuracy: 0.1, "3D at size factor \(s)")
        }
    }

    /// 3D at size factor 1.00 measured 24.5 at 1 to 10 m. What this shows: with the reference each distance's whole
    /// inches give (38 in at 1 m is 152, a few inches out), the rule still gives 24.5, because 3D 16:9 is width limited
    /// for any reference of about 140 in or more (its height limit only takes over below). It doesn't show anything
    /// about the distance itself, which the rule doesn't take.
    func testThreeDStaysWidthLimitedForTheReferencesTheDistancesGive() throws {
        for d in [1.0, 2.0, 4.0, 10.0] {
            let inches = (154 * d / 4).rounded(.down)
            let ref = try XCTUnwrap(GlassesOptics.monitorReference(inches: inches, sizeFactor: 1, distance: d))
            XCTAssertGreaterThanOrEqual(ref.inches, 140)
            let got = try XCTUnwrap(fov(3840, 1080, 1, ref: ref.inches))
            XCTAssertEqual(got, 24.5, accuracy: 0.1, "3D at \(d) m")
        }
        // Where the height limit takes over: about 139.6 in at fx 2484.49.
        let widthLimited = try XCTUnwrap(fov(3840, 1080, 1, ref: 154))
        XCTAssertEqual(try XCTUnwrap(fov(3840, 1080, 1, ref: 140)), widthLimited, accuracy: 1e-9)
        XCTAssertLessThan(try XCTUnwrap(fov(3840, 1080, 1, ref: 139)), widthLimited)
    }

    func testTwoDAtEverySizeFactor() throws {
        // 1920x1200, 16:10: height limited (Href / 8 = 0.2397 under tanW / A = 0.2415).
        for (s, measured) in [(0.80, 21.7), (0.90, 24.4), (0.95, 25.6), (1.00, 27.0)] {
            let got = try XCTUnwrap(fov(1920, 1200, s))
            XCTAssertEqual(got, measured, accuracy: 0.1, "2D at size factor \(s)")
        }
    }

    func testTheLimits() {
        let tanW = 960 / fx
        XCTAssertEqual(tanW / (16.0 / 9), 0.2173, accuracy: 0.0001)
        XCTAssertEqual(GlassesOptics.referenceTanY(154), 0.2397, accuracy: 0.0001)
        // At size factor 1.00 each limit alone.
        XCTAssertEqual(fov(3840, 1080, 1)!, 2 * atan(tanW / (16.0 / 9)) * 180 / .pi, accuracy: 1e-9)
        XCTAssertEqual(fov(1920, 1200, 1)!, 2 * atan(GlassesOptics.referenceTanY(154)) * 180 / .pi, accuracy: 1e-9)
        // 2D at 1 m the size factor reads 3.80. The rule's extrapolation, not a measurement: the angle the glasses'
        // quad gave there was not checked (the 2D angles measured are at 0.80 to 1.00, at 4 m).
        XCTAssertEqual(fov(1920, 1200, 3.8)!, 2 * atan(3.8 * GlassesOptics.referenceTanY(154)) * 180 / .pi, accuracy: 1e-9)
        // 2D 16:9 (1920x1080) is width limited, as 3D's eyes are.
        XCTAssertEqual(fov(1920, 1080, 1)!, fov(3840, 1080, 1)!, accuracy: 1e-9)
        // A 21:9 ultrawide is one picture, not two.
        XCTAssertEqual(fov(2560, 1080, 1)!, 2 * atan(tanW / (2560.0 / 1080)) * 180 / .pi, accuracy: 1e-9)
    }

    // MARK: The fallbacks

    func testFxFallsBackToTheHostRenderTangent() throws {
        let one = 2 * atan(GlassesOptics.oneHostRenderTanX / (16.0 / 9)) * 180 / .pi
        for bad in [nil, 0, -2484, 499, 20001, .nan, .infinity] as [Double?] {
            XCTAssertEqual(try XCTUnwrap(fov(3840, 1080, 1, fx: bad)), one, accuracy: 1e-9, "fx \(String(describing: bad))")
        }
        // The ends of the range are believed: at 20000 the width limits, at 500 the reference's height does.
        XCTAssertEqual(try XCTUnwrap(fov(3840, 1080, 1, fx: 20000)), 2 * atan(0.048 / (16.0 / 9)) * 180 / .pi, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(fov(3840, 1080, 1, fx: 500)), 2 * atan(GlassesOptics.referenceTanY(154)) * 180 / .pi, accuracy: 1e-9)
    }

    func testNoReferenceOnlyWhenWidthLimitedAnyway() throws {
        for bad in [nil, 79, 401, 0, -154, .nan, .infinity] as [Double?] {
            // 3D 16:9: width limited against the 1S's 154, so no reference is needed.
            XCTAssertEqual(try XCTUnwrap(fov(3840, 1080, 0.95, ref: bad)), try XCTUnwrap(fov(3840, 1080, 0.95)), accuracy: 1e-9)
            // 2D 16:10: height limited, so without a believable reference there is no answer (the caller falls back).
            XCTAssertNil(fov(1920, 1200, 0.95, ref: bad), "ref \(String(describing: bad))")
        }
        // A believable reference small enough to limit even 16:9.
        let small = try XCTUnwrap(fov(3840, 1080, 1, ref: 100))
        XCTAssertEqual(small, 2 * atan(GlassesOptics.referenceTanY(100)) * 180 / .pi, accuracy: 1e-9)
        XCTAssertLessThan(small, 24.5)
        // The ends of the range are believed.
        XCTAssertNotNil(fov(1920, 1200, 1, ref: 80))
        XCTAssertNotNil(fov(1920, 1200, 1, ref: 400))
    }

    func testGarbage() {
        for s in [0, 0.09, 6.01, -1, .nan, .infinity, -.infinity] {
            XCTAssertNil(fov(3840, 1080, s), "size factor \(s)")
        }
        XCTAssertNotNil(fov(3840, 1080, 0.1))
        XCTAssertNotNil(fov(3840, 1080, 6))
        XCTAssertNil(fov(0, 1080, 1))
        XCTAssertNil(fov(3840, 0, 1))
        XCTAssertNil(fov(-3840, 1080, 1))
        XCTAssertNil(fov(3840, -1080, 1))
        for s in [0.1, 1, 3.8, 6] {
            let v = fov(3840, 1080, s)!
            XCTAssertTrue(v.isFinite && v > 0 && v < 180)
        }
    }

    // MARK: The reference diagonal

    func testReferenceFromReadings() throws {
        // 3D at 1 m: 38 in at 1.00 → 152; 2D at 1 m: 146 in at 3.80 → 153.7; 4 m and 10 m at 1.00 → 154.
        XCTAssertEqual(try XCTUnwrap(GlassesOptics.monitorReference(inches: 38, sizeFactor: 1, distance: 1)).inches, 152, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(GlassesOptics.monitorReference(inches: 146, sizeFactor: 3.8, distance: 1)).inches, 153.68, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(GlassesOptics.monitorReference(inches: 146, sizeFactor: 0.38, distance: 10)).inches, 153.68, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(GlassesOptics.monitorReference(inches: 154, sizeFactor: 1, distance: 4)).inches, 154, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(GlassesOptics.monitorReference(inches: 385, sizeFactor: 1, distance: 10)).inches, 154, accuracy: 1e-9)
        // Its range: 37.5 to 39 in, times 4.
        let r = try XCTUnwrap(GlassesOptics.monitorReference(inches: 38, sizeFactor: 1, distance: 1))
        XCTAssertEqual(r.low, 150, accuracy: 1e-9)
        XCTAssertEqual(r.high, 156, accuracy: 1e-9)
        XCTAssertEqual(r.readInches, 38)
    }

    func testReferenceGarbage() {
        XCTAssertNil(GlassesOptics.monitorReference(inches: nil, sizeFactor: 1, distance: 4))
        XCTAssertNil(GlassesOptics.monitorReference(inches: 154, sizeFactor: nil, distance: 4))
        XCTAssertNil(GlassesOptics.monitorReference(inches: 154, sizeFactor: 1, distance: nil))
        for bad in [0, -1, .nan, .infinity] as [Double] {
            XCTAssertNil(GlassesOptics.monitorReference(inches: bad, sizeFactor: 1, distance: 4))
            XCTAssertNil(GlassesOptics.monitorReference(inches: 154, sizeFactor: bad, distance: 4))
            XCTAssertNil(GlassesOptics.monitorReference(inches: 154, sizeFactor: 1, distance: bad))
        }
        XCTAssertNil(GlassesOptics.monitorReference(inches: 154, sizeFactor: 7, distance: 4), "size factor out of range")
        // Outside 80 to 400 once derived (a reading taken mid-change: 385 in with 1 m).
        XCTAssertNil(GlassesOptics.monitorReference(inches: 385, sizeFactor: 1, distance: 1))
        XCTAssertNil(GlassesOptics.monitorReference(inches: 19, sizeFactor: 1, distance: 1))
    }

    /// One read, nothing pending before it: the reference kept after it.
    private func keep(_ kept: GlassesOptics.MonitorReference?, _ new: GlassesOptics.MonitorReference?) -> GlassesOptics.MonitorReference? {
        GlassesOptics.monitorReference(keeping: kept, pending: nil, new: new).kept
    }

    func testTheMorePreciseReferenceIsKept() throws {
        let at1 = GlassesOptics.monitorReference(inches: 38, sizeFactor: 1, distance: 1)
        let at4 = GlassesOptics.monitorReference(inches: 154, sizeFactor: 1, distance: 4)
        let at10 = GlassesOptics.monitorReference(inches: 385, sizeFactor: 1, distance: 10)
        let twoD = GlassesOptics.monitorReference(inches: 146, sizeFactor: 3.8, distance: 1)
        // Nothing kept: the new one; nothing new: the kept one.
        XCTAssertEqual(keep(nil, at1), at1)
        XCTAssertEqual(keep(at4, nil), at4)
        XCTAssertNil(keep(nil, nil))
        // 1 m after 4 m agrees within its rounding: 154 stays. 10 m after 4 m: agrees, from more inches: taken.
        XCTAssertEqual(keep(at4, at1), at4)
        XCTAssertEqual(keep(at4, at10), at10)
        XCTAssertEqual(keep(at10, at4), at10)
        // 2D's 153.7 (from 146 in) gives way to 154 (from 154 in) at once, and 154 stays after it.
        XCTAssertEqual(keep(twoD, at4), at4)
        XCTAssertEqual(keep(at4, twoD), at4)
        // 4 m after 1 m: 152 is outside 4 m's range, so they disagree: replaced only when the next read agrees with it.
        let once = GlassesOptics.monitorReference(keeping: at1, pending: nil, new: at4)
        XCTAssertEqual(once.kept, at1)
        XCTAssertEqual(once.pending, at4)
        let twice = GlassesOptics.monitorReference(keeping: once.kept, pending: once.pending, new: at4)
        XCTAssertEqual(twice.kept, at4)
        XCTAssertNil(twice.pending)
        // With the kept reference, 2D at 1.00 is drawn as measured; with 1 m's 152 alone it would be out.
        let kept = try XCTUnwrap(keep(at4, at1))
        XCTAssertEqual(try XCTUnwrap(fov(1920, 1200, 1, ref: kept.inches)), 27.0, accuracy: 0.1)
        XCTAssertGreaterThan(abs(try XCTUnwrap(fov(1920, 1200, 1, ref: at1!.inches)) - 27.0), 0.1)
    }

    /// Build 40, review: a read caught while the wearer changed the menu from 3 m to 4 m mixes 3 m's 115 in with 4 m's
    /// distance (115 in at size factor 1.00 and 4 m: a 115 in reference): alone it leaves the kept 154; the same twice
    /// replaces it.
    func testAMixedReadReplacesOnlyWhenConfirmed() throws {
        let at4 = try XCTUnwrap(GlassesOptics.monitorReference(inches: 154, sizeFactor: 1, distance: 4))
        let mixed = try XCTUnwrap(GlassesOptics.monitorReference(inches: 115, sizeFactor: 1, distance: 4))
        let once = GlassesOptics.monitorReference(keeping: at4, pending: nil, new: mixed)
        XCTAssertEqual(once.kept, at4, "kept 154 stays")
        XCTAssertEqual(once.pending, mixed)
        // The next read, the menu settled at 4 m (154 in): agrees with the kept one, and the pending one is dropped.
        let settled = GlassesOptics.monitorReference(keeping: once.kept, pending: once.pending, new: at4)
        XCTAssertEqual(settled.kept, at4)
        XCTAssertNil(settled.pending)
        // Or the same mixed read again: confirmed, replaced.
        let twice = GlassesOptics.monitorReference(keeping: once.kept, pending: once.pending, new: mixed)
        XCTAssertEqual(twice.kept, mixed)
        XCTAssertNil(twice.pending)
        // Two disagreeing reads that disagree with each other too: neither replaces; the later waits.
        let other = try XCTUnwrap(GlassesOptics.monitorReference(inches: 200, sizeFactor: 1, distance: 4))
        let apart = GlassesOptics.monitorReference(keeping: once.kept, pending: once.pending, new: other)
        XCTAssertEqual(apart.kept, at4)
        XCTAssertEqual(apart.pending, other)
        // A read that gives no reference between breaks the run.
        let broken = GlassesOptics.monitorReference(keeping: once.kept, pending: once.pending, new: nil)
        XCTAssertEqual(broken.kept, at4)
        XCTAssertNil(broken.pending)
        XCTAssertEqual(GlassesOptics.monitorReference(keeping: broken.kept, pending: broken.pending, new: mixed).kept, at4)
    }

    // MARK: Nothing new is sent

    func testOnlyReadsAndTheForbiddenStayRefused() {
        // Build 40's reads: the picture's three, and Ultrawide and 3D (keepPictureRead).
        for type in [ControlWire.diagonalInchesGet, ControlWire.sizeGet, ControlWire.distanceGet, ControlWire.ultrawideGet,
                     ControlWire.stereoGet] {
            XCTAssertTrue(ControlWire.sendable.contains(type))
            XCTAssertFalse(ControlWire.sets.contains(type), "read only")
        }
        XCTAssertEqual(ControlWire.forbidden, [10079, 10110, 10112, 10325, 10326, 10327, 10328])
        // Build 40, third review: the exact set, as build 39 left it: nothing added.
        XCTAssertEqual(ControlWire.sendable, [
            ControlWire.heartbeat, ControlWire.stereoGet, ControlWire.stereoSet, ControlWire.ultrawideGet,
            ControlWire.ultrawideSet, ControlWire.sizeRange, ControlWire.sizeGet, ControlWire.sizeSet, ControlWire.anchorGet,
            ControlWire.anchorSet, ControlWire.serialGet, ControlWire.recenter, ControlWire.spaceModeGet,
            ControlWire.spaceMode, ControlWire.sceneMode, ControlWire.netLog, ControlWire.distanceGet,
            ControlWire.displayModeGet, ControlWire.boostGet, ControlWire.boostSet, ControlWire.calibrationGet,
            ControlWire.diagonalInchesGet, ControlWire.diagonalRangeGet,
            // Build 42, the Eye video probe.
            ControlWire.eyeVideoStart, ControlWire.eyeVideoStop,
        ])
        XCTAssertTrue(ControlWire.sendable.isDisjoint(with: ControlWire.forbidden))
        XCTAssertThrowsError(try ControlWire.rpc(10079, 0x8000_0001), "EDID stays refused")
    }

    func testTheStateForgetsTheReference() {
        var s = SettingsControl.State()
        s.oneReference = GlassesOptics.monitorReference(inches: 154, sizeFactor: 1, distance: 4)
        XCTAssertTrue(s.pictureKnown)
        s.forgetPicture()
        XCTAssertNil(s.oneReference)
        XCTAssertFalse(s.pictureKnown)
    }

    func testTheStateKeepsCountingReadings() {
        var s = SettingsControl.State()
        XCTAssertEqual(s.pictureReads, 0)
        s.pictureReads = 3
        s.oneSize = 1
        s.forgetPicture()
        XCTAssertEqual(s.pictureReads, 3, "a new link doesn't count back: the app compares against a number it was given")
        XCTAssertFalse(s.pictureKnown)
    }

    func testWhatGivesUpAReadForTheLink() {
        func answer(result: Int = 0, value: Double? = 1, shaped: Bool = true) -> ControlWire.Answer {
            ControlWire.Answer(type: 0, id: 0, result: result, value: value, value2: nil, text: nil, shaped: shaped)
        }
        for type in [ControlWire.diagonalInchesGet, ControlWire.sizeGet, ControlWire.distanceGet, ControlWire.ultrawideGet,
                     ControlWire.stereoGet, ControlWire.spaceModeGet] {
            XCTAssertTrue(SettingsControl.pictureRefusal(type, answer(result: 3)), "refused: \(type)")
            XCTAssertFalse(SettingsControl.pictureRefusal(type, answer()), "plain: \(type)")
            XCTAssertFalse(SettingsControl.pictureRefusal(type, answer(value: nil)), "empty (a 0): \(type)")
        }
        // Another shape: never a number for the floats; a flag's 0 needs no value.
        for type in [ControlWire.diagonalInchesGet, ControlWire.sizeGet, ControlWire.distanceGet] {
            XCTAssertTrue(SettingsControl.pictureRefusal(type, answer(shaped: false)))
        }
        for type in [ControlWire.ultrawideGet, ControlWire.stereoGet, ControlWire.spaceModeGet] {
            XCTAssertFalse(SettingsControl.pictureRefusal(type, answer(shaped: false)))
        }
    }

    // MARK: Build 40: which field of view the Space is drawn with (SpaceFov.decide)

    private let published = GlassesOptics.fovYDeg(diagonalDeg: GlassesOptics.oneDiagonalDeg)
    private let sbs = SpaceFov.Screen(width: 3840, height: 1080)
    private let flat = SpaceFov.Screen(width: 1920, height: 1200)

    private func decide(pick: String = "one", oneFamily: Bool = true, size: Double? = 1, ultrawide: Int? = 0,
                        screen: SpaceFov.Screen? = nil, fx: Double? = 2484.49, ref: Double? = 154,
                        stereo: Int? = nil, previous: SpaceFov.Decision? = nil, fresh: Bool = true,
                        sizeRefused: Bool = false) -> SpaceFov.Outcome {
        SpaceFov.decide(pick: pick, oneFamily: oneFamily, publishedDeg: published, oneSize: size, ultrawide: ultrawide,
                        screen: screen, fx: fx, referenceInches: ref, stereo: stereo, previous: previous, fresh: fresh,
                        sizeRefused: sizeRefused)
    }

    private func measured(_ deg: Double, _ screen: SpaceFov.Screen, pick: String = "one") -> SpaceFov.Decision {
        SpaceFov.Decision(deg: deg, measured: true, screen: screen, pick: pick)
    }

    func testDecideMeasures() throws {
        let threeD = decide(screen: sbs, stereo: 1)
        XCTAssertTrue(threeD.measured)
        XCTAssertEqual(threeD.deg, 24.5, accuracy: 0.1)
        XCTAssertEqual(threeD.decision, SpaceFov.Decision(deg: threeD.deg, measured: true, screen: sbs, pick: "one"))
        XCTAssertEqual(threeD.log, ": the glasses' size factor 1.00, 3D side by side 3840x1080 (fx 2484.5, reference 154.0 in)")
        let twoD = decide(screen: flat, stereo: 0)
        XCTAssertTrue(twoD.measured)
        XCTAssertEqual(twoD.deg, 27.0, accuracy: 0.1)
        XCTAssertEqual(twoD.log, ": size factor 1.00 (the glasses' 1.00 not followed in 2D), 2D 1920x1200 (fx 2484.5, reference 154.0 in)")
        // 3D not read: no check of it.
        XCTAssertTrue(decide(screen: sbs, stereo: nil).measured)
        // A value of 3D other than 0 or 1 isn't taken as either.
        XCTAssertTrue(decide(screen: sbs, stereo: 2).measured)
    }

    /// Build 41 (the wearer's choice): in 2D the window grows and shrinks with the glasses' size and distance, as in
    /// build 39: the angle stays the 2D picture's at size factor 1.00 whatever the size factor reads. 3D still follows it.
    func testTwoDDoesNotFollowTheSizeFactorButThreeDDoes() {
        for s in [0.38, 0.8, 1.3, 3.8, 5.2] {
            let twoD = decide(size: s, screen: flat, stereo: 0)
            XCTAssertTrue(twoD.measured)
            XCTAssertEqual(twoD.deg, 27.0, accuracy: 0.1, "2D at size factor \(s)")
            XCTAssertTrue(twoD.log.contains("not followed in 2D"))
        }
        // A 2D size factor outside the believable range (or not a number) isn't used, so the angle is still measured.
        for s in [0.01, 9.0, Double.nan] {
            let twoD = decide(size: s, screen: flat, stereo: 0)
            XCTAssertTrue(twoD.measured, "2D at size factor \(s)")
            XCTAssertEqual(twoD.deg, 27.0, accuracy: 0.1)
        }
        for (s, want) in [(0.8, 19.7), (1.3, 31.5)] {
            XCTAssertEqual(decide(size: s, screen: sbs, stereo: 1).deg, want, accuracy: 0.1, "3D at size factor \(s)")
        }
    }

    func testDecideLogsFxOnlyWhenUsedAndTheReferenceAsItIs() {
        for bad in [nil, 499, .nan] as [Double?] {
            let out = decide(screen: sbs, fx: bad)
            XCTAssertTrue(out.measured)
            XCTAssertEqual(out.deg, 2 * atan(GlassesOptics.oneHostRenderTanX / (16.0 / 9)) * 180 / .pi, accuracy: 1e-9)
            XCTAssertTrue(out.log.contains("fx not used; the 1S tangent used"), out.log)
            XCTAssertFalse(out.log.contains("fx 4"), out.log)
        }
        XCTAssertTrue(decide(screen: sbs, ref: nil).log.hasSuffix("(fx 2484.5, reference not read)"))
        let outside = decide(screen: sbs, ref: 450)
        XCTAssertTrue(outside.measured, "3D is width limited anyway")
        XCTAssertTrue(outside.log.hasSuffix("(fx 2484.5, reference read as 450 in, outside 80 to 400 in, not used)"), outside.log)
    }

    func testDecidePublishedForOtherPicks() {
        let aura = decide(pick: "aura", oneFamily: false, screen: sbs, previous: measured(24.5, sbs))
        XCTAssertFalse(aura.measured)
        XCTAssertEqual(aura.deg, published)
        XCTAssertEqual(aura.log, ", for the aura")
        for pick in ["onepro", "oneproplus"] {
            let out = decide(pick: pick, screen: sbs, previous: measured(24.5, sbs, pick: pick))
            XCTAssertFalse(out.measured)
            XCTAssertEqual(out.deg, published)
            XCTAssertEqual(out.log, ", for the \(pick) (published; not measured on this model)")
            XCTAssertEqual(out.decision.pick, pick)
        }
    }

    /// Build 40, third review: no screen holds the last measured angle (only the phone's preview draws then), so the
    /// first glasses screen keeps it; with nothing measured before, the published figure.
    func testDecideHoldsWithNoScreen() {
        let before = measured(24.5, sbs)
        let out = decide(size: nil, screen: nil, previous: before)
        XCTAssertEqual(out.decision, before)
        XCTAssertEqual(out.log, ", for the one (the last measured angle held; no glasses screen)")
        // The screen back as it was, not read yet: still held.
        XCTAssertEqual(decide(size: nil, screen: sbs, previous: out.decision, fresh: false).decision, before)
        let none = decide(size: nil, screen: nil, previous: nil)
        XCTAssertFalse(none.measured)
        XCTAssertEqual(none.log, ", for the one (published; no glasses screen)")
        XCTAssertFalse(decide(screen: SpaceFov.Screen(width: 0, height: 1080), previous: nil).measured)
        XCTAssertFalse(decide(size: nil, screen: nil, previous: measured(24.5, sbs, pick: "onepro")).measured)
    }

    /// Build 40, third review: a refused size factor gives the published figure, not a hold for the whole link.
    func testDecidePublishedWhenTheSizeFactorIsRefused() {
        let out = decide(size: nil, screen: sbs, previous: measured(24.5, sbs), sizeRefused: true)
        XCTAssertFalse(out.measured)
        XCTAssertEqual(out.log, ", for the one (published; the size factor refused on this link)")
        // Fourth review: nor held while waiting for a reading after a screen change.
        XCTAssertFalse(decide(size: nil, screen: sbs, previous: measured(24.5, sbs), fresh: false, sizeRefused: true).measured)
    }

    func testDecidePublishedInUltrawide() {
        for u in [1, 2, -1] {
            let out = decide(ultrawide: u, screen: sbs, previous: measured(24.5, sbs))
            XCTAssertFalse(out.measured)
            XCTAssertEqual(out.log, ", for the one (published; Ultrawide on)")
        }
    }

    func testDecideHoldsOverANewLink() {
        let before = measured(24.5, sbs)
        // The size factor or Ultrawide not read yet: the last measured angle held, for the same pick and screen.
        for (size, ultrawide, why) in [(nil, 0, "size factor not read yet"), (1.0, nil, "Ultrawide not read yet"),
                                       (nil, nil, "size factor not read yet")] as [(Double?, Int?, String)] {
            let held = decide(size: size, ultrawide: ultrawide, screen: sbs, previous: before)
            XCTAssertEqual(held.decision, before)
            XCTAssertEqual(held.log, ", for the one (the last measured angle held; \(why))")
            // Held again from the held one.
            XCTAssertEqual(decide(size: size, ultrawide: ultrawide, screen: sbs, previous: held.decision).decision, before)
            // Not for another screen size, another pick, or nothing measured before.
            XCTAssertFalse(decide(size: size, ultrawide: ultrawide, screen: flat, previous: before).measured)
            XCTAssertEqual(decide(size: size, ultrawide: ultrawide, screen: flat, previous: before).log,
                           ", for the one (published; \(why))")
            XCTAssertFalse(decide(size: size, ultrawide: ultrawide, screen: sbs, previous: measured(24.5, sbs, pick: "onepro")).measured)
            let wasPublished = SpaceFov.Decision(deg: published, measured: false, screen: sbs, pick: "one")
            XCTAssertFalse(decide(size: size, ultrawide: ultrawide, screen: sbs, previous: wasPublished).measured)
            XCTAssertFalse(decide(size: size, ultrawide: ultrawide, screen: sbs, previous: nil).measured)
        }
    }

    func testDecideHoldsUntilAReadingAfterTheScreenChange() {
        // A 2D screen of another size (16:10 to 16:9): the size factor in hand may be from before the change, so the
        // angle is held until a reading after it.
        let flat169 = SpaceFov.Screen(width: 1920, height: 1080)
        let before = measured(27.0, flat)
        let held = decide(size: 1, screen: flat169, previous: before, fresh: false)
        XCTAssertEqual(held.decision, before)
        XCTAssertEqual(held.log, ", for the one (the last measured angle held; waiting for a reading after the screen change)")
        // Build 40, third review: across 3D and 2D the size factor belongs to each mode (2D at 1 m reads 3.80, an
        // angle of 84.7 degrees), so the other mode's angle isn't held: the published figure until a reading.
        let across = decide(size: 1, screen: flat, previous: measured(24.5, sbs), fresh: false)
        XCTAssertFalse(across.measured)
        XCTAssertEqual(across.deg, published)
        XCTAssertEqual(across.log, ", for the one (published; waiting for a reading after the screen change)")
        XCTAssertEqual(decide(size: 3.8, screen: sbs, previous: measured(84.7, flat), fresh: false).deg, published)
        // Nothing measured before: the published figure meanwhile.
        let none = decide(size: 1, screen: flat, previous: nil, fresh: false)
        XCTAssertFalse(none.measured)
        XCTAssertEqual(none.deg, published)
        XCTAssertEqual(none.log, ", for the one (published; waiting for a reading after the screen change)")
        XCTAssertFalse(decide(size: 1, screen: flat, previous: measured(27.0, flat169, pick: "onepro"), fresh: false).measured)
        // Fresh: measured for the new screen.
        let after = decide(size: 1, screen: flat, previous: measured(24.5, sbs), fresh: true)
        XCTAssertTrue(after.measured)
        XCTAssertEqual(after.deg, 27.0, accuracy: 0.1)
        XCTAssertEqual(after.decision.screen, flat)
    }

    func testDecideHoldsWhileTheGlassesThreeDDisagreesWithTheScreen() {
        // Held when the last angle was for a screen of this shape (the screen already switched back, say).
        let before = measured(27.0, flat)
        let a = decide(size: 1, screen: flat, stereo: 1, previous: before)
        XCTAssertEqual(a.decision, before)
        XCTAssertEqual(a.log, ", for the one (the last measured angle held; the glasses read 3D but the screen is 1920x1200)")
        let b = decide(size: 3.8, screen: sbs, stereo: 0, previous: measured(24.5, sbs))
        XCTAssertEqual(b.deg, 24.5)
        XCTAssertTrue(b.log.hasSuffix("the glasses read 2D but the screen is 3840x1080)"), b.log)
        // The other shape's angle isn't held (third review).
        XCTAssertFalse(decide(size: 1, screen: flat, stereo: 1, previous: measured(24.5, sbs)).measured)
        let none = decide(size: 1, screen: flat, stereo: 1, previous: nil)
        XCTAssertFalse(none.measured)
        XCTAssertEqual(none.deg, published)
        XCTAssertTrue(decide(size: 1, screen: flat, stereo: 0, previous: measured(24.5, sbs)).measured)
    }

    func testDecidePublishedWhenTheRuleHasNoAnswer() {
        let notBelieved = decide(size: 7, screen: sbs, previous: measured(24.5, sbs))
        XCTAssertFalse(notBelieved.measured)
        XCTAssertEqual(notBelieved.log, ", for the one (published; size factor 7.00 not believed)")
        let noRef = decide(size: 0.95, screen: flat, ref: nil)
        XCTAssertFalse(noRef.measured)
        XCTAssertEqual(noRef.log, ", for the one (published; size factor 0.95, but at 1920x1200 the reference screen is needed "
                       + "(reference not read))")
        let outside = decide(size: 0.95, screen: flat, ref: 79)
        XCTAssertFalse(outside.measured)
        XCTAssertTrue(outside.log.contains("(reference read as 79 in, outside 80 to 400 in, not used)"), outside.log)
    }

    func testTheReferenceForTheLog() throws {
        let kept = try XCTUnwrap(GlassesOptics.monitorReference(inches: 154, sizeFactor: 1, distance: 4))
        XCTAssertEqual(SpaceFov.referenceInches(kept: kept, diagonal: 385, sizeFactor: 1, distance: 1), 154)
        // Read, but outside the range: what the readings give.
        XCTAssertEqual(try XCTUnwrap(SpaceFov.referenceInches(kept: nil, diagonal: 385, sizeFactor: 1, distance: 1)), 1540,
                       accuracy: 1e-9)
        // Not read, or readings monitorReference doesn't take at all.
        XCTAssertNil(SpaceFov.referenceInches(kept: nil, diagonal: nil, sizeFactor: 1, distance: 4))
        XCTAssertNil(SpaceFov.referenceInches(kept: nil, diagonal: 154, sizeFactor: nil, distance: 4))
        XCTAssertNil(SpaceFov.referenceInches(kept: nil, diagonal: 154, sizeFactor: 1, distance: nil))
        XCTAssertNil(SpaceFov.referenceInches(kept: nil, diagonal: 154, sizeFactor: 7, distance: 4))
        XCTAssertNil(SpaceFov.referenceInches(kept: nil, diagonal: 0, sizeFactor: 1, distance: 4))
        XCTAssertNil(SpaceFov.referenceInches(kept: nil, diagonal: 154, sizeFactor: 1, distance: 0))
        XCTAssertNil(SpaceFov.referenceInches(kept: nil, diagonal: .nan, sizeFactor: 1, distance: 4))
    }

    // MARK: Build 40, review: holds, the 3D reading, the kept decision

    /// A screen change that also drops the link (3D to 2D re-plugs the display): the new link hasn't read the size
    /// factor, the screen is another, and no reading has come since the change: the side by side angle held.
    func testDecideHoldsAcrossAScreenChangeThatDropsTheLink() {
        let before = measured(24.5, sbs)
        let sbsOther = SpaceFov.Screen(width: 3840, height: 1200)
        for (size, ultrawide) in [(nil, 0), (1.0, nil), (nil, nil)] as [(Double?, Int?)] {
            let held = decide(size: size, ultrawide: ultrawide, screen: sbsOther, previous: before, fresh: false)
            XCTAssertEqual(held.decision, before)
            XCTAssertEqual(held.log, ", for the one (the last measured angle held; waiting for a reading after the screen change)")
            // Third review: not across 3D and 2D.
            XCTAssertFalse(decide(size: size, ultrawide: ultrawide, screen: flat, previous: before, fresh: false).measured)
        }
        // Once read again (fresh) with the size factor still not read: for the same screen only, as on a new link.
        XCTAssertFalse(decide(size: nil, screen: flat, previous: before, fresh: true).measured)
        XCTAssertEqual(decide(size: nil, screen: sbs, previous: before, fresh: true).decision, before)
        // Ultrawide read on still gives the published figure.
        XCTAssertFalse(decide(size: nil, ultrawide: 1, screen: flat, previous: before, fresh: false).measured)
    }

    func testTheThreeDReadingFromAPlainAnswerOnly() {
        func answer(result: Int = 0, value: Double? = 1, shaped: Bool = true) -> ControlWire.Answer {
            ControlWire.Answer(type: ControlWire.stereoGet, id: 0, result: result, value: value, value2: nil, text: nil, shaped: shaped)
        }
        XCTAssertEqual(SettingsControl.stereoReading(answer()), 1)
        XCTAssertEqual(SettingsControl.stereoReading(answer(value: nil)), 0, "an empty plain answer is 0")
        XCTAssertNil(SettingsControl.stereoReading(answer(result: 3, value: nil)), "a refusal is no reading (its flag reads 0)")
        XCTAssertNil(SettingsControl.stereoReading(answer(value: nil, shaped: false)))
        var s = SettingsControl.State()
        s.stereoRead = 1
        s.stereo = 1
        s.forgetPicture()
        XCTAssertNil(s.stereoRead, "not known on a new link")
        XCTAssertEqual(s.stereo, 1, "stereo keeps its meaning for the rest")
    }

    func testTheThreeDReadingIsOverruledAfterTwoReadings() {
        // Disagreeing: held for the first reading after the change, overruled from the second.
        XCTAssertEqual(SpaceFov.stereoForDecide(stereo: 0, screen: sbs, readingsSinceChange: 0).stereo, 0)
        XCTAssertEqual(SpaceFov.stereoForDecide(stereo: 0, screen: sbs, readingsSinceChange: 1).stereo, 0)
        let over = SpaceFov.stereoForDecide(stereo: 0, screen: sbs, readingsSinceChange: 2)
        XCTAssertNil(over.stereo)
        XCTAssertTrue(over.overruled)
        XCTAssertTrue(SpaceFov.stereoForDecide(stereo: 1, screen: flat, readingsSinceChange: 5).overruled)
        // Agreeing, not read, another value, or no screen: as it is.
        for (st, screen) in [(1, sbs), (0, flat), (nil, sbs), (2, sbs)] as [(Int?, SpaceFov.Screen?)] {
            let r = SpaceFov.stereoForDecide(stereo: st, screen: screen, readingsSinceChange: 9)
            XCTAssertEqual(r.stereo, st)
            XCTAssertFalse(r.overruled)
        }
        XCTAssertFalse(SpaceFov.stereoForDecide(stereo: 1, screen: nil, readingsSinceChange: 9).overruled)
        // Overruled, decide goes by the screen's shape.
        let out = decide(screen: sbs, stereo: SpaceFov.stereoForDecide(stereo: 0, screen: sbs, readingsSinceChange: 2).stereo,
                         previous: measured(27.0, flat))
        XCTAssertTrue(out.measured)
        XCTAssertEqual(out.deg, 24.5, accuracy: 0.1)
    }

    func testReadingsSinceTheScreenChange() {
        XCTAssertEqual(SpaceFov.readingsSinceChange(changeRun: 1, changeReads: 4, run: 1, reads: 4), 0)
        XCTAssertEqual(SpaceFov.readingsSinceChange(changeRun: 1, changeReads: 4, run: 1, reads: 6), 2)
        // A later control counts from 0, all after the change.
        XCTAssertEqual(SpaceFov.readingsSinceChange(changeRun: 1, changeReads: 4, run: 2, reads: 0), 0)
        XCTAssertEqual(SpaceFov.readingsSinceChange(changeRun: 1, changeReads: 4, run: 2, reads: 1), 1)
        // No control at the change (run 0, count 0): the first control's first reading.
        XCTAssertEqual(SpaceFov.readingsSinceChange(changeRun: 0, changeReads: 0, run: 1, reads: 1), 1)
        XCTAssertEqual(SpaceFov.readingsSinceChange(changeRun: 1, changeReads: 4, run: 1, reads: 2), 0, "never below 0")
    }

    func testTheDecisionKeptBetweenLaunches() throws {
        let d = measured(24.5, sbs)
        let data = try JSONEncoder().encode(d)
        let back = try JSONDecoder().decode(SpaceFov.Decision.self, from: data)
        XCTAssertEqual(back, d)
        XCTAssertEqual(SpaceFov.saved(back, pick: "one"), d)
        XCTAssertNil(SpaceFov.saved(back, pick: "onepro"), "only for the same pick")
        XCTAssertNil(SpaceFov.saved(nil, pick: "one"))
        XCTAssertNil(SpaceFov.saved(SpaceFov.Decision(deg: 25.8, measured: false, screen: sbs, pick: "one"), pick: "one"))
        XCTAssertNil(SpaceFov.saved(SpaceFov.Decision(deg: 24.5, measured: true, screen: nil, pick: "one"), pick: "one"))
        XCTAssertNil(SpaceFov.saved(SpaceFov.Decision(deg: .nan, measured: true, screen: sbs, pick: "one"), pick: "one"))
        // At launch the first screen is a change: the kept angle is held until a reading, for a screen of its shape.
        let held = decide(size: nil, ultrawide: nil, screen: sbs, previous: SpaceFov.saved(back, pick: "one"), fresh: false)
        XCTAssertEqual(held.decision, d)
        XCTAssertFalse(decide(size: nil, ultrawide: nil, screen: flat, previous: SpaceFov.saved(back, pick: "one"),
                              fresh: false).measured)
    }

    // MARK: Build 40, review: the picture reads' bookkeeping (PictureReadBook)

    private let t0 = Date(timeIntervalSinceReferenceDate: 1000)
    private func plain(_ type: Int, result: Int = 0, value: Double? = 1, shaped: Bool = true) -> ControlWire.Answer {
        ControlWire.Answer(type: type, id: 0, result: result, value: value, value2: nil, text: nil, shaped: shaped)
    }

    func testKeepBacksOffThirtySecondsAfterASilence() {
        var b = PictureReadBook()
        let size = ControlWire.sizeGet
        XCTAssertTrue(b.mayAsk(size, by: .keep, now: t0))
        XCTAssertEqual(b.note(size, nil, by: .keep, now: t0), [.unanswered])
        // Fourth review: the first silence of a read carrying the angle is retried at the next pass.
        XCTAssertFalse(b.mayAsk(size, by: .keep, now: t0.addingTimeInterval(2.9)))
        XCTAssertTrue(b.mayAsk(size, by: .keep, now: t0.addingTimeInterval(3)))
        // The second in a row backs off 30 s.
        XCTAssertEqual(b.note(size, nil, by: .keep, now: t0.addingTimeInterval(3)), [])
        XCTAssertFalse(b.mayAsk(size, by: .keep, now: t0.addingTimeInterval(32.9)))
        XCTAssertTrue(b.mayAsk(size, by: .keep, now: t0.addingTimeInterval(33)))
        // The diagonal and distance back off 30 s from the first.
        var d = PictureReadBook()
        _ = d.note(ControlWire.distanceGet, nil, by: .keep, now: t0)
        XCTAssertFalse(d.mayAsk(ControlWire.distanceGet, by: .keep, now: t0.addingTimeInterval(29.9)))
        XCTAssertTrue(d.mayAsk(ControlWire.distanceGet, by: .keep, now: t0.addingTimeInterval(30)))
        // The check isn't held by keep's backoff.
        XCTAssertTrue(b.mayAsk(size, by: .check, now: t0.addingTimeInterval(1)))
        // Silent again: said once a run, backed off again; the size factor, Ultrawide and 3D are never given up.
        for n in 3...6 {
            XCTAssertEqual(b.note(size, nil, by: .keep, now: t0.addingTimeInterval(30 * Double(n))), [], "silence \(n)")
        }
        XCTAssertFalse(b.keepGaveUp.contains(size))
        XCTAssertTrue(b.mayAsk(size, by: .keep, now: t0.addingTimeInterval(30 * 7)))
        for type in [ControlWire.ultrawideGet, ControlWire.stereoGet] {
            for n in 0..<5 { _ = b.note(type, nil, by: .keep, now: t0.addingTimeInterval(30 * Double(n))) }
            XCTAssertTrue(b.mayAsk(type, by: .keep, now: t0.addingTimeInterval(30 * 6)))
        }
        // An answer, to either reader, ends the backoff.
        XCTAssertEqual(b.note(size, plain(size), by: .check, now: t0.addingTimeInterval(200)), [.answersAgain])
        XCTAssertTrue(b.mayAsk(size, by: .keep, now: t0.addingTimeInterval(200)))
        XCTAssertNil(b.retryAt[size])
    }

    func testARefusalStopsTheReadForTheLink() {
        var b = PictureReadBook()
        XCTAssertEqual(b.note(ControlWire.sizeGet, plain(ControlWire.sizeGet, result: 2), by: .keep, now: t0), [.refused(result: 2)])
        XCTAssertEqual(b.note(ControlWire.distanceGet, plain(ControlWire.distanceGet, value: nil, shaped: false), by: .check, now: t0),
                       [.otherShape])
        for reader in [PictureReadBook.Reader.keep, .check] {
            XCTAssertFalse(b.mayAsk(ControlWire.sizeGet, by: reader, now: t0.addingTimeInterval(1000)))
            XCTAssertFalse(b.mayAsk(ControlWire.distanceGet, by: reader, now: t0.addingTimeInterval(1000)))
        }
        // A flag answered in another shape is a 0, not a refusal.
        XCTAssertEqual(b.note(ControlWire.stereoGet, plain(ControlWire.stereoGet, value: nil, shaped: false), by: .keep, now: t0), [])
        XCTAssertTrue(b.mayAsk(ControlWire.stereoGet, by: .keep, now: t0))
        // Refused by the link's first read (readPicture).
        b.refuse(ControlWire.diagonalInchesGet)
        XCTAssertFalse(b.mayAsk(ControlWire.diagonalInchesGet, by: .keep, now: t0))
        // A new link asks again.
        b.newLink()
        for type in [ControlWire.sizeGet, ControlWire.distanceGet, ControlWire.diagonalInchesGet] {
            XCTAssertTrue(b.mayAsk(type, by: .keep, now: t0))
            XCTAssertTrue(b.mayAsk(type, by: .check, now: t0))
        }
    }

    func testTheDiagonalAndDistanceAreGivenUpAfterThreeSilences() {
        for type in [ControlWire.diagonalInchesGet, ControlWire.distanceGet] {
            var b = PictureReadBook()
            XCTAssertEqual(b.note(type, nil, by: .keep, now: t0), [.unanswered])
            XCTAssertEqual(b.note(type, nil, by: .keep, now: t0.addingTimeInterval(30)), [])
            XCTAssertEqual(b.note(type, nil, by: .keep, now: t0.addingTimeInterval(60)), [.gaveUp(times: 3)])
            XCTAssertFalse(b.mayAsk(type, by: .keep, now: t0.addingTimeInterval(1000)))
            // The check keeps its own rules (twice unanswered on its own reads).
            XCTAssertTrue(b.mayAsk(type, by: .check, now: t0.addingTimeInterval(1000)))
            b.newLink()
            XCTAssertTrue(b.mayAsk(type, by: .keep, now: t0.addingTimeInterval(1000)))
            // In a row: an answer between starts the count again.
            _ = b.note(type, nil, by: .keep, now: t0)
            _ = b.note(type, nil, by: .keep, now: t0.addingTimeInterval(30))
            XCTAssertEqual(b.note(type, plain(type), by: .keep, now: t0.addingTimeInterval(60)), [.answersAgain])
            XCTAssertEqual(b.note(type, nil, by: .keep, now: t0.addingTimeInterval(90)), [.unanswered])
            XCTAssertEqual(b.note(type, nil, by: .keep, now: t0.addingTimeInterval(120)), [])
            XCTAssertTrue(b.mayAsk(type, by: .keep, now: t0.addingTimeInterval(150)))
        }
        // The check gives up the second time, as in build 39.
        var b = PictureReadBook()
        XCTAssertEqual(b.note(ControlWire.sizeGet, nil, by: .check, now: t0), [])
        XCTAssertEqual(b.note(ControlWire.sizeGet, nil, by: .check, now: t0), [.gaveUp(times: 2)])
        XCTAssertFalse(b.mayAsk(ControlWire.sizeGet, by: .check, now: t0))
        XCTAssertTrue(b.mayAsk(ControlWire.sizeGet, by: .keep, now: t0), "the check's silences don't back keep off")
    }

    /// Build 40, third review: a reference only from a read that answered all three with plain numbers, so a pass
    /// that stopped at a silence (or skipped a read backed off or given up) can't confirm one from stale values.
    func testTheReferenceOnlyFromAReadOfAllThree() {
        let d = plain(ControlWire.diagonalInchesGet, value: 154)
        let s = plain(ControlWire.sizeGet, value: 1)
        let m = plain(ControlWire.distanceGet, value: 4)
        XCTAssertTrue(SettingsControl.allPlain(d, s, m))
        XCTAssertFalse(SettingsControl.allPlain(nil, s, m), "the diagonal not asked or unanswered")
        XCTAssertFalse(SettingsControl.allPlain(d, s, nil), "the distance not asked or unanswered")
        XCTAssertFalse(SettingsControl.allPlain(d, plain(ControlWire.sizeGet, result: 3, value: nil), m), "refused")
        XCTAssertFalse(SettingsControl.allPlain(d, s, plain(ControlWire.distanceGet, value: nil, shaped: false)))
    }

    func testAPassThatGaveWayKeepsTheAsk() {
        var b = PictureReadBook()
        _ = b.readSoon()
        b.passBegins(keep: true)
        XCTAssertFalse(b.soon)
        XCTAssertFalse(b.passEnds())
        b.passGaveWay()
        XCTAssertTrue(b.soon)
        XCTAssertTrue(b.keepDue(now: t0, lastKeepAt: t0, lastCheckAt: t0, every: 3))
    }

    func testARefusedSizeFactorStillCountsThePass() {
        var b = PictureReadBook()
        b.passBegins(keep: true)
        _ = b.note(ControlWire.sizeGet, plain(ControlWire.sizeGet, result: 5, value: nil), by: .keep, now: t0)
        XCTAssertTrue(b.passEnds(), "a refused size factor is never answered: the wait after a screen change must still end")
        XCTAssertEqual(b.reads, 1)
        b.passBegins(keep: true)
        XCTAssertFalse(b.mayAsk(ControlWire.sizeGet, by: .keep, now: t0.addingTimeInterval(3)), "not asked again on this link")
        XCTAssertTrue(b.passEnds())
        XCTAssertEqual(b.reads, 2)
    }

    func testTheFirstSilenceEndsAKeepPass() {
        var b = PictureReadBook()
        b.passBegins(keep: true)
        XCTAssertTrue(b.mayAsk(ControlWire.diagonalInchesGet, by: .keep, now: t0))
        _ = b.note(ControlWire.diagonalInchesGet, nil, by: .keep, now: t0)
        XCTAssertTrue(b.passHalted)
        for type in [ControlWire.sizeGet, ControlWire.distanceGet, ControlWire.ultrawideGet, ControlWire.stereoGet] {
            XCTAssertFalse(b.mayAsk(type, by: .keep, now: t0), "\(type) waits for the next pass")
        }
        XCTAssertFalse(b.passEnds(), "the size factor wasn't asked")
        // The next pass: what was silent waits out its backoff, the rest are asked.
        b.passBegins(keep: true)
        XCTAssertFalse(b.mayAsk(ControlWire.diagonalInchesGet, by: .keep, now: t0.addingTimeInterval(3)))
        XCTAssertTrue(b.mayAsk(ControlWire.sizeGet, by: .keep, now: t0.addingTimeInterval(3)))
        XCTAssertEqual(b.note(ControlWire.sizeGet, plain(ControlWire.sizeGet), by: .keep, now: t0.addingTimeInterval(3)), [])
        XCTAssertTrue(b.mayAsk(ControlWire.distanceGet, by: .keep, now: t0.addingTimeInterval(3)))
        XCTAssertTrue(b.passEnds())
        // The check's passes don't stop at a silence.
        b.passBegins(keep: false)
        _ = b.note(ControlWire.sizeGet, nil, by: .check, now: t0)
        XCTAssertFalse(b.passHalted)
        XCTAssertTrue(b.mayAsk(ControlWire.distanceGet, by: .check, now: t0))
        _ = b.passEnds()
        XCTAssertFalse(b.passHalted)
    }

    func testReadingSoonMakesAPassDueButKeepsTheBackoff() {
        var b = PictureReadBook()
        let every = 3.0
        XCTAssertFalse(b.keepDue(now: t0, lastKeepAt: t0.addingTimeInterval(-1), lastCheckAt: .distantPast, every: every))
        XCTAssertTrue(b.keepDue(now: t0, lastKeepAt: t0.addingTimeInterval(-3), lastCheckAt: .distantPast, every: every))
        XCTAssertFalse(b.keepDue(now: t0, lastKeepAt: t0.addingTimeInterval(-3), lastCheckAt: t0.addingTimeInterval(-1), every: every))
        _ = b.note(ControlWire.sizeGet, nil, by: .keep, now: t0)
        XCTAssertEqual(b.readSoon(), 0)
        XCTAssertTrue(b.keepDue(now: t0, lastKeepAt: t0, lastCheckAt: t0, every: every), "due now")
        b.passBegins(keep: true)
        XCTAssertFalse(b.soon, "served by the pass begun after it")
        XCTAssertFalse(b.mayAsk(ControlWire.sizeGet, by: .keep, now: t0.addingTimeInterval(1)), "still backed off")
        XCTAssertTrue(b.mayAsk(ControlWire.diagonalInchesGet, by: .keep, now: t0.addingTimeInterval(1)))
        // Asked during a pass: one more than the count, as that pass may have read before the change.
        XCTAssertEqual(b.readSoon(), 1)
        XCTAssertTrue(b.soon)
        _ = b.passEnds()
        XCTAssertTrue(b.soon, "the pass under way when it was asked doesn't serve it")
    }

    func testOnlyPassesWithTheSizeFactorAnsweredCount() {
        var b = PictureReadBook()
        // The size factor unanswered (or not asked): not counted.
        b.passBegins(keep: true)
        _ = b.note(ControlWire.diagonalInchesGet, plain(ControlWire.diagonalInchesGet), by: .keep, now: t0)
        _ = b.note(ControlWire.sizeGet, nil, by: .keep, now: t0)
        XCTAssertFalse(b.passEnds())
        XCTAssertEqual(b.reads, 0)
        // Answered: counted, by either reader, and by the link's first read (sizeAnswered).
        b.passBegins(keep: true)
        _ = b.note(ControlWire.sizeGet, plain(ControlWire.sizeGet, value: 0.95), by: .keep, now: t0.addingTimeInterval(40))
        XCTAssertTrue(b.passEnds())
        b.passBegins(keep: false)
        _ = b.note(ControlWire.sizeGet, plain(ControlWire.sizeGet), by: .check, now: t0)
        XCTAssertTrue(b.passEnds())
        b.passBegins(keep: false)
        b.sizeAnswered()
        XCTAssertTrue(b.passEnds())
        XCTAssertEqual(b.reads, 3)
        // Another read answered: not counted. Outside a pass: not counted.
        b.passBegins(keep: true)
        _ = b.note(ControlWire.stereoGet, plain(ControlWire.stereoGet), by: .keep, now: t0)
        XCTAssertFalse(b.passEnds())
        _ = b.note(ControlWire.sizeGet, plain(ControlWire.sizeGet), by: .keep, now: t0)
        b.sizeAnswered()
        XCTAssertFalse(b.passEnds())
        XCTAssertEqual(b.reads, 3)
        // A new link doesn't count back.
        b.newLink()
        XCTAssertEqual(b.reads, 3)
        XCTAssertEqual(b.readSoon(), 3)
    }
}
