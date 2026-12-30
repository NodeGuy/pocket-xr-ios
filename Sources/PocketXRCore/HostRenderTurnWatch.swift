import Foundation

/// Build 24, a diagnostic for the host render test: the scene was seen to tilt (roll) by about 5 degrees on a quick head
/// turn and stay tilted. This watches the poses Pocket XR streams: for each quick turn, the roll of the pose before the
/// turn, as it ended, and two seconds after. The fusion's tilt follows gravity at 1/s, so about a seventh of an error
/// of its own is left after two seconds. The log can't tell a real roll of the head from an error, so the wearer holds
/// the head level and still after each turn: a roll that then reads the same before and after while the scene stays
/// tilted is not in the poses.
public struct TurnWatch: Sendable {
    /// A turn is quick from this speed, degrees a second.
    public static let quickDegS = 100.0
    /// It has ended under this speed.
    public static let calmDegS = 20.0
    /// The roll after a turn is read once the head has been calm this long, seconds.
    public static let settleS = 2.0
    /// No more lines than this in a run.
    public static let maxLines = 30

    private enum State: Sendable { case calm, turning, settling(since: Double) }
    private var state = State.calm
    private var calmRoll: Double?
    private var calmYaw: Double?
    private var startRoll = 0.0
    private var startYaw = 0.0
    private var startT = 0.0
    private var endRoll = 0.0
    private var endRollWanted = false
    private var peak = 0.0

    /// Quick turns begun, those measured (the head was calm for [settleS] after), and the largest change of roll
    /// across a measured one, degrees.
    public private(set) var begun = 0
    public private(set) var turns = 0
    public private(set) var largestChangeDeg = 0.0

    public init() {}

    /// The roll of [q], degrees: how far the head's right side points above the level, when [q] is the head against
    /// the level room (HeadFusion.recentreTilt times the sample's orientation; the orientation alone is against the
    /// recentre's own pitch, where a level head reads a roll that grows with its heading). The sign is the axes' own.
    public static func rollDeg(_ q: Quat) -> Double {
        let r = q.rotate(SIMD3(1, 0, 0))
        return asin(min(1.0, max(-1.0, r.y))) * 180 / .pi
    }

    /// The turn from heading [from] to [to], degrees, the shorter way round.
    static func turned(from: Double, to: Double) -> Double {
        var d = (to - from).truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 }
        if d < -180 { d += 360 }
        return d
    }

    /// A recentre turned the poses' heading (against the level room the roll is as it was): the heading before the
    /// next turn is read afresh.
    public mutating func headingMoved() {
        calmYaw = nil
    }

    /// One pose at [t] (seconds, any steady clock): the head against the level room [q] and its speed [degS]. A line
    /// for the log when a quick turn has ended and the head has been calm for [settleS], else nil.
    public mutating func add(_ q: Quat, degS: Double, t: Double) -> String? {
        let roll = Self.rollDeg(q)
        let yaw = q.yaw * 180 / .pi
        switch state {
        case .calm:
            if degS >= Self.quickDegS {
                begun += 1
                startRoll = calmRoll ?? roll
                startYaw = calmYaw ?? yaw
                startT = t
                peak = degS
                state = .turning
            } else if degS < Self.calmDegS {
                calmRoll = roll
                calmYaw = yaw
            }
            return nil
        case .turning:
            peak = max(peak, degS)
            if degS < Self.calmDegS {
                endRoll = roll
                endRollWanted = false
                state = .settling(since: t)
            }
            return nil
        case .settling(let since):
            if degS >= Self.quickDegS {
                // Another quick turn before the head was calm for long enough: one turn with the last.
                peak = max(peak, degS)
                state = .turning
                return nil
            }
            if degS >= Self.calmDegS {
                // Still moving: the calm starts again, and the turn ends at the next calm pose.
                state = .settling(since: t)
                endRollWanted = true
                return nil
            }
            if endRollWanted {
                endRoll = roll
                endRollWanted = false
            }
            guard t - since >= Self.settleS else { return nil }
            state = .calm
            calmRoll = roll
            calmYaw = yaw
            turns += 1
            let change = roll - startRoll
            largestChangeDeg = max(largestChangeDeg, abs(change))
            guard turns <= Self.maxLines else { return nil }
            return "quick turn \(turns): " + String(
                format: "peak %.0f deg/s, %.1f s until calm, heading turned %.0f deg; our pose's roll against the level %.1f deg "
                    + "before, %.1f as it ended, %.1f after %.0f s calm (changed by %.1f)",
                peak, since - startT, Self.turned(from: startYaw, to: yaw), startRoll, endRoll, roll, Self.settleS, change)
        }
    }

    /// The run's summary.
    public var summary: String {
        guard begun > 0 else { return "no quick turns (none reached \(Int(Self.quickDegS)) deg/s)" }
        let measured = turns == 0 ? "none measured (the head was never calm for \(Int(Self.settleS)) s after one)"
            : "\(turns) measured, " + String(format: "our pose's roll against the level changed by at most %.1f deg across one", largestChangeDeg)
        return "\(begun) quick turns begun; \(measured)"
    }
}

/// Build 24: the kinds of line the glasses' log holds. Only the lines GlassesNetLog.keeps go to Pocket XR's log; the
/// rest (the glasses' own head tracking among them) were never looked at. A line's kind is the line without its time
/// and thread and with every number replaced, so the first line of each kind can be shown and the kinds counted.
public struct LineKinds: Sendable {
    /// No more kinds than this are told apart; later ones count as "other".
    public static let maxKinds = 400

    private var counts = [String: Int]()
    public private(set) var lines = 0
    public private(set) var other = 0

    public init() {}

    private static let head = try! NSRegularExpression(pattern: "^\\[[^\\]]*\\] \\[\\d+\\] ")
    /// An address or a hash: 0x and hex digits, or eight or more hex digits in a row with a letter among them (digits
    /// alone are a number, below).
    private static let hex = try! NSRegularExpression(pattern: "\\b(0[xX][0-9a-fA-F]+|(?=[0-9]*[a-fA-F])[0-9a-fA-F]{8,})\\b")
    private static let number = try! NSRegularExpression(pattern: "-?\\d+(\\.\\d+)?")

    /// [line]'s kind: its leading "[time] [thread] " taken off, each number, address or hash made "#", at most 100
    /// characters.
    public static func kind(_ line: String) -> String {
        let bare = head.stringByReplacingMatches(in: line, range: NSRange(line.startIndex..., in: line), withTemplate: "")
        let noHex = hex.stringByReplacingMatches(in: bare, range: NSRange(bare.startIndex..., in: bare), withTemplate: "#")
        let plain = number.stringByReplacingMatches(in: noHex, range: NSRange(noHex.startIndex..., in: noHex), withTemplate: "#")
        return String(plain.prefix(100))
    }

    /// Counts [line]; true when it is the first of its kind.
    public mutating func add(_ line: String) -> Bool { add(kind: Self.kind(line)) }

    /// Counts a line of kind [k] (from [kind], worked out before any lock is taken); true when it is the first.
    public mutating func add(kind k: String) -> Bool {
        lines += 1
        if let n = counts[k] {
            counts[k] = n + 1
            return false
        }
        guard counts.count < Self.maxKinds else {
            other += 1
            return false
        }
        counts[k] = 1
        return true
    }

    public var kinds: Int { counts.count }

    /// The [top] most common kinds, "count x kind", most common first (ties by the kind's text, so the order is fixed).
    public func tally(top: Int) -> [String] {
        counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(max(0, top)).map { "\($0.value) x \($0.key)" }
    }
}
