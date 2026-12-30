import Foundation

/// Build 39: the field of view check (Settings, Developer, "Field of view check (60 s)"; docs/FIELD-OF-VIEW.md), a
/// diagnostic to pin down how tall the glasses' own picture is in their normal (monitor) mode on the One family. The
/// app draws the Space at the One's published 50 degree diagonal (25.8 degrees tall) in every mode; a model from the
/// user's reverse engineering (GlassesOptics.monitorQuad) predicts the glasses' virtual screen instead, and fits three
/// status lines a 1S logged. This collects what is needed to confirm it: while the wearer changes the picture size and
/// distance in the glasses' menu, in 2D and 3D, the glasses' compositor's status line (the virtual screen it draws, its
/// "quad") beside what the control link reads (the menu's diagonal, 10425; the size factor, 10397; the distance, 10400;
/// the space mode, Ultrawide and 3D).
///
/// Nothing here sends anything. The check changes nothing the app draws.
///
/// Build 40: what the check found on a 1S (docs/FIELD-OF-VIEW.md) is GlassesOptics.monitorFovYDeg, which the app now
/// draws the Space with on the One family in normal mode; the "app draws" in each line is that angle as in use.
///
/// Pure: the parser of the compositor's status line, and the log of a check (FovCheckLog). The app gathers the lines
/// and the readings, and logs what this returns. Raw lines of the glasses' log are never logged (they can carry
/// identifiers): only the fields parsed here.
public enum FovCheckPlan {
    /// How long a check runs.
    public static let runS = 60.0
    /// The control link's reads, this often.
    public static let readEveryS = 3.0
    /// The most status lines a check logs (they come every 1000 frames, about one in 8 s at 120 Hz).
    public static let maxStatusLines = 60
    /// The most lines of readings a check logs.
    public static let maxReadingLines = 60

    /// The compositor's status line, every 1000 frames: `[Flinger] space:1 scene:0 plane:0 percep:2 dp_in:0
    /// fps:119_120 duty:0.90 src/read_2979/2999:1840x1152 quad:2.91x1.82(-0.0027,-0.0143,-4.00) fov:(0.95,0.95,0.95)`.
    /// Each field nil when the line doesn't give it (or gives it in some other form).
    public struct FlingerStatus: Equatable, Sendable {
        public var scene: Int?
        public var percep: Int?
        public var fps: String?
        /// The part of each frame the glasses read, pixels.
        public var srcWidth: Int?
        public var srcHeight: Int?
        /// The virtual screen, metres: its size, and its centre (z is the distance, negative ahead).
        public var quadWidth: Double?
        public var quadHeight: Double?
        public var centreX: Double?
        public var centreY: Double?
        public var centreZ: Double?
        /// The three numbers after `fov:`; the first is taken as the picture's scale.
        public var fov: [Double]?
        public init() {}
    }

    static let number = "([-+]?(?:[0-9]+\\.?[0-9]*|\\.[0-9]+)(?:[eE][-+]?[0-9]+)?)"
    static let srcRe = try! NSRegularExpression(pattern: "src/read_[0-9]+/[0-9]+:([0-9]+)x([0-9]+)")
    static let quadRe = try! NSRegularExpression(
        pattern: "\\bquad:\(number)x\(number)(?:\\(\\s*\(number)\\s*,\\s*\(number)\\s*,\\s*\(number)\\s*\\))?")
    static let fovRe = try! NSRegularExpression(pattern: "\\bfov:\\(\\s*\(number)\\s*,\\s*\(number)\\s*,\\s*\(number)\\s*\\)")

    /// The groups of [re]'s first match in [s] (nil for a group that took no part), or nil with no match.
    static func groups(_ re: NSRegularExpression, _ s: String) -> [String?]? {
        guard let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (1..<m.numberOfRanges).map { i in Range(m.range(at: i), in: s).map { String(s[$0]) } }
    }

    static func finite(_ s: String?) -> Double? {
        guard let s, let v = Double(s), v.isFinite else { return nil }
        return v
    }

    /// The status in [line], or nil when it is not the compositor's status line (one with `scene:` and a number,
    /// as HostRenderTestPlan.status reads it). Numbers that aren't finite are left out.
    public static func flingerStatus(_ line: String) -> FlingerStatus? {
        // Review, build 39: a compositor status line has its source or its quad, so another kept line that only names a
        // scene ("SetGlassesSceneMode scene:1") isn't taken for one.
        guard line.contains("src/read_") || line.contains("quad:"), let base = HostRenderTestPlan.status(line) else { return nil }
        var s = FlingerStatus()
        s.scene = base.scene
        s.percep = base.percep
        s.fps = base.fps
        if let g = groups(srcRe, line), g.count == 2, let w = g[0].flatMap({ Int($0) }), let h = g[1].flatMap({ Int($0) }),
           w > 0, h > 0 {
            s.srcWidth = w
            s.srcHeight = h
        }
        if let g = groups(quadRe, line), g.count == 5, let w = finite(g[0]), let h = finite(g[1]) {
            s.quadWidth = w
            s.quadHeight = h
            if let x = finite(g[2]), let y = finite(g[3]), let z = finite(g[4]) {
                s.centreX = x
                s.centreY = y
                s.centreZ = z
            }
        }
        if let g = groups(fovRe, line), g.count == 3 {
            let v = g.compactMap { finite($0) }
            if v.count == 3 { s.fov = v }
        }
        return s
    }

