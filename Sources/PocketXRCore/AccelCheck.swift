import Foundation

/// Build 43: the accelerometer check (docs/CALIBRATION.md; the app's AccelCheckRun). The glasses' factory calibration
/// carries an accelerometer offset (FactoryCalibration.accelBias) that nothing here applies. Before it is, two things
/// have to be known: whether the samples the glasses stream have it taken out already, and if not, in which sign and
/// on which axes. This measures the offset the stream really has and compares. It only listens: nothing is sent to
/// the glasses.
///
/// How: the glasses lie still on several different sides. At rest the accelerometer reads gravity and its own offset c,
/// so every pose's mean reading a has |a - c| = g: the readings lie on a sphere round c. Which way up each pose is
/// doesn't matter, and gravity here is solved for, not assumed.
///
/// Everything is in the sensor's raw axes, as ImuSample gives them, before HeadFusion's signs: the factory's offset is
/// taken to be in those too, which is part of what the check tests.

/// The glasses at rest on one side.
public struct AccelPose: Equatable, Sendable {
    /// The mean raw accelerometer reading, m/s2.
    public var accel: SIMD3<Double>
    /// Each axis's standard deviation over the raw samples, m/s2.
    public var accelSd: SIMD3<Double>
    /// The mean raw gyro, rad/s: the gyro's offset, as nothing turns.
    public var gyro: SIMD3<Double>
    public var samples: Int
    /// How long the samples span, s.
    public var seconds: Double

    public init(accel: SIMD3<Double>, accelSd: SIMD3<Double>, gyro: SIMD3<Double>, samples: Int, seconds: Double) {
        self.accel = accel
        self.accelSd = accelSd
        self.gyro = gyro
        self.samples = samples
        self.seconds = seconds
    }

    public var length: Double { (accel * accel).sum().squareRoot() }
}

/// Finds the poses in the sensor stream, sample by sample. The stillness test borrows from HeadFusion's StaticDetector:
/// chunks of a tenth of a second with their extremes and sums, so a 1 kHz stream costs a few operations a sample and a
/// look over at most 30 chunks ten times a second. Its limits are looser on the gyro and it has no need for the parts to
/// agree, as what is wanted is gravity's mean, not the gyro's.
public struct AccelPoseFinder: Sendable {
    /// Still for this long makes a pose, s.
    public static let holdS = 3.0
    /// The start of the still spell that is left out of the pose's means, s: the glasses still settling after being put
    /// down can move a mean by several thousandths of a m/s2 within the limits, as much as the offsets looked for.
    public static let settleS = 0.5
    public static let chunkS = 0.1
    /// The most any accelerometer axis may move over the spell, peak to peak after the low pass, m/s2.
    public static let accelPeakToPeak = 0.15
    /// The same for the gyro's axes, rad/s.
    public static let gyroPeakToPeak = 0.03
    /// How far a new pose's direction must be from every one already taken, degrees.
    public static let apartDeg = 25.0
    public static let posesMax = 12
    /// A step longer than this between two samples starts the spell again, s (HeadFusion drops such a step).
    public static let gapS = 0.05
    static let holdChunks = Int((holdS / chunkS).rounded())
    static let settleChunks = Int((settleS / chunkS).rounded())

    /// What the finder is doing, for the phone's line.
    public enum State: Equatable, Sendable {
        /// Not still.
        case moving
        /// Still for so many seconds, not yet long enough.
        case still(Double)
        /// Resting on a side already taken: the pose's number, from 1.
        case sameSide(Int)
        /// posesMax poses: nothing more is taken.
        case full
    }

    private struct Chunk: Sendable {
        var accelMin = SIMD3<Double>(repeating: .infinity)
        var accelMax = SIMD3<Double>(repeating: -.infinity)
        var gyroMin = SIMD3<Double>(repeating: .infinity)
        var gyroMax = SIMD3<Double>(repeating: -.infinity)
        var accelSum = SIMD3<Double>(repeating: 0)
        var accelSq = SIMD3<Double>(repeating: 0)
        var gyroSum = SIMD3<Double>(repeating: 0)
        var n = 0
        var s = 0.0
    }

