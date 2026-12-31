import Foundation

/// The newest fused head sample, for the pose chain (HeadPose): everything read under the fusion's lock at once.
public struct HeadSample: Equatable, Sendable {
    /// The head relative to the recentred forward (x right, y up, z back).
    public var orientation: Quat
    /// The gyro's rate with the learnt bias taken out, in the head's own axes, rad/s.
    public var rate: SIMD3<Double>
    /// When the sample was taken, on the host's clock (ProcessInfo.processInfo.systemUptime), seconds: the glasses'
    /// own time stamp carried over by ImuClock, so a burst of reports is not all stamped with the burst's arrival.
    public var hostTime: Double
    /// How many recentres the fusion has made: a change means the orientation's frame jumped.
    public var recentres: Int
    /// The glasses' own stamp for the sample, ns on their IMU clock (host render sends its poses on it); 0 if unknown.
    public var deviceNs: UInt64
    /// The gyro bias the fusion has learnt and takes out of [rate], in the same head axes, rad/s (the host render test's
    /// pose timing can send it); zero until learnt, or the one saved last time (seedBias, build 29).
    public var bias: SIMD3<Double>

    public init(orientation: Quat, rate: SIMD3<Double>, hostTime: Double, recentres: Int, deviceNs: UInt64 = 0,
                bias: SIMD3<Double> = .zero) {
        self.orientation = orientation
        self.rate = rate
        self.hostTime = hostTime
        self.recentres = recentres
        self.deviceNs = deviceNs
        self.bias = bias
    }
}

/// Head orientation from gyro and accelerometer: a small complementary filter, ported as it is from Pocket XR for
/// Steam Deck's fusion.py (tuned there on Mike's Aura, 11 and 12 November 2026).
///
/// Head axes are x right, y up, z back. The Aura's sensor already uses them; the One family is x right, y down, z front
/// (Pocket XR's AxisMap), so its y and z are negated.
public final class HeadFusion: @unchecked Sendable {
    public enum Axes: Sendable {
        case aura, one
        var sign: SIMD3<Double> { self == .aura ? SIMD3(1, 1, 1) : SIMD3(1, -1, -1) }
    }

    /// 0.1.1: which axes the glasses use, told from gravity on their raw accelerometer while they are worn or lie
    /// roughly upright. The Aura's y points up and the One family's down, so the raw y reads about +g on an Aura and
    /// about -g on a One. Nil when the reading is not gravity alone (moving) or the glasses are on their side.
    /// The first device report (an iPad with a One, 25 November 2026) ran with the Aura's axes and drew the Space
    /// upside down.
    public static func axes(fromRawAccel a: SIMD3<Double>) -> Axes? {
        let n = (a * a).sum().squareRoot()
        guard n > 7, n < 13 else { return nil }
        let y = a.y / n
        if y > 0.7 { return .aura }
        if y < -0.7 { return .one }
        return nil
    }

    static let kp = 1.0 // how hard tilt follows gravity, 1/s
    /// Build 30, the host render test (setGentlePull): how hard the tilt follows gravity with the head quiet (under
    /// quietRadS, about 3 deg/s) and with it moving, 1/s, in place of kp at any speed. Android has pulled gently since
    /// 0.5.11 (FusionSettings: 0.05 quiet, 0.005 moving, 0.3 static or while the offset is still being learnt), where
    /// 1.0 was found to tilt the room towards a false up at a degree or two a second: the accelerometer reads the
    /// head's own pushes as a lean. This port still had 0.5.10's 1.0. Not Android's lowest values: a pull this gentle
    /// shows an error b in the gyro's offset as a tilt of b / pull, and this port learnt the offset more crudely
    /// (two still seconds, up to 3 deg/s taken) than Android does (since build 33 from static windows, as Android, but
    /// without Android's learning while worn). At 0.3 a tenth of a degree a second is a third of a degree; at 0.02 a
    /// 15 degree false lean pulls at 0.3 degrees a second where kp pulled at 15.
    public static let gentleKp = 0.3
    public static let gentleKpMoving = 0.02
    public static let quietRadS = 0.05
    /// Build 26, the host render test: while the tilt hold is on, the tilt stops following the accelerometer for this
    /// long after the head last turned faster than the hold's rate. A quick turn's stop pushes the sensor sideways,
    /// which the accelerometer reads as a lean; this outlasts it.
    public static let tiltHoldAfterNs: UInt64 = 300_000_000
    /// The longest the tilt is held in one go. A head that never slows would otherwise never be corrected, and the tilt
    /// would drift with whatever the gyro's bias is off by; past this the accelerometer is followed again until the
    /// head has been slow for tiltHoldAfterNs.
    public static let tiltHoldMaxNs: UInt64 = 2_000_000_000
    /// Build 33: the gyro's offset is learnt as Android has learnt it since 0.5.11 (its StaticDetector and
    /// staticStep): only from a window of four seconds that StaticDetector finds truly static. A window within
    /// biasTrust of a measured offset moves it 1/biasTauS of the way each tenth of a second (StaticDetector.chunkS),
    /// by biasStepPerS a second at most. The offset is never larger than maxBias on any axis.
    ///
    /// Where a window may replace the offset rather than nudge it:
    /// - a zero (nothing measured, nothing saved): the fusion's first window replaces it whole (running on the raw
    ///   gyro is worse than any window);
    /// - the one saved last time (seedBias): a window within biasTrust of it replaces it at once; one further away is
    ///   held, and replaces it only once a second window that shares no time with it agrees with it within biasTrust
    ///   in the same unbroken still spell (so eight still seconds; the two windows' mean is taken). A later window
    ///   that disagrees with the held one takes its place, and a full window closing without a static verdict (the
    ///   stillness broken) drops it;
    /// - a measured offset: a window further than biasTrust from it is a slow turn, not drift, and is left out, unless
    ///   two windows that share no time agree with each other within biasTrust while both lie beyond it, under the
    ///   same rule (one unbroken still spell): their mean is then taken as a fresh measurement (remeasures), the way
    ///   out of a first window that was wrong.
    /// Android has the first rule for any offset and no way out. Not Android's because a slow yaw sway (0.03 to 0.05
    /// Hz, 0.3 to 0.5 deg/s) passes StaticDetector near its crests in some phases (the window's mean up to 0.49 deg/s
    /// out; worked through at 1 kHz): taken whole over a good saved offset it would stay for the session. Its slopes
    /// between crests are not static, so the unbroken spell is what keeps it out: with a held window kept across
    /// them, the next crest the same way confirmed it (0.3 deg/s at 0.05 Hz, a saved offset replaced by one 0.28 deg/s
    /// out). Accepted: a turn held steady to a hundredth of a degree a second for eight seconds is taken, since
    /// nothing from the gyro alone tells it from the offset (glasses resting in a train's curve or a banked turn, 0.3
    /// to 1.1 deg/s with the accelerometer steady); eight still seconds in straight motion take it back out.
    ///
    /// Why (build 32's three minute run on a 1S, windows anchored in the room): the windows drifted sideways. The old
    /// test (half second blocks, each axis's spread under 0.6 deg/s and mean under 3, four in a row taken as "two
    /// still seconds"; the first spell replacing the offset, each later one moving it halfway) took a worn head's slow
    /// motion for the offset: its first spell read y -0.448 deg/s against -0.032 saved the run before, and later spells
    /// swung it by 0.3 to 0.4 deg/s, where real stillness agrees to about 0.01 (the 1S's factory gyro_std is 0.0011
    /// rad/s a sample at 1 kHz). An offset 0.3 deg/s out is about 50 degrees of yaw in three minutes.
    public static let biasTrust = 0.002 // rad/s, about 0.11 deg/s (vector length)
    public static let biasTauS = 60.0
    public static let biasStepPerS = 0.0005 // rad/s per second, 0.03 deg/s
    public static let maxBias = 0.05 // rad/s per axis, about 2.9 deg/s
    /// A window replaces the offset (or is held to) only with each axis's mean under this, as the old test took (1
    /// deg/s on the Aura, calibrated on board; 3 on the One family); seedBias takes only what it would take, clamped
    /// to maxBias. Not Android's: there the first window is clamped to maxBias whatever it reads.
    static let restMaxAura = 1.0 * Double.pi / 180
    static let restMaxOther = 3.0 * Double.pi / 180
    /// The fusion's first measured offset recentres the view if it comes within this of the first report, s (a fresh
    /// measurement later, remeasures, does not). Build 33: a static window lasts four seconds, so this now needs the
    /// head still from about the first second, and a saved offset the first window does not agree with is replaced
    /// only after eight.
    static let firstRecentreS = 5.0
    /// A recentre that follows the head's tilt takes its pitch as straight ahead only past this, degrees (Pocket XR's
    /// FusionSettings.recentreTiltMinDeg). Android 1.6.28 made it 0: the windows land where the head looks.
    public static let recentreTiltMinDeg = 0.0
    /// Looking nearly straight up or down, the forward's heading is noise: the head's right side gives it instead.
    static let nearVerticalDeg = 80.0

