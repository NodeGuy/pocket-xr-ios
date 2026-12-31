import PocketXRCore
import UIKit

/// Build 43: the accelerometer check (Settings, Developer, "Accelerometer check"; PocketXRCore's AccelPoseFinder and
/// AccelCheck, docs/CALIBRATION.md): the wearer rests the glasses still on several sides, and from the raw readings the
/// accelerometer's own offset is worked out and set beside the factory's (FactoryCalibration.accelBias), so the log says
/// whether the stream is already corrected, and in which sign the factory's offset would go in if not. Nothing the app
/// draws or tracks with changes by it.
///
/// Commands: none. It reads the sensor stream the head tracking already has (Probe.watchSamples) and the factory
/// calibration already read, and needs no control link.
///
/// It ends after 3 minutes, at 12 poses, on a second press, when the sensor stream stops, or when the app goes to the
/// background; each end gives the verdict on what it has.
@MainActor
final class AccelCheckRun: ObservableObject {
    static let shared = AccelCheckRun()

    /// The longest it runs, s.
    private static let runS = 180.0

    @Published private(set) var running = false
    /// A short line for the phone: what the check needs next, then what it found.
    @Published private(set) var status = ""
    /// Why the button can't start the check now (shown under it, the button disabled), or nil.
    @Published private(set) var unavailable: String?

    private var feed: AccelFeed?
    private var startedAt = 0.0
    private var posesSaid = 0
    /// The factory calibration has been seen this run of the app, and its accelerometer offset. Kept from when it was seen,
    /// as unplugging the glasses' control link may take it away before the end.
    private var factoryRead = false
    private var factory: [Double]?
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
        posesSaid = 0
        factoryRead = false
        factory = nil
        let now = ProcessInfo.processInfo.systemUptime
        startedAt = now
        AppLog.line("accel check: start: up to \(Int(Self.runS)) s or \(AccelPoseFinder.posesMax) poses. Nothing is sent to the glasses: it only listens to "
                    + "their sensor stream. A pose is \(Int(AccelPoseFinder.holdS)) s of stillness on a side at least \(Int(AccelPoseFinder.apartDeg)) deg from the others; "
                    + "raw sensor axes throughout")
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
        guard !factoryRead, let cal = GlassesControl.shared.factoryCalibration else { return }
        factoryRead = true
        factory = cal.accelBias
    }

    /// Each pose not logged yet: its line, and a tap from the phone, as the wearer's eyes are on the glasses.
    private func sayNew(_ r: AccelFeed.Report) {
        guard r.poses.count > posesSaid else { return }
        for i in posesSaid..<r.poses.count {
            AppLog.line("accel check: " + AccelCheck.poseLine(r.poses[i], number: i + 1)
                        + String(format: "; %.1f s after the sensor stream opened", r.takenAtS[i]))
        }
        posesSaid = r.poses.count
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    /// What it needs next, and the offset so far once there is one.
    private func statusLine(_ r: AccelFeed.Report) -> String {
        let count = r.poses.count
        var line: String
        switch r.state {
        case .moving:
            line = String(format: L("%ld poses taken. Rest the glasses still for 3 seconds on a side not used yet"), count)
        case .still(let s):
            line = String(format: L("%ld poses taken. Still for %.0f s; leave them"), count, s.rounded(.down))
        case .sameSide(let n):
            line = n == count ? String(format: L("Pose %ld taken. Turn the glasses to a new side and rest them still"), n)
                : String(format: L("This side is pose %ld already. Turn the glasses to a new side and rest them still"), n)
        case .full:
            line = String(format: L("Pose %ld taken"), count)
        }
        if let fit = AccelCheck.fit(r.poses) {
            line += "\n" + String(format: L("Offset so far: %@ m/s²"), AccelCheck.show(fit.offset))
        } else if count >= AccelCheck.posesMin {
            line += "\n" + L("The sides so far are too alike to work it out: rest them on an end too")
        }
        return line
    }

    /// Ends the check for [why], with the fit and the verdict on the poses taken.
    private func stop(_ why: String) {
        guard running else { return }
        Probe.shared.watchSamples(nil)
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
        // As Pocket mode leaves it: the glasses keep the phone awake while they are its screen.
        UIApplication.shared.isIdleTimerDisabled = SpaceController.shared.onGlasses
        AppLog.line("accel check: ended: \(why); \(poses.count) poses")
        if !factoryRead {
            AppLog.line("accel check: the glasses' factory calibration wasn't read this run, so there is no factory offset to compare with")
        } else if let b = factory, b.count == 3 {
            AppLog.line("accel check: compared with the factory's accel_bias \(AccelCheck.show(SIMD3(b[0], b[1], b[2]))) m/s2")
        } else {
            AppLog.line("accel check: the glasses' factory calibration has no believable accel_bias to compare with")
        }
        guard let fit = AccelCheck.fit(poses) else {
            let reason = AccelCheck.refusal(poses) ?? "no fit"
            AppLog.line("accel check: no fit: \(reason)")
            status = String(format: L("Ended with %ld poses, too few or too alike to work out the offset. Run it again with at least six sides, the ends too"), poses.count)
            return
        }
        let verdict = AccelCheck.verdict(fit, factory: factory)
        AppLog.line("accel check: " + verdict.text)
        status = String(format: L("Done: %ld poses. %@. Send the report."), poses.count, L(verdict.headline))
    }
}

/// The pose finder on the sensor stream's thread, read from the main thread. A read's samples (a handful) go in under one
/// lock, held for microseconds.
private final class AccelFeed: @unchecked Sendable {
    struct Report: Sendable {
        var poses: [AccelPose]
        /// When each was taken, seconds since the sensor stream opened.
        var takenAtS: [Double]
        var state: AccelPoseFinder.State
        /// When samples last came, host seconds.
        var lastAt: Double
    }

    private let lock = NSLock()
    // All below with the lock held.
    private var finder = AccelPoseFinder()
    private var takenAtS = [Double]()
    private var lastAt: Double

    init(now: Double) { lastAt = now }

    func take(_ samples: [ImuSample], sinceOpenS: Double) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock(); defer { lock.unlock() }
        lastAt = now
        for s in samples where finder.add(s) { takenAtS.append(sinceOpenS) }
    }

    func report() -> Report {
        lock.lock(); defer { lock.unlock() }
        return Report(poses: finder.poses, takenAtS: takenAtS, state: finder.state, lastAt: lastAt)
    }
}