    public private(set) var poses = [AccelPose]()
    public private(set) var state = State.moving
    /// The unbroken still spell's chunks, newest last; at most holdChunks.
    private var chunks = [Chunk]()
    private var current = Chunk()
    private var lowAccel: SIMD3<Double>?
    private var lowGyro: SIMD3<Double>?
    private var lastNs: UInt64?
    /// Motion (or a gap, in which anything may have happened) since the last pose.
    private var moved = true

    public init() {}

    /// Takes the next sample; true when it completed a new pose.
    @discardableResult
    public mutating func add(_ s: ImuSample) -> Bool {
        guard poses.count < Self.posesMax else { return false }
        guard let last = lastNs else {
            lastNs = s.timestampNs
            return false
        }
        // The same time twice adds no time and nothing to go by.
        if s.timestampNs == last { return false }
        lastNs = s.timestampNs
        guard s.timestampNs > last else { restart(); return false }
        let dt = Double(s.timestampNs - last) / 1e9
        guard dt <= Self.gapS else { restart(); return false }

        let ka = dt / (StaticDetector.accelLowPassS + dt)
        let la: SIMD3<Double> = lowAccel.map { $0 + (s.accel - $0) * ka } ?? s.accel
        lowAccel = la
        let kg = dt / (StaticDetector.gyroLowPassS + dt)
        let lg: SIMD3<Double> = lowGyro.map { $0 + (s.gyro - $0) * kg } ?? s.gyro
        lowGyro = lg
        current.accelMin = pointwiseMin(current.accelMin, la)
        current.accelMax = pointwiseMax(current.accelMax, la)
        current.gyroMin = pointwiseMin(current.gyroMin, lg)
        current.gyroMax = pointwiseMax(current.gyroMax, lg)
        current.accelSum += s.accel
        current.accelSq += s.accel * s.accel
        current.gyroSum += s.gyro
        current.n += 1
        current.s += dt
        guard current.s >= Self.chunkS - 1e-9 else { return false }
        return closeChunk()
    }

    /// The spell starts again from nothing.
    private mutating func restart() {
        chunks.removeAll(keepingCapacity: true)
        current = Chunk()
        lowAccel = nil
        lowGyro = nil
        moved = true
        state = .moving
    }

    private mutating func closeChunk() -> Bool {
        chunks.append(current)
        current = Chunk()
        // The longest run of chunks up to now that is still as a whole: what lies before it is motion, and dropped.
        var aMin = SIMD3<Double>(repeating: .infinity)
        var aMax = SIMD3<Double>(repeating: -.infinity)
        var gMin = SIMD3<Double>(repeating: .infinity)
        var gMax = SIMD3<Double>(repeating: -.infinity)
        var from = chunks.count
        while from > 0 {
            let c = chunks[from - 1]
            aMin = pointwiseMin(aMin, c.accelMin)
            aMax = pointwiseMax(aMax, c.accelMax)
            gMin = pointwiseMin(gMin, c.gyroMin)
            gMax = pointwiseMax(gMax, c.gyroMax)
            guard (aMax - aMin).max() <= Self.accelPeakToPeak, (gMax - gMin).max() <= Self.gyroPeakToPeak else { break }
            from -= 1
        }
        if from > 0 {
            moved = true
            chunks.removeFirst(from)
        }
        if chunks.count > Self.holdChunks { chunks.removeFirst(chunks.count - Self.holdChunks) }
        guard !chunks.isEmpty else { state = .moving; return false }
        guard moved else { return false } // still resting where the last pose was taken: state stays sameSide
        guard chunks.count == Self.holdChunks else {
            state = .still(Double(chunks.count) * Self.chunkS)
            return false
        }
        let pose = measure(chunks[Self.settleChunks...])
        if let i = poses.firstIndex(where: { Self.apart($0.accel, pose.accel) < Self.apartDeg }) {
            state = .sameSide(i + 1)
            return false
        }
        poses.append(pose)
        moved = false
        state = poses.count >= Self.posesMax ? .full : .sameSide(poses.count)
        return true
    }

