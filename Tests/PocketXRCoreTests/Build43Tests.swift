import XCTest
@testable import PocketXRCore

/// Build 43: the accelerometer check: the poses found in the stream, the ellipsoid through them, the verdict against the
/// factory's offset, and that offset read from the factory calibration.
final class Build43Tests: XCTestCase {
    /// The 1S's own.
    private let factory = [0.00671343, 0.0120442, 0.0200883]

    /// The same noise every run (SplitMix64, Box-Muller).
    private struct Noise {
        var state: UInt64
        mutating func uniform() -> Double {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
        }
        mutating func gauss() -> Double { (-2 * log(1 - uniform())).squareRoot() * cos(2 * Double.pi * uniform()) }
        mutating func vector(_ sd: Double) -> SIMD3<Double> { SIMD3(gauss() * sd, gauss() * sd, gauss() * sd) }
    }

    /// A 1 kHz stream of a pair of glasses with a known offset, fed to a finder.
    private struct Rig {
        var finder = AccelPoseFinder()
        var noise = Noise(state: 7)
        var ns: UInt64 = 5_000_000_000
        var offset = SIMD3<Double>(0, 0, 0)
        var gravity = 9.81
        var scale = SIMD3<Double>(1, 1, 1)
        var warmth = 31.0
        var direction = SIMD3<Double>(0, -1, 0)

        mutating func feed(_ accel: SIMD3<Double>, gyro: SIMD3<Double>) {
            ns += 1_000_000
            let bias = SIMD3<Double>(-0.0065, -0.0004, -0.0002)
            finder.add(ImuSample(timestampNs: ns, gyro: gyro + bias + noise.vector(0.0011), accel: accel * scale + offset + noise.vector(0.017),
                                  temperature: warmth))
        }

        mutating func rest(_ seconds: Double) {
            for _ in 0..<Int(seconds * 1000) { feed(direction * gravity, gyro: .zero) }
        }

        /// Carried in the hand to [to]: a turn with tremor.
        mutating func carry(to: SIMD3<Double>, seconds: Double = 1.0) {
            let end = to / (to * to).sum().squareRoot()
            let n = Int(seconds * 1000)
            let from = direction
            for i in 0..<n {
                let k = Double(i) / Double(n)
                // By way of a side, so opposite ends don't pass through nothing.
                var d = from * (1 - k) + end * k + SIMD3(0.31, 0.22, 0.27) * sin(Double.pi * k)
                d = d / max(0.1, (d * d).sum().squareRoot())
                let shake = 0.6 * sin(2 * Double.pi * 9 * Double(i) / 1000)
                feed(d * gravity + SIMD3(shake, -shake, shake * 0.5), gyro: SIMD3(1.5 + shake, 0.8, -shake))
            }
            direction = end
        }
    }

    /// The six sides, each about a tenth off square, then the eight corners in between.
    private let sides: [SIMD3<Double>] = [
        SIMD3(0.05, -0.1, 1), SIMD3(0, 0.1, -1), SIMD3(0.1, 1, 0.05), SIMD3(0, -1, 0.1), SIMD3(1, 0.1, 0), SIMD3(-1, 0, 0.12),
        SIMD3(1, 1, 1), SIMD3(-1, 1, -1), SIMD3(1, -1, -1), SIMD3(-1, -1, 1), SIMD3(-1, -1, -1), SIMD3(1, 1, -1),
        SIMD3(-1, 1, 1), SIMD3(1, -1, 1),
    ]

    private func run(_ list: [SIMD3<Double>], offset: SIMD3<Double>, gravity: Double = 9.81, scale: SIMD3<Double> = SIMD3(1, 1, 1),
                     seed: UInt64 = 7) -> AccelPoseFinder {
        var rig = Rig(noise: Noise(state: seed), offset: offset, gravity: gravity, scale: scale)
        for s in list {
            rig.carry(to: s)
            rig.rest(3.6)
        }
        return rig.finder
    }

    private func check(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ within: Double, _ what: String, line: UInt = #line) {
        for i in 0..<3 { XCTAssertEqual(a[i], b[i], accuracy: within, "\(what), axis \(i)", line: line) }
    }

