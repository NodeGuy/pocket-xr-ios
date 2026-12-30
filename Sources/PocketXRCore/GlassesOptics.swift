import Foundation

/// What each model of glasses shows, so the Space's projection matches the real field of view (Pocket XR's
/// GlassesOptics and GlassesProfile).
public enum GlassesOptics {
    /// The Aura's vertical field per eye, degrees: the number proven on Mike's Aura with the Steam Deck port and the
    /// first Mac run (16 Nov 2026). Do not change it without a new measurement on the glasses.
    ///
    /// It differs from the Android app, which does not use one fixed number for the Aura: there the projection
    /// follows the glasses' own calibration and their Display size (4.122 by 2.319 m at 4 m at size 1.0, which is
    /// 32.3 degrees tall for a 1920 x 1080 picture, 30.8 at the 3D mode's saved 0.95), and before that XREAL's
    /// published 70 degrees diagonal on the 1920 x 1200 panels (36.9 degrees tall for a 1080 picture). The Mac does
    /// not read the glasses' Display size yet, so it keeps the proven 38.
    public static let auraFovYDeg = 38.0

    /// XREAL's published diagonal fields of view, degrees, over a 1920 x 1080 picture per eye.
    public static let oneDiagonalDeg = 50.0
    public static let oneProDiagonalDeg = 57.0 // the One Pro and the One Pro+
    public static let airDiagonalDeg = 46.0
    /// Glasses with no published figure known here (the 1S, VITURE, anything else): the One's, the nearest model
    /// the project has run on.
    public static let unknownDiagonalDeg = 50.0

    /// Host render on the One family: the half angle tangent across the picture's width, from a 1S's factory
    /// calibration (960 / fx = 0.3855, 42.2 degrees wide, xreal-spatial-desk's notes). In host render the glasses place
    /// each pixel where the frame's record says, so the record and the drawing must both use the real field of view.
    public static let oneHostRenderTanX = 0.3855

    /// The vertical field of view for host render on a picture [width] by [height], degrees.
    public static func hostRenderFovYDeg(width: Double, height: Double) -> Double {
        let tanY = oneHostRenderTanX * max(height, 1) / max(width, 1)
        return 2 * atan(tanY) * 180 / Double.pi
    }

    /// Wider than this (width over height) is two pictures side by side: 32:9 is 3.56, 21:9 ultrawide is 2.37.
    public static let sbsMinAspect = 3.2

    /// The vertical field of a 16:9 picture whose diagonal spans [diagonalDeg], degrees:
    /// 2 atan(tan(diagonal / 2) * 9 / sqrt(16 * 16 + 9 * 9)).
    public static func fovYDeg(diagonalDeg: Double) -> Double {
        let halfDiagonal = diagonalDeg * Double.pi / 360
        let share = 9.0 / (337.0).squareRoot()
        return 2 * atan(tan(halfDiagonal) * share) * 180 / Double.pi
    }

    /// The published diagonal field for these glasses, degrees; nil for the Aura (it has its own number) and for no
    /// glasses.
    public static func diagonalDeg(glasses: Glasses?) -> Double? {
        guard let g = glasses else { return nil }
        switch g.family {
        case .aura:
            return nil
        case .one:
            // The One Pro and One Pro+ by their USB product, else by name; the One, the 1S (not published: the
            // One's) and any other XREAL glasses taken as One family are 50.
            let name = Glasses.oneFamily[g.product] ?? g.name
            return name.contains("Pro") ? oneProDiagonalDeg : oneDiagonalDeg
        case .air:
            return airDiagonalDeg
        case .viture, .other:
            return unknownDiagonalDeg
        }
    }

