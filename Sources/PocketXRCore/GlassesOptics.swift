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
    /// The field of view check logs it beside what the glasses say; nothing the app draws uses it yet. nil for a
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

    /// The vertical angle a picture [height] tall takes at [distance] (metres; its sign ignored, the glasses give the
    /// picture's place at z -4.00), degrees: 2 atan(h / 2|d|). nil for no number, or none above 0.
    public static func fovYDeg(height: Double, distance: Double) -> Double? {
        let d = abs(distance)
        guard height.isFinite, height > 0, d.isFinite, d > 0 else { return nil }
        return 2 * atan(height / (2 * d)) * 180 / Double.pi
    }
}