    /// Poses made straight from the model, each off it by [off] m/s2 along gravity.
    private func poses(_ list: [SIMD3<Double>], offset: SIMD3<Double> = .zero, gravity: Double = 9.81,
                       scale: SIMD3<Double> = SIMD3(1, 1, 1), off: [Double] = []) -> [AccelPose] {
        list.enumerated().map { i, d in
            let u = d / (d * d).sum().squareRoot()
            return AccelPose(accel: u * (gravity + (i < off.count ? off[i] : 0)) * scale + offset, accelSd: SIMD3(repeating: 0.017),
                             gyro: .zero, samples: 2500, seconds: 2.5, temperature: 30 + Double(i) * 0.1)
        }
    }

    private func made(_ c: SIMD3<Double>, sigma: SIMD3<Double> = SIMD3(repeating: 0.0003), gravity: Double = 9.81, poses: Int = 12,
                      missing: [AccelCheck.Side] = [], warmth: Double? = 0.5) -> AccelCheck.Fit {
        AccelCheck.Fit(offset: c, gravity: gravity, scaleY: 1.001, scaleZ: 0.998, residualRms: 0.001, residualWorst: 0.002, worstPose: 2,
                       magnified: 0.6, sigma: sigma, poses: poses, missing: missing, warmth: warmth)
    }

    private func verdict(_ fit: AccelCheck.Fit, _ f: [Double]? = nil) -> AccelCheck.Verdict {
        AccelCheck.verdict(fit, factory: f ?? factory, axes: .one)
    }

    // MARK: the stream and the fit

    func testTheOffsetComesBackFromTheStreamWithScalesOut() throws {
        let truth = SIMD3(factory[0], factory[1], factory[2])
        for (n, g, seed) in [(10, 9.79, 1), (12, 9.81, 2), (14, 9.83, 3)] as [(Int, Double, UInt64)] {
            let scale = SIMD3(1.0, 1.004, 0.997)
            let f = run(Array(sides.prefix(n)), offset: truth, gravity: g, scale: scale, seed: seed)
            XCTAssertEqual(f.poses.count, n)
            let fit = try XCTUnwrap(AccelCheck.fit(f.poses), AccelCheck.refusal(f.poses) ?? "")
            check(fit.offset, truth, 0.002, "\(n) poses")
            XCTAssertEqual(fit.gravity, g, accuracy: 0.003)
            XCTAssertEqual(fit.scaleY, 1.004, accuracy: 0.0003)
            XCTAssertEqual(fit.scaleZ, 0.997, accuracy: 0.0003)
            XCTAssertLessThan(fit.residualRms, 0.002)
            XCTAssertEqual(fit.spare, n - 6)
            XCTAssertTrue(fit.enough)
            XCTAssertNil(AccelCheck.refusal(f.poses))
            XCTAssertEqual(verdict(fit).kind, .matches([1, 1, 1]))
        }
    }

    func testALargeOffsetComesBackToo() throws {
        let truth = SIMD3(-0.3, 0.25, 0.4)
        let fit = try XCTUnwrap(AccelCheck.fit(run(Array(sides.prefix(8)), offset: truth, gravity: 9.8).poses))
        check(fit.offset, truth, 0.003, "large")
        XCTAssertEqual(fit.gravity, 9.8, accuracy: 0.003)
    }

    func testAPosesNumbers() throws {
        let p = try XCTUnwrap(run([SIMD3(0, 0, 1)], offset: .zero).poses.first)
        check(p.accel, SIMD3(0, 0, 9.81), 0.002, "mean")
        check(p.accelSd, SIMD3(repeating: 0.017), 0.002, "sd")
        check(p.gyro, SIMD3(-0.0065, -0.0004, -0.0002), 0.0002, "gyro")
        XCTAssertEqual(p.seconds, 2.5, accuracy: 0.02)
        XCTAssertEqual(Double(p.samples), 2500, accuracy: 20)
        XCTAssertEqual(p.temperature ?? 0, 31, accuracy: 1e-6)
        let line = AccelCheck.poseLine(p, number: 3)
        XCTAssertTrue(line.hasPrefix("position 3: accelerometer x "), line)
        XCTAssertTrue(line.contains("gyro x -0.37"), line)
        XCTAssertTrue(line.hasSuffix("; 31.0 degrees"), line)
        var bare = p
        bare.temperature = nil
        XCTAssertTrue(AccelCheck.poseLine(bare, number: 1).hasSuffix("no temperature"))
    }

