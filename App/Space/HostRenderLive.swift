import PocketXRCore
import UIKit

/// "Glasses hold the Space" (build 34; Settings, The Space): host render as a mode of the app, with exactly the recipe
/// the host render test proved (PoseTiming.Options.proven, run by HostRenderEngine; docs/HOST-RENDER.md's summary):
///
///   1. 3D side by side, 3840x1080, as the Space always asks for it (SpaceStereo, GlassesControl.apply): nothing of its
///      own, it waits for the screen to come up so.
///   2. Spatial Anchor is the user's, set in the glasses' menu (their panels then run at 120 Hz), never set. Scene mode
///      1 is never sent (it gives 90 Hz, which flashes).
///   3. The head's poses at 1 kHz on their own connection (HostRenderLink), glasses mode LSR (205), no lead. The poses
///      alone start host render. Build 35: no wait for the control link's age (the test waits 30 s, Android's guard
///      against scene mode 1 reaching glasses up under 30 s; this never sends scene mode 1).
///   4. Each frame drawn from the newest pose, frame info (102) before it, the small record in the left eye's top rows;
///      the roll by the glasses' warp.
///   5. The tilt held in a quick turn and levelled gently, only while the poses go.
///   6. The end: the fixed record back with frames straight ahead, scene mode 0 (10281 empty), then the record off and
///      the poses stopped.
///
/// It runs whenever HostRenderLivePlan's conditions hold, with no time limit, and starts again by itself when they come
/// back. A settings job that reaches the glasses' settings thread while it runs is held there until host render has
/// ended (SettingsControl.onHeldJob), then runs, and host render starts again after it. If the glasses leave host
/// render on their own they go back in by themselves while the poses flow (the test's experience): nothing is sent to
/// bring them back. Build 35: the glasses' own log is on for each run, as the test turns it on, filtered down to what
/// explains a flash (HostRenderLiveLog), and the line under the switch gives their own display rate from it.
///
/// Commands, all of them ones the test sends: reads of 10273, 10404 and 10277 as a run starts (TestStep.liveStart);
/// reads of 10404, 10277 and 10421 every 3 s while the switch is on (SettingsControl.setWatch: Ultrawide turned on in
/// the glasses' menu ends a run); the glasses' log on as the test turns it on (TestStep.netLogOn: reads of their picture's
/// size and distance and of 10078, then 10280 = 1), and off after scene mode 0 (10280 empty); LSR (205 in device message
/// 11000) as the poses' connection opens and again once they arrive; the poses and frame info (11000) on that
/// connection; scene mode 0 (10281, empty) at the end.
///
/// Review, build 34: three starts in a row that don't come up and it stops trying until the switch is turned off and on,
/// a new control link or the screen comes back (HostRenderLivePlan.maxFailedStarts). With the switch on and the glasses
/// in Spatial Anchor, the Space is drawn head fixed whenever host render isn't running (SpaceController.anchorHeld),
/// since the glasses hold the picture themselves then. Build 36: Anchor is the space mode (10421) reading 0, found in
/// build 35 (HostRenderLivePlan.anchorHoldsPicture); each start logs it.
@MainActor
final class HostRenderLive: ObservableObject {
    static let shared = HostRenderLive()

    /// The line under the switch in Settings; empty with the switch off.
    @Published private(set) var status = ""

