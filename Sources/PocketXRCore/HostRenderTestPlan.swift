import Foundation

/// The host render test (Settings, "Host render test (3D, 3 min)"): one press finds out whether the XREAL One family's
/// glasses take host render (HostRender) from 3D side by side, 3840x1080 at 60 Hz, each eye's half 1920x1080. The
/// first try, in 2D at 1920x1200, never got the records read; Pocket XR for Android, XREAL's own iOS SDK and the Aura
/// all point to 3D side by side.
///
/// By default the record is fixed (frameRecord is the per-frame option's), built once and drawn unchanged on every frame
/// (Android's 3D record test D, GlassesWarp.kt), in
/// xreal-spatial-desk's format for the glasses' 3D input (lsrcard.c `payload` with two eyes): buffer mode 1, entries
/// for eye 0 and eye 1, the GUID named (the remote tracker, 3DoF), signed tangents of one eye's half from a 1S's
/// calibration, no turn (the identity), the plane far away, no pose time, frame 1. The same bytes go at x = 0 of each
/// eye's half (x = 0 and x = 1920), over the top two rows, as Android's test D and lsrcard lay them: the glasses read
/// one eye's buffer, a row of which carries at most 1920 / 9 - 4 = 209 bytes.
///
/// Pure: the bytes, the places and the reading of the glasses' log; the app draws and sends.
public enum HostRenderTestPlan {
    /// The glasses' 3D side by side input, pixels.
    public static let pictureWidth = 3840
    public static let pictureHeight = 1080
    /// How long the test holds host render, seconds (60 until build 23, as Android's FIXED_TEST_MS; 3 minutes since,
    /// to count the glasses' drops at one display rate).
    public static let runS = 180.0
    /// How long the glasses' screen is waited for in 3840x1080 after 3D is asked for, seconds.
    public static let screenWaitS = 10.0
    /// Android's guard (GlassesWarp.kt, MIN_GLASSES_UP_MS): no scene mode 1 to glasses up less than this. iOS can't read
    /// the glasses' uptime (their heartbeat's clock), so the control link must have been open this long instead.
    public static let minUpS = 30.0
    /// Records and poses this long before scene mode 1, as xreal-spatial-desk's desk.py (LSR_AFTER_S): the frames carry
    /// their records by the time scene mode 1 goes out.
    public static let recordsBeforeSceneS = 2.0
    /// Scene mode 0 tries on the open link at the end (Android sends it again until answered, MAX_RESTORE_TRIES 10; each
    /// try here waits the control link's 3 s for its answer).
    public static let sceneOffTries = 3
    /// The record's frame number: one record, the same every frame.
    public static let frame: UInt64 = 1