    func testPosesTooAlikeAreRefused() {
        // All in one plane, and a ring leaning alike: a plane that misses the centre.
        let flat: [SIMD3<Double>] = (0..<8).map { SIMD3(0, cos(Double($0) * Double.pi / 4), sin(Double($0) * Double.pi / 4)) }
        let ring: [SIMD3<Double>] = flat.map { SIMD3(1, $0.y, $0.z) }
        for (name, list) in [("flat", flat), ("ring", ring)] {
            XCTAssertNil(AccelCheck.fit(poses(list)), name)
            XCTAssertTrue(AccelCheck.refusal(poses(list))?.contains("too alike") ?? false, name)
        }
        // Eight all leaning to one side of x: its offset can't be told from its scale.
        let oneSided: [SIMD3<Double>] = flat.enumerated().map { i, d in SIMD3(i % 2 == 0 ? 0.3 : 0.5, d.y, d.z) }
        XCTAssertNil(AccelCheck.fit(poses(oneSided)))
        // Both ends make the flat set good.
        XCTAssertNotNil(AccelCheck.fit(poses(flat + [SIMD3(1, 0, 0), SIMD3(-1, 0, 0)])))
    }

    func testTooFewPosesForTheSums() {
        XCTAssertNil(AccelCheck.fit([]))
        XCTAssertNil(AccelCheck.fit(poses(Array(sides.prefix(5)))))
        XCTAssertTrue(AccelCheck.refusal(poses(Array(sides.prefix(5))))?.contains("only 5 of the 6") ?? false)
        let six = AccelCheck.fit(poses(Array(sides.prefix(6))))
        XCTAssertNotNil(six, "a first idea")
        XCTAssertEqual(six?.tolerance.x, .infinity, "and nothing to check it by")
        XCTAssertEqual(six.map { verdict($0).kind }, .notEnough)
    }

    func testTheMagnificationOfSquareSides() throws {
        // (a+ - a-) / 2: an error in each of two poses, 0.71 of one.
        let square: [SIMD3<Double>] = [SIMD3(1, 0, 0), SIMD3(-1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, -1, 0), SIMD3(0, 0, 1), SIMD3(0, 0, -1)]
        XCTAssertEqual(try XCTUnwrap(AccelCheck.fit(poses(square))).magnified, 0.5.squareRoot(), accuracy: 1e-6)
    }

    func testTheErrorGivenIsTheErrorMadeWithScalesOut() throws {
        var noise = Noise(state: 99)
        for n in [8, 12] {
            var square = 0.0
            var said = 0.0
            for _ in 0..<400 {
                let scale = SIMD3(1 + 0.01 * (noise.uniform() - 0.5), 1 + 0.01 * (noise.uniform() - 0.5), 1 + 0.01 * (noise.uniform() - 0.5))
                let list = Array(sides.prefix(n))
                let fit = try XCTUnwrap(AccelCheck.fit(poses(list, scale: scale, off: list.map { _ in noise.gauss() * 0.003 })))
                square += (fit.offset * fit.offset).sum()
                said += (fit.sigma * fit.sigma).sum()
            }
            XCTAssertEqual((said / square).squareRoot(), 1, accuracy: 0.12, "\(n) poses")
        }
    }