    private let lock = NSLock()
    private let sign: SIMD3<Double>
    private let restMax: Double
    private var q = Quat.identity // world from head
    private var ref = Quat.identity // the recentre
    /// The tilt the last recentre gave straight ahead: its pitch, and the half turn when flipped (Android 1.6.41).
    private var tilt = Quat.identity
    private var lastTs: UInt64?
    private var firstTs: UInt64 = 0
    private var bias = SIMD3<Double>(0, 0, 0)
    // Build 33: the static test the offset is learnt from, and the chunk (detector.chunksClosed) whose window was last
    // counted in restBlocks.
    private var detector = StaticDetector()
    private var countedChunk: Int?
    // Build 33: a window far from the offset (saved or measured), held until a second that shares no time with it, in
    // the same unbroken still spell, agrees (its mean and the chunk it closed on); and the fresh measurements so made
    // once the offset was known.
    private var heldWindow: (mean: SIMD3<Double>, chunk: Int)?
    private var remeasures = 0
    // Build 29: the offset was started from a saved one (seedBias) and has not been measured by this fusion yet.
    private var biasSeeded = false
    // Build 30: the gentle pull (setGentlePull), and the steps that followed the accelerometer, at any pull and gently.
    private var gentlePull = false
    private var followedCount = 0
    private var gentleCount = 0
    // Build 29: the factory's gyro matrix (setGyroMatrix), 3x3 row-major on the raw gyro, nil for none.
    private var gyroMatrix: [Double]?
    private var gMag: Double?
    // The tilt hold (setTiltHold): the rate above which the tilt is gyro alone, rad/s (0: never held, as always); the
    // sample time the hold lasts to; and the steps it was held in.
    private var tiltHoldRate = 0.0
    private var tiltHeldUntil: UInt64 = 0
    private var tiltHoldBegan: UInt64?
    private var tiltHeldCount = 0
    // Build 28: each tilt hold's end measured (TiltRelease). The hold under way, the one being measured, and those done.
    private var wasTiltHeld = false
    private var holdBeganTs: UInt64 = 0
    private var holdPeak = 0.0
    private var holdTurned = SIMD3<Double>(0, 0, 0)
    private var releasePending: TiltRelease?
    private var releaseAt: UInt64 = 0
    private var releaseSum = SIMD3<Double>(0, 0, 0)
    private var releaseSq = 0.0
    private var releaseN = 0
    /// The accelerometer's correction lately (about 50 ms), outside the holds: what a hold starts from.
    private var correctionLately = SIMD3<Double>(0, 0, 0)
    private var holdBefore = SIMD3<Double>(0, 0, 0)
    private var releases = [TiltRelease]()
    private var releaseCount = 0
    private var wantRecentre = true
    private var recentreYaw = 0.0
    // The pitch the last recentre took as straight ahead, radians (0 on the horizon), and whether the recentre that
    // waits was asked for by the user (it decides the pitch again) or is the fusion's own (it keeps the pitch).
    private var refPitch = 0.0
    private var recentreSetsTilt = false
    private var recentreFollowsTilt = false
    // Whether the last recentre turned the straight ahead half a turn (Android 1.6.32).
    private var refFlipped: Bool?
    private var clock = ImuClock()
    private var newest: HeadSample?
    private var sink: ((HeadSample) -> Void)?
    private var stepCounts = FusionSteps()

    /// Recentres made so far (the first sample's and the one when the bias is first known count too).
    public private(set) var recentres = 0
    /// Build 41: what a recentre sets, kept whole so it can be put back: the straight ahead ([ref], in the fusion's own
    /// room frame; a direction d in the Space is ref.rotate(d) in that frame), its pitch, the tilt the wallpaper is
    /// drawn with, and whether it was turned half a turn.
    public struct Reference: Equatable, Sendable {
        public let ref: Quat
        let refPitch: Double
        let tilt: Quat
        let flipped: Bool?
    }

    /// Build 41: the straight ahead the last recentre set (Reference).
    public var reference: Reference {
        lock.lock(); defer { lock.unlock() }
        return Reference(ref: ref, refPitch: refPitch, tilt: tilt, flipped: refFlipped)
    }

