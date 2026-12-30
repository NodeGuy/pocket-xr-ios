import Foundation

/// The host render test's pose timing controls (Settings, under "Host render test"), to find what takes out the jitter
/// that grows with the head's speed while the glasses hold host render: a timing error between the pose the glasses use
/// for each 32-line strip's display time and where the head really is then. Changed live while the test runs; outside
/// it the stream is always [PoseTiming.Options.baseline], which is exactly what HostRenderLink has always sent.
///
/// What the glasses' DevicePose takes (perception.DevicePose): 1 Transform, 2 the time (ns on their IMU clock, what we
/// send), 3 a second time, 4 the tracking reason, 5 to 9 Vector3f {1 x, 2 y, 3 z}. INFERRED from XREAL's SDK (its C to
/// DevicePose converter and NRImuTracking): 7 the angular velocity and 9 the gyro bias; xreal-spatial-desk's notes
/// guessed 6 velocity and 8 accelerometer bias. Units probably rad/s; the frame XREAL means is not known, so head and
/// world frames are both offered.
public enum PoseTiming {
    /// The DevicePose field the angular velocity goes in, and in which frame.
    public enum Velocity: Int, CaseIterable, Sendable, CustomStringConvertible {
        case off, field7Head, field7World, field6Head, field6World

        /// The DevicePose field number, or nil when off.
        public var field: Int? {
            switch self {
            case .off: return nil
            case .field7Head, .field7World: return 7
            case .field6Head, .field6World: return 6
            }
        }

        /// The rate turned into the recentred world's axes (the poses' own), not left in the head's.
        public var world: Bool { self == .field7World || self == .field6World }

        public var description: String {
            switch self {
            case .off: return "off"
            case .field7Head: return "field 7, head frame"
            case .field7World: return "field 7, world frame"
            case .field6Head: return "field 6, head frame"
            case .field6World: return "field 6, world frame"
            }
        }
    }

    /// Which of the record's fields change from frame to frame, to find the one that makes the glasses leave host render
    /// (build 18). The others stay as in the fixed record: no turn, pose time 0, frame 1.
    public enum RecordVaries: Int, CaseIterable, Sendable, CustomStringConvertible {
        /// Drawn per frame: the pose, the pose time and the frame number (builds 12 to 17).
        case all
        /// Drawn per frame: the pose only (frame 1, pose time 0 every frame).
        case pose
        /// Drawn per frame: the pose and the frame number (pose time 0).
        case poseFrame
        /// Drawn per frame: the pose and the pose time (frame 1).
        case poseTime
        /// Fixed frames (drawn straight ahead), the frame number counting up: only the frame number changes.
        case frameOnly

        public var description: String {
            switch self {
            case .all: return "pose, time and frame number"
            case .pose: return "the pose only"
            case .poseFrame: return "the pose and frame number"
            case .poseTime: return "the pose and pose time"
            case .frameOnly: return "the frame number only (no turn)"
            }
        }
        public var pose: Bool { self != .frameOnly }
        public var time: Bool { self == .all || self == .poseTime }
        public var frame: Bool { self == .all || self == .poseFrame || self == .frameOnly }

        /// What the record really does with frames drawn per frame or not ([perFrame]): the pose varies only per
        /// frame, so "frame number only" drawn per frame is the pose and frame number, and the per-frame choices with
        /// fixed frames are the fixed record (nil).
        public func inForce(perFrame: Bool) -> RecordVaries? {
            if perFrame { return self == .frameOnly ? .poseFrame : self }
            return self == .frameOnly ? .frameOnly : nil
        }
    }

    /// The time a per-frame record (Options.perFrame) is drawn for and names.
    public enum FramePose: Int, CaseIterable, Sendable, CustomStringConvertible {
        /// The newest sensor sample's time and orientation, unpredicted: a pose the glasses were streamed (build 15).
        case newest
        /// The head predicted to the frame's light, as builds 12 to 14: a time no pose was streamed for yet.
        case predicted

        public var description: String {
            switch self {
            case .newest: return "the newest pose"
            case .predicted: return "predicted"
            }
        }
    }

    /// The most a pose lead turns a pose forward, degrees: past this a fast or glitched turn rate would throw the pose
    /// out by more than the glasses' warp can take cleanly (seen as the whole scene jumping).
    public static let maxLeadDeg = 8.0

