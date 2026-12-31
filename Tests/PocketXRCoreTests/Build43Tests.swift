import XCTest
@testable import PocketXRCore

/// Build 43: the accelerometer check: the poses found in the stream, the sphere through them, the verdict against the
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
        var direction = SIMD3<Double>(0, -1, 0)

        mutating func feed(_ accel: SIMD3<Double>, gyro: SIMD3<Double>) {
            ns += 1_000_000
            let bias = SIMD3<Double>(-0.0065, -0.0004, -0.0002)
            finder.add(ImuSample(timestampNs: ns, gyro: gyro + bias + noise.vector(0.0011), accel: accel + offset + noise.vector(0.017)))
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

    private let sides: [SIMD3<Double>] = [
        SIMD3(0.05, -0.1, 1), SIMD3(0, 0.1, -1), SIMD3(0.1, 1, 0.05), SIMD3(0, -1, 0.1), SIMD3(1, 0.1, 0), SIMD3(-1, 0, 0.12),
        SIMD3(1, 1, 1), SIMD3(-1, 1, -1), SIMD3(1, -1, -1), SIMD3(-1, -1, 1),
    ]
    /// Four sides as far apart as four can be.
    private var four: [SIMD3<Double>] { Array(sides[6...9]) }

    private func run(_ list: [SIMD3<Double>], offset: SIMD3<Double>, gravity: Double = 9.81, seed: UInt64 = 7) -> AccelPoseFinder {
        var rig = Rig(noise: Noise(state: seed), offset: offset, gravity: gravity)
        for s in list {
            rig.carry(to: s)
            rig.rest(3.6)
        }
        return rig.finder
    }

    private func check(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ within: Double, _ what: String, line: UInt = #line) {
        for i in 0..<3 { XCTAssertEqual(a[i], b[i], accuracy: within, "\(what), axis \(i)", line: line) }
    }

    /// Poses made straight from a sphere, each off it by [off] m/s2.
    private func poses(_ list: [SIMD3<Double>], offset: SIMD3<Double>, gravity: Double = 9.81, off: [Double] = []) -> [AccelPose] {
        list.enumerated().map { i, d in
            let u = d / (d * d).sum().squareRoot()
            return AccelPose(accel: u * (gravity + (i < off.count ? off[i] : 0)) + offset, accelSd: SIMD3(repeating: 0.017),
                             gyro: .zero, samples: 2500, seconds: 2.5)
        }
    }

    private func made(_ c: SIMD3<Double>, sigma: Double = 0.0005, gravity: Double = 9.81, poses: Int = 8) -> AccelCheck.Fit {
        AccelCheck.Fit(offset: c, gravity: gravity, residualRms: 0.001, residualWorst: 0.002, worstPose: 2, spread: 0.3,
                       sigma: SIMD3(repeating: sigma), poses: poses)
    }

    // MARK: the stream and the fit

    func testTheOffsetComesBackFromTheStream() throws {
        let truth = SIMD3(factory[0], factory[1], factory[2])
        for (list, g, seed) in [(four, 9.79, 1), (Array(sides.prefix(6)), 9.81, 2), (sides, 9.83, 3)] as [([SIMD3<Double>], Double, UInt64)] {
            let f = run(list, offset: truth, gravity: g, seed: seed)
            XCTAssertEqual(f.poses.count, list.count)
            let fit = try XCTUnwrap(AccelCheck.fit(f.poses), AccelCheck.refusal(f.poses) ?? "")
            check(fit.offset, truth, 0.003, "\(list.count) poses")
            XCTAssertEqual(fit.gravity, g, accuracy: 0.003)
            XCTAssertLessThan(fit.residualRms, 0.002)
            XCTAssertGreaterThanOrEqual(fit.residualWorst, fit.residualRms)
            XCTAssertGreaterThan(fit.sigma.min(), 0)
            XCTAssertLessThan(fit.sigma.max(), 0.002)
            XCTAssertEqual(fit.spare, list.count - 4)
            XCTAssertNil(AccelCheck.refusal(f.poses))
            XCTAssertEqual(AccelCheck.verdict(fit, factory: factory).kind, .matches([[1, 1, 1]]))
        }
    }

    func testALargeOffsetComesBackToo() throws {
        let truth = SIMD3(-0.3, 0.25, 0.4)
        let fit = try XCTUnwrap(AccelCheck.fit(run(Array(sides.prefix(6)), offset: truth, gravity: 9.8).poses))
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
        let line = AccelCheck.poseLine(p, number: 3)
        XCTAssertTrue(line.hasPrefix("pose 3: accelerometer x "), line)
        XCTAssertTrue(line.contains("gyro x -0.37"), line)
    }

    func testPosesInOnePlaneAreRefused() {
        let flat: [SIMD3<Double>] = [SIMD3(0, 0, 1), SIMD3(0, 0, -1), SIMD3(0, 1, 0), SIMD3(0, -1, 0), SIMD3(0, 1, 1)]
        XCTAssertNil(AccelCheck.fit(poses(flat, offset: .zero)))
        XCTAssertTrue(AccelCheck.refusal(poses(flat, offset: .zero))?.contains("one plane") ?? false)
        // A ring leaning alike: a plane that misses the centre.
        let ring: [SIMD3<Double>] = (0..<6).map { SIMD3(cos(Double($0) * Double.pi / 3), 1, sin(Double($0) * Double.pi / 3)) }
        XCTAssertNil(AccelCheck.fit(poses(ring, offset: .zero)))
        XCTAssertEqual(AccelCheck.spread(poses(ring, offset: .zero)), 0, accuracy: 1e-9)
        // One on an end makes the flat set good.
        XCTAssertNotNil(AccelCheck.fit(poses(flat + [SIMD3(1, 0, 0)], offset: .zero)))
    }

    func testTooFewPoses() {
        XCTAssertNil(AccelCheck.fit([]))
        XCTAssertEqual(AccelCheck.spread([]), 0)
        XCTAssertNil(AccelCheck.fit(poses(Array(four.prefix(3)), offset: .zero)))
        XCTAssertTrue(AccelCheck.refusal(poses(Array(four.prefix(3)), offset: .zero))?.contains("only 3 of the 4") ?? false)
    }

    func testTheSpreadOfACubesFaces() {
        let cube: [SIMD3<Double>] = [SIMD3(1, 0, 0), SIMD3(-1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, -1, 0), SIMD3(0, 0, 1), SIMD3(0, 0, -1)]
        XCTAssertEqual(AccelCheck.spread(poses(cube, offset: .zero)), 1.0 / 3, accuracy: 1e-9)
        // Without two of them the rest lie in a plane.
        let squashed: [SIMD3<Double>] = [SIMD3(1, 0, 0), SIMD3(-1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, -1, 0)]
        XCTAssertEqual(AccelCheck.spread(poses(squashed, offset: .zero)), 0, accuracy: 1e-9)
    }

    func testTheErrorGivenIsTheErrorMade() throws {
        // Poses off the sphere by 0.003 at random: the offsets found scatter as sigma says.
        var noise = Noise(state: 99)
        for list in [Array(sides.prefix(6)), sides] {
            var square = 0.0
            var said = 0.0
            let runs = 400
            for _ in 0..<runs {
                let fit = try XCTUnwrap(AccelCheck.fit(poses(list, offset: .zero, off: list.map { _ in noise.gauss() * 0.003 })))
                square += (fit.offset * fit.offset).sum()
                said += (fit.sigma * fit.sigma).sum()
            }
            XCTAssertEqual((said / square).squareRoot(), 1, accuracy: 0.12, "\(list.count) poses")
        }
    }

    func testWithFourPosesTheErrorIsThePosesOwnNoise() throws {
        // A pose 0.02 off can't show with four poses: the residual is nothing all the same.
        let fit = try XCTUnwrap(AccelCheck.fit(poses(four, offset: .zero, off: [0.02])))
        XCTAssertEqual(fit.residualRms, 0, accuracy: 1e-9)
        // 0.017 / sqrt(2500) = 0.00034 a pose; four corners give an axis 0.00034 / sqrt(4 / 3).
        check(fit.sigma, SIMD3(repeating: 0.00034 * (3.0 / 4).squareRoot()), 0.00003, "sigma")
        XCTAssertTrue(AccelCheck.verdict(fit, factory: factory).text.contains("With exactly 4 poses nothing is left over"))
    }

    func testTheWorstPoseIsNamed() throws {
        let fit = try XCTUnwrap(AccelCheck.fit(poses(sides, offset: .zero, off: [0, 0, 0, 0, 0.05])))
        XCTAssertEqual(fit.worstPose, 5)
        XCTAssertGreaterThan(fit.residualWorst, 0.02)
    }

    func testGaussSwapsRowsAndRefusesTheSingular() {
        let x = AccelCheck.gauss([[0, 2], [4, 1]], [6, 9])
        XCTAssertEqual(x?[0] ?? 0, 1.5, accuracy: 1e-12)
        XCTAssertEqual(x?[1] ?? 0, 3, accuracy: 1e-12)
        XCTAssertNil(AccelCheck.gauss([[1, 2], [2, 4]], [1, 2]))
    }

    // MARK: the pose finder

    func testTheSamePoseIsNotTakenTwice() {
        var rig = Rig()
        rig.carry(to: SIMD3(0, 0, 1))
        rig.rest(12)
        XCTAssertEqual(rig.finder.poses.count, 1, "resting on gives one")
        XCTAssertEqual(rig.finder.state, .sameSide(1))
        rig.carry(to: SIMD3(0.3, 0, 1)) // 17 degrees away
        XCTAssertNotEqual(rig.finder.state, .sameSide(1))
        rig.rest(5)
        XCTAssertEqual(rig.finder.poses.count, 1, "too near the first")
        XCTAssertEqual(rig.finder.state, .sameSide(1))
        rig.carry(to: SIMD3(0.7, 0, 1)) // 35 degrees
        rig.rest(5)
        XCTAssertEqual(rig.finder.poses.count, 2)
        rig.carry(to: SIMD3(0, 0, 1))
        rig.rest(5)
        XCTAssertEqual(rig.finder.poses.count, 2, "the first again")
        XCTAssertEqual(rig.finder.state, .sameSide(1))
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

    func testTwelvePosesAtMost() {
        let more: [SIMD3<Double>] = [SIMD3(1, 0, 1), SIMD3(-1, 0, -1), SIMD3(0, 1, 1), SIMD3(0, -1, -1)]
        let f = run(sides + more, offset: .zero)
        XCTAssertEqual(f.poses.count, 12)
        XCTAssertEqual(f.state, .full)
    }

    // MARK: the verdict

    func testAlreadyCorrected() {
        let v = AccelCheck.verdict(made(SIMD3(0.001, -0.002, 0.001)), factory: factory)
        XCTAssertEqual(v.kind, .alreadyCorrected)
        XCTAssertTrue(v.text.contains("already corrected"), v.text)
        XCTAssertTrue(v.text.contains("a tilt of 0.14 deg at most"), v.text)
        XCTAssertTrue(v.text.contains("8 poses"), v.text)
        XCTAssertTrue(v.text.contains("gravity 9.8100"), v.text)
    }

    func testEachOfTheEightSigns() {
        for x in [1, -1] { for y in [1, -1] { for z in [1, -1] {
            let c = SIMD3(factory[0] * Double(x) + 0.001, factory[1] * Double(y) - 0.001, factory[2] * Double(z) + 0.001)
            XCTAssertEqual(AccelCheck.verdict(made(c), factory: factory).kind, .matches([[x, y, z]]))
        } } }
        let b = SIMD3(factory[0], factory[1], factory[2])
        XCTAssertTrue(AccelCheck.verdict(made(b), factory: factory).text.contains("subtract it from each raw reading"))
        XCTAssertTrue(AccelCheck.verdict(made(-b), factory: factory).text.contains("add it to each raw reading"))
        let mixed = AccelCheck.verdict(made(b * SIMD3(1, -1, -1)), factory: factory).text
        XCTAssertTrue(mixed.contains("subtract x, add y, add z"), mixed)
    }

    func testNeither() {
        XCTAssertEqual(AccelCheck.verdict(made(SIMD3(0.1, 0, -0.05)), factory: factory).kind, .neither)
        // The factory's in another order of axes is not taken for it.
        XCTAssertEqual(AccelCheck.verdict(made(SIMD3(factory[2], factory[0], factory[1])), factory: factory).kind, .neither)
    }

    func testTooUncertain() {
        let b = SIMD3(factory[0], factory[1], factory[2])
        let v = AccelCheck.verdict(made(b, sigma: 0.006), factory: factory)
        XCTAssertEqual(v.kind, .tooUncertain)
        XCTAssertTrue(v.text.contains("Too uncertain to tell"), v.text)
        XCTAssertEqual(AccelCheck.verdict(made(b, sigma: 0.003), factory: factory).kind, .matches([[1, 1, 1]]))
    }

    func testNoFactoryValue() {
        for f in [nil, [], [0.1, 0.2], [.nan, 0, 0]] as [[Double]?] {
            let v = AccelCheck.verdict(made(.zero), factory: f)
            XCTAssertEqual(v.kind, .noFactoryValue)
            XCTAssertTrue(v.text.contains("measured offset"), v.text)
        }
    }

    func testAnAxisTooSmallForItsSign() {
        let v = AccelCheck.verdict(made(SIMD3(0.001, 0.012, 0.02)), factory: [0.001, 0.012, 0.02])
        XCTAssertEqual(v.kind, .matches([[1, 1, 1], [-1, 1, 1]]))
        XCTAssertTrue(v.text.contains("+ + + or - + +"), v.text)
        // An axis of nothing has no sign to tell.
        XCTAssertEqual(AccelCheck.verdict(made(SIMD3(0, 0.012, 0.02)), factory: [0, 0.012, 0.02]).kind, .matches([[1, 1, 1]]))
    }

    func testCorrectedAndNotThatCantBeToldApart() {
        // A factory offset too small to see.
        let tiny = AccelCheck.verdict(made(.zero), factory: [0.002, 0.001, -0.002])
        XCTAssertEqual(tiny.kind, .tooUncertain)
        XCTAssertTrue(tiny.text.contains("can't be told apart"), tiny.text)
        XCTAssertTrue(tiny.text.contains("too small for this check to see"), tiny.text)
        // Half way between nothing and the factory's.
        let half = AccelCheck.verdict(made(SIMD3(0.0035, 0.003, 0.003)), factory: [0.007, 0.006, 0.006])
        XCTAssertEqual(half.kind, .tooUncertain)
        XCTAssertTrue(half.text.contains("can't be told apart"), half.text)
        XCTAssertTrue(half.text.contains("lies between"), half.text)
    }

    func testAGravityTheGroundHasNotIsSaid() {
        XCTAssertTrue(AccelCheck.verdict(made(.zero, gravity: 9.6), factory: factory).text.contains("not one the ground has"))
        XCTAssertFalse(AccelCheck.verdict(made(.zero, gravity: 9.79), factory: factory).text.contains("not one the ground has"))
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