    /// The review's finding: with scales out by up to 0.5 % and each side 10 to 20 degrees off square, the answer was wrong
    /// or none. Wrong must be never here, for whole sets, sets cut short and sets without a side.
    func testNoConfidentWrongAnswerWithScalesOut() {
        var noise = Noise(state: 5)
        func tilted(_ d: SIMD3<Double>) -> SIMD3<Double> {
            let u = d / (d * d).sum().squareRoot()
            var p = noise.vector(1)
            p -= u * (p * u).sum()
            let a = (10 + 10 * noise.uniform()) * Double.pi / 180
            return u * cos(a) + p / (p * p).sum().squareRoot() * sin(a)
        }
        let noRightEnd = sides.filter { $0.x < 0.5 } + [SIMD3(0, 1, 1), SIMD3(0, -1, -1), SIMD3(0, 1, -1), SIMD3(-1, 1, 0)]
        for (name, list, answers) in [("12", Array(sides.prefix(12)), true), ("4", Array(sides.prefix(4)), false), ("7", Array(sides.prefix(7)), false),
                                      ("no right end", noRightEnd, false)] as [(String, [SIMD3<Double>], Bool)] {
            var right = 0
            let runs = 500
            for i in 0..<runs {
                let signs = (0..<3).map { _ in noise.uniform() < 0.5 ? -1 : 1 }
                let corrected = i % 2 == 0
                let truth: SIMD3<Double> = corrected ? .zero
                    : SIMD3(factory[0] * Double(signs[0]), factory[1] * Double(signs[1]), factory[2] * Double(signs[2]))
                let scale = SIMD3(1 + 0.01 * (noise.uniform() - 0.5), 1 + 0.01 * (noise.uniform() - 0.5), 1 + 0.01 * (noise.uniform() - 0.5))
                let p = poses(list.map(tilted), offset: truth, scale: scale, off: list.map { _ in noise.gauss() * 0.0006 })
                guard let fit = AccelCheck.fit(p) else { continue }
                switch verdict(fit).kind {
                case .alreadyCorrected:
                    XCTAssertTrue(corrected, name)
                    right += 1
                case .matches(let s):
                    XCTAssertFalse(corrected, name)
                    XCTAssertFalse(zip(s, signs).contains { $0 != 0 && $0 != $1 }, "\(name): \(s) for \(signs)")
                    if s[1] != 0 && s[2] != 0 { right += 1 }
                default: break
                }
            }
            if answers { XCTAssertGreaterThan(right, runs * 95 / 100, name) } else { XCTAssertEqual(right, 0, name) }
        }
    }

    func testTheWorstPoseIsNamedOnceItCanBe() throws {
        let fit = try XCTUnwrap(AccelCheck.fit(poses(sides, off: [0, 0, 0, 0, 0.05])))
        XCTAssertEqual(fit.worstPose, 5)
        XCTAssertEqual(AccelCheck.retake(fit), 5)
        XCTAssertNil(AccelCheck.retake(try XCTUnwrap(AccelCheck.fit(poses(sides)))), "all fit")
        let seven = try XCTUnwrap(AccelCheck.fit(poses(Array(sides.prefix(7)), off: [0, 0, 0, 0, 0.2])))
        XCTAssertNil(AccelCheck.retake(seven), "one to spare can't say which")
    }

    func testGaussSwapsRowsAndRefusesTheSingular() {
        let x = AccelCheck.gauss([[0, 2], [4, 1]], [6, 9])
        XCTAssertEqual(x?[0] ?? 0, 1.5, accuracy: 1e-12)
        XCTAssertEqual(x?[1] ?? 0, 3, accuracy: 1e-12)
        XCTAssertNil(AccelCheck.gauss([[1, 2], [2, 4]], [1, 2]))
    }

    // MARK: the sides' names