    /// The field the gyro bias goes in (INFERRED, XREAL's SDK).
    public static let biasField = 9

    public struct Options: Equatable, Sendable, CustomStringConvertible {
        /// Each pose stamped this far ahead of its sample (or of the send time, steady), the orientation turned forward
        /// to match, ms.
        public var leadMs = 0
        public var velocity = Velocity.off
        /// The fusion's gyro bias in field 9, in the head's axes.
        public var bias = false
        /// Re-sent on a 1 kHz timer, the newest sample turned forward to the send time; else each sample as it comes.
        public var steady = false
        /// The turn rate the lead uses: 0, the sample's own gyro (build 11); else fitted as a trend through the last
        /// this many ms of orientations (RateFit), so one noisy reading doesn't throw a pose 40 ms out.
        public var rateWindowMs = 0
        /// Turn rates near zero faded out before the lead uses them (RateFit.fade), so a still head doesn't shimmer.
        public var fadeTinyTurns = false
        /// The test's frames: false, one fixed picture drawn straight ahead (record: no turn, pose time 0, frame 1);
        /// true, every frame drawn from the predicted head pose, the record carrying that pose, the time it was
        /// predicted for and a frame number counting up.
        public var perFrame = false
        /// The frame's details sent over the network (frame info, render message 102) each frame, with only a small
        /// record (the frame number) in the picture; else the full record in the picture.
        public var frameInfo = false
        /// Drawn per frame: the time each frame is drawn for and its record names (FramePose).
        public var framePose = FramePose.newest
        /// The host render test only: when the glasses enter host render with their display at 60 Hz, scene mode 0 and 1
        /// again once, after they have gone back to 90 Hz, so host render holds at 90 (as after a drop and recovery).
        public var reenterFor90 = true
        /// The host render test only: scene mode 1 before the record and the poses (they start host render), so the
        /// glasses pick their host display rate (90 Hz) when it starts; else after them, as xreal-spatial-desk.
        public var sceneFirst = true
        /// The host render test only (build 23): scene mode 1 (10281 = 1) is never sent. The poses alone start host
        /// render, and the glasses keep their own display rate under it (60 Hz, 120 Hz in Anchor) at every entry, also
        /// after a drop: with scene mode 1 set they come back from every drop at 90 Hz, where frames drawn per frame
        /// flash. [sceneFirst] and [reenterFor90] then do nothing. Scene mode 0 still goes out at the end.
        public var noSceneMode = false
        /// The host render test only: which of the record's fields change each frame (RecordVaries). .frameOnly applies
        /// to fixed frames, the others to frames drawn per frame.
        public var recordVaries = RecordVaries.all
        /// The host render test only, frame details over the network: the small record on both eyes' top rows (as the
        /// full record is), else on the left eye's only and the right eye's rows black.
        public var smallRecordBothEyes = false
        /// The host render test only (build 25): the roll is left out of every pose sent and of the pose each frame is
        /// drawn from (withoutRoll), so the windows stay square to the display. The roll is the one in the poses' own
        /// frame, the recentred one the windows are drawn in: the head's real roll, and with it the roll a level head
        /// reads away from straight ahead when straight ahead was set looking up or down (TurnWatch). After a quick
        /// turn the scene was seen tilted about 5 degrees; with this on, a tilt that stays is the glasses' own doing.
        /// The angular velocity fields (Velocity) are not levelled: they stay the real head's, best left off with this.
        public var noRoll = false
        /// The host render test only (build 26): the head fusion's tilt follows the gyro alone while the head turns
        /// faster than tiltHoldDegS (HeadFusion.setTiltHold), so the poses don't wander from the gyro through a quick
        /// turn. The app sets the fusion; nothing in the pose's bytes says so.
        public var holdTilt = false
        /// The host render test only (build 26): frames are drawn with the head's roll left out and say so in their
        /// details, while the poses sent keep it, so the glasses' warp does the whole roll. That is how the roll is
        /// handled with fixed frames, where a slow tilt of the head was smooth and locked (build 25's last run). The
        /// app's drawing reads this; the poses' bytes are as without it. noRoll wins if both are set.
        public var rollByWarp = false
        /// The host render test only (build 29): the factory's gyro matrix (FactoryCalibration.gyroMatrix, read from
        /// the glasses with 10015) is applied to the raw gyro in the head fusion (HeadFusion.setGyroMatrix), as
        /// Android does. The app sets the fusion; nothing in the pose's bytes says so.
        public var factoryGyro = false
        /// The host render test only (build 30): the head fusion's tilt follows the accelerometer gently, as Android
        /// has since 0.5.11 (HeadFusion.setGentlePull), in place of this port's hard pull at any speed. The app sets the fusion;
        /// nothing in the pose's bytes says so.
        public var gentleTilt = false