    private func measure(_ part: ArraySlice<Chunk>) -> AccelPose {
        var a = SIMD3<Double>(repeating: 0)
        var sq = SIMD3<Double>(repeating: 0)
        var g = SIMD3<Double>(repeating: 0)
        var n = 0
        var seconds = 0.0
        for c in part {
            a += c.accelSum
            sq += c.accelSq
            g += c.gyroSum
            n += c.n
            seconds += c.s
        }
        let count = Double(max(n, 1))
        let mean: SIMD3<Double> = a / count
        let variance: SIMD3<Double> = pointwiseMax(sq / count - mean * mean, SIMD3<Double>(repeating: 0))
        let sd = SIMD3<Double>(variance.x.squareRoot(), variance.y.squareRoot(), variance.z.squareRoot())
        return AccelPose(accel: mean, accelSd: sd, gyro: g / count, samples: n, seconds: seconds)
    }

    /// The angle between two readings, degrees; 0 if either is nothing.
    static func apart(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
        let n = ((a * a).sum() * (b * b).sum()).squareRoot()
        guard n > 0 else { return 0 }
        return acos(max(-1, min(1, (a * b).sum() / n))) * 180 / Double.pi
    }
}

/// The sphere through the poses, and what its centre says about the factory's offset.
public enum AccelCheck {
    public static let posesMin = 4
    /// The least spread of the poses' directions about their own mean that the fit takes: the smallest eigenvalue of
    /// their covariance (0 when they all lie in one plane, which needn't pass through the centre: a ring of poses
    /// leaning alike is as useless as a flat one; 1/3 for the six faces of a cube). At this value the offset's
    /// uncertainty the thin way is about 2.4 times the poses' own error with six poses.
    public static let spreadMin = 0.03
    /// The least a hypothesis's tolerance is, m/s2 (0.02 degrees of tilt): however small the fit's own error comes out, an
    /// offset isn't steady to better than this from one day or temperature to another.
    public static let toleranceMin = 0.004
    /// How many of the fit's standard errors an axis may be off by.
    public static let sigmas = 3.0

    public struct Fit: Equatable, Sendable {
        /// The accelerometer's offset, raw axes, m/s2: a reading minus this is gravity alone.
        public var offset: SIMD3<Double>
        /// The local gravity, m/s2, as this accelerometer reads it.
        public var gravity: Double
        /// The RMS of |a - offset| - gravity over the poses, m/s2, and the largest of them (its size), with its pose from 1.
        public var residualRms: Double
        public var residualWorst: Double
        public var worstPose: Int
        /// The poses' spread (spreadMin).
        public var spread: Double
        /// The standard error of each axis of the offset, m/s2.
        public var sigma: SIMD3<Double>
        public var poses: Int
        /// Poses beyond the four unknowns: what the fit can be checked by. With none, the residual is nothing by
        /// construction and [sigma] is from the poses' own noise alone: an axis with a wrong scale wouldn't show.
        public var spare: Int { poses - AccelCheck.posesMin }
    }

    /// Why [poses] give no fit, for the phone and the log; nil when they do.
    public static func refusal(_ poses: [AccelPose]) -> String? {
        if poses.count < posesMin { return "only \(poses.count) of the \(posesMin) poses the fit needs" }
        let s = spread(poses)
        if !(s >= spreadMin) {
            return String(format: "the \(poses.count) poses lie too nearly in one plane (spread %.3f, at least %.2f needed): it needs one on another side, such as on an end",
                          s, spreadMin)
        }
        return solve(poses) == nil ? "the sums have no solution" : nil
    }

