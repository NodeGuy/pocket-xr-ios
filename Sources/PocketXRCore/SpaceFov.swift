import Foundation

/// Build 40: which vertical field of view the Space is drawn with, from what the glasses and iOS say now and what was
/// decided before (docs/FIELD-OF-VIEW.md). The app (SpaceController.useGlassesFov) gathers the readings, keeps the last
/// decision, draws with the angle and logs the text; this decides.
///
/// Pure: nothing here reads the glasses or sends anything.
public enum SpaceFov {
    /// Build 40: the setup check's pick the glasses' own picture was measured on (the field of view check, on a 1S): the
    /// pick the One and the 1S use. The One Pro and Pro+ have picks of their own and keep their published figure: their
    /// optics differ and nothing was measured on them.
    public static let measuredPick = "one"

    /// Build 40: the glasses' screen as iOS has it, pixels.
    public struct Screen: Equatable, Sendable, Codable {
        public var width: Int
        public var height: Int
        public init(width: Int, height: Int) {
            self.width = width
            self.height = height
        }
    }

    /// Build 40: what was decided: the angle (degrees), whether it came from the glasses' readings (measured) rather
    /// than the published figure, the screen it was worked out for and the pick it was for. A held decision is the one
    /// it holds, unchanged (its screen is the one its angle was worked out for). Build 40, review: Codable, as the app
    /// keeps the last measured one between launches (saved(_:pick:)).
    public struct Decision: Equatable, Sendable, Codable {
        public var deg: Double
        public var measured: Bool
        public var screen: Screen?
        public var pick: String
        public init(deg: Double, measured: Bool, screen: Screen?, pick: String) {
            self.deg = deg
            self.measured = measured
            self.screen = screen
            self.pick = pick
        }
    }

    /// Build 40: a decision and its log text (starting with its separator, after "space: field of view N deg tall").
    public struct Outcome: Equatable, Sendable {
        public var decision: Decision
        public var log: String
        public var deg: Double { decision.deg }
        public var measured: Bool { decision.measured }
    }