    /// Build 41: puts back a straight ahead kept from this fusion (reference), at once, and cancels a recentre asked
    /// for but not yet made (it would land after, undoing this). Counts as a recentre (HeadSample.recentres): the
    /// orientation's frame jumps, so smoothing and the host render clock fit start again. Leaving Desktop mode puts back
    /// the Space's straight ahead from before Desktop mode's own recentre, so its windows come back where they were in
    /// the room (the wearer saw a window come back a foot to the right).
    public func restore(_ r: Reference) {
        lock.lock(); defer { lock.unlock() }
        guard [r.ref.w, r.ref.x, r.ref.y, r.ref.z, r.refPitch, r.tilt.w, r.tilt.x, r.tilt.y, r.tilt.z].allSatisfy({ $0.isFinite })
        else { return }
        ref = r.ref
        refPitch = r.refPitch
        tilt = r.tilt
        refFlipped = r.flipped
        wantRecentre = false
        recentreSetsTilt = false
        recentres += 1
    }

    /// The pitch the last recentre took as straight ahead, degrees up; 0 on the horizon.
    public var recentrePitchDeg: Double {
        lock.lock(); defer { lock.unlock() }
        return refPitch * 180 / .pi
    }

    public private(set) var count = 0
    /// A static window (StaticDetector) has measured the offset, at some time in this fusion's life.
    public private(set) var biasReady = false
    /// Build 33: the static windows that went into the offset (one that replaced it, a confirmed pair counted once, and
    /// later ones within biasTrust), counting a nudging window only if it shares no time with the last one counted:
    /// four seconds of stillness count once, eight twice. The windows slide by a tenth of a second, so one still spell
    /// gives many.
    public private(set) var restBlocks = 0
    public private(set) var lastGyro = SIMD3<Double>(0, 0, 0)

    /// Build 30, the host render test: the tilt follows the accelerometer gently (gentleKp with the head quiet,
    /// gentleKpMoving with it moving) in place of kp at any speed, once the gyro's offset is known (pull).
    ///
    /// Why (build 29's runs): a head kept moving for more than tiltHoldMaxNs came out of the tilt hold still moving,
    /// with the accelerometer reading 6 to 18 degrees off the tracking's up, and at kp the tilt went after it at once:
    /// the scene tilted, then levelled over the next seconds. Turns that ended calm inside the hold were a degree off
    /// at most. The hold stays as it is; past its limit the pull is now the gentle one. No settling at 1.0 when this
    /// goes on: a tilt standing then levels at gentleKp once the head is quiet, a few seconds.
    public func setGentlePull(_ on: Bool) {
        lock.lock(); defer { lock.unlock() }
        gentlePull = on
    }

    /// How hard the tilt follows the accelerometer, 1/s. Gentle only with the gyro's offset known (measured, or the
    /// one saved last time): an offset b left in leaves the tilt off by b / gentleKp with the head quiet and heading
    /// for b / gentleKpMoving while it moves, most of a degree and twelve for the quarter of a degree a second this
    /// 1S's gyro reads at rest, so without one it is kp as always.
    public static func pull(gentle: Bool, offsetKnown: Bool, rateRadS: Double) -> Double {
        guard gentle, offsetKnown else { return kp }
        return rateRadS < quietRadS ? gentleKp : gentleKpMoving
    }

    /// The steps that followed the accelerometer, and those of them at a gentle pull (setGentlePull).
    public var pullSteps: (followed: Int, gentle: Int) {
        lock.lock(); defer { lock.unlock() }
        return (followedCount, gentleCount)
    }

    /// Build 26, the host render test: while the head turns faster than [rateDegS] degrees a second, and for
    /// tiltHoldAfterNs after, the tilt follows the gyro alone and the accelerometer is left out, for tiltHoldMaxNs in
    /// one go at most; 0 (or anything not a positive number) follows it at any speed, as always.
    ///
    /// Why: the sensor sits in front of the neck, so a quick turn pushes it sideways and inwards by a few m/s2. That
    /// passes the magnitude check (it changes the reading's length by a few percent only) and reads as a lean (2 to
    /// 3 m/s2 sideways is 12 to 17 degrees), which kp pulls the tilt towards for as long as it lasts and lets go again
    /// over the next seconds. An estimate, not measured on a head. The glasses under host render seem to turn the
    /// picture by their own gyro and take our poses in steps (build 25's fixed frames with the roll left out), so a
    /// pose that leaves the gyro's path in a turn may show as steps; whether it does is what the test's switch is for.
    public func setTiltHold(rateDegS: Double) {
        lock.lock(); defer { lock.unlock() }
        let rate = rateDegS.isFinite && rateDegS > 0 ? rateDegS * .pi / 180 : 0
        // The same rate again (the test sets it with every change to its options) leaves a hold under way as it is.
        guard rate != tiltHoldRate else { return }
        tiltHoldRate = rate
        tiltHeldUntil = 0
        tiltHoldBegan = nil
        wasTiltHeld = false
        releasePending = nil
    }

    /// Build 28: how far the tracking's up was from the accelerometer's before one tilt hold and as it ended; the gyro
    /// alone ran between the two. Not a plain difference: each is in the head's axes of its own moment, so a lean
    /// fixed in the room moves between roll and pitch as the head yaws (carry "before" through the yaw first:
    /// pitch' = pitch cos - roll sin, roll' = pitch sin + roll cos). The accelerometer also reads the head's own
    /// stopping and starting, and has its own offset, which reads just as a gyro's cross-term does: a large spreadDeg
    /// is a poor reading after, a small one no proof of a good one. Sensor axes (a One Pro's mount is not taken off).
    public struct TiltRelease: Equatable, Sendable {
        /// How long the hold lasted, seconds, and the fastest turn in it, deg/s.
        public var heldS: Double
        public var peakDegS: Double
        /// The gyro summed over the hold, degrees about the head's x (pitch), y (yaw) and z (roll).
        public var turnedDeg: SIMD3<Double>
        /// Where the tracking stood against the accelerometer just before the hold, in the same sense as offDeg: a
        /// running mean over about the last 50 trusted steps outside the holds, so after a hold that ended less than
        /// that long ago, part of it is from before that one.
        public var beforeDeg: SIMD3<Double>
        /// Where it stood as the hold ended, degrees about x (pitch) and z (roll): the turn the tracking has too much
        /// of (the opposite of the correction asked for), the mean over the first tiltReleaseSteps steps the
        /// accelerometer was trusted in. The same sign as turnedDeg for a gyro that reads too much.
        public var offDeg: SIMD3<Double>
        /// How far those steps' readings lay from their mean (root mean square), degrees.
        public var spreadDeg: Double
        /// The hold ended at its longest (tiltHoldMaxNs), not by the head going calm: the head may still be turning.
        public var capped: Bool
    }

    /// The steps a hold's end is measured over, how long after the end they may come, and how many are kept.
    public static let tiltReleaseSteps = 50
    public static let tiltReleaseWithinNs: UInt64 = 500_000_000
    public static let tiltReleasesKept = 200