    private var machine = HostRenderLivePlan.Machine()
    private var engine: HostRenderEngine { HostRenderEngine.shared }
    private var foreground = true
    private var timer: Timer?
    private var observers = [NSObjectProtocol]()
    /// A run is under way: its start, its hold or its end.
    private var session = false
    /// A run is under way (for the test, which ends it first).
    var busy: Bool { session }
    /// Why the run under way ends; nil while it goes on.
    private var stopWhy: String?
    /// Those waiting for the run under way to have ended (stopForTest).
    private var waiters = [CheckedContinuation<Void, Never>]()
    /// What the log last said about why it doesn't run (once per kind, not each second of a countdown).
    private var blockSaid: String?
    /// When the run under way began to hold the Space (host seconds), for the line as it ends.
    private var heldSince: Double?
    /// The settings thread's number for the run under way (SettingsControl.beginLive); nil before it has one.
    private var liveRun: Int?
    /// It stopped trying (HostRenderLivePlan.maxFailedStarts), said once.
    private var gaveUpSaid = false
    /// The run's filter of the glasses' own log (build 35); nil while no run has it on.
    private var glassesLog: HostRenderLiveLog?
    /// The display rate the glasses' log last gave this run, and whether it was said yet.
    private var hzSaid: Int?

    private init() {}