        public init(leadMs: Int = 0, velocity: Velocity = .off, bias: Bool = false, steady: Bool = false,
                    rateWindowMs: Int = 0, fadeTinyTurns: Bool = false, perFrame: Bool = false, frameInfo: Bool = false,
                    framePose: FramePose = .newest, reenterFor90: Bool = true, sceneFirst: Bool = true,
                    noSceneMode: Bool = false, recordVaries: RecordVaries = .all, smallRecordBothEyes: Bool = false,
                    noRoll: Bool = false, holdTilt: Bool = false, rollByWarp: Bool = false) {
            self.leadMs = leadMs
            self.velocity = velocity
            self.bias = bias
            self.steady = steady
            self.rateWindowMs = rateWindowMs
            self.fadeTinyTurns = fadeTinyTurns
            self.perFrame = perFrame
            self.frameInfo = frameInfo
            self.framePose = framePose
            self.reenterFor90 = reenterFor90
            self.sceneFirst = sceneFirst
            self.noSceneMode = noSceneMode
            self.recordVaries = recordVaries
            self.smallRecordBothEyes = smallRecordBothEyes
            self.noRoll = noRoll
            self.holdTilt = holdTilt
            self.rollByWarp = rollByWarp
        }

        /// What the pose stream has always sent: each sample as it comes, its own stamp, no prediction, no extra fields.
        public static let baseline = Options()

        /// The recipe the host render test proved (build 33's defaults; docs/HOST-RENDER.md's summary), and what
        /// "Glasses hold the Space" runs with: frames drawn per frame from the newest pose, their details over the
        /// network (frame info before each frame, the small record in the left eye's rows only), scene mode 1 never
        /// sent, the roll by the glasses' warp, the tilt held in a quick turn and levelled gently. The poses' own bytes
        /// are the baseline's: no lead, no extra fields, each sample as it comes.
        public static var proven: Options {
            var o = Options()
            o.perFrame = true
            o.frameInfo = true
            o.smallRecordBothEyes = false
            o.framePose = .newest
            o.noSceneMode = true
            o.holdTilt = true
            o.rollByWarp = true
            o.gentleTilt = true
            return o
        }

        public static let leadRange = 0...40
        public static let leadStep = 5
        /// The rate windows offered, ms (0: the sample's own gyro).
        public static let rateWindows = [0, 10, 20, 30]

        /// Whether the lead's rate comes from the fit (else the sample's own gyro, exactly as build 11).
        public var fitsRate: Bool { rateWindowMs > 0 || fadeTinyTurns }

        public var description: String {
            let poses: String = "lead \(leadMs) ms, rate \(rateWindowMs > 0 ? "fitted over \(rateWindowMs) ms" : "the sample's gyro")"
                + "\(fadeTinyTurns ? ", tiny turns faded" : ""), velocity \(velocity), bias \(bias ? "on" : "off"), "
                + "\(steady ? "steady 1 kHz" : "bursts"), frames \(perFrame ? "per frame (\(framePose))" : "fixed"), "
                + "details \(frameInfo ? "over the network" : "in the picture"), "
            let scene: String = noSceneMode ? "scene mode 1 not sent (the glasses' own display rate)"
                : "re-enter for 90 Hz \(reenterFor90 ? "on" : "off"), scene mode \(sceneFirst ? "before" : "after") the poses"
            let record: String = frameInfo ? ", small record on \(smallRecordBothEyes ? "both eyes" : "the left eye only")"
                : ", record varies: " + (recordVaries.inForce(perFrame: perFrame).map { "\($0)" } ?? "nothing (the fixed record)")
            let warp: String = rollByWarp ? ", roll by the glasses' warp (frames drawn without it)" : ""
            let roll: String = noRoll ? ", roll left out (level with the head)" : warp
            let tilt: String = holdTilt ? ", tilt held in a turn" : ""
            let gyro: String = factoryGyro ? ", the factory's gyro matrix" : ""
            let gentle: String = gentleTilt ? ", tilt levelled gently" : ""
            return poses + scene + record + roll + tilt + gyro + gentle
        }
    }

