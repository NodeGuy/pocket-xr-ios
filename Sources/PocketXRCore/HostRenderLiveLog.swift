import Foundation

/// Build 35: the glasses' own log while "Glasses hold the Space" runs (GlassesNetLog, turned on as the test turns it on),
/// filtered down to what explains a flash, so hours of running can't fill Pocket XR's log (its first 120 lines and a
/// ring of the last 400). Build 34's live run on the 1S held 350 s with every pose and frame info delivered, and the
/// wearer still saw a few flashes; this is to see what the glasses did then.
///
///   - `scene_mode changed`: always logged with its time (up to sceneChangesPerMinute a minute, a hard cap).
///   - Frames not shown (`use padding color reason`): counted; the first paddingPerMinute a minute logged.
///   - Leaving or entering host render (`Switch perception`, `StopDpRender`, `StartDpRender`, `DpRender Stopped`,
///     `SetSceneMode`, `SetGlassesSceneMode`, `PerceptionRecenter`) and a frame's record or details refused (`Warp
///     error`, `Wrong magic`, `Failed to deserialize`, `Failed to get metadata`, `frame_id inconsistent`, `meta data too
///     close`, `not shown reason`): counted; the first eventsPerMinute a minute logged with their text.
///   - Past those, one line a minute of how many more came, by kind.
///   - Build 36, a burst window: after a `scene_mode changed` or a `Switch perception` line, every event (all kinds,
///     padding included) is logged with its time for the next burstS, up to burstCap lines a window; each such line
///     moves the window's end on. Build 35's drop at 44.4 s came with 26 more events that minute whose times the budget
///     hid; the window shows the whole sequence.
///   - The compositor's status line (`space:… scene:… percep:… fps:…_… src/…`): only when its scene, tracker, display
///     rate (nominal, nominalHz) or src size changes from the last one logged (not the frames coming in, which jitter),
///     and once every statusEveryS anyway.
///   - The error counts (`not_shown/skip/addr_mismatch/pose_error/metadata_size_error`): only when one changes, as the
///     increase since the last line logged, with the time into the run; at most one line every countsEveryS (the rest
///     add up into the next).
///   - `dpu0 fps`: only when it changes by more than 1.
///   - Everything else: dropped.
///
/// The display rate measured goes to the line under the switch, snapped to the nominal rates (nominalHz) and only from
/// lines that say host render runs: a status line with scene 1 or tracker 100, a brightness line with tracker 100, and
/// `dpu0 fps` once such a status line has come this run (the glasses' own rate in the moment before the poses start is
/// not host render's). Pure: the app feeds it lines and the time (host seconds) and logs what it returns.
public struct HostRenderLiveLog: Sendable {
    public static let eventsPerMinute = 5
    public static let paddingPerMinute = 5
    public static let sceneChangesPerMinute = 30
    public static let burstS = 20.0
    public static let burstCap = 60
    /// Build 36, review: all burst windows together log at most this many lines in each burstPeriodS, so glasses that
    /// flash every few seconds can't fill the app's log ring in minutes; past it the per-minute budgets apply.
    public static let burstBudget = 300
    public static let burstPeriodS = 600.0
    /// The display rates the glasses run at; a reading within nominalSlack of one is that one.
    public static let nominalRates = [60, 72, 90, 120]
    static let nominalSlack = 3.0
    public static let statusEveryS = 300.0
    public static let countsEveryS = 20.0
    /// Status lines logged for a change, at most this many a minute (a flapping one shows at its next change after).
    public static let statusChangesPerMinute = 6

    /// The display rate the glasses' own log gave last, Hz; nil before any.
    public private(set) var hz: Int?

    /// Since the last takeStats: the glasses leaving host render (scene mode 1 to 0, outside the run's own end), frames
    /// they showed the padding colour for, and the increase of their error counts.
    public struct Stats: Equatable, Sendable {
        public var drops = 0
        public var padding = 0
        public var errors = HostRenderTestPlan.Counts()
        public init() {}
        public var errorTotal: Int { HostRenderLiveLog.total(errors) }
        public var line: String {
            "glasses log: \(drops) drops, \(padding) frames in padding colour, error counts up \(errorTotal)"
                + (errorTotal > 0 ? " (\(errors.line))" : "")
        }
    }

    private let start: Double
    private var stats = Stats()
    private var minuteAt: Double
    private var eventsInMinute = 0
    private var paddingInMinute = 0
    private var scenesInMinute = 0
    private var moreInMinute = [String: Int]()
    /// The status line last logged, as compared: scene, tracker, nominal display rate, src size.
    private var lastStatus: StatusKey?
    /// A status line saying host render runs (scene 1 or tracker 100) has come this run: dpu0 fps counts from then.
    private var hostRenderSeen = false
    private var countsResetSaid = false
    /// The burst window: open until this host time, and the lines logged in it.
    private var burstUntil = -Double.infinity
    private var burstLines = 0
    private var burstPeriodAt = -Double.infinity
    private var burstPeriodLines = 0
    private var burstCappedSaid = false
    private var statusAt = -Double.infinity
    private var statusMinuteAt: Double
    private var statusInMinute = 0
    /// The error counts last logged (the increase is from these), and the newest seen.
    private var countsLogged: HostRenderTestPlan.Counts?
    private var countsAt = -Double.infinity
    private var countsNewest: HostRenderTestPlan.Counts?
    private var countsAtStats: HostRenderTestPlan.Counts?
    private var dpuLogged: Double?