    /// The sphere through [poses]; nil when there are too few or they lie too nearly in one plane ([refusal] says which).
    public static func fit(_ poses: [AccelPose]) -> Fit? {
        guard poses.count >= posesMin, spread(poses) >= spreadMin else { return nil }
        return solve(poses)
    }

    /// Least squares on |a|^2 = 2 a . c + k, k = g^2 - |c|^2, linear in c and k. In units of the readings' mean length,
    /// so all four columns are of one size.
    private static func solve(_ poses: [AccelPose]) -> Fit? {
        let n = poses.count
        let unit: Double = poses.reduce(0.0) { $0 + $1.length } / Double(n)
        guard unit.isFinite, unit > 0 else { return nil }
        var rows = [[Double]]()
        var right = [Double]()
        for p in poses {
            let x: SIMD3<Double> = p.accel / unit
            rows.append([2 * x.x, 2 * x.y, 2 * x.z, 1])
            right.append((x * x).sum())
        }
        var normal = [[Double]](repeating: [Double](repeating: 0, count: 4), count: 4)
        var rhs = [Double](repeating: 0, count: 4)
        for i in 0..<n {
            for a in 0..<4 {
                rhs[a] += rows[i][a] * right[i]
                for b in 0..<4 { normal[a][b] += rows[i][a] * rows[i][b] }
            }
        }
        guard let p = gauss(normal, rhs) else { return nil }
        var inverse = [[Double]]() // symmetric, so its rows are its columns
        for a in 0..<4 {
            var e = [Double](repeating: 0, count: 4)
            e[a] = 1
            guard let column = gauss(normal, e) else { return nil }
            inverse.append(column)
        }
        let c = SIMD3<Double>(p[0], p[1], p[2])
        let g2: Double = p[3] + (c * c).sum()
        guard g2.isFinite, g2 > 0 else { return nil }
        let offset: SIMD3<Double> = c * unit
        let gravity: Double = g2.squareRoot() * unit

        var sumSq = 0.0
        var worst = 0.0
        var worstPose = 1
        var linearSq = 0.0
        var noise = SIMD3<Double>(repeating: 0)
        for i in 0..<n {
            let d: SIMD3<Double> = poses[i].accel - offset
            let length: Double = (d * d).sum().squareRoot()
            let r: Double = length - gravity
            sumSq += r * r
            if abs(r) > worst { worst = abs(r); worstPose = i + 1 }
            var predicted = 0.0
            for a in 0..<4 { predicted += rows[i][a] * p[a] }
            linearSq += (right[i] - predicted) * (right[i] - predicted)
            // The pose's own noise in its mean, along gravity, carried through the solution's weights.
            let u: SIMD3<Double> = d / max(length, 1e-9)
            let sd2: SIMD3<Double> = poses[i].accelSd * poses[i].accelSd
            let meanVariance: Double = (u * u * sd2).sum() / Double(max(poses[i].samples, 1))
            let side: Double = 2 * length / (unit * unit)
            for a in 0..<3 {
                var w = 0.0
                for b in 0..<4 { w += inverse[a][b] * rows[i][b] }
                noise[a] += w * w * side * side * meanVariance
            }
        }
        // From the residual with poses to spare, but never less than the noise gives: with one or two to spare the
        // residual can be small by luck.
        var sigma = SIMD3<Double>(repeating: 0)
        for a in 0..<3 {
            let fromResidual: Double = n > posesMin ? linearSq / Double(n - posesMin) * inverse[a][a] : 0
            sigma[a] = max(fromResidual, noise[a]).squareRoot() * unit
        }
        let out = Fit(offset: offset, gravity: gravity, residualRms: (sumSq / Double(n)).squareRoot(), residualWorst: worst,
                      worstPose: worstPose, spread: spread(poses), sigma: sigma, poses: n)
        guard offset.x.isFinite, offset.y.isFinite, offset.z.isFinite, sigma.x.isFinite, sigma.y.isFinite, sigma.z.isFinite else { return nil }
        return out
    }