    /// The head's turn rate above which Options.holdTilt holds the tilt, degrees a second: above an attentive head's
    /// drift, below any turn that pushes the sensor about.
    public static let tiltHoldDegS = 25.0

    /// [q] (head -> world) with its roll taken out: it looks the same way, and the head's right side is level in [q]'s
    /// own world. The same quaternion sign as [q], so a run of poses stays continuous through a heading of 180 degrees.
    /// Looking within about 3 degrees of straight up or down there is no heading to keep: [q] as it is.
    public static func withoutRoll(_ q: Quat) -> Quat {
        let f = q.rotate(SIMD3(0, 0, -1))
        let flat = (f.x * f.x + f.z * f.z).squareRoot()
        guard flat.isFinite, f.y.isFinite, flat > 0.05 else { return q }
        let yaw = atan2(-f.x, -f.z)
        let pitch = atan2(f.y, flat)
        let r = (Quat.aboutY(yaw) * Quat.aboutX(pitch)).normalized
        let dot = r.w * q.w + r.x * q.x + r.y * q.y + r.z * q.z
        return dot < 0 ? Quat(-r.w, -r.x, -r.y, -r.z) : r
    }

    /// [q] (head -> world) turned forward [seconds] at [rate] (rad/s in the head's own axes, as HeadSample.rate): the
    /// fusion's own step, q * exp(rate * t / 2), taken in one go. [seconds] 0 gives [q] exactly.
    public static func predict(_ q: Quat, rate: SIMD3<Double>, seconds: Double) -> Quat {
        guard seconds != 0, seconds.isFinite else { return q }
        let w = rate * seconds
        let angle = (w * w).sum().squareRoot()
        guard angle.isFinite else { return q }
        if angle < 1e-12 { return q }
        let k = sin(angle / 2) / angle
        return (q * Quat(cos(angle / 2), w.x * k, w.y * k, w.z * k)).normalized
    }

    /// [rate] scaled down so that turning [seconds] forward at it turns no more than maxLeadDeg; a non-finite rate
    /// gives none.
    public static func capped(_ rate: SIMD3<Double>, seconds: Double) -> SIMD3<Double> {
        let m = (rate * rate).sum().squareRoot()
        guard m.isFinite else { return SIMD3(0, 0, 0) }
        let angle = m * abs(seconds)
        let cap = maxLeadDeg * .pi / 180
        guard angle > cap, angle.isFinite else { return rate }
        return rate * (cap / angle)
    }

    /// A Vector3f {1 x, 2 y, 3 z} (zeros left out, as proto3).
    static func vector(_ v: SIMD3<Double>) -> [UInt8] {
        ControlWire.pbFloat(1, Float(v.x)) + ControlWire.pbFloat(2, Float(v.y)) + ControlWire.pbFloat(3, Float(v.z))
    }

    /// The DevicePose's extra fields, in field order: the angular velocity [rate] (head axes) in [options]' field and
    /// frame (world: turned by [q]), and the gyro [bias] (head axes) in field 9. Empty for the baseline.
    public static func extras(_ options: Options, q: Quat, rate: SIMD3<Double>, bias: SIMD3<Double>) -> [(Int, [UInt8])] {
        var out = [(Int, [UInt8])]()
        if let f = options.velocity.field {
            let v = options.velocity.world ? q.rotate(rate) : rate
            out.append((f, vector(v)))
        }
        if options.bias { out.append((biasField, vector(bias))) }
        return out
    }

    /// Keeps the poses' stamps rising: a lead lowered live would otherwise stamp a pose before the one sent last, so a
    /// new sample whose stamp lands at or before the last one is stamped just after it. A sample that is itself no newer
    /// than the last one ([device] at or before it: a duplicate or a backward step from the glasses) is passed through
    /// as it is, as the plain stream always did, so a glitch is never turned forward; the glasses drop it. A stamp more
    /// than a second behind is the glasses' clock starting again (a restart) and is taken as it is.
    public struct Stamper: Sendable {
        public private(set) var last: UInt64 = 0
        /// The stamp given out most recently (the last one, or a passed-through glitch).
        public private(set) var sent: UInt64 = 0
        private var lastDevice: UInt64 = 0
        public init() {}

