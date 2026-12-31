import PocketXRCore
import UIKit

/// Build 43: the accelerometer check (Settings, Developer, "Accelerometer check"; PocketXRCore's AccelPoseFinder and
/// AccelCheck, docs/CALIBRATION.md): the wearer rests the glasses still in a dozen positions, and from the raw readings the
/// accelerometer's own offset is worked out and set beside the factory's (FactoryCalibration.accelBias), so the log says
/// whether the stream is already corrected, and in which sign the factory's offset would go in if not. Nothing the app
/// draws or tracks with changes by it.
///
/// Commands: none. It reads the sensor stream the head tracking already has (Probe.watchSamples) and the factory
/// calibration already read, and needs no control link.
///
/// Taps on the glasses are ignored while it runs (Probe.sampleWatch), as handling them would recentre the view.
///
/// It ends after 8 minutes, at 18 poses, on a second press, when the sensor stream stops, or when the app goes to the
/// background; each end gives the verdict on what it has, which with too few poses or a side missing is that there is none.
@MainActor
final class AccelCheckRun: ObservableObject {
    static let shared = AccelCheckRun()

    /// The longest it runs, s.
    private static let runS = 480.0

    @Published private(set) var running = false
    /// A short line for the phone: what the check needs next, then what it found.
    @Published private(set) var status = ""
    /// Why the button can't start the check now (shown under it, the button disabled), or nil.
    @Published private(set) var unavailable: String?

    private var feed: AccelFeed?
    private var startedAt = 0.0
    private var takenSaid = 0
    /// The positions the wearer was asked to take again (AccelCheck.ask).
    private var asked = Set<Int>()
    /// The factory calibration has been seen this run of the app, and its accelerometer offset. Kept from when it was seen,
    /// as unplugging the glasses' control link may take it away before the end.
    private var factoryRead = false
    private var factory: [Double]?
    /// One was read but not kept, as there was nothing in it the app uses.
    private var factoryDropped = false
    private var timer: Timer?
    private var observers = [NSObjectProtocol]()

    private init() {}