    /// Build 29: the gyro's offset as the fusion has it now.
    public struct BiasState: Equatable, Sendable {
        /// A static window (four still seconds) has measured it, at some time in this fusion's life (it outlives a
        /// re-plug).
        public var ready: Bool
        /// It was started from a saved one (seedBias) and not measured by this fusion yet.
        public var seeded: Bool
        /// The offset taken off the gyro, rad/s, in the fusion's axes (x right, y up, z back); zero until known.
        public var radS: SIMD3<Double>
        /// The still spells of four seconds that have gone into it, none sharing time with another (restBlocks).
        public var rests: Int
        /// Build 33: how often two windows four seconds apart in one unbroken still spell, agreeing with each other
        /// but not with the measured offset, were taken as a fresh measurement.
        public var remeasures: Int = 0
        /// Build 33: a still window that read it differently (further than biasTrust) waits for a second, four
        /// seconds on in the same unbroken still spell, to agree.
        public var pending: Bool = false
    }

    public var biasState: BiasState {
        lock.lock(); defer { lock.unlock() }
        return BiasState(ready: biasReady, seeded: biasSeeded, radS: bias, rests: restBlocks, remeasures: remeasures,
                         pending: heldWindow != nil)
    }

    /// Build 29: starts the gyro's offset from [b] (rad/s, the fusion's axes: what biasState gave in an earlier run of
    /// the same glasses), so the tracking does not run on the raw gyro until the head has been still for four seconds
    /// (a static window, build 33). Until then a tilt held in a turn (setTiltHold) drifts by the whole offset, and the
    /// accelerometer holds the tilt off by the offset over kp. A static window within biasTrust of it replaces it;
    /// one further away must be confirmed by a second (see biasTrust). Taken only before the offset has been measured,
    /// and only an offset a window itself would be taken with (each axis finite and under restMax), clamped to
    /// maxBias. True if taken.
    @discardableResult
    public func seedBias(_ b: SIMD3<Double>) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !biasReady, b.x.isFinite, b.y.isFinite, b.z.isFinite,
              abs(b.x) < restMax, abs(b.y) < restMax, abs(b.z) < restMax else { return false }
        bias = Self.clampBias(b)
        biasSeeded = true
        return true
    }

    /// Build 29: a gyro matrix near the identity (each term within 0.05 of it, as Android's FactoryCalibration takes
    /// one): nine finite numbers, row-major.
    public static func usableGyroMatrix(_ m: [Double]) -> Bool {
        guard m.count == 9 else { return false }
        for i in 0..<9 {
            let want: Double = i % 4 == 0 ? 1 : 0
            guard m[i].isFinite, abs(m[i] - want) < 0.05 else { return false }
        }
        return true
    }

    /// Build 29: the factory's gyro matrix (FactoryCalibration.gyroMatrix), applied to each raw gyro reading before
    /// the axes, as Android does; nil for none, as always. One that is not usableGyroMatrix is not taken (and none is
    /// then in use). True if [m] is in use after the call.
    @discardableResult
    public func setGyroMatrix(_ m: [Double]?) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if let m, Self.usableGyroMatrix(m) {
            gyroMatrix = m
            return true
        }
        gyroMatrix = nil
        return false
    }

    /// The 3x3 row-major [m] times [v].
    static func times(_ m: [Double], _ v: SIMD3<Double>) -> SIMD3<Double> {
        let x: Double = m[0] * v.x + m[1] * v.y + m[2] * v.z
        let y: Double = m[3] * v.x + m[4] * v.y + m[5] * v.z
        let z: Double = m[6] * v.x + m[7] * v.y + m[8] * v.z
        return SIMD3(x, y, z)
    }

    /// The holds measured so far (all of them counted, the last tiltReleasesKept kept).
    public var tiltReleases: (all: Int, kept: [TiltRelease]) {
        lock.lock(); defer { lock.unlock() }
        return (releaseCount, releases)
    }

    /// The steps the tilt hold left the accelerometer out of, and all the steps used so far.
    public var tiltHold: (held: Int, steps: Int) {
        lock.lock(); defer { lock.unlock() }
        return (tiltHeldCount, stepCounts.used)
    }

    /// The steps used and dropped so far, for the glasses report.
    public var steps: FusionSteps {
        lock.lock(); defer { lock.unlock() }
        return stepCounts
    }

    /// Display axes to IMU axes (Android's LevelCalibration.mount): glasses whose sensor sits tilted in the frame
    /// would otherwise read a turn of the head partly as a roll. The display's orientation is q times this.
    private let mount: Quat

    /// [mountPitchDeg]: the sensor's pitch in the frame while the display is level (Android 1.6.24's
    /// GlassesModel.defaultMountPitchDeg, -30.44 on a One Pro, -40 on a One Pro+, 0 otherwise).
    public init(axes: Axes, mountPitchDeg: Double = 0) {
        sign = axes.sign
        restMax = axes == .aura ? Self.restMaxAura : Self.restMaxOther
        mount = Self.mount(pitchDeg: mountPitchDeg)
    }

    /// Android's LevelCalibration.mount with no roll: the shortest rotation taking the display's up onto the IMU's up
    /// while the display is level, (0, 1, tan pitch).
    public static func mount(pitchDeg: Double) -> Quat {
        guard pitchDeg != 0, pitchDeg.isFinite else { return .identity }
        let p = pitchDeg * .pi / 180
        let up = SIMD3<Double>(0, 1, tan(p)) / (1 + tan(p) * tan(p)).squareRoot()
        // (0, 1, 0) x up, an axis along x.
        let axisX = up.z
        let angle = atan2(abs(axisX), up.y)
        let half = angle / 2
        return Quat(cos(half), axisX >= 0 ? sin(half) : -sin(half), 0, 0).normalized
    }

    /// The display's orientation in the world (the lock is held).
    private var display: Quat { (q * mount).normalized }

    /// One sample from the glasses, which arrived at [arrived] on the host's clock (seconds, the clock HeadPose's
    /// drawPose is called with).
    public func report(_ s: ImuSample, arrived: Double = ProcessInfo.processInfo.systemUptime) {
        let a = s.accel * sign
        lock.lock()
        // Build 29: the factory's gyro matrix on the raw gyro, before the axes (Android's HeadFusion, 0.5.65).
        let raw: SIMD3<Double> = gyroMatrix.map { Self.times($0, s.gyro) } ?? s.gyro
        let g = raw * sign
        var out: HeadSample?
        var to: ((HeadSample) -> Void)?
        if integrate(s, g, a) {
            let host: Int64 = clock.toHost(deviceNs: Int64(bitPattern: s.timestampNs), arrivedNs: Int64(arrived * 1e9))
            let made = HeadSample(
                orientation: (ref.conjugate * display).normalized, rate: mount.conjugate.rotate(lastGyro), hostTime: Double(host) / 1e9, recentres: recentres,
                deviceNs: s.timestampNs, bias: mount.conjugate.rotate(bias)
            )
            newest = made
            out = made
            to = sink
        }
        lock.unlock()
        // Outside the lock, so the receiver may call back into the fusion.
        if let made = out, let receiver = to { receiver(made) }
    }

    /// The fusion's step for one sample (the lock is held). True when the orientation moved on with it.
    private func integrate(_ s: ImuSample, _ g: SIMD3<Double>, _ a: SIMD3<Double>) -> Bool {
        count += 1
        guard let last = lastTs else {
            lastTs = s.timestampNs
            firstTs = s.timestampNs
            levelFrom(a)
            return false
        }
        let dt = Double(Int64(bitPattern: s.timestampNs &- last)) / 1e9
        lastTs = s.timestampNs
        guard dt > 0, dt < 0.05 else {
            stepCounts.dropped += 1
            stepCounts.lastDroppedS = dt
            return false
        }
        stepCounts.used += 1
        let an = (a * a).sum().squareRoot()
        gMag = gMag.map { 0.999 * $0 + 0.001 * an } ?? an
        learnBias(g, a, dt, s.timestampNs)
        var w = g - bias
        lastGyro = w
        // The tilt hold: gyro alone while the head turns fast and for a moment after. A stamp that steps back would
        // leave the hold's end far ahead, so a hold with more than its own length left is over.
        var tiltHeld = false
        var capped = false
        if tiltHoldRate > 0 {
            if (w * w).sum().squareRoot() > tiltHoldRate { tiltHeldUntil = s.timestampNs &+ Self.tiltHoldAfterNs }
            let left = Int64(bitPattern: tiltHeldUntil &- s.timestampNs)
            let inHold = tiltHeldUntil != 0 && left > 0 && left <= Int64(Self.tiltHoldAfterNs)
            if !inHold {
                tiltHoldBegan = nil
            } else {
                var began = tiltHoldBegan ?? s.timestampNs
                // A stamp before the hold's start (the glasses' clock began again): the hold starts here.
                if Int64(bitPattern: s.timestampNs &- began) < 0 { began = s.timestampNs }
                tiltHoldBegan = began
                tiltHeld = Int64(bitPattern: s.timestampNs &- began) <= Int64(Self.tiltHoldMaxNs)
            }
            if tiltHeld { tiltHeldCount += 1 }
            capped = inHold && !tiltHeld
        }
        // Build 28: the hold's length, fastest turn and the gyro's sum; at its end, the measuring begins.
        if tiltHeld {
            if !wasTiltHeld {
                holdBeganTs = s.timestampNs
                holdPeak = 0
                holdTurned = SIMD3<Double>(0, 0, 0)
                holdBefore = correctionLately * (-180 / Double.pi)
                releasePending = nil
            }
            holdPeak = max(holdPeak, (w * w).sum().squareRoot())
            holdTurned += w * dt
        } else if wasTiltHeld {
            let toDeg = 180 / Double.pi
            releasePending = TiltRelease(heldS: max(0, Double(Int64(bitPattern: s.timestampNs &- holdBeganTs)) / 1e9), peakDegS: holdPeak * toDeg,
                                         turnedDeg: holdTurned * toDeg, beforeDeg: holdBefore, offDeg: SIMD3<Double>(0, 0, 0),
                                         spreadDeg: 0, capped: capped)
            releaseAt = s.timestampNs
            releaseSum = SIMD3<Double>(0, 0, 0)
            releaseSq = 0
            releaseN = 0
        }
        wasTiltHeld = tiltHeld
        // Tilt: the accelerometer reads the reaction to gravity, "up", in head axes.
        if !tiltHeld, an > 0, let gm = gMag, abs(an / gm - 1) < 0.1 {
            let upEst = q.conjugate.rotate(SIMD3(0, 1, 0))
            let am = a / an
            let e = SIMD3(
                am.y * upEst.z - am.z * upEst.y,
                am.z * upEst.x - am.x * upEst.z,
                am.x * upEst.y - am.y * upEst.x
            )
            correctionLately = correctionLately * 0.98 + e * 0.02
            if let pending = releasePending {
                let since = Int64(bitPattern: s.timestampNs &- releaseAt)
                if since < 0 || since > Int64(Self.tiltReleaseWithinNs) {
                    releasePending = nil
                } else {
                    releaseSum += e
                    releaseSq += (e * e).sum()
                    releaseN += 1
                    if releaseN >= Self.tiltReleaseSteps {
                        var done = pending
                        let n = Double(releaseN)
                        let mean = releaseSum / n
                        let toDeg = 180 / Double.pi
                        // |e| is the sine of the angle between the two ups: the angle itself, this small. e is the turn
                        // asked for; the tracking has the opposite too much.
                        done.offDeg = mean * (-toDeg)
                        done.spreadDeg = max(0, releaseSq / n - (mean * mean).sum()).squareRoot() * toDeg
                        if releases.count >= Self.tiltReleasesKept { releases.removeFirst() }
                        releases.append(done)
                        releaseCount += 1
                        releasePending = nil
                    }
                }
            }
            let speed: Double = (w * w).sum().squareRoot()
            let pull: Double = Self.pull(gentle: gentlePull, offsetKnown: biasReady || biasSeeded, rateRadS: speed)
            followedCount += 1
            if pull != Self.kp { gentleCount += 1 }
            w += e * pull
        }
        let half = 0.5 * dt
        q = (q * Quat(1, w.x * half, w.y * half, w.z * half)).normalized
        if wantRecentre {
            applyRecentre()
            wantRecentre = false
        }
        return true
    }

    /// Makes the head's heading straight ahead (the lock is held). A recentre the user asked for that follows the
    /// head's tilt takes its pitch as straight ahead too, never the roll (Pocket XR 1.2.13); since Android 1.6.28 at
    /// any pitch, so the windows land where the head looks. The fusion's own recentres keep the pitch the last one took.
    /// Android 1.6.32: a head tipped back past straight up (on a pillow) has its crown pointing down behind it, so the
    /// straight ahead is turned half a turn about the view and the windows' top stays at the crown.
    private func applyRecentre() {
        let d = display
        let f = d.rotate(SIMD3(0, 0, -1))
        let headPitch = asin(min(1.0, max(-1.0, f.y)))
        if recentreSetsTilt {
            let past = abs(headPitch) > Self.recentreTiltMinDeg * Double.pi / 180
            refPitch = (recentreFollowsTilt && past) ? headPitch : 0
            recentreSetsTilt = false
        }
        var yaw = d.yaw
        var pitch = refPitch
        if abs(headPitch) >= Self.nearVerticalDeg * Double.pi / 180 {
            // up x right: where the head faces along the floor.
            let r = d.rotate(SIMD3(1, 0, 0))
            let sideLength = (r.z * r.z + r.x * r.x).squareRoot()
            if sideLength >= 0.2 {
                yaw = atan2(-r.z, r.x)
                // On the side's heading the pitch is measured from it, so a head just past straight up reads over 90
                // degrees (the forward's own pitch, under 90, put the windows that much below the view).
                if pitch != 0 { pitch = atan2(f.y, (f.x * r.z - f.z * r.x) / sideLength) }
            }
        }
        refPitch = pitch
        var straight = Quat.aboutY(yaw - recentreYaw)
        if pitch != 0 { straight = (straight * Quat.aboutX(pitch)).normalized }
        let flipped = (d.rotate(SIMD3(0, 1, 0)) * straight.rotate(SIMD3(0, 1, 0))).sum() < 0
        refFlipped = flipped
        if flipped { straight = (straight * Quat(0, 0, 0, 1)).normalized } // half a turn about the view's axis
        var t = pitch != 0 ? Quat.aboutX(pitch) : Quat.identity
        if flipped { t = (t * Quat(0, 0, 0, 1)).normalized }
        tilt = t
        ref = straight
        recentres += 1
    }

    /// Android 1.6.41 (Crr66, VITURE Luma XR: the wallpaper's horizon tipped as they turned, and behind them they had
    /// to look up to see it; their recentre was 31.6 degrees below the horizon): the tilt the last recentre gave straight
    /// ahead, on the room's side of `view()`. `recentreTilt * view()` is the head against the level room with the
    /// recentre's heading: what the wallpaper is drawn with.
    public var recentreTilt: Quat {
        lock.lock(); defer { lock.unlock() }
        return tilt
    }

    /// True when the last recentre the user asked for turned the straight ahead half a turn (head tipped back past
    /// straight up), Android 1.6.32.
    public var recentreFlipped: Bool {
        lock.lock(); defer { lock.unlock() }
        return refFlipped ?? false
    }

    /// Build 33: Android's staticStep, for the offset alone, with the confirmation of biasTrust's doc (the lock is
    /// held). [g] is the gyro and [a] the accelerometer in the fusion's axes (rad/s, m/s2), before the offset comes
    /// off; [dt] the step, s.
    private func learnBias(_ g: SIMD3<Double>, _ a: SIMD3<Double>, _ dt: Double, _ ts: UInt64) {
        let before = detector.chunksClosed
        guard let mean = detector.add(gyro: g, accel: a, dt: dt) else {
            // A full window closed without a verdict: the stillness was broken, and a held window goes with it. A
            // confirming window must come from the same unbroken spell; a slow periodic sway's next crest the same way,
            // a whole period later, agreed with the first and confirmed it (the review of build 33: 0.3 deg/s at
            // 0.05 Hz over a good saved offset, replaced by one 0.28 deg/s out).
            if detector.chunksClosed != before, detector.chunksClosed >= StaticDetector.windowChunks { heldWindow = nil }
            return
        }
        let closed = detector.chunksClosed
        let near = Self.distance(mean, bias) <= Self.biasTrust
        if biasReady && near {
            // A Kalman style gain: each static chunk moves the offset 1/biasTauS s of the way, at most biasStepPerS.
            heldWindow = nil
            var step = (mean - bias) * min(1, StaticDetector.chunkS / Self.biasTauS)
            let maxStep = Self.biasStepPerS * StaticDetector.chunkS
            let length = (step * step).sum().squareRoot()
            if length > maxStep { step *= maxStep / length }
            bias = Self.clampBias(bias + step)
            // Counted once per window that shares no time with the last one counted.
            if countedChunk.map({ closed - $0 >= StaticDetector.windowChunks }) ?? true { countRest(closed) }
            return
        }
        // Everything else would replace the offset: only a window the old still check would have taken.
        guard abs(mean.x) < restMax, abs(mean.y) < restMax, abs(mean.z) < restMax else { return }
        if !biasReady && (!biasSeeded || near) {
            // Nothing to keep (a zero), or a window that agrees with the saved offset: taken whole.
            heldWindow = nil
            takeFirst(mean, ts)
            countRest(closed)
            return
        }
        // Far from the saved offset, or from the measured one: one window alone may be a sway or a slow turn. Held
        // until a second that shares no time with it agrees, in the same unbroken still spell (eight seconds of it);
        // overlapping windows that agree just wait.
        if let held = heldWindow, Self.distance(mean, held.mean) <= Self.biasTrust {
            guard closed - held.chunk >= StaticDetector.windowChunks else { return }
            let measured = (mean + held.mean) / 2
            heldWindow = nil
            if biasReady {
                bias = Self.clampBias(measured)
                remeasures += 1
            } else {
                takeFirst(measured, ts)
            }
            countRest(closed)
        } else {
            heldWindow = (mean, closed)
        }
    }

    /// The fusion's first measured offset (the lock is held).
    private func takeFirst(_ m: SIMD3<Double>, _ ts: UInt64) {
        bias = Self.clampBias(m)
        biasReady = true
        biasSeeded = false
        if Double(ts &- firstTs) / 1e9 < Self.firstRecentreS { wantRecentre = true }
    }

    private func countRest(_ closed: Int) {
        restBlocks += 1
        countedChunk = closed
    }

    static func distance(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
        let d = a - b
        return (d * d).sum().squareRoot()
    }

    /// [b] with each axis within maxBias (Android's clampBias).
    static func clampBias(_ b: SIMD3<Double>) -> SIMD3<Double> {
        let m = maxBias
        return SIMD3(min(max(b.x, -m), m), min(max(b.y, -m), m), min(max(b.z, -m), m))
    }

    /// Starts with tilt from gravity, yaw zero.
    private func levelFrom(_ a: SIMD3<Double>) {
        let n = (a * a).sum().squareRoot()
        guard n > 0 else { return }
        let up = a / n
        let c = up.y
        let axis = SIMD3(-up.z, 0, up.x) // up x (0, 1, 0)
        let s = (axis.x * axis.x + axis.z * axis.z).squareRoot()
        if s < 1e-6 {
            q = c > 0 ? .identity : Quat(0, 1, 0, 0)
            return
        }
        let ang = atan2(s, c)
        let k = sin(ang / 2) / s
        q = Quat(cos(ang / 2), axis.x * k, 0, axis.z * k).normalized
    }

    /// The head's heading becomes straight ahead, with the view turned [yawDeg] (left positive), so the panels' middle
    /// comes in front of the head. With [followTilt] and the head more than recentreTiltMinDeg up or down, the head's
    /// pitch becomes straight ahead too, so the screens come to where the head looks. Takes effect with the next sample.
    public func recentre(yawDeg: Double = 0, followTilt: Bool = false) {
        lock.lock(); defer { lock.unlock() }
        recentreYaw = yawDeg * .pi / 180
        recentreFollowsTilt = followTilt
        recentreSetsTilt = true
        wantRecentre = true
    }

    /// The newest sample: orientation, rate and host time together. Nil before the second report.
    public func latest() -> HeadSample? {
        lock.lock(); defer { lock.unlock() }
        return newest
    }

    /// Every sample from now on is also handed to [receiver], on the thread that reports (HeadPose's predictor needs
    /// each one, not only the newest). One receiver at a time; nil stops it.
    public func setSampleSink(_ receiver: ((HeadSample) -> Void)?) {
        lock.lock(); defer { lock.unlock() }
        sink = receiver
    }

    /// The head's orientation relative to the recentred forward.
    public func view() -> Quat {
        lock.lock(); defer { lock.unlock() }
        return ref.conjugate * display
    }
}