    func testTheSidesNamesOnBothKindsOfGlasses() {
        // What the accelerometer reads is up. A One worn level reads -y; its z points out of the front, so lenses up is +z.
        let one: [(SIMD3<Double>, String)] = [
            (SIMD3(0, -9.8, 0.3), "upright as worn"), (SIMD3(0, 9.8, 0), "upside down"), (SIMD3(0, 0, 9.8), "lenses facing up"),
            (SIMD3(0, 0, -9.8), "lenses facing down"), (SIMD3(9.8, 0, 0), "right end up"), (SIMD3(-9.8, 0, 0), "left end up"),
        ]
        // The Aura's raw axes are the head's: y up, z out of the back.
        let aura: [(SIMD3<Double>, String)] = [
            (SIMD3(0, 9.8, 0.3), "upright as worn"), (SIMD3(0, -9.8, 0), "upside down"), (SIMD3(0, 0, -9.8), "lenses facing up"),
            (SIMD3(0, 0, 9.8), "lenses facing down"), (SIMD3(9.8, 0, 0), "right end up"), (SIMD3(-9.8, 0, 0), "left end up"),
        ]
        for (axes, list) in [(HeadFusion.Axes.one, one), (.aura, aura)] {
            XCTAssertEqual(HeadFusion.axes(fromRawAccel: list[0].0), axes, "worn, as the head tracking tells them")
            for (a, name) in list {
                let p = AccelPose(accel: a, accelSd: .zero, gyro: .zero, samples: 1, seconds: 1)
                XCTAssertEqual(AccelCheck.nearest(p).name(axes), name)
                let left = AccelCheck.missing([p]).map { $0.name(axes) }
                XCTAssertEqual(left.count, 5)
                XCTAssertFalse(left.contains(name), "\(name) is in")
            }
        }
        XCTAssertEqual(Set(AccelCheck.Side.all.map { $0.name(.one) }).count, 6)
        XCTAssertEqual(AccelCheck.sides(AccelCheck.Side.all.filter { $0.axis != 2 }, .one), "upside down, upright as worn, right end up or left end up")
        XCTAssertTrue(AccelCheck.missing(poses(sides)).isEmpty)
        XCTAssertEqual(AccelCheck.missing([]).count, 6)
    }

    // MARK: the pose finder

    func testTheSamePoseIsNotTakenTwice() {
        var rig = Rig()
        rig.carry(to: SIMD3(0, 0, 1))
        rig.rest(12)
        XCTAssertEqual(rig.finder.poses.count, 1, "resting on gives one")
        XCTAssertEqual(rig.finder.state, .resting(1))
        let first = rig.finder.poses[0]
        rig.carry(to: SIMD3(0.3, 0, 1)) // 17 degrees away
        XCTAssertNotEqual(rig.finder.state, .resting(1))
        rig.rest(5)
        XCTAssertEqual(rig.finder.poses.count, 1, "too near the first: in its place")
        XCTAssertGreaterThan(AccelPoseFinder.apart(first.accel, rig.finder.poses[0].accel), 15)
        XCTAssertEqual(rig.finder.state, .resting(1))
        rig.carry(to: SIMD3(0, 0, 1))
        rig.rest(5)
        XCTAssertLessThan(AccelPoseFinder.apart(first.accel, rig.finder.poses[0].accel), 1, "and back")
        rig.carry(to: SIMD3(0.7, 0, 1)) // 35 degrees
        rig.rest(5)
        XCTAssertEqual(rig.finder.poses.count, 2)
        rig.carry(to: SIMD3(0, 0, 1))
        rig.rest(5)
        XCTAssertEqual(rig.finder.poses.count, 2, "the first again")
        XCTAssertEqual(rig.finder.state, .resting(1))
    }

    func testWhatIsTakenIsSaidOnce() {
        var f = AccelPoseFinder()
        var taken = [AccelPoseFinder.Taken]()
        var ns: UInt64 = 0
        func rest(_ a: SIMD3<Double>, _ seconds: Int) {
            for _ in 0..<(seconds * 1000) {
                ns += 1_000_000
                if let t = f.add(ImuSample(timestampNs: ns, gyro: .zero, accel: a)) { taken.append(t) }
            }
        }
        rest(SIMD3(0, 0, 9.8), 8)
        rest(SIMD3(0, 9.8, 0), 8)
        rest(SIMD3(0, 1, 9.7), 8)
        XCTAssertEqual(taken, [.init(number: 1, again: false), .init(number: 2, again: false), .init(number: 1, again: true)])
    }