    /// [m] x = [v] by Gaussian elimination with partial pivoting; nil when it is singular.
    static func gauss(_ m: [[Double]], _ v: [Double]) -> [Double]? {
        let n = v.count
        var a = m
        var b = v
        for col in 0..<n {
            var pivot = col
            for r in (col + 1)..<n where abs(a[r][col]) > abs(a[pivot][col]) { pivot = r }
            guard abs(a[pivot][col]) > 1e-9 else { return nil }
            a.swapAt(col, pivot)
            b.swapAt(col, pivot)
            for r in (col + 1)..<n {
                let f = a[r][col] / a[col][col]
                for k in col..<n { a[r][k] -= f * a[col][k] }
                b[r] -= f * b[col]
            }
        }
        var x = [Double](repeating: 0, count: n)
        for r in stride(from: n - 1, through: 0, by: -1) {
            var s = b[r]
            for k in (r + 1)..<n { s -= a[r][k] * x[k] }
            x[r] = s / a[r][r]
        }
        return x
    }

    /// The smallest eigenvalue of the covariance of the poses' directions (spreadMin); 0 for no poses.
    public static func spread(_ poses: [AccelPose]) -> Double {
        var units = [SIMD3<Double>]()
        for p in poses where p.length > 0 { units.append(p.accel / p.length) }
        guard !units.isEmpty else { return 0 }
        let n = Double(units.count)
        var mean = SIMD3<Double>(repeating: 0)
        for u in units { mean += u / n }
        var xx = 0.0, yy = 0.0, zz = 0.0, xy = 0.0, xz = 0.0, yz = 0.0
        for u in units {
            let d: SIMD3<Double> = u - mean
            xx += d.x * d.x / n
            yy += d.y * d.y / n
            zz += d.z * d.z / n
            xy += d.x * d.y / n
            xz += d.x * d.z / n
            yz += d.y * d.z / n
        }
        // The closed form for a symmetric 3x3 matrix.
        let q: Double = (xx + yy + zz) / 3
        let off: Double = xy * xy + xz * xz + yz * yz
        let ax = xx - q, ay = yy - q, az = zz - q
        let p: Double = ((ax * ax + ay * ay + az * az + 2 * off) / 6).squareRoot()
        guard p > 1e-12 else { return max(0, q) }
        let det: Double = ax * (ay * az - yz * yz) - xy * (xy * az - yz * xz) + xz * (xy * yz - ay * xz)
        let angle: Double = acos(max(-1, min(1, det / (2 * p * p * p)))) / 3
        return max(0, q + 2 * p * cos(angle + 2 * Double.pi / 3))
    }

    // MARK: the verdict

    public enum Kind: Equatable, Sendable {
        /// The stream has no offset left: the glasses take it out themselves.
        case alreadyCorrected
        /// The stream has the factory's offset, with these signs of its x, y and z (1 or -1). More than one set when an
        /// axis is too small to tell its sign.
        case matches([[Int]])
        /// An offset, but not the factory's.
        case neither
        /// It can't tell "already corrected" from "not".
        case tooUncertain
        /// No factory offset to compare with.
        case noFactoryValue
    }

    public struct Verdict: Equatable, Sendable {
        public var kind: Kind
        /// One short sentence, for the phone.
        public var headline: String
        /// All of it in plain English, for the log.
        public var text: String
    }

    /// The tilt an offset gives gravity at most (lying square to it), degrees.
    public static func tiltDeg(_ offset: SIMD3<Double>, gravity: Double) -> Double {
        atan2((offset * offset).sum().squareRoot(), gravity) * 180 / Double.pi
    }