/// Build 33: is the head truly static? Android's StaticDetector (0.5.11, with 0.5.12's measured gate and 0.5.18's
/// exit), ported for HeadFusion's offset (see HeadFusion.biasTrust for why). Over a window of windowS seconds, kept as
/// chunkS chunks of extremes and sums so a 1 kHz stream costs a few operations a sample:
///
/// - each gyro axis, through a 50 Hz one-pole low pass, moves less than the gate peak to peak (peakToPeak, 0.02
///   rad/s or 1.1 deg/s; a head held "still", with its sub-degree sway and tremor, is above it);
/// - each accelerometer axis, through 10 Hz, moves less than accelShare of gravity peak to peak (about 0.1 m/s2 or
///   0.6 degrees of tilt: no translation, so gravity is all it feels);
/// - and the window's parts agree on the mean rate within partsAgree (a constant offset reads the same throughout).
///
/// One change from Android, whose last test splits the window in two halves: here it is split in four (parts), and
/// they must agree within partsAgree, 0.0005 rad/s, where Android's halves had 0.0003. Worked through on Android's
/// own numbers (1 kHz, the 1S's noise), a yaw sway of 0.5 deg/s at 0.03 to 0.4 Hz keeps its peak to peak just under
/// the gate (1.0 deg/s and the gyro's noise) and leaves the accelerometer alone, and as the window slides by a tenth
/// of a second its two halves agree now and then: such a window's mean was up to 0.49 deg/s from the true offset.
/// Four parts of a second each, at 0.00045 to 0.0006, agreed on none of the sways from 0.1 to 0.4 Hz; at 0.03 to
/// 0.05 Hz, slow enough that the rate near a crest is all but constant for four seconds, they still pass in some
/// phases. Such a window is never taken alone over an offset: HeadFusion holds it until a second window agrees in
/// the same unbroken still spell, which a sway's slopes break (biasTrust's doc). Four parts
/// average fewer samples each than two halves, so they are stricter on the gyro's noise (about 2.6 times at the same
/// limit); 0.0005 leaves still glasses with a 1S's noise (0.0011 rad/s a sample) far inside it, and a noisier gyro
/// room.
///
/// The gate is measured (0.5.12) when the accelerometer is steady but the gyro's own noise keeps its peak to peak over
/// peakToPeak: after gateWindows such windows in a row, 1.5 times the 99th percentile of the last 32, never above
/// gateMax. Otherwise a noisy gyro would never be found static.
struct StaticDetector {
    static let chunkS = 0.1
    static let windowS = 4.0
    static let peakToPeak = 0.02
    static let accelShare = 0.01
    /// Android's staticHalves (0.0003 there, for two halves), rad/s: the parts' means agree within this on every axis.
    static let partsAgree = 0.0005
    static let parts = 4
    static let gateMax = 0.03
    static let gateWindows = 10
    /// 0.5.18: once static, a chunk's gyro must pass the gate by this share before the static verdict ends early.
    static let exitShare = 1.25
    static let gyroLowPassS = 0.0032 // 50 Hz
    static let accelLowPassS = 0.016 // 10 Hz
    static let quietKept = 32
    /// The chunks in a window: 40.
    static let windowChunks = max(1, Int((windowS / chunkS - 1e-9).rounded(.up)))