    func testAReadingThatIsNotANumberIsGotOver() {
        for bad in [SIMD3<Double>(.nan, 0, 0), SIMD3<Double>(0, .infinity, 0)] {
            var rig = Rig()
            rig.carry(to: SIMD3(0, 0, 1))
            rig.rest(1)
            rig.finder.add(ImuSample(timestampNs: rig.ns + 500_000, gyro: .zero, accel: bad))
            rig.finder.add(ImuSample(timestampNs: rig.ns + 600_000, gyro: bad, accel: .zero))
            rig.rest(2.8)
            XCTAssertTrue(rig.finder.poses.isEmpty)
            rig.rest(0.5)
            XCTAssertEqual(rig.finder.poses.count, 1)
        }
    }

    func testAPoseNeedsThreeStillSeconds() {
        var rig = Rig()
        rig.carry(to: SIMD3(0, 0, 1))
        rig.rest(2.7)
        XCTAssertTrue(rig.finder.poses.isEmpty)
        guard case .still(let s) = rig.finder.state else { return XCTFail("\(rig.finder.state)") }
        XCTAssertGreaterThan(s, 2)
        rig.rest(0.6)
        XCTAssertEqual(rig.finder.poses.count, 1)
    }

    func testAMovingHeadGivesNoPose() {
        var rig = Rig()
        // Worn and "held still": a sway of a degree and a tremor, 40 s.
        for i in 0..<40_000 {
            let t = Double(i) / 1000
            let lean = 0.02 * sin(2 * Double.pi * 0.3 * t)
            let tremor = 0.01 * sin(2 * Double.pi * 8 * t)
            rig.feed(SIMD3(sin(lean) * 9.81, -cos(lean) * 9.81, 0), gyro: SIMD3(tremor, 0, 0.02 * 2 * Double.pi * 0.3 * cos(2 * Double.pi * 0.3 * t) + tremor))
        }
        XCTAssertTrue(rig.finder.poses.isEmpty)
    }

    func testAGapOrAStepBackStartsAgain() {
        for step in [Int64(80_000_000), -500_000_000] {
            var rig = Rig()
            rig.carry(to: SIMD3(0, 0, 1))
            rig.rest(2.5)
            rig.ns = UInt64(Int64(rig.ns) + step)
            rig.rest(2.8)
            XCTAssertTrue(rig.finder.poses.isEmpty, "\(step)")
            rig.rest(0.4)
            XCTAssertEqual(rig.finder.poses.count, 1, "\(step)")
            // After a gap at rest, the same side still isn't taken again.
            rig.ns += 3_000_000_000
            rig.rest(5)
            XCTAssertEqual(rig.finder.poses.count, 1, "\(step)")
            // Turned during a gap: no motion seen, but a new side.
            rig.ns += 3_000_000_000
            rig.direction = SIMD3(1, 0, 0)
            rig.rest(5)
            XCTAssertEqual(rig.finder.poses.count, 2, "\(step)")
        }
    }

    func testTheSameTimeTwiceIsLeftOut() {
        var f = AccelPoseFinder()
        for _ in 0..<10_000 { f.add(ImuSample(timestampNs: 5, gyro: .zero, accel: SIMD3(0, 0, 9.81))) }
        XCTAssertTrue(f.poses.isEmpty)
        XCTAssertEqual(f.state, .moving)
    }

    func testEighteenPosesAtMost() {
        // On three levels, 25 degrees apart and more.
        var list = [SIMD3<Double>]()
        for (up, n) in [(0.0, 9), (0.65, 6), (-0.65, 6)] as [(Double, Int)] {
            for i in 0..<n {
                let a = 2 * Double.pi * Double(i) / Double(n)
                list.append(SIMD3(cos(a), sin(a), up / (1 - up * up).squareRoot()))
            }
        }
        let f = run(list, offset: .zero)
        XCTAssertEqual(f.poses.count, 18)
        XCTAssertEqual(f.state, .full)
    }

    // MARK: the verdict