    /// What [fit] says about the [factory]'s offset (FactoryCalibration.accelBias): already taken out, there with its
    /// own or other signs, neither, or not to be told.
    public static func verdict(_ fit: Fit, factory: [Double]?) -> Verdict {
        let c = fit.offset
        var measured = "measured offset \(show(c)) m/s2, give or take \(plain(fit.sigma)) (one standard error), a tilt of "
            + String(format: "%.2f deg at most; ", tiltDeg(c, gravity: fit.gravity))
            + String(format: "gravity %.4f m/s2; the poses are off the fit by %.4f m/s2 RMS, %.4f at worst (pose \(fit.worstPose)); ",
                     fit.gravity, fit.residualRms, fit.residualWorst)
            + String(format: "\(fit.poses) poses, spread %.2f. ", fit.spread)
        if fit.spare <= 0 {
            measured += "With exactly \(posesMin) poses nothing is left over to check the fit by, so its residual says nothing and the error given is only the poses' own noise: more poses would make this surer. "
        } else if fit.spare == 1 {
            measured += "Only one pose more than the fit needs, so the error given is rough. "
        }
        // Gravity on the ground is 9.76 to 9.83.
        if fit.gravity < 9.7 || fit.gravity > 9.9 {
            measured += "That gravity is not one the ground has (9.76 to 9.83), so the accelerometer's scale is off or the glasses weren't at rest: don't rely on this. "
        }
        guard let f = factory, f.count == 3, f.allSatisfy({ $0.isFinite }) else {
            return Verdict(kind: .noFactoryValue, headline: "Offset \(show(c)) m/s²; no factory value to compare it with",
                           text: measured + "No factory offset (accel_bias) to compare it with, so this doesn't say whether the stream is corrected.")
        }
        let b = SIMD3<Double>(f[0], f[1], f[2])
        let size: Double = (b * b).sum().squareRoot()
        measured += "The factory's offset (accel_bias) is \(show(b)) m/s2, a tilt of "
            + String(format: "%.2f deg at most. ", tiltDeg(b, gravity: fit.gravity))

        let wide: Double = sigmas * fit.sigma.max()
        let tolerance: SIMD3<Double> = pointwiseMax(fit.sigma * sigmas, SIMD3<Double>(repeating: toleranceMin))
        func fits(_ h: SIMD3<Double>) -> Bool {
            let d: SIMD3<Double> = c - h
            return abs(d.x) <= tolerance.x && abs(d.y) <= tolerance.y && abs(d.z) <= tolerance.z
        }
        let zero = fits(SIMD3<Double>(repeating: 0))
        let signs: [[Int]] = patterns(b).filter { s in
            fits(SIMD3<Double>(b.x * Double(s[0]), b.y * Double(s[1]), b.z * Double(s[2])))
        }
        let within = "every axis within \(plain(tolerance)) m/s2"

        // A factory offset the check couldn't see however good the fit: nothing to gain either way.
        let tiny = abs(b.x) <= toleranceMin && abs(b.y) <= toleranceMin && abs(b.z) <= toleranceMin
        if !tiny && wide > size / 2 {
            return Verdict(kind: .tooUncertain, headline: "Not sure enough to tell. Run it again with more sides, resting on something firm",
                           text: measured + String(format: "Too uncertain to tell: the measurement is only good to %.4f m/s2 (three standard errors), more than half the factory's offset (%.4f). ", wide, size)
                               + "Don't apply the factory's offset on this; run the check again with more poses, on something firm.")
        }
        switch (zero, signs.isEmpty) {
        case (true, true):
            return Verdict(kind: .alreadyCorrected, headline: "The glasses' stream is already corrected: nothing to apply",
                           text: measured + "The stream is already corrected: its offset is nothing (\(within)) and no signs of the factory's fit. Applying the factory's offset would put an error in: don't.")
        case (true, false):
            let why = tiny ? "the factory's offset is itself too small for this check to see, and as small a gain if applied"
                : "the measured offset lies between nothing and the factory's"
            return Verdict(kind: .tooUncertain, headline: "Can't tell a corrected stream from an uncorrected one",
                           text: measured + "\"Already corrected\" and \"not corrected\" can't be told apart: both no offset and the factory's with signs \(signs.map(name).joined(separator: " or ")) fit (\(within)), as \(why). Don't apply it on this.")
        case (false, false):
            let first = signs[0]
            if signs.count > 1 {
                return Verdict(kind: .matches(signs), headline: "Not corrected; the factory's offset fits, but not every axis's sign is sure",
                               text: measured + "The stream is not corrected: the factory's offset is in it, with signs (x y z) \(signs.map(name).joined(separator: " or ")) (\(within)). They can't be told apart, as an axis of the factory's offset is too small to show its sign. "
                                   + (signs.contains([1, 1, 1]) ? "The factory's own signs are among them, the likeliest: applying it would be to subtract it from each raw reading."
                                       : "The factory's own signs are not among them, so the undecided axes should be settled before it is applied."))
            }
            return Verdict(kind: .matches(signs), headline: "Not corrected: the factory's offset is in the stream, signs \(name(first))",
                           text: measured + "The stream is not corrected: the factory's offset is in it, with signs (x y z) \(name(first)) (\(within)). " + apply(first))
        case (false, true):
            return Verdict(kind: .neither, headline: "An offset, but not the factory's: don't apply the factory's",
                           text: measured + "Neither: the stream has an offset, but it is not the factory's in any signs (\(within)). It may have changed since the factory, or be written in another order of axes. Don't apply the factory's offset; the measured one is what would level this pair, if a second run gives it again.")
        }
    }