    /// Once, as the app starts: watches the app going to and from the background and the glasses' screen changing, and
    /// checks the conditions four times a second.
    func setUp() {
        guard timer == nil else { return }
        foreground = UIApplication.shared.applicationState != .background
        observers.append(NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil,
                                                                queue: .main) { _ in
            MainActor.assumeIsolated { HostRenderLive.shared.wentToBackground() }
        })
        observers.append(NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil,
                                                                queue: .main) { _ in
            MainActor.assumeIsolated {
                HostRenderLive.shared.foreground = true
                HostRenderLive.shared.update()
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: UIScreen.modeDidChangeNotification, object: nil,
                                                                queue: .main) { _ in
            MainActor.assumeIsolated { HostRenderLive.shared.update() }
        })
        // In the common modes, so it keeps going while a list on the phone scrolls.
        let t = Timer(timeInterval: 0.25, repeats: true) { _ in
            MainActor.assumeIsolated { HostRenderLive.shared.update() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    // MARK: Deciding

    /// What the app sees now (HostRenderLivePlan.Conditions).
    private func conditions() -> HostRenderLivePlan.Conditions {
        let space = SpaceController.shared
        let glasses = GlassesControl.shared
        let probe = Probe.shared.snapshot
        var c = HostRenderLivePlan.Conditions()
        c.switchOn = space.tracking.hostRender
        c.testRunning = HostRenderTest.shared.running
        // Build 39: paused while the field of view check runs (it needs the glasses' own picture, and has their log).
        c.fovCheck = FovCheck.shared.running
        c.foreground = foreground
        c.oneFamily = probe.axesOne
        // The control link, started for the One family (it starts again as the One when the glasses picked change).
        c.linkUp = glasses.linked && glasses.isOne
        c.sensorStreaming = probe.link == .streaming
        c.headTracking = space.tracking.headTracking
        c.smoothFollow = space.tracking.trackingMode == .smoothFollow
        c.desktop = space.desktop
        c.steady = space.steady
        c.pcVr = PcVrSession.shared.active
        if let screen = GlassesSceneDelegate.screen, GlassesSceneDelegate.glassesWindow != nil {
            let size = screen.currentMode?.size ?? .zero
            c.screenConnected = true
            c.screenWidth = Int(size.width)
            c.screenHeight = Int(size.height)
        }
        c.screenSizePicked = AppModel.shared.screenMode != nil
        c.ultrawide = glasses.state.ultrawide
        c.links = glasses.state.linksOpened
        c.spaceMode = glasses.state.oneSpaceMode
        return c
    }

    /// The conditions checked: a run starts when they all hold, and ends when one goes.
    func update() {
        let c = conditions()
        // Spatial Anchor and Ultrawide read every few seconds while the switch is on (One family only).
        GlassesControl.shared.setWatch(c.switchOn && c.oneFamily)
        let action = machine.update(c, now: ProcessInfo.processInfo.systemUptime)
        switch action {
        case .start: begin()
        case .stop(let why): stop(why)
        case .none: break
        }
        noteBlock()
        if machine.gaveUp != gaveUpSaid {
            gaveUpSaid = machine.gaveUp
            AppLog.line(machine.gaveUp ? "host render: \(HostRenderLivePlan.maxFailedStarts) starts in a row did not come up; no more tries "
                                        + "until the switch is turned off and on, a new control link or the glasses' screen comes back"
                                       : "host render: trying again (the switch, the control link or the screen started again)")
        }
        publish()
    }

    /// The line under the switch, in the phone's language.
    private func publish() {
        let s = machine.status
        let text = s.format.isEmpty ? "" : (s.number.map { String(format: L(s.format), $0) } ?? L(s.format))
        if status != text { status = text }
    }

    /// One line in the log each time the reason it doesn't run changes (not with the switch off).
    private func noteBlock() {
        guard let b = machine.block, b != .switchOff, machine.phase == .off else {
            if machine.block == .switchOff || machine.block == nil { blockSaid = nil }
            return
        }
        let kind = b.reason
        guard kind != blockSaid else { return }
        blockSaid = kind
        AppLog.line("host render: waiting: \(b.reason)")
    }

    // MARK: Events

    /// The host render test is starting (its running is true already): a run ends first and this returns once its end
    /// has gone out; none starts while the test runs.
    func stopForTest() async {
        update()
        guard session else { return }
        stop("the host render test is starting; this starts again by itself after it", pause: nil)
        await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in waiters.append(k) }
    }

    /// The glasses' settings thread holds a settings job ([what]) for host render run [run] (SettingsControl.onHeldJob):
    /// the run ends (scene mode 0 lets the job go on), and starts again a moment after.
    func settingsJobWaiting(_ what: String, run: Int) {
        guard session, run == liveRun else {
            // A hold of a run that isn't under way (not expected; or an earlier run's, whose own scene mode 0 step, still
            // queued, ends it): ended now if it is still that run's (SettingsControl.releaseLiveHold, which sends nothing).
            AppLog.line("host render: a settings job waits (\(what)) for run \(run), which is not under way; its hold ends")
            GlassesControl.shared.releaseLiveHold(run: run)
            return
        }
        if case .stop(let why) = machine.settingsJobWaiting(what) {
            stop(why, pause: .settings)
            publish()
        }
    }

    /// The glasses' screen went away (sceneDidDisconnect): the pose stream stops at once (no frame can carry its details
    /// now), and the run ends.
    func screenGone() {
        guard session else { return }
        if engine.owner == .live, engine.streaming { engine.stopPosesNow() }
        stop("the glasses' screen went away", pause: nil)
        publish()
    }

    private func wentToBackground() {
        foreground = false
        // Time to send scene mode 0 before iOS suspends the app.
        if session { engine.beginBackground("host render") }
        update()
    }

    /// Ends the run under way for [why]; [pause] before the next start (nil: the conditions alone decide; the machine
    /// has already been told when it decided the stop itself).
    private func stop(_ why: String, pause: HostRenderLivePlan.Pause? = nil) {
        guard session, stopWhy == nil else { return }
        stopWhy = why
        machine.end(pause)
        AppLog.line("host render: stopping: \(why)")
        // A step queued and not yet run sends nothing now (but the end's scene mode 0).
        GlassesControl.shared.endTest()
    }

    /// The run ends by itself ([why]): it didn't come up, or stopped working; the next try after HostRenderLivePlan.retryS.
    private func fail(_ why: String) {
        stop(why, pause: .retry)
    }

    // MARK: A run

    private func begin() {
        guard !session else { return }
        guard engine.claim(.live, options: .proven) else {
            // The test has it (not expected: the conditions keep this off while it runs).
            machine.end(.retry)
            machine.stopped(now: ProcessInfo.processInfo.systemUptime)
            return
        }
        session = true
        stopWhy = nil
        heldSince = nil
        blockSaid = nil
        Task { @MainActor in
            await self.run()
            await self.finish()
        }
    }

    private func run() async {
        // Stopped before it began (a condition went in the same moment): nothing queued.
        guard stopWhy == nil else { return }
        let glasses = GlassesControl.shared
        let links = glasses.state.linksOpened
        engine.links = links
        guard let number = glasses.beginLive() else { fail("no control link"); return }
        liveRun = number
        AppLog.line("host render: starting on control link number \(links): 3D side by side 3840x1080, the poses at 1 kHz, "
                    + "frames drawn per frame with their details over the network; no scene mode 1, Spatial Anchor left as it is")
        // Everything queued for the glasses' settings before this has run by the time it answers; from then on a
        // settings job ends the run first.
        // Not waited for past a stop: the step then runs later as not current (no hold, nothing set).
        let step = await stepUnlessStopped(.liveStart(link: links), timeoutS: 30)
        guard stopWhy == nil, let answered = step else { return }
        guard let start = answered else { fail("the glasses' settings did not answer in 30 s"); return }
        guard start.ok else { fail("the glasses' settings could not be read on control link number \(links)"); return }
        if start.sceneHeld == true {
            // As the test: the glasses would come up at 90 Hz. The end sends scene mode 0; the next try goes on.
            fail("scene mode 1 may still be on from an earlier host render test; scene mode 0 goes out now")
            return
        }
        if start.ultrawide == 1 { fail("the glasses read Ultrawide on"); return }
        guard start.stereo == 1 else { fail("the glasses read 3D \(start.stereo.map { "\($0)" } ?? "?"), not 3D side by side"); return }
        // Build 36: the menu's Anchor is the space mode (10421) reading 0 (build 35 on the 1S); 10404, whatever it is, is
        // still logged. The Anchor-held drawing goes by 10421.
        let space = glasses.state.oneSpaceMode
        let anchor = space == 0 ? "Anchor on" : space == 1 ? "Anchor off (Follow)" : "Anchor not known"
        AppLog.line("host render: at the start 10421 (space mode) reads \(Self.show(space)), \(anchor); 10404 \(Self.show(start.anchor)); "
                    + "the Space is drawn head fixed while host render isn't running only with Anchor on, so "
                    + "\(space == 0 ? "it is" : "it isn't") now")
        // The glasses' own log, as the test turns it on, filtered (HostRenderLiveLog). The run goes on without it.
        glassesLog = HostRenderLiveLog(start: ProcessInfo.processInfo.systemUptime)
        hzSaid = nil
        GlassesNetLog.shared.setFiltered(true)
        GlassesNetLog.shared.watch { line in
            DispatchQueue.main.async { MainActor.assumeIsolated { HostRenderLive.shared.took(line) } }
        }
        let logStep = await stepUnlessStopped(.netLogOn(link: links), timeoutS: 20)
        guard stopWhy == nil, let logAnswer = logStep else { return }
        if let log = logAnswer {
            AppLog.line("host render: the glasses' log " + (log.ok ? "on (filtered: leaving and entering host render, frames not shown, "
                        + "status and error count changes)" : "not on (result \(Self.show(log.result))); host render goes on without it"))
        } else {
            AppLog.line("host render: the glasses' log: no answer from the settings thread; host render goes on without it")
        }
        guard engine.drawRecords() else { fail("the record could not be drawn"); return }
        engine.startPoses()
        let fed = await engine.waitForPoses { [unowned self] s in await self.hold(s) }
        guard let fed else { return }
        guard fed else { fail("the head's poses are not reaching the glasses"); return }
        let lsr = engine.sendLateWarpAgain()
        machine.began()
        machine.measured(hz: glassesLog?.hz)
        publish()
        heldSince = ProcessInfo.processInfo.systemUptime
        AppLog.line("host render: on, the poses reach the glasses; LSR (205) \(lsr ? "sent again" : "not sent again") on the poses' connection")
        await holdTheSpace()
    }

    /// While the run holds: the poses' numbers every 10 s, logged once a minute or when something is off; the run ends
    /// when the poses stop reaching the glasses for HostRenderLivePlan.posesLostS.
    private func holdTheSpace() async {
        var windowAt = ProcessInfo.processInfo.systemUptime
        var loggedAt = windowAt
        var fedAt = windowAt
        var outagesSaid = engine.infoOutages
        _ = HostRenderLink.shared.takeStats()
        _ = HostRenderLink.shared.takeTiming()
        _ = HostRenderLink.shared.takeFrameInfoStats()
        _ = SpaceController.shared.takeLateFrames()
        while await hold(0.25) {
            let now = ProcessInfo.processInfo.systemUptime
            // The glasses' log's count of a minute's events, once the minute is over.
            if let lines = glassesLog?.flush(now: now) { for l in lines { AppLog.line("host render: " + l) } }
            if HostRenderLink.shared.fed {
                fedAt = now
            } else if now - fedAt >= HostRenderLivePlan.posesLostS {
                fail(String(format: "the head's poses have not reached the glasses for %.0f s (their connection lost)", now - fedAt))
                return
            }
            guard now - windowAt >= HostRenderLivePlan.statsWindowS else { continue }
            let poses = HostRenderLink.shared.takeStats()
            let timing = HostRenderLink.shared.takeTiming()
            let info = HostRenderLink.shared.takeFrameInfoStats()
            let outages = engine.infoOutages - outagesSaid
            let late = SpaceController.shared.takeLateFrames()
            let off = poses.failed > 0 || info.failed > 0 || outages > 0 || (glassesLog?.dropsPending ?? 0) > 0
            if off || now - loggedAt >= HostRenderLivePlan.statsLogS {
                // The glasses' own numbers since the last of these lines (when their log is on).
                var glasses = ""
                if var log = glassesLog {
                    glasses = "; " + log.takeStats().line
                    glassesLog = log
                }
                let s = timing.stats
                let span = max(now - windowAt, 0.001)
                let age = s.ageQuantile(0.5).map { String(format: "%.1f", $0 * 1000) } ?? "?"
                let age99 = s.ageQuantile(0.99).map { String(format: "%.1f", $0 * 1000) } ?? "?"
                let held = heldSince.map { String(format: "held %.0f s; ", now - $0) } ?? ""
                AppLog.line("host render: \(held)" + String(format: "last %.0f s: %ld poses (%.0f/s), %ld not sent, longest gap %.1f ms, ",
                                                            span, s.sends, Double(s.sends) / span, poses.failed, s.maxGap * 1000)
                            + "sample age median \(age) ms, 99th \(age99) ms; "
                            + String(format: "frame info %ld sent, %ld not; %ld late frames on the phone", info.sent, info.failed, late.count)
                            + (late.count > 0 ? String(format: " (the longest %.0f ms after the one before)", late.longestS * 1000) : "")
                            + (outages > 0 ? "; frame details stopped going out \(outages) times (frames drawn straight ahead meanwhile)" : "")
                            + glasses)
                loggedAt = now
                outagesSaid = engine.infoOutages
            }
            windowAt = now
        }
    }

    /// A kept line of the glasses' own log (on a reader thread, then here): filtered to Pocket XR's log, and the display
    /// rate it gives to the line under the switch.
    private func took(_ line: String) {
        guard session, var log = glassesLog else { return }
        let now = ProcessInfo.processInfo.systemUptime
        // A scene mode 1 to 0 while the run holds is the glasses' own drop, not the run's end.
        let lines = log.take(line, now: now, counting: machine.phase == .running && stopWhy == nil)
        glassesLog = log
        for l in lines { AppLog.line("host render: " + l) }
        guard let hz = log.hz, hz != hzSaid else { return }
        if hzSaid == nil {
            let st = GlassesControl.shared.state
            AppLog.line("host render: the glasses' display \(hz) Hz (their own log); 10421 (space mode, Anchor at 0) reads "
                        + "\(Self.show(st.oneSpaceMode)), 10404 \(Self.show(st.anchor))")
        } else {
            AppLog.line("host render: the glasses' display \(hz) Hz now (was \(Self.show(hzSaid)))")
        }
        hzSaid = hz
        machine.measured(hz: hz)
        publish()
    }

    private static func show(_ v: Int?) -> String { v.map { "\($0)" } ?? "?" }

    /// One step on the glasses' settings thread, waited for up to [timeoutS] but not past a stop: nil once the run is
    /// stopping, else the step's answer (itself nil with none in time).
    private func stepUnlessStopped(_ step: SettingsControl.TestStep, timeoutS: Double) async -> SettingsControl.TestAnswer?? {
        let box = StepBox()
        Task { @MainActor in
            box.answer = await GlassesControl.shared.testStep(step, timeoutS: timeoutS)
            box.done = true
        }
        while !box.done {
            if stopWhy != nil { return nil }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return .some(box.answer)
    }

    /// Waits [seconds], a quarter second at a time, while the run goes on: false once it is ending, or when the screen,
    /// its window or the control link changed under it (the run then ends).
    private func hold(_ seconds: Double) async -> Bool {
        let end = ProcessInfo.processInfo.systemUptime + seconds
        while true {
            if stopWhy != nil { return false }
            if let why = engine.problem() {
                stop(why, pause: nil)
                return false
            }
            let left = end - ProcessInfo.processInfo.systemUptime
            if left <= 0 { return true }
            try? await Task.sleep(nanoseconds: UInt64(min(left, 0.25) * 1e9))
        }
    }

    /// The end, in the test's order (HostRenderEngine.end): the fixed record back, scene mode 0, the record off and the
    /// poses stopped; then the engine is free and the conditions decide again.
    private func finish() async {
        let why = stopWhy ?? "stopped"
        publish()
        let streamed = engine.posesStarted
        // Stopped as it started, nothing drawn or streamed: the end's step queued, not waited for (prompt with the link
        // down); else the whole end, waited for.
        let waited = streamed || engine.recordsDrawn
        let off: SettingsControl.TestAnswer?
        if waited {
            off = await engine.end()
        } else {
            engine.endUnwaited()
            off = nil
        }
        let scene: String
        if !waited {
            scene = "nothing was drawn or streamed (scene mode 0's step queued: it sends only if scene mode 1 may be on)"
        } else if let r = off?.result {
            scene = "scene mode 0 answered, result \(r)"
        } else if off == nil {
            scene = "scene mode 0: no answer from the settings thread"
        } else {
            scene = streamed ? "scene mode 0 not answered or not sent (the glasses leave host render when the poses stop)" : "nothing was streamed"
        }
        let held = heldSince.map { String(format: " after %.0f s", ProcessInfo.processInfo.systemUptime - $0) } ?? ""
        AppLog.line("host render: off\(held): \(why); \(scene)")
        // The glasses' log went off after scene mode 0 (the end's step); the rest of its lines aren't wanted now. What
        // its numbers have since the last line of them (a run that ends after a drop) is said here.
        if var log = glassesLog {
            for l in log.flush(now: ProcessInfo.processInfo.systemUptime + 60) { AppLog.line("host render: " + l) }
            if log.anyPending { AppLog.line("host render: since the last line of numbers, " + log.takeStats().line) }
            glassesLog = log
        }
        GlassesNetLog.shared.watch(nil)
        glassesLog = nil
        hzSaid = nil
        engine.release()
        engine.endBackground()
        session = false
        stopWhy = nil
        heldSince = nil
        liveRun = nil
        machine.stopped(now: ProcessInfo.processInfo.systemUptime)
        let waiting = waiters
        waiters.removeAll()
        for k in waiting { k.resume() }
        update()
    }
}

/// A step's answer, filled in by the task that waits for it (HostRenderLive.stepUnlessStopped).
@MainActor
private final class StepBox {
    var done = false
    var answer: SettingsControl.TestAnswer?
}