    /// Build 40: the Space's vertical field of view.
    ///
    /// - [pick]: the setup check's pick; [oneFamily]: whether it is one of the One family's. [publishedDeg]: the pick's
    ///   published figure (GlassesChoice.fovYDeg), the fallback.
    /// - [oneSize]: the glasses' size factor (10397) read on this control link; [ultrawide]: their Ultrawide (10277),
    ///   0 off; [stereo]: their 3D (10273), 1 side by side, 0 2D, nil not read (State.stereoRead: never from a refusal,
    ///   which would read as 0; stereoForDecide drops one that still disagrees two readings after a screen change).
    /// - [screen]: the glasses' screen now, nil with none. [fx]: the displays' fx from the factory calibration.
    /// - [referenceInches]: the reference diagonal derived from the menu's readings, nil when not read. One outside
    ///   GlassesOptics.monitorReferenceRange is not used, and the log says it was read but not believed.
    /// - [previous]: the decision before this one. [fresh]: false from a change of the glasses' screen until the
    ///   glasses' picture has been read again after it (SettingsControl.readPictureSoon, State.pictureReads).
    ///
    /// The rule (GlassesOptics.monitorFovYDeg) only for the measured pick, with a screen, Ultrawide 0, a size factor,
    /// a reading after the last screen change and the glasses' 3D or 2D (when read) agreeing with the screen.
    /// Otherwise the published figure, except while something is only waiting to be read again, when the last measured
    /// angle for the same pick is held, so the Space (and Desktop mode's windows, which follow the angle) doesn't jump
    /// to the published figure and back:
    /// - a new control link (the size factor or Ultrawide not read yet on it) after the last screen change has been
    ///   read: held only for the same screen size the angle was worked out for, as the size factor belongs to each
    ///   mode (2D at 1 m reads 3.80, 3D 1.00);
    /// - a screen change not yet followed by a reading, or the glasses' 3D or 2D not matching the screen (the glasses
    ///   and iOS switch a moment apart): held for a screen of the same shape (third review), because the size factor in hand may be the other
    ///   mode's, which would give the wrong angle (79 degrees for 2D's 3.80 on a 3D screen) for up to 3 s. Build 40,
    ///   review: the screen change is held so even with the size factor or Ultrawide not read (the change dropped the
    ///   link), and the app's first screen at launch counts as a change (the last measured angle is kept between
    ///   launches: SpaceController's fovDecision).
    /// Another pick, Ultrawide on, the size factor refused: the published figure, and nothing held after it. Build 40,
    /// third review: no screen holds (hold), and a hold across screens needs the same shape.
    public static func decide(pick: String, oneFamily: Bool, publishedDeg: Double, oneSize: Double?, ultrawide: Int?,
                              screen: Screen?, fx: Double?, referenceInches: Double?, stereo: Int?,
                              previous: Decision?, fresh: Bool, sizeRefused: Bool = false) -> Outcome {
        func published(_ why: String?) -> Outcome {
            Outcome(decision: Decision(deg: publishedDeg, measured: false, screen: screen, pick: pick),
                    log: why.map { ", for the \(pick) (published; \($0))" } ?? ", for the \(pick)")
        }
        /// The previous measured angle for this pick, held while [why] (for the same screen only when [sameScreen]),
        /// else the published figure. Build 40, third review: across screens only one of the same shape (side by side
        /// or not), as the size factor belongs to each mode: build 40's 2D angle at 1 m (84.7 degrees; build 41's 2D
        /// no longer follows the size factor) held on a 3D screen
        /// would be far worse than the published figure. With no screen, any (only the phone's preview draws then, and
        /// the first glasses screen keeps the angle it showed).
        func hold(_ why: String, sameScreen: Bool) -> Outcome {
            func shape(_ s: Screen?) -> Bool? { s.map { GlassesOptics.isSideBySide(width: $0.width, height: $0.height) } }
            if let p = previous, p.measured, p.pick == pick,
               sameScreen ? p.screen == screen : (screen == nil || shape(p.screen) == shape(screen)) {
                return Outcome(decision: p, log: ", for the \(pick) (the last measured angle held; \(why))")
            }
            return published(why)
        }
        guard oneFamily else { return published(nil) }
        guard pick == measuredPick else { return published("not measured on this model") }
        // Build 40, third review: no screen holds the last measured angle (the preview's only), so the first glasses
        // screen at launch, or after a re-plug, doesn't move the angle and lay Desktop mode out again.
        guard let screen, screen.width > 0, screen.height > 0 else { return hold("no glasses screen", sameScreen: false) }
        if let u = ultrawide, u != 0 { return published("Ultrawide on") }
        // Build 40, fourth review: before the holds, as it doesn't depend on the mode.
        if sizeRefused { return published("the size factor refused on this link") }
        // Build 40, review: before the size factor and Ultrawide are looked at, so a screen change that also drops the
        // control link (a 3D to 2D switch re-plugs the display) holds whatever the screen, though the new link hasn't
        // read either yet, rather than the published figure for seconds.
        guard fresh else { return hold("waiting for a reading after the screen change", sameScreen: false) }
        guard let s = oneSize else { return hold("size factor not read yet", sameScreen: true) }
        guard ultrawide != nil else { return hold("Ultrawide not read yet", sameScreen: true) }
        let w = screen.width, h = screen.height
        let sbs = GlassesOptics.isSideBySide(width: w, height: h)
        if let st = stereo, st == 0 || st == 1, (st == 1) != sbs {
            return hold(String(format: "the glasses read %@ but the screen is %ldx%ld", st == 1 ? "3D" : "2D", w, h),
                        sameScreen: false)
        }
        let fxUsed = fx.flatMap { $0.isFinite && GlassesOptics.monitorFxRange.contains($0) ? $0 : nil }
        let refUsed = referenceInches.flatMap { $0.isFinite && GlassesOptics.monitorReferenceRange.contains($0) ? $0 : nil }
        let range = GlassesOptics.monitorReferenceRange
        let refText: String
        if let refUsed {
            refText = String(format: "reference %.1f in", refUsed)
        } else if let r = referenceInches {
            refText = String(format: "reference read as %.0f in, outside %.0f to %.0f in, not used", r, range.lowerBound,
                             range.upperBound)
        } else {
            refText = "reference not read"
        }
        // Build 41 (the wearer's choice): in 2D the window follows the glasses' picture as in build 39, growing and
        // shrinking with the menu's size and distance, so the angle is the 2D picture's at size factor 1.00 (27.0
        // degrees on the 1S). Following 2D's size factor (3.80 at 1 m, 5.20 at 1 m and size 1.30) drew windows with a
        // quarter of their pixels, which the glasses then blew up: unreadable text. 3D still follows it.
        let sUsed = sbs ? s : 1.0
        guard let deg = GlassesOptics.monitorFovYDeg(screenWidth: w, screenHeight: h, sizeFactor: sUsed, fx: fxUsed,
                                                     refDiagonalInches: refUsed) else {
            if !sUsed.isFinite || !GlassesOptics.monitorSizeRange.contains(sUsed) {
                return published(String(format: "size factor %.2f not believed", s))
            }
            return published(String(format: "size factor %.2f, but at %ldx%ld the reference screen is needed (%@)", s, w, h,
                                    refText))
        }
        let fxText = fxUsed.map { String(format: "fx %.1f", $0) } ?? "fx not used; the 1S tangent used"
        let sizeText = sbs ? String(format: "the glasses' size factor %.2f", s)
            : String(format: "size factor 1.00 (the glasses' %.2f not followed in 2D)", s)
        return Outcome(decision: Decision(deg: deg, measured: true, screen: screen, pick: pick),
                       log: String(format: ": %@, %@ %ldx%ld (%@, %@)", sizeText,
                                   sbs ? "3D side by side" : "2D", w, h, fxText, refText))
    }