    /// The sign patterns of [b] that differ: an axis of exactly 0 has only one.
    private static func patterns(_ b: SIMD3<Double>) -> [[Int]] {
        func of(_ v: Double) -> [Int] { v == 0 ? [1] : [1, -1] }
        var out = [[Int]]()
        for x in of(b.x) { for y in of(b.y) { for z in of(b.z) { out.append([x, y, z]) } } }
        return out
    }

    private static func name(_ s: [Int]) -> String { s.map { $0 < 0 ? "-" : "+" }.joined(separator: " ") }

    private static func apply(_ s: [Int]) -> String {
        if s == [1, 1, 1] { return "Applying it is right: subtract it from each raw reading, before the head tracking's axis signs." }
        if s == [-1, -1, -1] { return "Applying it is right with its sign turned: add it to each raw reading, before the head tracking's axis signs." }
        let each: String = zip(["x", "y", "z"], s).map { "\($0.1 > 0 ? "subtract" : "add") \($0.0)" }.joined(separator: ", ")
        return "Applying it is right with mixed signs, on each raw reading before the head tracking's axis signs: \(each). Mixed signs mean the factory's axes aren't the stream's, so a second run should agree first."
    }

    /// Three signed numbers to four decimals.
    public static func show(_ v: SIMD3<Double>) -> String { String(format: "x %+.4f, y %+.4f, z %+.4f", v.x, v.y, v.z) }

    private static func plain(_ v: SIMD3<Double>) -> String { String(format: "%.4f, %.4f, %.4f", v.x, v.y, v.z) }

    /// A pose's line for the log.
    public static func poseLine(_ p: AccelPose, number: Int) -> String {
        let g: SIMD3<Double> = p.gyro * (180 / Double.pi)
        return "pose \(number): accelerometer \(show(p.accel)) m/s2, "
            + String(format: "length %.4f; ", p.length) + "sd \(plain(p.accelSd)); "
            + String(format: "gyro x %+.3f, y %+.3f, z %+.3f deg/s; ", g.x, g.y, g.z)
            + String(format: "%ld samples in %.1f s", p.samples, p.seconds)
    }
}