    func testNotEnoughSaysWhatIsMissing() {
        let few = verdict(made(.zero, poses: 9))
        XCTAssertEqual(few.kind, .notEnough)
        XCTAssertTrue(few.headline.contains("9 of at least 10 positions"), few.headline)
        let side = verdict(made(.zero, missing: [.init(axis: 0, positive: true), .init(axis: 1, positive: true)]))
        XCTAssertEqual(side.kind, .notEnough)
        XCTAssertTrue(side.headline.contains("none with the glasses right end up or upside down"), side.headline)
        XCTAssertFalse(side.text.contains("already corrected"), side.text)
        XCTAssertEqual(verdict(made(.zero, poses: 9), []).kind, .notEnough, "before the factory's value matters")
    }

    func testAlreadyCorrectedNamesTheAxisThatCantBeTold() {
        let v = verdict(made(SIMD3(0.001, -0.002, 0.001)))
        XCTAssertEqual(v.kind, .alreadyCorrected)
        XCTAssertTrue(v.text.contains("already corrected on y and z"), v.text)
        XCTAssertTrue(v.text.contains("says nothing by itself about x"), v.text)
        XCTAssertTrue(v.text.contains("a tilt of 0.14 deg at most"), v.text)
        XCTAssertTrue(v.text.contains("12 positions"), v.text)
        XCTAssertTrue(v.text.contains("the y axis reads +0.100 % and the z axis -0.200 % against x"), v.text)
    }

    func testEachOfTheEightSigns() {
        for x in [1, -1] { for y in [1, -1] { for z in [1, -1] {
            let c = SIMD3(factory[0] * Double(x) + 0.001, factory[1] * Double(y) - 0.001, factory[2] * Double(z) + 0.001)
            XCTAssertEqual(verdict(made(c)).kind, .matches([x, y, z]))
        } } }
        let b = SIMD3(factory[0], factory[1], factory[2])
        XCTAssertTrue(verdict(made(b)).text.contains("subtract it from each raw reading"))
        XCTAssertTrue(verdict(made(b)).text.contains("the sign on x can still be told"))
        XCTAssertTrue(verdict(made(-b)).text.contains("add it to each raw reading"))
        let mixed = verdict(made(b * SIMD3(1, -1, -1))).text
        XCTAssertTrue(mixed.contains("subtract x, add y, add z"), mixed)
    }

    func testAnAxisThatCantBeToldHasNoSign() {
        let b = SIMD3(factory[0], factory[1], factory[2])
        // 4.8 standard errors with 12 poses: x and y good to 0.0072, not to x's 0.0067 nor to half of y's 0.0120; z is.
        let v = verdict(made(b, sigma: SIMD3(0.0015, 0.0015, 0.0005)))
        XCTAssertEqual(v.kind, .matches([0, 1, 1]))
        XCTAssertTrue(v.text.contains("Signs (x y z): ? + +"), v.text)
        XCTAssertTrue(v.text.contains("The sign on x isn't known"), v.text)
        XCTAssertFalse(v.text.contains("subtract x"), v.text)
        XCTAssertFalse(v.text.contains("likel"), v.text)
    }

    func testNeither() {
        XCTAssertEqual(verdict(made(SIMD3(0.1, 0, -0.05))).kind, .neither)
        // The factory's in another order of axes is not taken for it.
        XCTAssertEqual(verdict(made(SIMD3(factory[2], factory[0], factory[1]))).kind, .neither)
        // z the factory's and y nothing: both can't be.
        let split = verdict(made(SIMD3(0.003, 0, factory[2])))
        XCTAssertEqual(split.kind, .neither)
        XCTAssertTrue(split.text.contains("z read as the factory's and y as already corrected"), split.text)
        XCTAssertTrue(split.text.contains("the same ones would only repeat the same errors"), split.text)
    }