    /// Each eye's vertical field of view in degrees for these glasses. The Aura: 38 (see `auraFovYDeg`). Other
    /// models: from their published diagonal field over a 16:9 picture (One 50, One Pro and Pro+ 57, Air family 46,
    /// unknown, 1S and VITURE 50 degrees). No glasses: 38. Only the Aura's has been seen on a Mac; the others are
    /// from published figures, untested.
    public static func fovYDeg(glasses: Glasses?) -> Double {
        guard let diagonal = diagonalDeg(glasses: glasses) else { return auraFovYDeg }
        return fovYDeg(diagonalDeg: diagonal)
    }

    /// Side by side when the picture is at least 3.2 times as wide as tall (the Android rule): 3840 x 1080 is, a
    /// 21:9 ultrawide is not.
    public static func isSideBySide(width: Int, height: Int) -> Bool {
        if height <= 0 { return false }
        return Double(width) / Double(height) >= sbsMinAspect
    }

    // MARK: Build 39: the glasses' own picture in their normal (monitor) mode, a model to be checked

    /// The displays' fx when the factory calibration hasn't been read: the mean of a 1S's two (2486.95 and 2482.02,
    /// docs/HOST-RENDER.md).
    public static let monitorFallbackFx = 2484.485
    /// The model's reference screen: 154 inches across the diagonal of a 16:9 picture, at monitorReferenceDistance.
    public static let monitorReferenceInches = 154.0
    public static let monitorReferenceDistance = 4.0
    /// One display's width, pixels.
    public static let monitorPanelWidth = 1920.0

    /// What the model gives for the glasses' virtual screen (their compositor's "quad"), metres at the distance asked.
    public struct MonitorQuad: Equatable, Sendable {
        /// One eye's picture.
        public var eyeWidth: Double
        public var height: Double
        /// The width as the glasses' status line gave it in normal mode: both eyes for a side by side picture, the one
        /// picture in 2D. (Under host render the 1S gave one eye's width for a side by side picture.)
        public var quadWidth: Double
        /// Each eye's vertical field of view, degrees.
        public var fovYDeg: Double
    }

    /// Build 39, a model of the glasses' own picture in normal (monitor) mode, from the user's reverse engineering and
    /// not confirmed (docs/FIELD-OF-VIEW.md): the widest picture is one display's width at the displays' focal length
    /// (W0 = D 1920 / fx), the tallest a 154 inch 16:9 screen's height at 4 m, scaled with the distance
    /// (H0 = 154 0.0254 / sqrt(1 + (16/9)^2) D / 4); a picture of aspect A (one eye's width over its height) is fitted
    /// inside both, then scaled by [scale] (the glasses' fov factor: H = s min(H0, W0 / A), each eye A H wide). It
    /// fits three status lines a 1S logged: 2D 1840x1152 at 0.95 gave 2.91 x 1.82, 3D 3840x1080 at 0.95 gave
    /// 5.87 x 1.65 (both eyes), host render 3840x1078 at 1.00 gave 3.09 x 1.74 (one eye), all at 4 m.
    /// The field of view check logs it beside what the glasses say; nothing the app draws uses it. (Build 40: the app
    /// draws with monitorFovYDeg, the same rule as measured, with the reference screen read from the glasses.) nil for a
    /// picture, scale, distance or fx that is no number above 0.
    public static func monitorQuad(srcWidth: Int, srcHeight: Int, sideBySide: Bool, scale: Double, distance: Double,
                                   fx: Double) -> MonitorQuad? {
        guard srcWidth > 0, srcHeight > 0, scale.isFinite, scale > 0, distance.isFinite, distance > 0, fx.isFinite, fx > 0 else {
            return nil
        }
        let eyePixels = Double(srcWidth) / (sideBySide ? 2 : 1)
        let aspect = eyePixels / Double(srcHeight)
        let widest = distance * monitorPanelWidth / fx
        let tallest = monitorReferenceInches * 0.0254 / (1 + (16.0 / 9) * (16.0 / 9)).squareRoot() * distance / monitorReferenceDistance
        let height = scale * min(tallest, widest / aspect)
        let eyeWidth = aspect * height
        return MonitorQuad(eyeWidth: eyeWidth, height: height, quadWidth: eyeWidth * (sideBySide ? 2 : 1),
                           fovYDeg: fovYDeg(height: height, distance: distance) ?? 0)
    }