    /// What the control link read for the check, nil for not read: the menu's diagonal (10425), the size factor
    /// (10397), the distance (10400), the space mode (10421), Ultrawide (10277), 3D (10273).
    public struct Readings: Equatable, Sendable {
        public var diagonalInches: Double?
        public var size: Double?
        public var distance: Double?
        public var spaceMode: Int?
        public var ultrawide: Int?
        public var stereo: Int?
        public init(diagonalInches: Double? = nil, size: Double? = nil, distance: Double? = nil, spaceMode: Int? = nil,
                    ultrawide: Int? = nil, stereo: Int? = nil) {
            self.diagonalInches = diagonalInches
            self.size = size
            self.distance = distance
            self.spaceMode = spaceMode
            self.ultrawide = ultrawide
            self.stereo = stereo
        }

        public var line: String {
            func show(_ v: Int?) -> String { v.map { "\($0)" } ?? "not read" }
            func show(_ v: Double?, _ format: String) -> String { v.map { String(format: format, $0) } ?? "not read" }
            return "diagonal \(show(diagonalInches, "%.0f in")) (10425), size factor \(show(size, "%.2f")) (10397), "
                + "distance \(show(distance, "%.1f m")) (10400), space mode \(show(spaceMode)) (10421), "
                + "Ultrawide \(show(ultrawide)) (10277), 3D \(show(stereo)) (10273)"
        }
    }

    /// What a status line is set beside: the displays' fx, the angle the app draws at, the glasses' screen as the phone
    /// sees it, and the readings.
    public struct Context: Equatable, Sendable {
        public var fx: Double
        /// The fx came from the glasses' factory calibration (else GlassesOptics.monitorFallbackFx).
        public var fxFromCalibration: Bool
        public var appFovYDeg: Double
        public var screenWidth: Int
        public var screenHeight: Int
        public var readings: Readings
        public init(fx: Double, fxFromCalibration: Bool, appFovYDeg: Double, screenWidth: Int, screenHeight: Int,
                    readings: Readings) {
            self.fx = fx
            self.fxFromCalibration = fxFromCalibration
            self.appFovYDeg = appFovYDeg
            self.screenWidth = screenWidth
            self.screenHeight = screenHeight
            self.readings = readings
        }
    }

    /// The field of view a status line shows: the quad's height at its distance (|z|, else 10400's distance), degrees,
    /// per eye (the height is each eye's in 2D and 3D alike); nil without a height or a distance.
    public static func measuredFovYDeg(_ s: FlingerStatus, fallbackDistance: Double?) -> Double? {
        guard let h = s.quadHeight, let d = s.centreZ ?? fallbackDistance else { return nil }
        return GlassesOptics.fovYDeg(height: h, distance: d)
    }

    /// The model's quad for a status line's src at [scale] (GlassesOptics.monitorQuad), at the line's distance (|z|,
    /// else [fallbackDistance], else 4 m; the angle doesn't depend on it); nil without a src.
    public static func model(_ s: FlingerStatus, scale: Double, fx: Double, fallbackDistance: Double?) -> GlassesOptics.MonitorQuad? {
        guard let w = s.srcWidth, let h = s.srcHeight else { return nil }
        let d = s.centreZ.map { abs($0) } ?? fallbackDistance ?? GlassesOptics.monitorReferenceDistance
        return GlassesOptics.monitorQuad(srcWidth: w, srcHeight: h, sideBySide: GlassesOptics.isSideBySide(width: w, height: h),
                                         scale: scale, distance: d, fx: fx)
    }

