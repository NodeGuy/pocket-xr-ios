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
/// measured), which makes the sphere an ellipsoid along the axes: that is fitted too. Not in the verdict's model: axes out
/// of square with each other. Those show in the residual, and widen the error given; [fuller] fits them too, for the log.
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
        /// The readings [temperature] is the sum of: those that are numbers.
        var warm = 0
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
        if s.temperature.isFinite {
            current.temperature += s.temperature
            current.warm += 1
        }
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
        var warm = 0
        var n = 0
        var seconds = 0.0
        for c in part {
            a += c.accelSum
            sq += c.accelSq
            g += c.gyroSum
            warmth += c.temperature
            warm += c.warm
            n += c.n
            seconds += c.s
        }
        let count = Double(max(n, 1))
        let mean: SIMD3<Double> = a / count
        let variance: SIMD3<Double> = pointwiseMax(sq / count - mean * mean, SIMD3<Double>(repeating: 0))
        let sd = SIMD3<Double>(variance.x.squareRoot(), variance.y.squareRoot(), variance.z.squareRoot())
        // Exactly 0 throughout is a sample made without one.
        return AccelPose(accel: mean, accelSd: sd, gyro: g / count, samples: n, seconds: seconds,
                         temperature: warm > 0 && warmth != 0 ? warmth / Double(warm) : nil)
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
    /// The fewest poses a verdict is given on, and only with one on every side (missing). Six to spare: with fewer, each
    /// pose has so much say in the fit that one bad one bends it to itself and hardly shows. Simulated (20,000 runs a case):
    /// one pose 0.03 to 0.05 m/s2 off gave a confident wrong answer 2 to 4 times in 1,000 with 10.
    public static let posesForVerdict = 12
    /// What the wearer is told to aim for.
    public static let posesAdvised = 14
    /// From this many on, an answer still not sure isn't likely to come with more: the sensor's axes may be out of square.
    public static let posesEnough = 16
    /// The most errors in the poses may be magnified in the offset (Fit.magnified) for a fit to be taken.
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

    /// Which way the glasses lay in [pose], for telling the wearer: on a side when within the finder's apartDeg of it, else
    /// leaning between the two it is nearest to, or three when the third is nearly as near. Resting them flat for a leaning one would replace the flat one instead.
    public static func place(_ pose: AccelPose, _ axes: HeadFusion.Axes) -> String {
        let first = nearest(pose)
        guard pose.length > 0 else { return first.name(axes) }
        let a: SIMD3<Double> = pose.accel / pose.length
        if abs(a[first.axis]) >= cos(AccelPoseFinder.apartDeg * Double.pi / 180) { return first.name(axes) }
        let second: Int = (0..<3).filter { $0 != first.axis }.max { abs(a[$0]) < abs(a[$1]) } ?? first.axis
        let third = 3 - first.axis - second
        let name: (Int) -> String = { Side(axis: $0, positive: a[$0] > 0).name(axes) }
        // Towards a corner: two names alone would send the wearer to the edge between them, a different position.
        if abs(a[third]) >= 0.75 * abs(a[second]) { return "leaning, between \(first.name(axes)), \(name(second)) and \(name(third))" }
        return "leaning, between \(first.name(axes)) and \(name(second))"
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
        /// How much larger than the error of a pose the error it leaves in the offset's worst axis is, with errors of one size
        /// in every pose, each by itself (magnifiedMax): 0.7 for one pose square on each side, less with more, without end
        /// when the poses lie in one plane or none tells a scale from an offset.
        public var magnified: Double
        /// The standard error of each axis of the offset, m/s2.
        public var sigma: SIMD3<Double>
        public var poses: Int
        /// The sides no pose is on.
        public var missing: [Side]
        /// How far the poses' temperatures lie apart; nil when not given.
        public var warmth: Double?
        /// The offset fitted again without each pose in turn; nil where the rest are too alike to give one. Empty below
        /// posesForVerdict.
        public var without: [SIMD3<Double>?] = []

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
            : String(format: "the positions are too alike: their errors would come out %.1f times as large (at most %.0f is taken)", f.magnified, magnifiedMax)
    }

    /// The ellipsoid through [poses]; nil when there are too few or they are too alike ([refusal] says which).
    public static func fit(_ poses: [AccelPose]) -> Fit? {
        guard var f = taken(poses) else { return nil }
        if poses.count >= posesForVerdict {
            f.without = poses.indices.map { i in
                var rest = poses
                rest.remove(at: i)
                return taken(rest)?.offset
            }
        }
        return f
    }

    private static func taken(_ poses: [AccelPose]) -> Fit? {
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
        if warm.count > 1, let lo = warm.min(), let hi = warm.max() { warmth = hi - lo }
        return Fit(offset: c * unit, gravity: gravity * unit, scaleY: 1 / w.y.squareRoot(), scaleZ: 1 / w.z.squareRoot(),
                   residualRms: (sumSq / Double(n)).squareRoot(), residualWorst: worst, worstPose: worstPose, magnified: magnified,
                   sigma: sigma, poses: n, missing: missing(poses), warmth: warmth)
    }

    /// The pose to take again, from 1: the one furthest off the fit, once two or more to spare can tell which that is, and
    /// only if it is off by more than the least tolerance. Not one of [again], taken again already: still off then, it isn't
    /// the pose that is wrong but the model (axes out of square), and asking would never end.
    public static func retake(_ fit: Fit, again: Set<Int> = []) -> Int? {
        fit.spare >= 2 && fit.residualWorst > toleranceMin && !again.contains(fit.worstPose) ? fit.worstPose : nil
    }

    /// The most retakes asked for in one run: past those it isn't single positions that are wrong.
    public static let retakesMax = 3

    /// The pose to ask the wearer to take again: the one the answer hangs on, else the one furthest off the fit. Only once
    /// there are poses enough for a verdict, as earlier each new pose names another and uses up the asking. [asked]: those
    /// asked for so far, of which there are never more than retakesMax; [again]: those taken again already.
    public static func ask(_ fit: Fit, _ verdict: Verdict, asked: Set<Int>, again: Set<Int>) -> (pose: Int, hangs: Bool)? {
        guard fit.enough else { return nil }
        func may(_ n: Int) -> Bool { !again.contains(n) && (asked.contains(n) || asked.count < retakesMax) }
        if let n = verdict.hinge, may(n) { return (n, true) }
        if let n = retake(fit, again: again), may(n) { return (n, false) }
        return nil
    }

    // MARK: the fuller fit, for the log

    /// The offset with axes of any scale and any angle to each other: a fuller model to set beside the verdict's, never what
    /// a verdict is from.
    public struct Fuller: Equatable, Sendable {
        public var offset: SIMD3<Double>
        /// The standard error of each axis of the offset, m/s2; nil with no pose to spare.
        public var sigma: SIMD3<Double>?
        /// The local gravity as the x axis's scale reads it, m/s2.
        public var gravity: Double
        /// The scales of y and z over x's.
        public var scaleY: Double
        public var scaleZ: Double
        /// How far each pair of axes is from square, as the cosine of the angle between them (0.001 is 0.06 degrees): how much of
        /// the one the other reads.
        public var xy: Double
        public var xz: Double
        public var yz: Double
        public var residualRms: Double
        public var residualWorst: Double
        /// As Fit.magnified.
        public var magnified: Double
        public var poses: Int
    }

    /// Its unknowns: five for the shape, three for the offset, one for gravity.
    public static let fullerUnknowns = 9

    /// The ellipsoid a^T M a + 2 a . u + k = 0 through [poses], M symmetric with a trace of 3, by least squares linear in
    /// M's other five terms, u and k; the offset is then -M^-1 u. The inverse of M is, but for its size, the products of the
    /// axes' directions with each other: their lengths are the scales, their angles the cross terms. Nil below
    /// posesForVerdict, or when there is no such ellipsoid.
    public static func fuller(_ poses: [AccelPose]) -> Fuller? {
        let n = poses.count
        guard n >= posesForVerdict else { return nil }
        let unit: Double = poses.reduce(0.0) { $0 + $1.length } / Double(n)
        guard unit.isFinite, unit > 0 else { return nil }
        // M = I + D, D without a trace: |x|^2 = -x^T D x - 2 x . u - k.
        var rows = [[Double]]()
        var right = [Double]()
        for p in poses {
            let x: SIMD3<Double> = p.accel / unit
            rows.append([x.z * x.z - x.x * x.x, x.z * x.z - x.y * x.y, -2 * x.x * x.y, -2 * x.x * x.z, -2 * x.y * x.z,
                         -2 * x.x, -2 * x.y, -2 * x.z, -1])
            right.append((x * x).sum())
        }
        let m = fullerUnknowns
        var normal = [[Double]](repeating: [Double](repeating: 0, count: m), count: m)
        var rhs = [Double](repeating: 0, count: m)
        for i in 0..<n {
            for a in 0..<m {
                rhs[a] += rows[i][a] * right[i]
                for b in 0..<m { normal[a][b] += rows[i][a] * rows[i][b] }
            }
        }
        guard let p = gauss(normal, rhs) else { return nil }
        let shape: [[Double]] = [[1 + p[0], p[2], p[3]], [p[2], 1 + p[1], p[4]], [p[3], p[4], 1 - p[0] - p[1]]]
        var inverse = [[Double]]()
        for a in 0..<3 {
            var e = [0.0, 0.0, 0.0]
            e[a] = 1
            guard let column = gauss(shape, e) else { return nil }
            inverse.append(column)
        }
        guard inverse[0][0] > 0, inverse[1][1] > 0, inverse[2][2] > 0 else { return nil }
        func times(_ q: [[Double]], _ v: SIMD3<Double>) -> SIMD3<Double> {
            SIMD3<Double>(q[0][0] * v.x + q[0][1] * v.y + q[0][2] * v.z, q[1][0] * v.x + q[1][1] * v.y + q[1][2] * v.z,
                          q[2][0] * v.x + q[2][1] * v.y + q[2][2] * v.z)
        }
        let u = SIMD3<Double>(p[5], p[6], p[7])
        let c: SIMD3<Double> = -times(inverse, u)
        let g2: Double = (c * times(shape, c)).sum() - p[8]
        guard g2.isFinite, g2 > 0 else { return nil }
        let size: Double = g2.squareRoot()

        // How the offset follows from the nine: by u, and a little by the shape (c = -M^-1 u, so dc = -M^-1 (du + dM c)).
        let turns: [SIMD3<Double>] = [
            SIMD3<Double>(c.x, 0, -c.z), SIMD3<Double>(0, c.y, -c.z), SIMD3<Double>(c.y, c.x, 0), SIMD3<Double>(c.z, 0, c.x), SIMD3<Double>(0, c.z, c.y),
            SIMD3<Double>(1, 0, 0), SIMD3<Double>(0, 1, 0), SIMD3<Double>(0, 0, 1), .zero,
        ]
        let by: [SIMD3<Double>] = turns.map { -times(inverse, $0) }
        var share = SIMD3<Double>(repeating: 0)
        for axis in 0..<3 {
            let g: [Double] = by.map { $0[axis] }
            guard let h = gauss(normal, g) else { return nil }
            share[axis] = max(0, zip(g, h).reduce(0.0) { $0 + $1.0 * $1.1 })
        }
        var linearSq = 0.0
        var sumSq = 0.0
        var worst = 0.0
        for i in 0..<n {
            let predicted: Double = zip(rows[i], p).reduce(0.0) { $0 + $1.0 * $1.1 }
            linearSq += (right[i] - predicted) * (right[i] - predicted)
            let d: SIMD3<Double> = poses[i].accel / unit - c
            let r: Double = (max(0, (d * times(shape, d)).sum()).squareRoot() - size) * unit
            sumSq += r * r
            worst = max(worst, abs(r))
        }
        let root = SIMD3<Double>(share.x.squareRoot(), share.y.squareRoot(), share.z.squareRoot())
        let lengths = SIMD3<Double>(inverse[0][0].squareRoot(), inverse[1][1].squareRoot(), inverse[2][2].squareRoot())
        let magnified: Double = 2 * size * root.max()
        guard magnified.isFinite, (c + lengths).sum().isFinite else { return nil }
        return Fuller(offset: c * unit, sigma: n > m ? root * (linearSq / Double(n - m)).squareRoot() * unit : nil,
                      gravity: size * lengths.x * unit, scaleY: lengths.y / lengths.x, scaleZ: lengths.z / lengths.x,
                      xy: inverse[0][1] / (lengths.x * lengths.y), xz: inverse[0][2] / (lengths.x * lengths.z),
                      yz: inverse[1][2] / (lengths.y * lengths.z), residualRms: (sumSq / Double(n)).squareRoot(),
                      residualWorst: worst, magnified: magnified, poses: n)
    }

    /// The fuller fit's line for the log; nil below posesForVerdict.
    public static func fullerLine(_ poses: [AccelPose]) -> String? {
        guard poses.count >= posesForVerdict else { return nil }
        let head = "a fuller model for comparison only (axes at any angle to each other; the verdict is not from it): "
        guard let f = fuller(poses) else { return head + "the sums have no solution" }
        guard f.magnified <= magnifiedMax else {
            return head + String(format: "the positions are too alike for it: their errors would come out %.1f times as large (at most %.0f is taken)",
                                 f.magnified, magnifiedMax)
        }
        return head + "offset \(show(f.offset)) m/s2, "
            + (f.sigma.map { "good to one standard error of \(plain($0)) with only \(f.poses - fullerUnknowns) positions to spare, so roughly" } ?? "no position to spare to tell its error by")
            + String(format: "; gravity %.4f m/s2 by the x axis; the y axis reads %+.3f %% and the z axis %+.3f %% against x; ",
                     f.gravity, (f.scaleY - 1) * 100, (f.scaleZ - 1) * 100)
            + String(format: "out of square: x and y %+.3f %%, x and z %+.3f %%, y and z %+.3f %%; ", f.xy * 100, f.xz * 100, f.yz * 100)
            + String(format: "the positions are off it by %.4f m/s2 RMS, %.4f at worst; %ld positions, their errors magnified %.1f times",
                     f.residualRms, f.residualWorst, f.poses, f.magnified)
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
        /// The pose the answer hangs on alone, from 1, if one.
        public var hinge: Int? = nil
        /// More positions could still settle it; not when the factory's offset itself is too small.
        public var moreMayHelp = true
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

    /// The pose the answer hangs on, from 1: left out, the offset on an axis that can be told (not .open) moves by more than
    /// half of the factory's there, from what was measured or from what that was taken for, or the rest give no fit at all.
    /// A bad pose among few bends the fit to itself and leaves a small residual; this is what shows it. The one that moves
    /// it most; nil when no pose does.
    static func hinge(_ fit: Fit, factory b: SIMD3<Double>, each: [Axis]) -> Int? {
        var most = 1.0
        var pose: Int?
        for (i, without) in fit.without.enumerated() {
            guard let w = without else { return i + 1 }
            for a in 0..<3 where each[a] != .open && b[a] != 0 {
                let taken: Double
                switch each[a] {
                case .none: taken = 0
                case .factory(let sign): taken = Double(sign) * b[a]
                default: taken = fit.offset[a]
                }
                let moved: Double = max(abs(w[a] - fit.offset[a]), abs(w[a] - taken)) / (abs(b[a]) / 2)
                if moved > most { most = moved; pose = i + 1 }
            }
        }
        return pose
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
            + String(format: "the positions are off the fit by %.4f m/s2 RMS, %.4f at worst (position %ld); %ld positions, their errors magnified %.1f times. ",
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
        let other: Bool = each.contains(.other)
        // An axis too coarse to be told by itself can still rule out having no offset.
        let beyond: [Bool] = (0..<3).map { abs(c[$0]) > t[$0] }
        let findings: String = (0..<3).map { i -> String in
            let good = String(format: "%.4f", t[i])
            switch each[i] {
            case .none: return "\(names[i]) has none seen, good to \(good)"
            case .factory(let sign): return "\(names[i]) has the factory's, sign \(sign > 0 ? "+" : "-")"
            case .other: return "\(names[i]) has one that is neither the factory's in either sign nor nothing"
            case .open: return "\(names[i]) can't be told (good to \(good), the factory's there is \(String(format: "%.4f", abs(b[i]))))"
                + (beyond[i] ? ", though it isn't nothing" : "")
            }
        }.joined(separator: "; ") + ". "
        measured += "Axis by axis: " + findings
        let skewed = "Another possible reason is that the sensor's axes aren't square to each other, which this doesn't allow for; more positions may then not help. "
        if let i = hinge(fit, factory: b, each: each) {
            return Verdict(kind: .tooUncertain, headline: "Not sure: the answer hangs on position \(i) alone",
                           text: measured + "Too uncertain to tell: the answer hangs on position \(i). Without it an axis would read more than half of the factory's offset away from its reading now, or from the value it is taken for, or no offset could be worked out at all; so if that position is bad the answer may be wrong. Don't apply the factory's offset on this; take position \(i) again, or add positions unlike the others. \(skewed)", hinge: i)
        }
        // Said to be corrected on the axes that can be told, with an offset on one that can't: neither story holds.
        let stray: [String] = there.isEmpty && !none.isEmpty ? (0..<3).filter { each[$0] == .open && beyond[$0] }.map { names[$0] } : []
        if other || (!none.isEmpty && !there.isEmpty) || !stray.isEmpty {
            return Verdict(kind: .neither, headline: "The offset doesn't match the factory's: don't apply the factory's",
                           text: measured + "That is neither a corrected stream nor the factory's offset on every axis. It may have changed since the factory or during the run, or be written in another order of axes. Don't apply the factory's offset. To see whether the measured one holds, run it again in different positions: the same ones would only repeat the same errors.")
        }
        guard each[largest] != .open else {
            let tiny = abs(b[largest]) / 2 <= toleranceMin
            return Verdict(kind: .tooUncertain,
                           headline: tiny ? "Can't tell: the factory's offset is too small for this check to see"
                               : "Not sure enough to tell. More and different positions may help, or the sensor's axes aren't square",
                           text: measured + (tiny ? "Can't tell: the factory's offset is too small on every axis for this check to see, and as small a gain if applied. Leave it unapplied."
                               : "Too uncertain to tell: even on \(names[largest]), the factory's largest, the measurement isn't good to half the offset. Don't apply the factory's offset on this. More and different positions, on something firm, may settle it. \(skewed)"),
                           moreMayHelp: !tiny)
        }
        let unsaid: String = open.isEmpty ? "" : " Nothing is said about \(list(open)): the factory's offset there is too small for a measurement this good."
        if there.isEmpty {
            let most: Double = (0..<3).filter { each[$0] == .none }.map { t[$0] }.max() ?? 0
            let size = String(format: "none seen, good to %.4f", most)
            return Verdict(kind: .alreadyCorrected, headline: "The glasses' stream is already corrected on \(list(none)) (\(size) m/s²): nothing to apply",
                           text: measured + "The stream is already corrected on \(list(none)): \(size) m/s2, and the factory's is ruled out in either sign.\(unsaid) Applying the factory's offset would put an error in: don't.")
        }
        // One axis alone reads as the factory's by chance too often when the offset drifts or the axes are out: in simulation
        // nearly every wrong "not corrected" was z's alone, with y too coarse to say.
        guard there.count > 1 else {
            // Two axes can never be told when the factory's offset is large enough on one only.
            let possible = (0..<3).filter { abs(b[$0]) / 2 > toleranceMin }.count > 1
            return Verdict(kind: .tooUncertain, headline: "Not sure: only \(list(there)) reads as the factory's, and one axis alone can be chance",
                           text: measured + "Too uncertain to tell: only \(list(there)) reads as the factory's, and one axis alone can do that by chance. The factory's offset may well be in the stream, but don't apply it on this. "
                               + (possible ? "More and different positions may settle it. \(skewed)"
                                  : "The factory's offset on the other axes is too small for this check to see, so more positions won't settle it."),
                           moreMayHelp: possible)
        }
        let signs: [Int] = each.map { if case .factory(let sign) = $0 { return sign } else { return 0 } }
        let shown: String = signs.map { $0 == 0 ? "?" : ($0 > 0 ? "+" : "-") }.joined(separator: " ")
        let unknown: String = open.isEmpty ? "" : " The sign on \(list(open)) isn't known (?): the factory's offset there is too small for a measurement this good."
        return Verdict(kind: .matches(signs), headline: "Not corrected: the factory's offset is in the stream, signs x y z: \(shown)",
                       text: measured + "The stream is not corrected: the factory's offset is in it on \(list(there)), where a corrected stream is ruled out. Signs (x y z): \(shown).\(unknown) " + apply(signs))
    }

    /// What to do with signs [s]; an axis whose sign isn't known (0) is never given one.
    private static func apply(_ s: [Int]) -> String {
        let told: [(String, Int)] = Array(zip(["x", "y", "z"], s)).filter { $0.1 != 0 }
        let on = "each raw reading, before the head tracking's axis signs"
        let left: String = told.count == 3 ? "" : " What to do on \(list(zip(["x", "y", "z"], s).filter { $0.1 == 0 }.map { $0.0 })) isn't settled by this."
        if told.allSatisfy({ $0.1 > 0 }) { return "Applying it as it is written is right on \(list(told.map { $0.0 })): subtract it there from \(on).\(left)" }
        if told.allSatisfy({ $0.1 < 0 }) { return "Applying it is right with its sign turned on \(list(told.map { $0.0 })): add it there to \(on).\(left)" }
        let each: String = told.map { "\($0.1 > 0 ? "subtract" : "add") \($0.0)" }.joined(separator: ", ")
        return "Applying it is right with mixed signs, on \(on): \(each).\(left) Mixed signs mean the factory's axes aren't the stream's, so a run in different positions should agree first."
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