    // MARK: Build 40: the glasses' own picture in their normal (monitor) mode, measured, and drawn with

    /// Build 40: the believable range of the displays' fx, pixels; outside it oneHostRenderTanX stands in.
    public static let monitorFxRange = 500.0...20000.0
    /// Build 40: the believable range of the reference diagonal (the screen at size factor 1.00 and 4 m), inches.
    public static let monitorReferenceRange = 80.0...400.0
    /// Build 40: the believable range of the glasses' size factor (10397). In 2D it grows as the distance shrinks
    /// (3.80 at 1 m on a 1S), so it goes well past 1.
    public static let monitorSizeRange = 0.1...6.0

    /// Build 40: the half angle tangent of the reference screen's height (refDiagonalInches across a 16:9 diagonal, at
    /// monitorReferenceDistance): Href / 8 in docs/FIELD-OF-VIEW.md.
    static func referenceTanY(_ refDiagonalInches: Double) -> Double {
        refDiagonalInches * 0.0254 / (1 + (16.0 / 9) * (16.0 / 9)).squareRoot() / (2 * monitorReferenceDistance)
    }

    /// Build 40: each eye's vertical field of view in the glasses' normal (monitor) mode, degrees, as measured on a 1S
    /// with the field of view check (docs/FIELD-OF-VIEW.md: every reading within 0.1 degree, 3D side by side and 2D,
    /// size factor 0.80 to 1.30, distance 1 to 10 m): fovY = 2 atan(S T0), S the size factor (10397), T0 the smaller of
    /// tanW / A (the widest the picture can be: one display's half width, 960 / fx, over the picture's aspect A, one
    /// eye's width over its height) and Href / 8 (the tallest: the half height tangent of the reference 16:9 screen,
    /// refDiagonalInches across, at 4 m). The distance doesn't come into it: in 3D the glasses keep the size factor and
    /// scale the screen with the distance (10425's inches follow it), in 2D they keep the inches and change the size
    /// factor, so either way the size factor carries the angle.
    ///
    /// Side by side when the screen is at least sbsMinAspect wide (each eye half of it). [fx] nil or outside
    /// monitorFxRange: oneHostRenderTanX for tanW. [refDiagonalInches] nil or outside monitorReferenceRange: the
    /// picture is taken as width limited only when it would be against the 1S's reference (monitorReferenceInches; 3D
    /// 16:9 is), else nil, so the caller falls back rather than guess the height limit (2D 16:10 is height limited, and
    /// only just). nil too for no screen, or a size factor that is no number or outside monitorSizeRange.
    public static func monitorFovYDeg(screenWidth: Int, screenHeight: Int, sizeFactor: Double, fx: Double?,
                                      refDiagonalInches: Double?) -> Double? {
        guard screenWidth > 0, screenHeight > 0, sizeFactor.isFinite, monitorSizeRange.contains(sizeFactor) else { return nil }
        let sbs = isSideBySide(width: screenWidth, height: screenHeight)
        let aspect = Double(screenWidth) / (sbs ? 2 : 1) / Double(screenHeight)
        var tanW = oneHostRenderTanX
        if let fx, fx.isFinite, monitorFxRange.contains(fx) { tanW = monitorPanelWidth / 2 / fx }
        let widest = tanW / aspect
        let tallest: Double
        if let ref = refDiagonalInches, ref.isFinite, monitorReferenceRange.contains(ref) {
            tallest = referenceTanY(ref)
        } else {
            guard widest <= referenceTanY(monitorReferenceInches) else { return nil }
            tallest = widest
        }
        let deg = 2 * atan(sizeFactor * min(widest, tallest)) * 180 / Double.pi
        return deg.isFinite && deg > 0 ? deg : nil
    }