        public mutating func stamp(_ want: UInt64, device: UInt64) -> UInt64 {
            sent = next(want, device: device)
            return sent
        }

        private mutating func next(_ want: UInt64, device: UInt64) -> UInt64 {
            if last == 0 || want > last || last - want > 1_000_000_000 {
                last = want
                lastDevice = device
                return want
            }
            if device <= lastDevice { return want }
            last += 1
            lastDevice = device
            return last
        }
    }

    /// One pose to send: stamped [leadNs] after the sample's own [deviceNs] (kept rising by [stamper]), its orientation
    /// turned forward by the time the stamp really gives, so the two always agree. [leadRate]: the rate to turn it
    /// forward by (head axes, rad/s), the sample's own gyro when nil. Angular velocity in its field is always the
    /// sample's own. nil for a sample with no stamp.
    public static func pose(_ s: HeadSample, leadNs: UInt64, options: Options, stamper: inout Stamper,
                            leadRate: SIMD3<Double>? = nil) -> [UInt8]? {
        guard s.deviceNs != 0 else { return nil }
        let stamp = stamper.stamp(s.deviceNs &+ leadNs, device: s.deviceNs)
        let ahead = Double(Int64(bitPattern: stamp &- s.deviceNs)) / 1e9
        // The velocity's world axes come from the real pose: the rate is in the real head's axes, roll and all.
        let real = predict(s.orientation, rate: capped(leadRate ?? s.rate, seconds: ahead), seconds: ahead)
        let q = options.noRoll ? withoutRoll(real) : real
        return HostRender.poseFrame(q, deviceNs: stamp, extras: extras(options, q: real, rate: s.rate, bias: s.bias))
    }

    // MARK: the fitted turn rate

    /// The head's turn rate as a trend through its recent orientations, rather than one gyro reading: each kept
    /// orientation is written as a small turn away from the newest one (its rotation vector, head axes), and a straight
    /// line is fitted through those turns against time, least squares, one axis at a time. Its slope is the rate.
    /// Noise in one reading moves the slope by a fraction, where it would move a one-sample prediction in full.
    public struct RateFit: Sendable {
        /// Orientations kept no longer than this, ns.
        public static let keepNs: UInt64 = 60_000_000
        /// Rates below about this are faded out by fade(), rad/s (about 3 degrees a second).
        public static let fadeBelow = 0.05
        /// Fewer orientations than this in the window give no fit.
        public static let minPoints = 3

        private var points = [(ns: UInt64, q: Quat)]()
        public init() {}

        public mutating func reset() { points.removeAll(keepingCapacity: true) }

        /// One orientation at [ns] (the glasses' clock). A time at or before the newest kept is a glitch or a restart:
        /// a step back of over a second starts again, a smaller one is skipped.
        public mutating func add(_ q: Quat, ns: UInt64) {
            guard ns != 0, HeadMath.isFinite(q) else { return }
            if let last = points.last {
                if ns <= last.ns {
                    if last.ns - ns > 1_000_000_000 { points.removeAll(keepingCapacity: true) } else { return }
                }
            }
            points.append((ns, q))
            let oldest = ns > Self.keepNs ? ns - Self.keepNs : 0
            if let cut = points.firstIndex(where: { $0.ns >= oldest }), cut > 0 { points.removeFirst(cut) }
        }

        /// The rate over the last [windowNs] up to the newest orientation, head axes at the newest, rad/s; nil with too
        /// few points or no spread in time.
        public func rate(windowNs: UInt64) -> SIMD3<Double>? {
            guard let newest = points.last, windowNs > 0 else { return nil }
            let from = newest.ns > windowNs ? newest.ns - windowNs : 0
            let inv = newest.q.conjugate
            var ts = [Double](), rs = [SIMD3<Double>]()
            for p in points.reversed() {
                guard p.ns >= from else { break }
                ts.append(-Double(newest.ns - p.ns) / 1e9)
                rs.append(Self.rotationVector(inv * p.q))
            }
            guard ts.count >= Self.minPoints else { return nil }
            let n = Double(ts.count)
            let tMean = ts.reduce(0, +) / n
            var rMean = SIMD3<Double>(0, 0, 0)
            for r in rs { rMean += r }
            rMean /= n
            var stt = 0.0
            var str = SIMD3<Double>(0, 0, 0)
            for (t, r) in zip(ts, rs) {
                let dt = t - tMean
                stt += dt * dt
                str += dt * (r - rMean)
            }
            guard stt > 1e-12 else { return nil }
            let w = str / stt
            return w.x.isFinite && w.y.isFinite && w.z.isFinite ? w : nil
        }