    /// Once, as the app starts: why the button can't start the check, kept up to date, and the check's own ticks.
    func setUp() {
        guard timer == nil else { return }
        observers.append(NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil,
                                                                queue: .main) { _ in
            MainActor.assumeIsolated { AccelCheckRun.shared.stop("Pocket XR went to the background") }
        })
        let t = Timer(timeInterval: 0.25, repeats: true) { _ in
            MainActor.assumeIsolated { AccelCheckRun.shared.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// The button: starts the check, or finishes it while it runs.
    func press() {
        if running { stop("the button was pressed again") } else { start() }
    }

    /// Why the check can't start now, or nil.
    private func refusal() -> String? {
        Probe.shared.streamReporting ? nil : L("Needs the glasses' head tracking (plug them in)")
    }

    private func start() {
        if let why = refusal() {
            AppLog.line("accel check: not started: \(why)")
            status = String(format: L("Not started: %@"), why)
            return
        }
        running = true
        unavailable = nil
        takenSaid = 0
        asked = []
        factoryRead = false
        factory = nil
        factoryDropped = false
        let now = ProcessInfo.processInfo.systemUptime
        startedAt = now
        AppLog.line("accel check: start: up to \(Int(Self.runS)) s or \(AccelPoseFinder.posesMax) poses. Nothing is sent to the glasses: it only listens to "
                    + "their sensor stream. A pose is \(Int(AccelPoseFinder.holdS)) s of stillness on a side at least \(Int(AccelPoseFinder.apartDeg)) deg from the others "
                    + "(nearer, it replaces that one); a verdict takes \(AccelCheck.posesForVerdict) with every side among them; raw sensor axes throughout")
        if TapReader.shared.enabled { AppLog.line("accel check: taps on the glasses are ignored while it runs") }
        let f = AccelFeed(now: now)
        feed = f
        Probe.shared.watchSamples { samples, sinceOpenS in f.take(samples, sinceOpenS: sinceOpenS) }
        lookForFactory()
        tick()
    }

    private func tick() {
        if !running {
            let why = refusal()
            if why != unavailable { unavailable = why }
            return
        }
        guard let feed else { return }
        // The glasses' screen may go off once they are taken off, and with it what keeps the phone awake (Glasses.swift).
        if !UIApplication.shared.isIdleTimerDisabled { UIApplication.shared.isIdleTimerDisabled = true }
        lookForFactory()
        let r = feed.report()
        sayNew(r)
        let now = ProcessInfo.processInfo.systemUptime
        if r.poses.count >= AccelPoseFinder.posesMax { stop("\(AccelPoseFinder.posesMax) poses taken"); return }
        if now - startedAt >= Self.runS { stop("the \(Int(Self.runS)) s ended"); return }
        if now - r.lastAt >= Probe.silentS { stop("the sensor stream stopped"); return }
        let line = statusLine(r)
        if line != status { status = line }
    }

    private func lookForFactory() {
        guard !factoryRead else { return }
        if GlassesControl.shared.factoryCalibrationDropped { factoryDropped = true }
        guard let cal = GlassesControl.shared.factoryCalibration else { return }
        factoryRead = true
        factory = cal.accelBias
    }

    /// Each pose not logged yet: its line, and a tap from the phone, as the wearer's eyes are on the glasses.
    private func sayNew(_ r: AccelFeed.Report) {
        guard r.taken.count > takenSaid else { return }
        for t in r.taken[takenSaid...] {
            AppLog.line("accel check: " + AccelCheck.poseLine(t.pose, number: t.what.number)
                        + (t.what.again ? " (taken again: it replaces the earlier one)" : "")
                        + String(format: "; %.1f s after the sensor stream opened", t.atS))
        }
        takenSaid = r.taken.count
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    /// The sensor's axes in use, for the names of the glasses' sides.
    private var axes: HeadFusion.Axes { Probe.shared.snapshot.axesOne ? .one : .aura }

    /// What it needs next, the sides still missing, and the offset so far once there is one.
    private func statusLine(_ r: AccelFeed.Report) -> String {
        let count = r.poses.count
        var lines = [String]()
        switch r.state {
        case .moving:
            lines.append(String(format: L("%ld positions taken. Rest the glasses still for 3 seconds in a new one"), count))
        case .still(let s):
            lines.append(String(format: L("%ld positions taken. Still for %.0f s; leave them"), count, s.rounded(.down)))
        case .resting(let n):
            let again = r.taken.last?.what.again ?? false
            lines.append(String(format: again ? L("Position %ld taken again, in place of the earlier one. Turn the glasses to a new one and rest them still")
                                : L("Position %ld taken. Turn the glasses to a new one and rest them still"), n))
        case .full:
            lines.append(String(format: L("Position %ld taken"), count))
        }
        let missing = AccelCheck.missing(r.poses)
        let axes = self.axes
        let fit = AccelCheck.fit(r.poses)
        let verdict = fit.map { AccelCheck.verdict($0, factory: factory, axes: axes) }
        var ask: (pose: Int, hangs: Bool)?
        if let fit, let verdict { ask = AccelCheck.ask(fit, verdict, asked: asked, again: r.again) }
        if let n = ask?.pose { asked.insert(n) }
        if !missing.isEmpty {
            lines.append(String(format: L("Still needed: %@"), missing.map { L($0.name(axes)) }.joined(separator: ", ")))
        } else if count < AccelCheck.posesForVerdict {
            lines.append(String(format: L("All six sides are in. Still needed: %ld more, leaning in between"), AccelCheck.posesForVerdict - count))
        } else if ask?.hangs != true {
            // Which position to take again says it better.
            lines.append(enough(count, verdict))
        }
        if let fit {
            lines.append(String(format: fit.enough ? L("Offset: %@ m/s²") : L("Offset so far, not an answer yet: %@ m/s²"), AccelCheck.show(fit.offset)))
            if let ask, r.poses.indices.contains(ask.pose - 1) {
                lines.append(String(format: ask.hangs ? L("The answer hangs on position %ld (%@): rest the glasses that way again")
                                        : L("Position %ld (%@) fits worst; rest the glasses that way again to retake it"),
                                    ask.pose, L(AccelCheck.place(r.poses[ask.pose - 1], axes))))
            }
        }
        return lines.joined(separator: "\n")
    }

    /// Whether to finish now, with every side in and as many poses as a verdict takes: by what the verdict would be.
    private func enough(_ count: Int, _ verdict: AccelCheck.Verdict?) -> String {
        let kind = verdict?.kind
        if kind == .noFactoryValue {
            return factoryRead ? L("The glasses' factory calibration has no usable offset, so this run only measures theirs. Finish when you like")
                : factoryDropped ? L("The glasses' factory calibration was read but not kept, so this run only measures the offset. Finish when you like")
                : L("The glasses' factory calibration hasn't been read yet, so this run would only measure the offset. Finish when you like")
        }
        if let verdict, !verdict.moreMayHelp {
            return L("The factory's offset is too small for a sure answer, and more positions won't change that: finish the check")
        }
        guard let kind, kind != .notEnough, kind != .tooUncertain else {
            // Too uncertain with this many: likely the sensor's axes, which the log's fuller fit shows.
            return kind == .tooUncertain && count >= AccelCheck.posesEnough
                ? L("Not sure yet, and more positions may not change that: finishing is fine, the log will be read")
                : L("Not sure yet: more positions, unlike the others, would help")
        }
        return count < AccelCheck.posesAdvised
            ? String(format: L("Enough to finish; %ld more would make it surer"), AccelCheck.posesAdvised - count)
            : L("Enough: finish the check")
    }

    /// Ends the check for [why], with the fit and the verdict on the poses taken.
    private func stop(_ why: String) {
        guard running else { return }
        Probe.shared.watchSamples(nil)
        // What it saw before the check is minutes old.
        TapReader.shared.restart()
        lookForFactory()
        let poses: [AccelPose]
        if let r = feed?.report() {
            sayNew(r)
            poses = r.poses
        } else {
            poses = []
        }
        feed = nil
        running = false
        KeepAwake.settle()
        AppLog.line("accel check: ended: \(why); \(poses.count) poses")
        if !factoryRead {
            AppLog.line("accel check: no factory offset to compare with: the glasses' factory calibration "
                        + (factoryDropped ? "was read, but not kept, as it had neither a gyro matrix nor a display orientation" : "wasn't read this run"))
        } else if let b = factory, b.count == 3 {
            AppLog.line("accel check: compared with the factory's accel_bias \(AccelCheck.show(SIMD3(b[0], b[1], b[2]))) m/s2")
        } else {
            AppLog.line("accel check: the glasses' factory calibration has no believable accel_bias to compare with")
        }
        if let line = AccelCheck.fullerLine(poses) { AppLog.line("accel check: " + line) }
        let axes = self.axes
        let missing = AccelCheck.missing(poses)
        guard let fit = AccelCheck.fit(poses) else {
            AppLog.line("accel check: no fit: \(AccelCheck.refusal(poses) ?? "no reason known")"
                        + (missing.isEmpty ? "" : "; no position with the glasses \(AccelCheck.sides(missing, axes))"))
            status = missing.isEmpty
                ? String(format: L("Ended with %ld positions, not enough for an answer. Run it again with %ld"), poses.count, AccelCheck.posesAdvised)
                : String(format: L("Ended with %ld positions, not enough for an answer. Run it again with %ld. Missing: %@"), poses.count,
                         AccelCheck.posesAdvised, missing.map { L($0.name(axes)) }.joined(separator: ", "))
            return
        }
        let verdict = AccelCheck.verdict(fit, factory: factory, axes: axes)
        AppLog.line("accel check: " + verdict.text)
        status = String(format: L("Done: %ld positions. %@. Send the report."), poses.count, L(verdict.headline))
    }
}

/// The pose finder on the sensor stream's thread, read from the main thread. A read's samples (a handful) go in under one
/// lock, held for microseconds.
private final class AccelFeed: @unchecked Sendable {
    struct Taken: Sendable {
        var what: AccelPoseFinder.Taken
        var pose: AccelPose
        /// Seconds since the sensor stream opened.
        var atS: Double
    }

    struct Report: Sendable {
        var poses: [AccelPose]
        /// Every pose taken, replacements too, in turn.
        var taken: [Taken]
        var state: AccelPoseFinder.State
        /// When samples last came, host seconds.
        var lastAt: Double
        /// The numbers of the poses taken again so far.
        var again: Set<Int> { Set(taken.filter { $0.what.again }.map { $0.what.number }) }
    }

    private let lock = NSLock()
    // All below with the lock held.
    private var finder = AccelPoseFinder()
    private var taken = [Taken]()
    private var lastAt: Double

    init(now: Double) { lastAt = now }

    func take(_ samples: [ImuSample], sinceOpenS: Double) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock(); defer { lock.unlock() }
        lastAt = now
        for s in samples {
            guard let t = finder.add(s) else { continue }
            taken.append(Taken(what: t, pose: finder.poses[t.number - 1], atS: sinceOpenS))
        }
    }

    func report() -> Report {
        lock.lock(); defer { lock.unlock() }
        return Report(poses: finder.poses, taken: taken, state: finder.state, lastAt: lastAt)
    }
}