    private struct Chunk {
        var gyroMin = SIMD3<Double>(repeating: .infinity)
        var gyroMax = SIMD3<Double>(repeating: -.infinity)
        var gyroSum = SIMD3<Double>(repeating: 0)
        var accelMin = SIMD3<Double>(repeating: .infinity)
        var accelMax = SIMD3<Double>(repeating: -.infinity)
        var accelNormSum = 0.0
        var n = 0
        var s = 0.0

        var gyroSpread: Double { n == 0 ? 0 : (gyroMax - gyroMin).max() }
        var accelSpread: Double { n == 0 ? 0 : (accelMax - accelMin).max() }
    }

    private var chunks = [Chunk]()
    private var current = Chunk()
    private var lowGyro: SIMD3<Double>?
    private var lowAccel: SIMD3<Double>?
    private var quiet = [Double]()
    private var quietFailed = 0

    /// True while the last full window was static (and no chunk since has moved). Ported with the rest; nothing in
    /// this port reads it yet (Android trusts the accelerometer most while it holds).
    private(set) var isStatic = false
    /// The gyro's peak to peak gate in use, rad/s: peakToPeak, or measured.
    private(set) var gate = StaticDetector.peakToPeak
    /// The last full window's largest gyro axis peak to peak (rad/s) and accelerometer spread (share of gravity).
    private(set) var lastPeakToPeak = 0.0
    private(set) var lastAccelSpread = 0.0
    /// The chunks closed so far.
    private(set) var chunksClosed = 0

