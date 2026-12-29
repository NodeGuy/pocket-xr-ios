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

        public init(leadMs: Int = 0, velocity: Velocity = .off, bias: Bool = false, steady: Bool = false) {
            self.leadMs = leadMs
            self.velocity = velocity
            self.bias = bias
            self.steady = steady
        }

        /// What the pose stream has always sent: each sample as it comes, its own stamp, no prediction, no extra fields.
        public static let baseline = Options()

        public static let leadRange = 0...40
        public static let leadStep = 5

        public var description: String {
            "lead \(leadMs) ms, velocity \(velocity), bias \(bias ? "on" : "off"), \(steady ? "steady 1 kHz" : "bursts")"
        }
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
    /// turned forward by the time the stamp really gives, so the two always agree. nil for a sample with no stamp.
    public static func pose(_ s: HeadSample, leadNs: UInt64, options: Options, stamper: inout Stamper) -> [UInt8]? {
        guard s.deviceNs != 0 else { return nil }
        let stamp = stamper.stamp(s.deviceNs &+ leadNs, device: s.deviceNs)
        let ahead = Double(Int64(bitPattern: stamp &- s.deviceNs)) / 1e9
        let q = predict(s.orientation, rate: s.rate, seconds: ahead)
        return HostRender.poseFrame(q, deviceNs: stamp, extras: extras(options, q: q, rate: s.rate, bias: s.bias))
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