    func testTooUncertainOnTheLargestAxis() {
        // The review's case: nothing measured, but good only to 0.019: that isn't "already corrected".
        let v = verdict(made(.zero, sigma: SIMD3(repeating: 0.004)))
        XCTAssertEqual(v.kind, .tooUncertain)
        XCTAssertTrue(v.text.contains("even on z, the factory's largest"), v.text)
        // Fewer poses to spare, a wider tolerance on the same standard error.
        let edge = SIMD3<Double>(repeating: 0.0017)
        XCTAssertEqual(verdict(made(.zero, sigma: edge, poses: 12)).kind, .alreadyCorrected)
        XCTAssertEqual(verdict(made(.zero, sigma: edge, poses: 10)).kind, .tooUncertain)
    }

    func testNoFactoryValue() {
        for f in [nil, [], [0.1, 0.2], [.nan, 0, 0]] as [[Double]?] {
            let v = AccelCheck.verdict(made(.zero), factory: f, axes: .one)
            XCTAssertEqual(v.kind, .noFactoryValue)
            XCTAssertTrue(v.text.contains("measured offset"), v.text)
        }
    }

    func testAFactoryOffsetTooSmallToSee() {
        let tiny = verdict(made(.zero), [0.002, 0.001, -0.002])
        XCTAssertEqual(tiny.kind, .tooUncertain)
        XCTAssertTrue(tiny.text.contains("too small on every axis"), tiny.text)
        XCTAssertEqual(verdict(made(.zero), [0, 0, 0]).kind, .tooUncertain)
    }

    func testAChangeOfTemperatureIsSaidAndWarnedOf() throws {
        XCTAssertTrue(verdict(made(.zero, warmth: 1.2)).text.contains("changed by 1.2 degrees"))
        XCTAssertFalse(verdict(made(.zero, warmth: 1.2)).text.contains("ten minutes"))
        XCTAssertTrue(verdict(made(.zero, warmth: 4)).text.contains("leave the glasses off the face for ten minutes first"))
        XCTAssertTrue(verdict(made(.zero, warmth: nil)).text.contains("gave no temperature"))
        XCTAssertEqual(try XCTUnwrap(AccelCheck.fit(poses(sides))).warmth ?? 0, 1.3, accuracy: 1e-9)
        var some = poses(sides)
        some[3].temperature = nil
        XCTAssertNil(try XCTUnwrap(AccelCheck.fit(some)).warmth)
    }

    func testAGravityTheGroundHasNotIsSaid() {
        XCTAssertTrue(verdict(made(.zero, gravity: 9.6)).text.contains("not one the ground has"))
        XCTAssertFalse(verdict(made(.zero, gravity: 9.79)).text.contains("not one the ground has"))
    }

    // MARK: the factory calibration

    private func bias(_ device: String) -> [Double]? {
        FactoryCalibration.parse(text: "{\"IMU\":{\"device_1\":{\(device)}}}")?.accelBias
    }

    func testTheFactorysAccelerometerOffsetIsRead() throws {
        XCTAssertEqual(bias("\"accel_bias\":[0.00671343,0.0120442,0.0200883],\"scale_accel\":[1,1,1]"), factory)
        XCTAssertEqual(bias("\"imu_intrinsics\":{\"accel_bias\":[0.1,-0.2,0.3]}"), [0.1, -0.2, 0.3])
        XCTAssertEqual(bias("\"accel_bias\":[0.1,0,0],\"imu_intrinsics\":{\"accel_bias\":[0.2,0,0]}"), [0.1, 0, 0], "the device's own first")
        // It alone doesn't make a calibration worth keeping, as before.
        let c = try XCTUnwrap(FactoryCalibration.parse(text: "{\"IMU\":{\"device_1\":{\"accel_bias\":[0.1,0,0]}}}"))
        XCTAssertFalse(c.hasParts)
    }

    func testNonsenseIsNotAnOffset() {
        for v in ["[1,2,3]", "[0.1,0.2]", "[0.1,0.2,0.3,0.4]", "[0.1,-1.0,0]", "[\"0.1\",0,0]", "[]", "0.1", "null", "{\"x\":0.1}"] {
            XCTAssertNil(bias("\"accel_bias\":\(v)"), v)
        }
        XCTAssertNil(bias("\"gyro_bias\":[0,0,0]"))
        XCTAssertNil(FactoryCalibration.parse(text: "{}")?.accelBias)
    }
}