    /// Adds one sample: the gyro (rad/s) and accelerometer (m/s2) in one frame, [dt] seconds after the last. At the end
    /// of each chunk, the window's mean raw gyro if the window is static, else nil.
    mutating func add(gyro: SIMD3<Double>, accel: SIMD3<Double>, dt: Double) -> SIMD3<Double>? {
        let accelNorm = (accel * accel).sum().squareRoot()
        let k = min(1, max(0, dt / (Self.gyroLowPassS + dt)))
        let lg: SIMD3<Double> = lowGyro.map { $0 + (gyro - $0) * k } ?? gyro
        lowGyro = lg
        let ka = min(1, max(0, dt / (Self.accelLowPassS + dt)))
        let la: SIMD3<Double> = lowAccel.map { $0 + (accel - $0) * ka } ?? accel
        lowAccel = la
        current.gyroMin = pointwiseMin(current.gyroMin, lg)
        current.gyroMax = pointwiseMax(current.gyroMax, lg)
        current.gyroSum += gyro
        current.accelMin = pointwiseMin(current.accelMin, la)
        current.accelMax = pointwiseMax(current.accelMax, la)
        current.accelNormSum += accelNorm
        current.n += 1
        current.s += dt
        // Motion ends "static" at once, not when the chunk closes.
        if isStatic && (current.gyroSpread >= gate * Self.exitShare || current.accelSpread >= Self.accelShare * max(accelNorm, 1e-6)) {
            isStatic = false
        }
        guard current.s >= Self.chunkS else { return nil }
        chunks.append(current)
        current = Chunk()
        chunksClosed += 1
        if chunks.count > Self.windowChunks { chunks.removeFirst(chunks.count - Self.windowChunks) }
        guard chunks.count == Self.windowChunks else {
            isStatic = false
            return nil
        }
        var gMin = SIMD3<Double>(repeating: .infinity)
        var gMax = SIMD3<Double>(repeating: -.infinity)
        var aMin = SIMD3<Double>(repeating: .infinity)
        var aMax = SIMD3<Double>(repeating: -.infinity)
        var sum = SIMD3<Double>(repeating: 0)
        var aSum = 0.0
        var n = 0
        for c in chunks {
            gMin = pointwiseMin(gMin, c.gyroMin)
            gMax = pointwiseMax(gMax, c.gyroMax)
            aMin = pointwiseMin(aMin, c.accelMin)
            aMax = pointwiseMax(aMax, c.accelMax)
            sum += c.gyroSum
            aSum += c.accelNormSum
            n += c.n
        }
        let aMean = aSum / Double(max(n, 1))
        let gSpread = gMax - gMin
        lastPeakToPeak = gSpread.max()
        let aSpread = (aMax - aMin).max()
        lastAccelSpread = aMean > 1e-6 ? aSpread / aMean : 1
        let accelSteady = aMean > 1e-6 && aSpread < Self.accelShare * aMean
        // Still by the accelerometer but over the gate by the gyro: the gyro's own noise. After gateWindows such
        // windows in a row the gate is measured.
        if accelSteady && lastPeakToPeak >= gate && lastPeakToPeak < Self.gateMax * 2 {
            quiet.append(lastPeakToPeak)
            if quiet.count > Self.quietKept { quiet.removeFirst(quiet.count - Self.quietKept) }
            quietFailed += 1
            if quietFailed >= Self.gateWindows {
                gate = min(max(Self.percentile(quiet, 0.99) * 1.5, gate), Self.gateMax)
                quietFailed = 0
            }
        } else if !accelSteady || lastPeakToPeak < gate {
            quietFailed = 0
        }
        isStatic = gSpread.x < gate && gSpread.y < gate && gSpread.z < gate && accelSteady
        guard isStatic else { return nil }
        // A constant offset reads the same in every part of the window; a slow sway does not.
        let per = chunks.count / Self.parts
        var lo = SIMD3<Double>(repeating: .infinity)
        var hi = SIMD3<Double>(repeating: -.infinity)
        for p in 0..<Self.parts {
            let end = p == Self.parts - 1 ? chunks.count : (p + 1) * per
            var s = SIMD3<Double>(repeating: 0)
            var m = 0
            for c in chunks[(p * per)..<end] {
                s += c.gyroSum
                m += c.n
            }
            let mean = s / Double(max(m, 1))
            lo = pointwiseMin(lo, mean)
            hi = pointwiseMax(hi, mean)
        }
        let spread = hi - lo
        guard spread.x < Self.partsAgree, spread.y < Self.partsAgree, spread.z < Self.partsAgree else { return nil }
        return sum / Double(n)
    }

