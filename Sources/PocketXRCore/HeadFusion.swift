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
    /// shows an error b in the gyro's offset as a tilt of b / pull, and this port learns the offset more crudely
    /// (two still seconds, up to 3 deg/s taken) than Android does. At 0.3 a tenth of a degree a second is a third of
    /// a degree; at 0.02 a 15 degree false lean pulls at 0.3 degrees a second where kp pulled at 15.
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
    static let restBlock = 500 // reports, half a second at 1 kHz
    // A worn head turning slowly once passed an older test and was learnt as bias (the windows crept sideways), so the
    // bias is learnt only from two seconds of real stillness: four quiet half seconds in a row, each axis's mean under
    // 1 deg/s (3 on glasses not calibrated on board) and its spread under 0.6 deg/s.
    static let restSd = 0.6 * Double.pi / 180
    static let restMaxAura = 1.0 * Double.pi / 180
    static let restMaxOther = 3.0 * Double.pi / 180
    static let restRun = 4
    static let restGain = 0.5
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
    private var biasSum = SIMD3<Double>(0, 0, 0)
    private var biasSq = SIMD3<Double>(0, 0, 0)
    private var biasN = 0
    private var restRunMeans = [SIMD3<Double>]()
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
    /// The pitch the last recentre took as straight ahead, degrees up; 0 on the horizon.
    public var recentrePitchDeg: Double {
        lock.lock(); defer { lock.unlock() }
        return refPitch * 180 / .pi
    }

    public private(set) var count = 0
    public private(set) var biasReady = false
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
        /// Two still seconds have measured it, at some time in this fusion's life (it outlives a re-plug).
        public var ready: Bool
        /// It was started from a saved one (seedBias) and not measured by this fusion yet.
        public var seeded: Bool
        /// The offset taken off the gyro, rad/s, in the fusion's axes (x right, y up, z back); zero until known.
        public var radS: SIMD3<Double>
        /// The still spells (two seconds each) that have gone into it.
        public var rests: Int
    }

    public var biasState: BiasState {
        lock.lock(); defer { lock.unlock() }
        return BiasState(ready: biasReady, seeded: biasSeeded, radS: bias, rests: restBlocks)
    }

    /// Build 29: starts the gyro's offset from [b] (rad/s, the fusion's axes: what biasState gave in an earlier run of
    /// the same glasses), so the tracking does not run on the raw gyro until the head has been still for two seconds.
    /// Until then a tilt held in a turn (setTiltHold) drifts by the whole offset, and the accelerometer holds the tilt
    /// off by the offset over kp. The first two still seconds replace it whole, as they do a zero. Taken only before
    /// the offset has been measured, and only an offset the still check itself would take (each axis finite and under
    /// restMax). True if taken.
    @discardableResult
    public func seedBias(_ b: SIMD3<Double>) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !biasReady, b.x.isFinite, b.y.isFinite, b.z.isFinite,
              abs(b.x) < restMax, abs(b.y) < restMax, abs(b.z) < restMax else { return false }
        bias = b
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
        learnBias(g, s.timestampNs)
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

    private func learnBias(_ g: SIMD3<Double>, _ ts: UInt64) {
        biasSum += g
        biasSq += g * g
        biasN += 1
        guard biasN >= Self.restBlock else { return }
        let n = Double(biasN)
        let mean = biasSum / n
        let variance = biasSq / n - mean * mean
        let sd = SIMD3(max(0, variance.x).squareRoot(), max(0, variance.y).squareRoot(), max(0, variance.z).squareRoot())
        biasSum = .zero
        biasSq = .zero
        biasN = 0
        guard sd.max() < Self.restSd, abs(mean.x) < restMax, abs(mean.y) < restMax, abs(mean.z) < restMax else {
            restRunMeans.removeAll()
            return
        }
        restRunMeans.append(mean)
        guard restRunMeans.count >= Self.restRun else { return }
        let runMean = restRunMeans.reduce(SIMD3<Double>.zero, +) / Double(restRunMeans.count)
        restRunMeans.removeAll()
        let gain = biasReady ? Self.restGain : 1.0 // the first two still seconds are taken as they are
        bias += gain * (runMean - bias)
        restBlocks += 1
        biasSeeded = false
        if !biasReady {
            biasReady = true
            if Double(ts &- firstTs) / 1e9 < Self.firstRecentreS { wantRecentre = true }
        }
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