    /// A run's log, starting at host time [start].
    public init(start: Double) {
        self.start = start
        minuteAt = start
        statusMinuteAt = start
    }

    private struct StatusKey: Equatable, Sendable {
        var scene: Int?
        var percep: Int?
        var hz: Int?
        var src: String?
    }

    /// Which limit a kind of event is under.
    enum Budget: Sendable { case scene, padding, other }

    /// The kinds of line that mean leaving or entering host render, a frame not shown or its record refused, as the
    /// log names them (lowercased), the name counted under, and the limit; the first that matches is taken.
    static let events: [(String, String, Budget)] = [
        ("scene_mode changed", "scene mode changed", .scene),
        ("use padding color reason", "padding colour", .padding),
        ("switch perception", "perception switched", .other), ("stopdprender", "StopDpRender", .other),
        ("startdprender", "StartDpRender", .other), ("dprender stopped", "DpRender stopped", .other),
        ("setglassesscenemode", "SetGlassesSceneMode", .other), ("setscenemode", "SetSceneMode", .other),
        ("perceptionrecenter", "PerceptionRecenter", .other), ("warp error", "Warp error", .other),
        ("wrong magic", "Wrong magic", .other), ("failed to deserialize", "Failed to deserialize", .other),
        ("failed to get metadata", "Failed to get metadata", .other), ("frame_id inconsistent", "frame_id inconsistent", .other),
        ("meta data too close", "meta data too close", .other), ("not shown reason", "not shown reason", .other),
    ]

    /// A display rate reading snapped to the rate the glasses run at (60, 72, 90 or 120 within 3: 119.4 and 59.94 are
    /// 120 and 60), else rounded; nil if it is no rate.
    public static func nominalHz(_ f: Double) -> Int? {
        guard f.isFinite, f > 0, f <= 1000 else { return nil }
        if let n = nominalRates.min(by: { abs(Double($0) - f) < abs(Double($1) - f) }), abs(Double(n) - f) <= nominalSlack {
            return n
        }
        return Int(f.rounded())
    }

    static let dpuRe = try! NSRegularExpression(pattern: "dpu0 fps:\\s*([0-9]+(?:\\.[0-9]+)?)")

