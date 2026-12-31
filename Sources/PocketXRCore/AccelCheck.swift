import Foundation

/// Build 43: the accelerometer check (docs/CALIBRATION.md; the app's AccelCheckRun). The glasses' factory calibration
/// carries an accelerometer offset (FactoryCalibration.accelBias) that nothing here applies. Before it is, two things
/// have to be known: whether the samples the glasses stream have it taken out already, and if not, in which sign and
/// on which axes. This measures the offset the stream really has and compares. It only listens: nothing is sent to
/// the glasses.
///
/// How: the glasses lie still on several different sides. At rest the accelerometer reads gravity and its own offset c,
/// so every pose's mean reading a has |a - c| = g: the readings lie on a sphere round c. Which way up each pose is
/// doesn't matter, and gravity here is solved for, not assumed. Each axis may also have a scale of its own (0.1 % is
/// 0.01 m/s2, as much as the offsets looked for, and the factory's `scale_accel` of 1, 1, 1 may only mean it wasn't
/// measured), which makes the sphere an ellipsoid along the axes: that is fitted too. Not modelled: axes out of square
/// with each other. Those show in the residual, and widen the error given.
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
    /// The mean of the temperature the samples carry (taken to be degrees C); nil when they give none.
    public var temperature: Double?

    public init(accel: SIMD3<Double>, accelSd: SIMD3<Double>, gyro: SIMD3<Double>, samples: Int, seconds: Double,
                temperature: Double? = nil) {
        self.accel = accel
        self.accelSd = accelSd
        self.gyro = gyro
        self.samples = samples
        self.seconds = seconds
        self.temperature = temperature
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
    /// A pose nearer than this to one already taken, degrees, is that one taken again and replaces it: the way to put a
    /// bad one right.
    public static let apartDeg = 25.0
    public static let posesMax = 18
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
        /// Still resting where a pose was just taken: its number, from 1.
        case resting(Int)
        /// posesMax poses: nothing more is taken.
        case full
    }

    /// A pose taken: its number, from 1, and whether it replaced an earlier one.
    public struct Taken: Equatable, Sendable {
        public var number: Int
        public var again: Bool
    }

    private struct Chunk: Sendable {
        var accelMin = SIMD3<Double>(repeating: .infinity)
        var accelMax = SIMD3<Double>(repeating: -.infinity)
        var gyroMin = SIMD3<Double>(repeating: .infinity)
        var gyroMax = SIMD3<Double>(repeating: -.infinity)
        var accelSum = SIMD3<Double>(repeating: 0)
        var accelSq = SIMD3<Double>(repeating: 0)
        var gyroSum = SIMD3<Double>(repeating: 0)
        var temperature = 0.0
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

    /// Takes the next sample; what it completed, if a pose.
    @discardableResult
    public mutating func add(_ s: ImuSample) -> Taken? {
        guard poses.count < Self.posesMax else { return nil }
        // One reading that isn't a number would stay in the low pass for good.
        guard (s.accel + s.gyro).sum().isFinite else { restart(); return nil }
        guard let last = lastNs else {
            lastNs = s.timestampNs
            return nil
        }
        // The same time twice adds no time and nothing to go by.
        if s.timestampNs == last { return nil }
        lastNs = s.timestampNs
        guard s.timestampNs > last else { restart(); return nil }
        let dt = Double(s.timestampNs - last) / 1e9
        guard dt <= Self.gapS else { restart(); return nil }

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
        current.temperature += s.temperature
        current.n += 1
        current.s += dt
        guard current.s >= Self.chunkS - 1e-9 else { return nil }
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

    private mutating func closeChunk() -> Taken? {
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
        guard !chunks.isEmpty else { state = .moving; return nil }
        guard moved else { return nil } // still resting where the last pose was taken: state stays resting
        guard chunks.count == Self.holdChunks else {
            state = .still(Double(chunks.count) * Self.chunkS)
            return nil
        }
        let pose = measure(chunks[Self.settleChunks...])
        moved = false
        let near = poses.indices.min { Self.apart(poses[$0].accel, pose.accel) < Self.apart(poses[$1].accel, pose.accel) }
        if let i = near, Self.apart(poses[i].accel, pose.accel) < Self.apartDeg {
            poses[i] = pose
            state = .resting(i + 1)
            return Taken(number: i + 1, again: true)
        }
        poses.append(pose)
        state = poses.count >= Self.posesMax ? .full : .resting(poses.count)
        return Taken(number: poses.count, again: false)
    }

    private func measure(_ part: ArraySlice<Chunk>) -> AccelPose {
        var a = SIMD3<Double>(repeating: 0)
        var sq = SIMD3<Double>(repeating: 0)
        var g = SIMD3<Double>(repeating: 0)
        var warmth = 0.0
        var n = 0
        var seconds = 0.0
        for c in part {
            a += c.accelSum
            sq += c.accelSq
            g += c.gyroSum
            warmth += c.temperature
            n += c.n
            seconds += c.s
        }
        let count = Double(max(n, 1))
        let mean: SIMD3<Double> = a / count
        let variance: SIMD3<Double> = pointwiseMax(sq / count - mean * mean, SIMD3<Double>(repeating: 0))
        let sd = SIMD3<Double>(variance.x.squareRoot(), variance.y.squareRoot(), variance.z.squareRoot())
        // Exactly 0 throughout is a sample made without one.
        return AccelPose(accel: mean, accelSd: sd, gyro: g / count, samples: n, seconds: seconds,
                         temperature: warmth.isFinite && warmth != 0 ? warmth / count : nil)
    }

    /// The angle between two readings, degrees; 0 if either is nothing.
    static func apart(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
        let n = ((a * a).sum() * (b * b).sum()).squareRoot()
        guard n > 0 else { return 0 }
        return acos(max(-1, min(1, (a * b).sum() / n))) * 180 / Double.pi
    }
}

/// The ellipsoid through the poses, and what its centre says about the factory's offset.
public enum AccelCheck {
    /// The fit's unknowns: the offset, gravity, and the scales of y and z against x's.
    public static let unknowns = 6
    /// The fewest poses a verdict is given on, and only with one on every side (missing). Four to
    /// spare. Simulated (20,000 runs a case, scales up to 0.5 % out, each pose off by 10 to 20 degrees): with fewer, a
    /// sensor drifting by 0.01 m/s2 over the run leaves nearly every run too uncertain to tell; with 10 it leaves four
    /// in ten so, and with posesAdvised next to none.
    public static let posesForVerdict = 10
    /// What the wearer is told to aim for.
    public static let posesAdvised = 12
    /// The most an error in one pose may be magnified in the offset (Fit.magnified) for a fit to be taken: 0.7 for one
    /// pose square on each side, without end when the poses lie in one plane or none tells a scale from an offset.
    public static let magnifiedMax = 3.0
    /// The least the tolerance is, m/s2 (0.02 degrees of tilt): however small the fit's own error comes out, an
    /// offset isn't steady to better than this from one day or temperature to another.
    public static let toleranceMin = 0.004
    /// How far beyond level a pose has to point for it to count as on a side: the part of its direction along that axis.
    public static let sideMin = 0.5
    /// A change of temperature over the poses worth a warning, degrees: accelerometers of this kind move by 0.001 to 0.002
    /// m/s2 a degree, so this much is as large as the least tolerance.
    public static let warmthMax = 3.0
    /// Student's t, two-sided 99.7 % (what three standard errors are with poses without end), for 1, 2, 3... poses beyond the unknowns: how many standard errors an axis may be off
    /// by. With few poses to spare the residual can come out small by luck, which a flat 3 takes for a good fit.
    /// 99 % did as well in the simulation where the model holds; the rest is margin for what it leaves out (axes out of
    /// square, a pose that wasn't quite still).
    static let student = [212.21, 18.22, 8.89, 6.43, 5.38, 4.8, 4.44, 4.2, 4.02, 3.89, 3.79, 3.71]

    // MARK: the sides

    /// One of the six sides the glasses can rest on, by the raw axis that points up in it. An accelerometer at rest reads
    /// the push that holds it up, so its reading points up: a One worn level reads about -9.8 on its y, which points down.
    public struct Side: Hashable, Sendable {
        /// 0 to 2 for raw x, y, z.
        public var axis: Int
        /// The reading's sign on it.
        public var positive: Bool

        public static let all: [Side] = [1, 2, 0].flatMap { [Side(axis: $0, positive: true), Side(axis: $0, positive: false)] }

        /// What it looks like to the wearer. Head axes are x right, y up, z back (HeadFusion.Axes): the glasses' back up is
        /// their lenses down.
        public func name(_ axes: HeadFusion.Axes) -> String {
            let up = (axes.sign[axis] > 0) == positive
            switch axis {
            case 0: return up ? "right end up" : "left end up"
            case 1: return up ? "upright as worn" : "upside down"
            default: return up ? "lenses facing down" : "lenses facing up"
            }
        }
    }

    /// The side [pose] is nearest to, for telling the wearer which one it was.
    public static func nearest(_ pose: AccelPose) -> Side {
        let a = pose.accel
        let axis: Int = (0..<3).max { abs(a[$0]) < abs(a[$1]) } ?? 0
        return Side(axis: axis, positive: a[axis] > 0)
    }

    /// The sides no pose is on yet.
    public static func missing(_ poses: [AccelPose]) -> [Side] {
        Side.all.filter { s in
            !poses.contains { p in p.length > 0 && p.accel[s.axis] / p.length * (s.positive ? 1 : -1) >= sideMin }
        }
    }

    // MARK: the fit

    public struct Fit: Equatable, Sendable {
        /// The accelerometer's offset, raw axes, m/s2: what it reads beyond gravity.
        public var offset: SIMD3<Double>
        /// The local gravity as the x axis's scale reads it, m/s2.
        public var gravity: Double
        /// The scales of y and z over x's: 1.001 reads 0.1 % more.
        public var scaleY: Double
        public var scaleZ: Double
        /// The RMS over the poses of how far each lies off the fit, m/s2, and the largest (its size), with its pose from 1.
        public var residualRms: Double
        public var residualWorst: Double
        public var worstPose: Int
        /// How much an error in the poses is magnified in the offset's worst axis (magnifiedMax).
        public var magnified: Double
        /// The standard error of each axis of the offset, m/s2.
        public var sigma: SIMD3<Double>
        public var poses: Int
        /// The sides no pose is on.
        public var missing: [Side]
        /// How far the poses' temperatures lie apart; nil when not given.
        public var warmth: Double?

        /// Poses beyond the unknowns: what the fit can be checked by. With none the residual is nothing by construction and
        /// [sigma] is from the poses' own noise alone.
        public var spare: Int { poses - AccelCheck.unknowns }
        /// What a verdict can be based on: poses enough, and one on every side.
        public var enough: Bool { poses >= AccelCheck.posesForVerdict && missing.isEmpty }
        /// The most each axis of the offset may be off by: [student]'s share of [sigma], at least toleranceMin.
        public var tolerance: SIMD3<Double> {
            guard spare > 0 else { return SIMD3(repeating: .infinity) }
            let t: Double = AccelCheck.student[min(spare, AccelCheck.student.count) - 1]
            return pointwiseMax(sigma * t, SIMD3<Double>(repeating: AccelCheck.toleranceMin))
        }
    }

    /// Why [poses] give no fit, for the log; nil when they do.
    public static func refusal(_ poses: [AccelPose]) -> String? {
        if poses.count < unknowns { return "only \(poses.count) of the \(unknowns) positions the sums need" }
        guard let f = solve(poses) else { return "the positions are too alike for the sums to have a solution" }
        return f.magnified <= magnifiedMax ? nil
            : String(format: "the positions are too alike: an error in one would come out %.1f times as large (at most %.0f is taken)", f.magnified, magnifiedMax)
    }

    /// The ellipsoid through [poses]; nil when there are too few or they are too alike ([refusal] says which).
    public static func fit(_ poses: [AccelPose]) -> Fit? {
        guard poses.count >= unknowns, let f = solve(poses), f.magnified <= magnifiedMax else { return nil }
        return f
    }

    /// Least squares on |a|^2 = 2 a . c' + k - e_y a_y^2 - e_z a_z^2, linear in all six: 1 + e is the square of x's scale
    /// over that axis's, c' the offset times 1 + e (c' = c on x), and k = g^2 - (c . c'). In units of the readings' mean
    /// length, so the columns are of one size.
    private static func solve(_ poses: [AccelPose]) -> Fit? {
        let n = poses.count
        let unit: Double = poses.reduce(0.0) { $0 + $1.length } / Double(max(n, 1))
        guard unit.isFinite, unit > 0 else { return nil }
        var rows = [[Double]]()
        var right = [Double]()
        for p in poses {
            let x: SIMD3<Double> = p.accel / unit
            rows.append([2 * x.x, 2 * x.y, 2 * x.z, 1, -x.y * x.y, -x.z * x.z])
            right.append((x * x).sum())
        }
        var normal = [[Double]](repeating: [Double](repeating: 0, count: unknowns), count: unknowns)
        var rhs = [Double](repeating: 0, count: unknowns)
        for i in 0..<n {
            for a in 0..<unknowns {
                rhs[a] += rows[i][a] * right[i]
                for b in 0..<unknowns { normal[a][b] += rows[i][a] * rows[i][b] }
            }
        }
        guard let p = gauss(normal, rhs) else { return nil }
        var inverse = [[Double]]() // symmetric, so its rows are its columns
        for a in 0..<unknowns {
            var e = [Double](repeating: 0, count: unknowns)
            e[a] = 1
            guard let column = gauss(normal, e) else { return nil }
            inverse.append(column)
        }
        let w = SIMD3<Double>(1, 1 + p[4], 1 + p[5])
        guard w.y > 0.5, w.y < 2, w.z > 0.5, w.z < 2 else { return nil }
        let c: SIMD3<Double> = SIMD3<Double>(p[0], p[1], p[2]) / w
        let g2: Double = p[3] + (w * c * c).sum()
        guard g2.isFinite, g2 > 0 else { return nil }
        let gravity: Double = g2.squareRoot()

        // How each axis of the offset follows from the six: c' over w, so by c' and, a little, by e.
        var by = [[Double]](repeating: [Double](repeating: 0, count: unknowns), count: 3)
        for a in 0..<3 { by[a][a] = 1 / w[a] }
        by[1][4] = -c.y / w.y
        by[2][5] = -c.z / w.z
        var sumSq = 0.0
        var worst = 0.0
        var worstPose = 1
        var linearSq = 0.0
        var noise = SIMD3<Double>(repeating: 0)
        for i in 0..<n {
            let x: SIMD3<Double> = poses[i].accel / unit
            let d: SIMD3<Double> = x - c
            let length: Double = (w * d * d).sum().squareRoot()
            let r: Double = (length - gravity) * unit
            sumSq += r * r
            if abs(r) > worst { worst = abs(r); worstPose = i + 1 }
            var predicted = 0.0
            for a in 0..<unknowns { predicted += rows[i][a] * p[a] }
            linearSq += (right[i] - predicted) * (right[i] - predicted)
            // The pose's own noise in its mean, carried through the solution's weights.
            let slope: SIMD3<Double> = w * d * 2
            let sd: SIMD3<Double> = poses[i].accelSd / unit
            let variance: Double = (slope * slope * sd * sd).sum() / Double(max(poses[i].samples, 1))
            for a in 0..<3 {
                var weight = 0.0
                for b in 0..<unknowns { for q in 0..<unknowns { weight += by[a][b] * inverse[b][q] * rows[i][q] } }
                noise[a] += weight * weight * variance
            }
        }
        // From the residual with poses to spare, but never less than the noise gives.
        let each: Double = n > unknowns ? linearSq / Double(n - unknowns) : 0
        var sigma = SIMD3<Double>(repeating: 0)
        var magnified = 0.0
        for a in 0..<3 {
            var share = 0.0
            for b in 0..<unknowns { for q in 0..<unknowns { share += by[a][b] * inverse[b][q] * by[a][q] } }
            share = max(0, share)
            sigma[a] = max(each * share, noise[a]).squareRoot() * unit
            // An error e in a pose's length is 2 g e in the row.
            magnified = max(magnified, 2 * gravity * share.squareRoot())
        }
        guard (c + sigma).sum().isFinite, magnified.isFinite else { return nil }
        let warm: [Double] = poses.compactMap { $0.temperature }
        var warmth: Double?
        if warm.count == n, let lo = warm.min(), let hi = warm.max() { warmth = hi - lo }
        return Fit(offset: c * unit, gravity: gravity * unit, scaleY: 1 / w.y.squareRoot(), scaleZ: 1 / w.z.squareRoot(),
                   residualRms: (sumSq / Double(n)).squareRoot(), residualWorst: worst, worstPose: worstPose, magnified: magnified,
                   sigma: sigma, poses: n, missing: missing(poses), warmth: warmth)
    }

    /// The pose to take again, from 1: the one furthest off the fit, once two or more to spare can tell which that is, and
    /// only if it is off by more than the least tolerance.
    public static func retake(_ fit: Fit) -> Int? {
        fit.spare >= 2 && fit.residualWorst > toleranceMin ? fit.worstPose : nil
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

    // MARK: the verdict

    /// What the measurement says about one axis of the factory's offset b.
    public enum Axis: Equatable, Sendable {
        /// No offset, and b is large enough that this rules it out in either sign.
        case none
        /// The factory's with this sign, 1 or -1; the other sign, and nothing, ruled out.
        case factory(Int)
        /// Neither nothing nor the factory's in either sign.
        case other
        /// The measurement isn't fine enough to say.
        case open
    }

    public enum Kind: Equatable, Sendable {
        /// Too few poses, or a side without one: no verdict.
        case notEnough
        /// The stream has no offset left on the axes that can be told, the factory's largest among them.
        case alreadyCorrected
        /// The stream has the factory's offset, with these signs of its x, y and z: 1, -1, or 0 for an axis that can't be told.
        case matches([Int])
        /// An offset, but not the factory's.
        case neither
        /// It can't tell "already corrected" from "not" on the factory's largest axis.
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

    /// Each axis by itself. Nothing and the factory's are b apart, so a measurement good to less than half of b fits one of
    /// them at most; coarser than that it says nothing, unless it rules out all three.
    static func axis(measured c: Double, tolerance t: Double, factory b: Double) -> Axis {
        let zero = abs(c) <= t
        let plus = abs(c - b) <= t
        let minus = abs(c + b) <= t
        if !zero && !plus && !minus { return .other }
        guard t < abs(b) / 2 else { return .open }
        return zero ? .none : .factory(plus ? 1 : -1)
    }

    /// The sign of an axis known to have the factory's offset or its negative: they are 2 b apart, so a measurement good to
    /// less than b tells them. Nil when it doesn't.
    static func sign(measured c: Double, tolerance t: Double, factory b: Double) -> Int? {
        guard t < abs(b) else { return nil }
        if abs(c - b) <= t { return 1 }
        return abs(c + b) <= t ? -1 : nil
    }

    /// What [fit] says about the [factory]'s offset (FactoryCalibration.accelBias), axis by axis: taken out already, there
    /// with its own or other signs, neither, or not to be told. [axes]: the glasses', for the names of their sides.
    public static func verdict(_ fit: Fit, factory: [Double]?, axes: HeadFusion.Axes) -> Verdict {
        let c = fit.offset
        let t = fit.tolerance
        var measured = "measured offset \(show(c)) m/s2, one standard error \(plain(fit.sigma)), a tilt of "
            + String(format: "%.2f deg at most; ", tiltDeg(c, gravity: fit.gravity))
            + String(format: "gravity %.4f m/s2 by the x axis; the y axis reads %+.3f %% and the z axis %+.3f %% against x; ",
                     fit.gravity, (fit.scaleY - 1) * 100, (fit.scaleZ - 1) * 100)
            + String(format: "the positions are off the fit by %.4f m/s2 RMS, %.4f at worst (position %ld); %ld positions, an error in one magnified %.1f times. ",
                     fit.residualRms, fit.residualWorst, fit.worstPose, fit.poses, fit.magnified)
        if let d = fit.warmth {
            measured += String(format: "The sensor's temperature changed by %.1f degrees between them. ", d)
            if d >= warmthMax {
                measured += "That is enough to move the offset during the run by as much as is being looked for: leave the glasses off the face for ten minutes first, then run it again. "
            }
        } else {
            measured += "The sensor gave no temperature. "
        }
        // Gravity on the ground is 9.76 to 9.83, and the x axis's scale is in this.
        if fit.gravity < 9.7 || fit.gravity > 9.9 {
            measured += "That gravity is not one the ground has (9.76 to 9.83) by more than a scale should be off, so the glasses may not have been at rest: don't rely on this. "
        }
        let known: SIMD3<Double>? = factory.flatMap { f in
            f.count == 3 && f.allSatisfy { $0.isFinite } ? SIMD3<Double>(f[0], f[1], f[2]) : nil
        }
        if let b = known {
            measured += "The factory's offset (accel_bias) is \(show(b)) m/s2, a tilt of "
                + String(format: "%.2f deg at most. ", tiltDeg(b, gravity: fit.gravity))
        }
        guard fit.enough else {
            var lacks = [String]()
            if fit.poses < posesForVerdict { lacks.append("\(fit.poses) of at least \(posesForVerdict) positions") }
            if !fit.missing.isEmpty { lacks.append("none with the glasses " + sides(fit.missing, axes)) }
            return Verdict(kind: .notEnough, headline: "Not enough for an answer: " + lacks.joined(separator: ", and "),
                           text: measured + "Not enough for a verdict: \(lacks.joined(separator: ", and ")). The offset above is only a first idea; an axis's own scale can pass for an offset until every side is there and some to spare.")
        }
        measured += "Each axis is taken as good to \(plain(t)) m/s2. "
        guard let b = known else {
            return Verdict(kind: .noFactoryValue, headline: "Offset \(show(c)) m/s²; no factory value to compare it with",
                           text: measured + "No factory offset (accel_bias) to compare it with, so this doesn't say whether the stream is corrected.")
        }

        let each: [Axis] = (0..<3).map { axis(measured: c[$0], tolerance: t[$0], factory: b[$0]) }
        let names = ["x", "y", "z"]
        let open: [String] = (0..<3).filter { each[$0] == .open }.map { names[$0] }
        let largest: Int = (0..<3).max { abs(b[$0]) < abs(b[$1]) } ?? 0
        let none: [String] = (0..<3).filter { each[$0] == .none }.map { names[$0] }
        let there: [String] = (0..<3).filter { if case .factory = each[$0] { return true } else { return false } }.map { names[$0] }
        let other: [String] = (0..<3).filter { each[$0] == .other }.map { names[$0] }
        let unsaid: String = open.isEmpty ? ""
            : " This says nothing by itself about \(list(open)): the factory's offset there is too small for a measurement this good to tell from none."
        if !other.isEmpty || (!none.isEmpty && !there.isEmpty) {
            let why: String = other.isEmpty ? "\(list(there)) read as the factory's and \(list(none)) as already corrected, which can't both be"
                : "on \(list(other)) the offset is neither nothing nor the factory's in either sign"
            return Verdict(kind: .neither, headline: "An offset, but not the factory's: don't apply the factory's",
                           text: measured + "Neither: \(why). It may have changed since the factory or during the run, or be written in another order of axes. Don't apply the factory's offset. To see whether the measured one holds, run it again in different positions: the same ones would only repeat the same errors.")
        }
        guard each[largest] != .open else {
            let tiny = abs(b[largest]) / 2 <= toleranceMin
            return Verdict(kind: .tooUncertain,
                           headline: tiny ? "Can't tell: the factory's offset is too small for this check to see"
                               : "Not sure enough to tell. Run it again in more and different positions, on something firm",
                           text: measured + (tiny ? "Can't tell: the factory's offset is too small on every axis for this check to see, and as small a gain if applied. Leave it unapplied."
                               : "Too uncertain to tell: even on \(names[largest]), the factory's largest, the measurement isn't good to half the offset. Don't apply the factory's offset on this; run the check again in more and different positions, on something firm."))
        }
        if there.isEmpty {
            return Verdict(kind: .alreadyCorrected, headline: "The glasses' stream is already corrected (\(list(none))): nothing to apply",
                           text: measured + "The stream is already corrected on \(list(none)): no offset there, and the factory's ruled out in either sign.\(unsaid) Applying the factory's offset would put an error in: don't.")
        }
        let signs: [Int] = (0..<3).map { i in
            if case .factory(let s) = each[i] { return s }
            return sign(measured: c[i], tolerance: t[i], factory: b[i]) ?? 0
        }
        let shown: String = signs.map { $0 == 0 ? "?" : ($0 > 0 ? "+" : "-") }.joined(separator: " ")
        var text = measured + "The stream is not corrected: the factory's offset is in it on \(list(there)), where a corrected stream is ruled out. Signs (x y z): \(shown).\(unsaid) "
        let inferred: [String] = (0..<3).filter { each[$0] == .open && signs[$0] != 0 }.map { names[$0] }
        if !inferred.isEmpty { text += "Given that the rest is uncorrected, the sign on \(list(inferred)) can still be told. " }
        let unknown: [String] = (0..<3).filter { signs[$0] == 0 }.map { names[$0] }
        if !unknown.isEmpty { text += "The sign on \(list(unknown)) isn't known (?). " }
        return Verdict(kind: .matches(signs), headline: "Not corrected: the factory's offset is in the stream, signs x y z: \(shown)",
                       text: text + apply(signs))
    }

    private static func apply(_ s: [Int]) -> String {
        let told: [Int] = s.filter { $0 != 0 }
        let where_ = "raw reading, before the head tracking's axis signs"
        if told.allSatisfy({ $0 > 0 }) { return "Applying it as it is written is right on the axes told: subtract it from each \(where_)." }
        if told.allSatisfy({ $0 < 0 }) { return "Applying it is right with its sign turned on the axes told: add it to each \(where_)." }
        let each: String = zip(["x", "y", "z"], s).filter { $0.1 != 0 }.map { "\($0.1 > 0 ? "subtract" : "add") \($0.0)" }.joined(separator: ", ")
        return "Applying it is right with mixed signs, on each \(where_): \(each). Mixed signs mean the factory's axes aren't the stream's, so a run in different positions should agree first."
    }

    /// The names of [sides], in words.
    public static func sides(_ sides: [Side], _ axes: HeadFusion.Axes) -> String { list(sides.map { $0.name(axes) }, "or") }

    private static func list(_ s: [String], _ and: String = "and") -> String {
        s.count < 2 ? s.joined() : s.dropLast().joined(separator: ", ") + " \(and) " + s[s.count - 1]
    }

    /// Three signed numbers to four decimals.
    public static func show(_ v: SIMD3<Double>) -> String { String(format: "x %+.4f, y %+.4f, z %+.4f", v.x, v.y, v.z) }

    private static func plain(_ v: SIMD3<Double>) -> String { String(format: "x %.4f, y %.4f, z %.4f", v.x, v.y, v.z) }

    /// A pose's line for the log.
    public static func poseLine(_ p: AccelPose, number: Int) -> String {
        let g: SIMD3<Double> = p.gyro * (180 / Double.pi)
        return "position \(number): accelerometer \(show(p.accel)) m/s2, "
            + String(format: "length %.4f; ", p.length) + "sd \(plain(p.accelSd)); "
            + String(format: "gyro x %+.3f, y %+.3f, z %+.3f deg/s; ", g.x, g.y, g.z)
            + String(format: "%ld samples in %.1f s; ", p.samples, p.seconds)
            + (p.temperature.map { String(format: "%.1f degrees", $0) } ?? "no temperature")
    }
}