    /// One status line for the log, [elapsed] seconds into the check: what the glasses say, the angle that is, the
    /// model's beside it, the app's, and the screen and readings.
    public static func line(_ s: FlingerStatus, elapsed: Double, context c: Context) -> String {
        func f2(_ v: Double) -> String { String(format: "%.2f", v) }
        func deg(_ v: Double?) -> String { v.map { String(format: "%.1f°", $0) } ?? "?" }
        let src = s.srcWidth.flatMap { w in s.srcHeight.map { "\(w)x\($0)" } } ?? "not given"
        var quad = "not given"
        if let w = s.quadWidth, let h = s.quadHeight {
            quad = "\(f2(w))x\(f2(h))"
            if let x = s.centreX, let y = s.centreY, let z = s.centreZ {
                quad += String(format: " at %.2f m (%.4f, %.4f)", abs(z), x, y)
            }
        }
        let fov = s.fov.map { "(" + $0.map { f2($0) }.joined(separator: ",") + ")" } ?? "not given"
        let sbs = s.srcWidth.flatMap { w in s.srcHeight.map { GlassesOptics.isSideBySide(width: w, height: $0) } } ?? false
        let fallback = c.readings.distance
        let measured = measuredFovYDeg(s, fallbackDistance: fallback)
        let measuredText = measured.map {
            "measured \(deg($0)) tall per eye" + (s.centreZ == nil ? " (at 10400's distance)" : "")
        } ?? "measured: not known (no quad height or distance)"
        var modelText = "no model (no src)"
        if let one = model(s, scale: 1, fx: c.fx, fallbackDistance: fallback) {
            modelText = "model "
            if let scale = s.fov?.first, scale > 0, let m = model(s, scale: scale, fx: c.fx, fallbackDistance: fallback) {
                modelText += "\(deg(m.fovYDeg)) (quad \(f2(m.quadWidth))x\(f2(m.height))) at the fov factor, "
            }
            modelText += "\(deg(one.fovYDeg)) (quad \(f2(one.quadWidth))x\(f2(one.height))) at 1.00"
        }
        let fxText = String(format: "fx %.1f%@", c.fx, c.fxFromCalibration ? "" : " (not read from the glasses; a 1S's)")
        let screen = c.screenWidth > 0 ? "\(c.screenWidth)x\(c.screenHeight)" : "not connected"
        let diagonal = c.readings.diagonalInches.map { String(format: "%.0f in", $0) } ?? "diagonal not read"
        let distance = c.readings.distance.map { String(format: "%.1f m", $0) } ?? "distance not read"
        return String(format: "fov check (%.1f s): glasses src ", elapsed) + src + (sbs ? " (side by side)" : "")
            + ", quad \(quad), fov \(fov), scene \(show(s.scene)), percep \(show(s.percep)) → \(measuredText); "
            + "\(modelText); \(fxText); "
            + "app draws \(deg(c.appFovYDeg)); screen \(screen), \(diagonal), \(distance)"
    }

    static func show(_ v: Int?) -> String { v.map { "\($0)" } ?? "?" }

    /// What makes a status line worth logging again: its src, quad (size and distance), fov triple, scene and tracker.
    /// The fps and the centre's x and y (which may jitter) don't.
    public struct StatusKey: Equatable, Sendable {
        public var scene: Int?
        public var percep: Int?
        public var srcWidth: Int?
        public var srcHeight: Int?
        public var quadWidth: Double?
        public var quadHeight: Double?
        public var centreZ: Double?
        public var fov: [Double]?

        public init(_ s: FlingerStatus) {
            scene = s.scene
            percep = s.percep
            srcWidth = s.srcWidth
            srcHeight = s.srcHeight
            quadWidth = s.quadWidth
            quadHeight = s.quadHeight
            centreZ = s.centreZ
            fov = s.fov
        }
    }
}

/// Build 39: one field of view check's log (FovCheckPlan), fed the glasses' kept log lines and the control link's
/// readings, with the host time; it returns the lines to log. Raw lines are never returned, only parsed fields.
public struct FovCheckLog: Sendable {
    private let start: Double
    private var lastStatus: FovCheckPlan.StatusKey?
    private var lastReadings: FovCheckPlan.Readings?
    /// Status lines from the glasses, those logged (the first and each change), and changes past the cap.
    public private(set) var statusLines = 0
    public private(set) var statusLogged = 0
    public private(set) var statusChanges = 0
    /// Changes of the readings after the first, and the reading lines logged.
    public private(set) var settingChanges = 0
    private var readingLines = 0

    public init(start: Double) {
        self.start = start
    }

    /// A kept line of the glasses' log at host time [now]: a line to log when it is a status line that differs from
    /// the last one logged (src, quad, fov triple, scene, tracker), else none.
    public mutating func take(_ line: String, now: Double, context: FovCheckPlan.Context) -> [String] {
        guard let s = FovCheckPlan.flingerStatus(line) else { return [] }
        statusLines += 1
        let key = FovCheckPlan.StatusKey(s)
        guard key != lastStatus else { return [] }
        if lastStatus != nil { statusChanges += 1 }
        lastStatus = key
        guard statusLogged < FovCheckPlan.maxStatusLines else { return [] }
        statusLogged += 1
        return [FovCheckPlan.line(s, elapsed: now - start, context: context)]
    }

    /// The control link's readings at host time [now]: a line to log for the first, and for each change after it.
    public mutating func readings(_ r: FovCheckPlan.Readings, now: Double) -> [String] {
        guard r != lastReadings else { return [] }
        let first = lastReadings == nil
        if !first { settingChanges += 1 }
        lastReadings = r
        guard readingLines < FovCheckPlan.maxReadingLines else { return [] }
        readingLines += 1
        return [String(format: "fov check (%.1f s): the glasses read %@", now - start, first ? "at the start: " : "now: ") + r.line]
    }

    /// The last line, as the check ends at host time [now] for [why].
    public func summary(now: Double, why: String) -> String {
        String(format: "fov check: done after %.1f s (%@): ", now - start, why)
            + "\(statusLines) status lines from the glasses, \(statusChanges) changes among them (\(statusLogged) logged); "
            + "\(settingChanges) changes in what the control link read"
    }
}