    /// A rectangle of the glasses' picture, pixels from its top left corner.
    public struct PixelRect: Equatable, Sendable, CustomStringConvertible {
        public let x: Int, y: Int, width: Int, height: Int
        public init(x: Int, y: Int, width: Int, height: Int) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
        }
        public var description: String { "x \(x) y \(y) \(width)x\(height)" }
    }

    /// Whether a screen [width] x [height] (pixels) is the glasses' 3D side by side input.
    public static func isSideBySide(width: Int, height: Int) -> Bool {
        width == pictureWidth && height == pictureHeight
    }

    /// The half angle tangents of one eye's half [eyeWidth] x [eyeHeight]: across, a 1S's 960 / fx
    /// (GlassesOptics.oneHostRenderTanX, xreal-spatial-desk's notes), and up, that for the half's shape, as lsrcard's
    /// `tan_y = tan_x * h / eye_w`.
    public static func tangents(eyeWidth: Int, eyeHeight: Int) -> (x: Float, y: Float) {
        let tx = GlassesOptics.oneHostRenderTanX
        return (Float(tx), Float(tx * Double(max(eyeHeight, 1)) / Double(max(eyeWidth, 1))))
    }

    /// The fixed record for a side by side picture [width] x [height]: see the type's comment.
    public static func record(width: Int = pictureWidth, height: Int = pictureHeight) -> [UInt8] {
        let t = tangents(eyeWidth: width / 2, eyeHeight: height)
        return HostRender.record(.identity, tanX: t.x, tanY: t.y, poseNs: 0, frame: frame, named: true, eyes: 2)
    }

    /// A frame's own record, for frames drawn per frame (PoseTiming.Options.perFrame): the head pose [head] the frame
    /// was drawn from, [poseNs] the time on the glasses' clock it was predicted for, frame number [frame]; otherwise as
    /// the fixed record.
    public static func frameRecord(head: Quat, poseNs: UInt64, frame: UInt64,
                                   width: Int = pictureWidth, height: Int = pictureHeight) -> [UInt8] {
        let t = tangents(eyeWidth: width / 2, eyeHeight: height)
        return HostRender.record(head, tanX: t.x, tanY: t.y, poseNs: poseNs, frame: frame, named: true, eyes: 2)
    }

    /// The glasses' clock (ns) at host time [target] (seconds), from the newest sample's pair of times; 0 when there
    /// is none or the result would not be a time (the record then says no pose time, as the fixed one).
    public static func deviceNs(atHost target: Double, sampleHost: Double, sampleDeviceNs: UInt64) -> UInt64 {
        guard sampleDeviceNs != 0, target.isFinite, sampleHost.isFinite else { return 0 }
        let ahead = (target - sampleHost) * 1e9
        guard abs(ahead) < 1e9 else { return 0 }
        let r = Double(sampleDeviceNs) + ahead
        return r > 0 ? UInt64(r) : 0
    }

    /// One eye's row of the record, RGBA, [width] / 2 pixels; nil if it doesn't fit.
    public static func eyeRow(_ record: [UInt8], width: Int = pictureWidth) -> [UInt8]? {
        guard width > 0, width % 2 == 0 else { return nil }
        return HostRender.row(record, width: width / 2)
    }

    /// Where the two copies go in a side by side picture [width] wide: x = 0 and x = width / 2, the top two rows, each
    /// one eye's half wide. Empty for an odd or empty width.
    public static func rects(width: Int = pictureWidth) -> [PixelRect] {
        guard width > 0, width % 2 == 0 else { return [] }
        let half = width / 2
        return [0, half].map { PixelRect(x: $0, y: 0, width: half, height: HostRender.recordRows) }
    }

    /// The pixels the record itself takes from each copy's left edge (its framing included); black after them.
    public static func usedPixels(_ record: [UInt8]) -> Int {
        (record.count + HostRender.framing) * HostRender.pixelsPerByte
    }

    /// [bytes] as hex, the first [count] of them.
    public static func hex(_ bytes: [UInt8], count: Int = 24) -> String {
        bytes.prefix(count).map { String(format: "%02x", $0) }.joined(separator: " ")
    }

    /// How much longer to wait before scene mode 1, for a control link open [linkOpenS] seconds.
    public static func guardWaitS(linkOpenS: Double) -> Double {
        guard linkOpenS.isFinite else { return minUpS }
        return max(0, minUpS - max(0, linkOpenS))
    }

    // MARK: the glasses' own log

    /// What the compositor's status line says (every 1000 frames: `space:1 scene:1 plane:0 percep:100 dp_in:0
    /// fps:60_60 … src/read_0/0:1920x1198`): host render is scene 1 with tracker 100.
    public struct Status: Equatable, Sendable {
        public var scene: Int?
        public var percep: Int?
        public var fps: String?
        public var src: String?
    }

    static let sceneRe = try! NSRegularExpression(pattern: "\\bscene:(\\d+)")
    static let percepRe = try! NSRegularExpression(pattern: "\\bpercep:(\\d+)")
    static let fpsRe = try! NSRegularExpression(pattern: "\\bfps:([0-9_]+)")
    static let srcRe = try! NSRegularExpression(pattern: "src/read_\\d+/\\d+:(\\d+x\\d+)")
    static let changedRe = try! NSRegularExpression(pattern: "scene_mode changed from:\\s*(\\d+)\\s*to\\s*(\\d+)",
                                                    options: [.caseInsensitive])

    private static func first(_ re: NSRegularExpression, _ s: String) -> String? {
        guard let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), m.numberOfRanges > 1,
              let r = Range(m.range(at: 1), in: s) else { return nil }
        return String(s[r])
    }

    /// The status in [line], or nil if it is not the compositor's status line.
    public static func status(_ line: String) -> Status? {
        guard let scene = first(sceneRe, line) else { return nil }
        return Status(scene: Int(scene), percep: first(percepRe, line).flatMap { Int($0) },
                      fps: first(fpsRe, line), src: first(srcRe, line))
    }

    /// The display rate in a brightness line (`Current brightness perception_type:100 oled_resolution:3 key 0:90:0`):
    /// the tracker (2 the glasses' own, 100 host render's remote one), their display mode number and its rate, Hz. The
    /// glasses log one each time the display is set up again.
    public struct DisplayRate: Equatable, Sendable, CustomStringConvertible {
        public var perception: Int
        public var oled: Int
        public var hz: Int
        public init(perception: Int, oled: Int, hz: Int) {
            self.perception = perception
            self.oled = oled
            self.hz = hz
        }
        public var description: String { "\(hz) Hz (display mode \(oled), tracker \(perception))" }
    }

    static let rateRe = try! NSRegularExpression(pattern: "perception_type:(\\d+)\\s+oled_resolution:(\\d+)\\s+key\\s+\\d+:(\\d+)")

    /// The display rate a brightness line gives, else nil.
    public static func displayRate(_ line: String) -> DisplayRate? {
        guard let m = rateRe.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)), m.numberOfRanges > 3 else { return nil }
        func n(_ i: Int) -> Int? { Range(m.range(at: i), in: line).flatMap { Int(line[$0]) } }
        guard let p = n(1), let o = n(2), let hz = n(3), hz > 0, hz <= 1000 else { return nil }
        return DisplayRate(perception: p, oled: o, hz: hz)
    }

    /// The display rate, Hz, in a status line's fps ("60_90": 60 frames in, the display at 90), else nil.
    public static func displayHz(fps: String?) -> Int? {
        guard let f = fps else { return nil }
        let parts = f.split(separator: "_")
        guard parts.count == 2 else { return nil }
        return Int(parts[1])
    }

    /// The glasses' running error counts (`not_shown:272 skip:10 addr_mismatch:7 pose_error:15 metadata_size_error:0`),
    /// counted since they started, so a run's own is the change between its first and last line.
    public struct Counts: Equatable, Sendable {
        public var notShown = 0, skip = 0, addrMismatch = 0, poseError = 0, metadataSize = 0
        public init(notShown: Int = 0, skip: Int = 0, addrMismatch: Int = 0, poseError: Int = 0, metadataSize: Int = 0) {
            self.notShown = notShown
            self.skip = skip
            self.addrMismatch = addrMismatch
            self.poseError = poseError
            self.metadataSize = metadataSize
        }

        /// [self] minus [earlier], field by field (a count that went down, the glasses restarting, counts from 0).
        public func since(_ earlier: Counts) -> Counts {
            func d(_ a: Int, _ b: Int) -> Int { a >= b ? a - b : a }
            return Counts(notShown: d(notShown, earlier.notShown), skip: d(skip, earlier.skip),
                          addrMismatch: d(addrMismatch, earlier.addrMismatch), poseError: d(poseError, earlier.poseError),
                          metadataSize: d(metadataSize, earlier.metadataSize))
        }

        public var line: String {
            "not shown \(notShown), skipped \(skip), address mismatch \(addrMismatch), pose error \(poseError), metadata size \(metadataSize)"
        }
    }

    static let countsRe = try! NSRegularExpression(
        pattern: "not_shown:(\\d+)\\s+skip:(\\d+)\\s+addr_mismatch:(\\d+)\\s+pose_error:(\\d+)\\s+metadata_size_error:(\\d+)")

    /// The error counts in a counts line, else nil.
    public static func counts(_ line: String) -> Counts? {
        guard let m = countsRe.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)), m.numberOfRanges > 5 else { return nil }
        var v = [Int]()
        for i in 1...5 {
            guard let r = Range(m.range(at: i), in: line), let n = Int(line[r]) else { return nil }
            v.append(n)
        }
        return Counts(notShown: v[0], skip: v[1], addrMismatch: v[2], poseError: v[3], metadataSize: v[4])
    }

    /// The scene mode a `scene_mode changed from: a to b` line went to, else nil.
    public static func sceneChange(_ line: String) -> Int? {
        guard let m = changedRe.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)), m.numberOfRanges > 2,
              let r = Range(m.range(at: 2), in: line) else { return nil }
        return Int(line[r])
    }

    /// The scene mode a `scene_mode changed from: a to b` line came from, else nil.
    public static func sceneChangeFrom(_ line: String) -> Int? {
        guard let m = changedRe.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)), m.numberOfRanges > 2,
              let r = Range(m.range(at: 1), in: line) else { return nil }
        return Int(line[r])
    }

    /// Whether the part of each frame the glasses read ([src], "1920x1078") is the whole 3840x1080 input, less the record's
    /// two rows: one eye's half (1920 wide) or both (3840), at least 1078 tall. nil if [src] can't be read. In 2D the 1S
    /// held host render cleanly only reading its whole picture (1920x1198 of 1920x1200); reading a picture shrunk by its
    /// own screen size (1840x1152, 1840x1200) the record decoded but its dots stayed and the jitter remained.
    public static func srcFull(_ src: String) -> Bool? {
        let parts = src.split(separator: "x")
        guard parts.count == 2, let w = Int(parts[0]), let h = Int(parts[1]) else { return nil }
        return (w == pictureWidth || w == pictureWidth / 2) && h >= pictureHeight - HostRender.recordRows
    }

    /// What the test saw in the glasses' log, gathered line by line.
    public struct Seen: Equatable, Sendable {
        public var statusLines = 0
        /// A status line said scene 1, or the scene mode changed to 1.
        public var scene1 = false
        /// A status line said scene 1 with tracker 100: host render held.
        public var held = false
        /// The newest status line said scene 1 with tracker 100 (held now); any other status line, or a scene change
        /// to another mode, clears it.
        public var holdingNow = false
        /// The parts of each frame the glasses read (`src`), each once, in the order seen.
        public var srcSizes = [String]()
        public var fps = [String]()
        /// A status line read the whole input (srcFull), and one read less of it.
        public var srcFullSeen = false
        public var srcShrunkSeen = false
        /// The run's first and newest error counts (Counts); their difference is the run's own.
        public var firstCounts: Counts?
        public var lastCounts: Counts?
        /// Times the glasses' log said scene mode went from 1 to 0 (the test's own re-entry and end included).
        public var sceneDrops = 0
        /// The display rates the glasses gave under host render (tracker 100), each once, in the order seen.
        public var hostRates = [Int]()
        public init() {}

        /// The run's own error counts, or nil before two counts lines.
        public var runCounts: Counts? {
            guard let a = firstCounts, let b = lastCounts else { return nil }
            return b.since(a)
        }

        public mutating func take(_ line: String) {
            if let change = HostRenderTestPlan.sceneChange(line) {
                if change == 1 { scene1 = true } else { holdingNow = false }
                if change == 0, HostRenderTestPlan.sceneChangeFrom(line) == 1 { sceneDrops += 1 }
            }
            if let c = HostRenderTestPlan.counts(line) {
                if firstCounts == nil { firstCounts = c }
                lastCounts = c
            }
            if let r = HostRenderTestPlan.displayRate(line), r.perception == 100, !hostRates.contains(r.hz) { hostRates.append(r.hz) }
            guard let s = HostRenderTestPlan.status(line) else { return }
            statusLines += 1
            holdingNow = s.scene == 1 && s.percep == 100
            if s.scene == 1 {
                scene1 = true
                if s.percep == 100 { held = true }
            }
            if let src = s.src {
                if !srcSizes.contains(src) { srcSizes.append(src) }
                switch HostRenderTestPlan.srcFull(src) {
                case true?: srcFullSeen = true
                case false?: srcShrunkSeen = true
                case nil: break
                }
            }
            if let f = s.fps, !fps.contains(f) { fps.append(f) }
            if s.percep == 100, let hz = HostRenderTestPlan.displayHz(fps: s.fps), !hostRates.contains(hz) { hostRates.append(hz) }
        }
    }

    /// Whether the src sizes seen were the whole input: "yes", "no", "mixed" or "unknown".
    public static func srcVerdict(_ seen: Seen) -> String {
        switch (seen.srcFullSeen, seen.srcShrunkSeen) {
        case (true, false): return "yes"
        case (false, true): return "no"
        case (true, true): return "mixed"
        case (false, false): return "unknown"
        }
    }

    /// The one line summary for "host render test: done". [confirmed3D]: the glasses read back 3D side by side.
    public static func summary(_ seen: Seen, sceneAnswer: Int?, sceneSent: Bool, confirmed3D: Bool, why: String,
                               noSceneMode: Bool = false) -> String {
        let answer = !sceneSent ? (noSceneMode ? "not sent (the glasses' own display rate)" : "not sent") : (sceneAnswer.map { $0 == 0 ? "accepted" : "refused (result \($0))" } ?? "not answered")
        let held = seen.held ? "yes" : seen.scene1 ? "no (scene 1 seen, never with tracker 100)" : "no (no scene 1 seen)"
        let src = seen.srcSizes.isEmpty ? "none" : seen.srcSizes.joined(separator: ", ")
        let fps = seen.fps.isEmpty ? "" : "; fps \(seen.fps.joined(separator: ", "))"
        let rates = seen.hostRates.isEmpty ? "" : "; display under host render " + seen.hostRates.map { "\($0) Hz" }.joined(separator: ", ")
        let errors = seen.runCounts.map { "; the glasses' errors this run: \($0.line)" } ?? ""
        return "\(why); 3D confirmed \(confirmed3D ? "yes" : "no"); scene mode 1 \(answer); scene:1 percep:100 seen \(held); "
            + "src full size \(srcVerdict(seen)) (src \(src)) in \(seen.statusLines) status lines\(fps)\(rates); "
            + "scene 1 to 0 \(seen.sceneDrops) times (the test's own included)\(errors)"
    }

    /// Build 29: the gyro's offset in the head fusion at [when] ("as the poses start"), for the log: whether still
    /// spells of four seconds (HeadFusion's static windows, build 33; two seconds before) have measured it ([sinceOpen]
    /// of its still spells since the sensor stream last opened, so since the glasses were last plugged in: the fusion
    /// outlives a re-plug), or it runs from the one saved last time ([legacySeed]: saved by build 32 or earlier, by the
    /// old still check), or is not known at all; and its value in degrees a second (the fusion's axes: x right, y up,
    /// z back). Build 33: also how often eight still seconds that disagreed with it were taken afresh, and whether a
    /// still window that read it differently waits for four more still seconds to agree.
    public static func biasLine(_ b: HeadFusion.BiasState, sinceOpen: Int, when: String,
                                legacySeed: Bool = false) -> String {
        let d: SIMD3<Double> = b.radS * (180 / Double.pi)
        let value: String = String(format: "x %+.3f, y %+.3f, z %+.3f deg/s", d.x, d.y, d.z)
        let head: String = "host render test: the gyro's offset \(when): "
        let waits: String = "a still window that read it more than 0.11 deg/s apart waits for four more still seconds to agree"
        if b.ready {
            let n: Int = b.remeasures
            let afresh: String = n > 0
                ? "; taken afresh \(n) time\(n == 1 ? "" : "s") when eight still seconds agreed with each other but not with it"
                : ""
            return head + "\(value); measured in \(b.rests) still spell\(b.rests == 1 ? "" : "s") of four seconds, "
                + "\(sinceOpen) of them since the sensor stream last opened" + afresh + (b.pending ? "; " + waits : "")
        }
        if b.seeded {
            let source: String = legacySeed ? " (saved by build 32 or earlier, by the old still check)" : ""
            return head + "\(value), the one saved last time\(source); not measured yet ("
                + (b.pending ? waits : "no four still seconds so far") + ")"
        }
        return head + "not known (no four still seconds so far, and none saved): the gyro runs as it reads, so a tilt "
            + "held in a turn drifts by its whole offset"
    }

    /// Build 30: how the tilt followed the accelerometer while the poses went, as one line: of the steps that
    /// followed it, how many did so gently. With the gentle pull asked for and none gentle, the gyro's offset was
    /// not known (HeadFusion.pull).
    public static func pullLine(followed: Int, gentle: Int, asked: Bool) -> String {
        let share: Int = followed > 0 ? gentle * 100 / followed : 0
        var line: String = "host render test: the tilt followed the accelerometer in \(followed) steps while the poses went, "
            + "\(gentle) of them gently (\(share)%: \(HeadFusion.gentleKp) a second with the head quiet and "
            + "\(HeadFusion.gentleKpMoving) with it moving, in place of \(HeadFusion.kp))"
        if asked, gentle == 0 { line += "; asked for but never used: the gyro's offset was not known" }
        if !asked, gentle == 0 { line += "; not asked for" }
        return line
    }

    /// Build 28: the run's tilt holds as one line: where the tracking's up stood against the accelerometer's before
    /// each quick turn and as its hold ended. The [shown] fastest of [r] (the run's, the last kept of [all]), in order.
    public static func tiltReleasesLine(_ r: [HeadFusion.TiltRelease], all: Int, shown: Int = 12) -> String {
        let head = "host render test: the tracking's tilt against the accelerometer around each quick turn"
        guard all > 0 else {
            return head + ": none measured (no turn above the hold's rate, the hold off, or the head never calm after one)"
        }
        guard !r.isEmpty else { return head + ": \(all) measured, none kept" }
        func signed(_ v: Double) -> String { String(format: "%+.1f", v) }
        let fastest = r.indices.sorted { r[$0].peakDegS > r[$1].peakDegS }.prefix(max(1, shown)).sorted()
        var parts = [String]()
        for i in fastest {
            let t = r[i]
            let turned: String = "yaw \(signed(t.turnedDeg.y)) pitch \(signed(t.turnedDeg.x)) roll \(signed(t.turnedDeg.z))"
            let timing: String = String(format: "%.2f s, peak %.0f deg/s", t.heldS, t.peakDegS)
            let before: String = "before roll \(signed(t.beforeDeg.z)) pitch \(signed(t.beforeDeg.x))"
            let after: String = "after roll \(signed(t.offDeg.z)) pitch \(signed(t.offDeg.x))"
            let spread: String = String(format: "spread %.1f deg", t.spreadDeg)
            let limit: String = t.capped ? " (the hold ended at its limit, not by the head going calm)" : ""
            parts.append("\(i + 1): turned \(turned) deg in \(timing): \(before), \(after), \(spread)\(limit)")
        }
        let calm = r.filter { !$0.capped }
        let worstRoll: Double = calm.map { abs($0.offDeg.z) }.max() ?? 0
        let worstPitch: Double = calm.map { abs($0.offDeg.x) }.max() ?? 0
        let counts: String = "; \(all) measured in all, \(r.count) kept, the \(parts.count) fastest shown"
        let worst: String = calm.isEmpty ? "; none of the kept ended with the head calm"
            : String(format: "; the largest after, of the kept that ended with the head calm: roll %.1f, pitch %.1f deg", worstRoll, worstPitch)
        return head + " (degrees the tracking's up has too much of, the sign as the turn's; the gyro alone ran between before and after;"
            + " the accelerometer also reads the head's own stopping, so a large spread is a poor reading): "
            + parts.joined(separator: "; ") + counts + worst
    }
}