        /// [w] with rates near zero faded out smoothly: scaled by |w|² / (|w|² + fadeBelow²), so a still head's noise
        /// goes to almost nothing, fadeBelow keeps half, and a real turn (ten times it) keeps 99%.
        public static func fade(_ w: SIMD3<Double>) -> SIMD3<Double> {
            let m2 = (w * w).sum()
            let d2 = fadeBelow * fadeBelow
            guard m2 > 0, m2.isFinite else { return SIMD3(0, 0, 0) }
            return w * (m2 / (m2 + d2))
        }

        /// The rotation vector (axis times angle, radians) of the unit quaternion [q], the shorter way round.
        static func rotationVector(_ q: Quat) -> SIMD3<Double> {
            var q = q.normalized
            if q.w < 0 { q = Quat(-q.w, -q.x, -q.y, -q.z) }
            let v = SIMD3(q.x, q.y, q.z)
            let s = (v * v).sum().squareRoot()
            guard s > 1e-12 else { return v * 2 }
            return v * (2 * atan2(s, q.w) / s)
        }
    }

    /// The rate the lead uses under [options]: nil (the sample's own gyro, as build 11) unless fitting is on; the fit
    /// over the window (or the sample's gyro when the window is 0 or the fit has too few points), faded if asked.
    public static func leadRate(_ options: Options, fit: RateFit, sample: HeadSample) -> SIMD3<Double>? {
        guard options.fitsRate else { return nil }
        var w = sample.rate
        if options.rateWindowMs > 0, let f = fit.rate(windowNs: UInt64(options.rateWindowMs) * 1_000_000) { w = f }
        return options.fadeTinyTurns ? RateFit.fade(w) : w
    }

    // MARK: the timing statistics

    /// Ten seconds of sends, summed up: how old the newest real sample was at each send, the longest gap between sends,
    /// and the most sends in any 100 ms (bursts).
    public struct Stats: Sendable {
        private var ages = [Double]()
        private var lastSend: Double?
        public private(set) var maxGap = 0.0
        private var bucket: Int?
        private var inBucket = 0
        public private(set) var maxPer100ms = 0
        public private(set) var sends = 0
        public init() {}

        /// A send at [time] (host seconds) of a pose from a sample taken at [sampleTime] (the same clock).
        public mutating func add(time: Double, sampleTime: Double) {
            sends += 1
            if ages.count < 20_000 { ages.append(time - sampleTime) }
            if let l = lastSend { maxGap = max(maxGap, time - l) }
            lastSend = time
            let b = Int((time / 0.1).rounded(.down))
            if b == bucket { inBucket += 1 } else { bucket = b; inBucket = 1 }
            maxPer100ms = max(maxPer100ms, inBucket)
        }

        /// The [p] quantile (0 to 1) of the sample ages, seconds; nil with none.
        public func ageQuantile(_ p: Double) -> Double? {
            guard !ages.isEmpty else { return nil }
            let sorted = ages.sorted()
            let i = min(sorted.count - 1, max(0, Int((p * Double(sorted.count - 1)).rounded())))
            return sorted[i]
        }

        /// The window's line, [options] as they were.
        public func line(seconds: Double, options: Options) -> String {
            let med = ageQuantile(0.5).map { String(format: "%.1f", $0 * 1000) } ?? "?"
            let p99 = ageQuantile(0.99).map { String(format: "%.1f", $0 * 1000) } ?? "?"
            return String(format: "%.0f s: %ld poses sent (%.0f/s); sample age at send median %@ ms, 99th %@ ms; longest gap %.1f ms; "
                          + "most in 100 ms %ld; %@", seconds, sends, Double(sends) / max(seconds, 0.001), med, p99,
                          maxGap * 1000, maxPer100ms, options.description)
        }
    }
}