    /// Build 40, review: the glasses' 3D reading (State.stereoRead) to give decide, and whether it was overruled. One
    /// that disagrees with the screen (side by side or not) holds the last angle while the glasses and iOS switch a
    /// moment apart, but not for ever: once [readingsSinceChange] (State.pictureReads counted past the last screen
    /// change) reaches two and it still disagrees, it is dropped (nil, overruled) and the angle goes by the screen's
    /// shape. iOS draws the screen it has, whatever the glasses say: a reading stuck on the other mode (a pair that
    /// answers 10273 oddly) would otherwise hold the angle until the next screen change.
    public static func stereoForDecide(stereo: Int?, screen: Screen?,
                                       readingsSinceChange: Int) -> (stereo: Int?, overruled: Bool) {
        guard let st = stereo, st == 0 || st == 1, let screen, screen.width > 0, screen.height > 0,
              (st == 1) != GlassesOptics.isSideBySide(width: screen.width, height: screen.height),
              readingsSinceChange >= 2 else { return (stereo, false) }
        return (nil, true)
    }

    /// Build 40, review: the readings of the glasses' picture (State.pictureReads) counted since the last screen change,
    /// for decide's fresh (one or more) and stereoForDecide (two). At the change the app noted the settings control's
    /// number ([changeRun], GlassesControl.controlRun) and the count to pass ([changeReads], from readPictureSoon, or the
    /// count in hand with no control): on the same control, the count past it; on a later control, which counts from 0
    /// and began after the change, all of its count.
    public static func readingsSinceChange(changeRun: Int, changeReads: Int, run: Int, reads: Int) -> Int {
        max(run == changeRun ? reads - changeReads : reads, 0)
    }

    /// Build 40, review: the decision kept from an earlier launch, to start this one with (decide's previous), so the
    /// Space and Desktop mode don't open at the published figure and move to the measured angle at every launch (the
    /// first screen is a screen change, so it is held until a reading: decide's fresh). Only a measured one with a
    /// screen, for [pick] (the setup check's pick now); nil otherwise.
    public static func saved(_ d: Decision?, pick: String) -> Decision? {
        guard let d, d.measured, d.pick == pick, d.deg.isFinite, d.deg > 0, d.deg < 180, let s = d.screen, s.width > 0,
              s.height > 0 else { return nil }
        return d
    }

    /// Build 40: the reference diagonal for decide, from the state: the kept one (State.oneReference), else, when the
    /// menu's diagonal, the size factor and the distance were all read but gave none believable, what they give
    /// (inches 4 / (S D)), so the log can tell "read but outside the range" from "not read". nil when not read.
    public static func referenceInches(kept: GlassesOptics.MonitorReference?, diagonal: Double?, sizeFactor: Double?,
                                       distance: Double?) -> Double? {
        if let kept { return kept.inches }
        // Only what GlassesOptics.monitorReference turned down for its result alone (inputs it takes, a result outside
        // monitorReferenceRange), so this is never a believable reference the kept one lacks.
        guard let i = diagonal, let s = sizeFactor, let d = distance, i.isFinite, i > 0, s.isFinite,
              GlassesOptics.monitorSizeRange.contains(s), d.isFinite, d > 0 else { return nil }
        let r = i * GlassesOptics.monitorReferenceDistance / (s * d)
        return r.isFinite ? r : nil
    }
}