    /// The `dpu0 fps` value in [line], else nil.
    public static func dpuFps(_ line: String) -> Double? {
        guard let m = dpuRe.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)), m.numberOfRanges > 1,
              let r = Range(m.range(at: 1), in: line) else { return nil }
        return Double(line[r])
    }

    /// One kept line of the glasses' log at host time [now]; [counting]: the run holds (a scene mode 1 to 0 is the
    /// glasses' own, not the run's end). The lines to log, without a prefix.
    public mutating func take(_ line: String, now: Double, counting: Bool = true) -> [String] {
        var out = flush(now: now)
        let lower = line.lowercased()
        if let event = Self.events.first(where: { lower.contains($0.0) }) {
            if event.2 == .padding { stats.padding += 1 }
            if HostRenderTestPlan.sceneChangeFrom(line) == 1, HostRenderTestPlan.sceneChange(line) == 0, counting {
                stats.drops += 1
            }
            // A drop or a switch of tracker opens (or moves on) the burst window; a new window counts afresh.
            let trigger = event.2 == .scene || event.1 == "perception switched"
            if trigger {
                if now >= burstUntil { burstLines = 0 }
                burstUntil = now + Self.burstS
            }
            if now - burstPeriodAt >= Self.burstPeriodS {
                burstPeriodAt = now
                burstPeriodLines = 0
                burstCappedSaid = false
            }
            if now < burstUntil, burstLines < Self.burstCap, burstPeriodLines >= Self.burstBudget, !burstCappedSaid {
                burstCappedSaid = true
                out.append(String(format: "glasses (%.1f s): bursts capped at %d lines in %.0f min; the per-minute counts go on",
                                  now - start, Self.burstBudget, Self.burstPeriodS / 60))
            }
            if now < burstUntil, burstLines < Self.burstCap, burstPeriodLines < Self.burstBudget {
                burstLines += 1
                burstPeriodLines += 1
                out.append(String(format: "glasses (%.1f s): ", now - start) + String(line.suffix(200)))
                return out
            }
            let shown: Bool
            switch event.2 {
            case .scene:
                shown = scenesInMinute < Self.sceneChangesPerMinute
                if shown { scenesInMinute += 1 }
            case .padding:
                shown = paddingInMinute < Self.paddingPerMinute
                if shown { paddingInMinute += 1 }
            case .other:
                shown = eventsInMinute < Self.eventsPerMinute
                if shown { eventsInMinute += 1 }
            }
            if shown {
                out.append(String(format: "glasses (%.1f s): ", now - start) + String(line.suffix(200)))
            } else {
                moreInMinute[event.1, default: 0] += 1
            }
            return out
        }
        if let st = HostRenderTestPlan.status(line) {
            let rate = HostRenderTestPlan.displayHz(fps: st.fps).flatMap { Self.nominalHz(Double($0)) }
            // Only a status that says host render runs gives its rate (and lets dpu0 fps count from now).
            if st.scene == 1 || st.percep == 100 {
                hostRenderSeen = true
                if let rate { hz = rate }
            }
            if now - statusMinuteAt >= 60 { statusMinuteAt = now; statusInMinute = 0 }
            // Compared without the frames coming in (the fps pair's first number), which jitter 58 to 60.
            let key = StatusKey(scene: st.scene, percep: st.percep, hz: rate, src: st.src)
            let changed = lastStatus.map { $0 != key } ?? true
            if (changed && statusInMinute < Self.statusChangesPerMinute) || now - statusAt >= Self.statusEveryS {
                if changed { statusInMinute += 1 }
                lastStatus = key
                statusAt = now
                let display = rate.map { " (display \($0) Hz)" } ?? ""
                out.append("glasses status: scene \(Self.show(st.scene)), percep \(Self.show(st.percep)), fps \(st.fps ?? "?")\(display), "
                           + "src \(st.src ?? "not given")" + (changed ? "" : " (unchanged)"))
            }
            return out
        }
        if let c = HostRenderTestPlan.counts(line) {
            if countsAtStats == nil { countsAtStats = c }
            countsNewest = c
            guard let logged = countsLogged else {
                // The first: counted since the glasses started, so only the base the increases are taken from.
                countsLogged = c
                return out
            }
            guard c != logged else { return out }
            let up = c.since(logged)
            if Self.total(up) == 0 {
                // The counts went down (the glasses' counters started again): the base moves, nothing rose.
                countsLogged = c
                if !countsResetSaid {
                    countsResetSaid = true
                    out.append(String(format: "glasses error counts reset at %.1f s", now - start))
                }
                return out
            }
            if now - countsAt >= Self.countsEveryS {
                countsLogged = c
                countsAt = now
                out.append(String(format: "glasses error counts up at %.1f s: ", now - start) + up.line)
            }
            return out
        }
        if let f = Self.dpuFps(line) {
            // The display's own rate, once host render is seen to run this run.
            if hostRenderSeen, let n = Self.nominalHz(f) { hz = n }
            if dpuLogged.map({ abs($0 - f) > 1 }) ?? true {
                let was = dpuLogged.map { String(format: " (was %.1f)", $0) } ?? ""
                dpuLogged = f
                out.append(String(format: "glasses dpu0 fps %.1f", f) + was)
            }
            return out
        }
        // A brightness line: its rate only for host render's tracker (100).
        if let r = HostRenderTestPlan.displayRate(line), r.perception == 100, let n = Self.nominalHz(Double(r.hz)) { hz = n }
        return out
    }

    static func total(_ c: HostRenderTestPlan.Counts) -> Int {
        c.notShown + c.skip + c.addrMismatch + c.poseError + c.metadataSize
    }

    /// The minute's count of events not shown, once the minute is over (also from the app's own tick, with no line).
    public mutating func flush(now: Double) -> [String] {
        guard now - minuteAt >= 60 else { return [] }
        var out = [String]()
        if !moreInMinute.isEmpty {
            let kinds = moreInMinute.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key)" }.joined(separator: ", ")
            out.append(String(format: "glasses: %ld more host render events in the minute to %.0f s (%@)",
                              moreInMinute.values.reduce(0, +), now - start, kinds))
        }
        minuteAt = now
        eventsInMinute = 0
        paddingInMinute = 0
        scenesInMinute = 0
        moreInMinute = [:]
        return out
    }

    /// Drops since the last takeStats (the stats line goes out early for one).
    public var dropsPending: Int { stats.drops }

    /// Something since the last takeStats: a drop, a frame in padding colour or an error count risen.
    public var anyPending: Bool {
        if stats.drops > 0 || stats.padding > 0 { return true }
        if let base = countsAtStats, let newest = countsNewest { return Self.total(newest.since(base)) > 0 }
        return false
    }

    /// The drops, padding colour frames and error count increase since the last take.
    public mutating func takeStats() -> Stats {
        var s = stats
        if let base = countsAtStats, let newest = countsNewest { s.errors = newest.since(base) }
        countsAtStats = countsNewest
        stats = Stats()
        return s
    }

    static func show(_ v: Int?) -> String { v.map { "\($0)" } ?? "?" }
}