    /// Build 40: the reference diagonal (the screen at size factor 1.00 and 4 m, inches) derived from one reading of
    /// the glasses' menu, and how far its rounding lets it be out.
    public struct MonitorReference: Equatable, Sendable {
        /// The reference diagonal, inches: inches 4 / (S D).
        public var inches: Double
        /// The menu's diagonal (10425) it came from, inches: the larger, the less its rounding to whole inches matters.
        public var readInches: Double
        /// The range the true reference lies in, from the menu's whole inches being rounded or cut (38.5 read as 38 on
        /// a 1S): readInches - 0.5 to readInches + 1, scaled as inches is.
        public var low: Double
        public var high: Double
    }

    /// Build 40: the reference diagonal from one reading of the menu's diagonal [inches] (10425), the size factor
    /// (10397) and the distance in metres (10400): inches 4 / (S D), because the menu's diagonal grows with both (a 1S:
    /// 3D at 1 m, 38 in at 1.00, 152; 2D at 1 m, 146 in at 3.80, 153.7; 154 at 4 m and 1.00). nil when any is missing,
    /// no number or not above 0, the size factor is outside monitorSizeRange, or the result is outside
    /// monitorReferenceRange.
    public static func monitorReference(inches: Double?, sizeFactor: Double?, distance: Double?) -> MonitorReference? {
        guard let inches, let s = sizeFactor, let d = distance, inches.isFinite, inches > 0, s.isFinite,
              monitorSizeRange.contains(s), d.isFinite, d > 0 else { return nil }
        let scale = monitorReferenceDistance / (s * d)
        let ref = inches * scale
        guard ref.isFinite, monitorReferenceRange.contains(ref) else { return nil }
        return MonitorReference(inches: ref, readInches: inches, low: (inches - 0.5) * scale, high: (inches + 1) * scale)
    }

    /// Build 40: which reference to go on with, the one kept so far on this link or a [new] one just derived from a
    /// read of the glasses' picture, and the disagreeing one waiting to be confirmed ([pending]). The menu shows whole
    /// inches, so a reading at a small diagonal (38 in at 1 m) is several inches out once scaled, where one at a large
    /// diagonal is not: a new reading that agrees with the kept one (the kept value inside its range) replaces it only
    /// when from more inches. Build 40, review: one that disagrees replaces it only when the read before gave a
    /// disagreeing one too and the two agree (the pending value inside the new one's range); else it waits as pending.
    /// The three reads are a moment apart, so a read caught while the wearer changed the menu (3 m's 115 in with 4 m's
    /// distance) mixes two settings: alone it no longer replaces a good reference; the same twice is a real change.
    /// nil new (no reference from that read): the kept one, and nothing pending (two reads in a row are needed).
    public static func monitorReference(keeping kept: MonitorReference?, pending: MonitorReference?,
                                        new: MonitorReference?) -> (kept: MonitorReference?, pending: MonitorReference?) {
        guard let new else { return (kept, nil) }
        guard let kept else { return (new, nil) }
        if kept.inches >= new.low && kept.inches <= new.high {
            return (kept.readInches >= new.readInches ? kept : new, nil)
        }
        if let p = pending, p.inches >= new.low && p.inches <= new.high { return (new, nil) }
        return (kept, new)
    }

    /// The vertical angle a picture [height] tall takes at [distance] (metres; its sign ignored, the glasses give the
    /// picture's place at z -4.00), degrees: 2 atan(h / 2|d|). nil for no number, or none above 0.
    public static func fovYDeg(height: Double, distance: Double) -> Double? {
        let d = abs(distance)
        guard height.isFinite, height > 0, d.isFinite, d > 0 else { return nil }
        return 2 * atan(height / (2 * d)) * 180 / Double.pi
    }
}