    /// The [p] quantile (0...1) of [values], nearest rank (Android's RollingStats.percentile); 0 when empty.
    static func percentile(_ values: [Double], _ p: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let rank = min(max(Int((p * Double(sorted.count)).rounded(.up)), 1), sorted.count) - 1
        return sorted[rank]
    }
}

/// What a reading of gravity as the sensor stream opens may do to the kind of glasses in use. The kind decides what the
/// control link sends them, an Aura's settings or a One's. Without the accelerometer check (build 43) it is as it was since
/// 0.1.1: gravity decides unless the wearer picked. The check leaves the glasses lying any way up, and a One upside down
/// reads just as an Aura worn upright, so after it a kind that was confirmed before it stays.
public enum AxesRuling: Equatable, Sendable {
    /// Gravity gave no answer (moving, or on their side): the kind in use stays.
    case untold
    /// Gravity reads like the kind in use.
    case agrees
    /// It doesn't, but the wearer picked the kind.
    case picked
    /// It doesn't, but the accelerometer check has been started in this run of the app, and the kind was confirmed before.
    case checked
    case change(HeadFusion.Axes)

    /// [guess]: what gravity says. [inUse]: the kind in use. [picked]: the wearer chose it. [checked]: the accelerometer check
    /// has been started in this run of the app. [confirmed]: AxesMemory.confirmedBeforeCheck.
    public static func of(guess: HeadFusion.Axes?, inUse: HeadFusion.Axes, picked: Bool, checked: Bool, confirmed: Bool) -> AxesRuling {
        guard let guess else { return .untold }
        if guess == inUse { return .agrees }
        if picked { return .picked }
        if checked && confirmed { return .checked }
        return .change(guess)
    }
}

/// Build 43: what one run of the app remembers for AxesRuling (Probe keeps it under its lock).
public struct AxesMemory: Equatable, Sendable {
    /// The accelerometer check has been started in this run of the app.
    public private(set) var checked = false
    /// The kind in use was picked by hand, or a reading of gravity from before the check agreed with it or set it. One that
    /// wasn't (they opened on their side, so the kind is only the last or the default one) may still be put right after it.
    public private(set) var confirmedBeforeCheck = false

    public init() {}

    public mutating func checkStarted() { checked = true }

    public mutating func pickedByHand() { confirmedBeforeCheck = true }

    /// What the reading [guess] may do; one from before the check confirms the kind it leaves in use.
    public mutating func read(_ guess: HeadFusion.Axes?, inUse: HeadFusion.Axes, picked: Bool) -> AxesRuling {
        let ruling = AxesRuling.of(guess: guess, inUse: inUse, picked: picked, checked: checked, confirmed: confirmedBeforeCheck)
        switch ruling {
        case .agrees, .change: if !checked { confirmedBeforeCheck = true }
        case .untold, .picked, .checked: break
        }
        return ruling
    }
}

/// 0.1.1: the glasses' axes from their first quarter second of raw reports (HeadFusion.axes(fromRawAccel:)): the mean
/// of the accelerometer, so one jolt does not decide it.
public struct AxesGuess: Sendable {
    public static let samples = 250

    private var sum = SIMD3<Double>.zero
    private var count = 0
    /// True once enough reports were seen; [result] is then the guess, or nil when gravity did not say.
    public private(set) var done = false
    public private(set) var result: HeadFusion.Axes?

    public init() {}

    public mutating func add(_ s: ImuSample) {
        guard !done else { return }
        sum += s.accel
        count += 1
        if count >= Self.samples {
            done = true
            result = HeadFusion.axes(fromRawAccel: sum / Double(count))
        }
    }
}
