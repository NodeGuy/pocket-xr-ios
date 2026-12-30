import PocketXRCore
import QuartzCore
import UIKit

/// The host render test (Settings, "Host render test (3D, 3 min)"; HostRenderTestPlan): one press finds out whether XREAL
/// One family glasses take host render from 3D side by side, 3840x1080 at 60 Hz.
///
///   1. Refused, with nothing sent, unless the glasses are a screen, the control link is open, the glasses picked are
///      the One family and their head tracking stream is up. "Glasses hold the Space" (HostRenderLive), if it runs, ends
///      first (its scene mode 0 out, its record and poses off), and starts again by itself once the test is over.
///   2. 3D side by side (10274 = 1), and the glasses' screen waited for as 3840x1080, up to 10 s.
///   3. The glasses' own log: the phone listens, then 10280 = 1.
///   4. Android's guard: no scene mode 1 until the glasses have been up 30 s. iOS can't read their uptime, so the control
///      link must have been open 30 s.
///   5. The fixed record at x = 0 and x = 1920 of the top two rows, the head's poses streamed to the glasses' remote
///      tracker (the record names it), then, as xreal-spatial-desk's hostrender.py, scene mode 1 (10281 = 1) and glasses
///      mode LSR (205 in device message 11000; the poses' connection sent one already when it opened).
///      By default (build 23, PoseTiming.Options.noSceneMode) scene mode 1 is not sent at all: the poses alone start
///      host render, and the glasses keep their own display rate under it (60 Hz, 120 Hz in Anchor), also when they
///      come back from a drop. With scene mode 1 set they come back from every drop at 90 Hz, where frames drawn per
///      frame flash (60 Hz in, 90 Hz out); at 60 and 120 Hz they don't.
///   6. 3 minutes with the glasses' status lines logged, then scene mode 0 (tried 3 times), the record off, the poses
///      stopped and the glasses' log off; the glasses stay in 3D. It ends early on a second press, the app going to the
///      background, the glasses' screen going or changing, or the control link closing.
///
/// While the record is drawn the Space is drawn from straight ahead with the record's field of view (the record says no
/// turn): if the glasses take host render they turn it to the head themselves, so the windows stay put in the room.
/// With Frames "Drawn per frame" each frame is instead drawn from the head, and its details go over the network
/// (build 22, network only): frame info (the pose, its time on the glasses' clock, the frame number) before the frame,
/// and a small record with the frame's number and time in the left eye's top rows.
///
/// Build 34: the record, the frames' details, the poses and the end live in HostRenderEngine, shared with "Glasses hold
/// the Space", which runs the test's defaults (PoseTiming.Options.proven); this adds the time limit, the glasses' own log,
/// the options and the diagnostics.
@MainActor
final class HostRenderTest: ObservableObject {
    static let shared = HostRenderTest()

    @Published private(set) var running = false
    /// A short line for the phone: what the test is doing, then its result.
    @Published private(set) var status = ""
    /// What the glasses say now, for the screen during the test: their display rate, whether host render holds, how
    /// many times they left it, and a warning when their log isn't open (empty when nothing is known yet).
    @Published private(set) var glassesLine = ""

    private var engine: HostRenderEngine { HostRenderEngine.shared }
    /// The test has the engine (HostRenderEngine) and its record is drawn.
    private var recordsDrawn: Bool { engine.owner == .test && engine.recordsDrawn }
    /// The test's pose stream is running (its timing applied).
    private var streaming: Bool { engine.owner == .test && engine.streaming }

    /// The pose timing controls (PoseTiming): set before or during the test, applied to its pose stream live, and the
    /// stream put back to the baseline when it ends. Kept for the next test in this run of the app only.
    @Published private(set) var timing = HostRenderTest.defaults

    /// What the test starts with: frames drawn per frame, their details over the network, scene mode 1 not sent, the
    /// tilt held in a turn and the roll by the glasses' warp (build 26). Left out of the poses too (build 25), the
    /// glasses took the roll in steps. Build 34: the recipe these proved, which "Glasses hold the Space" runs.
    private static var defaults: PoseTiming.Options { networkOnly(.proven, perFrame: true) }

    /// Network only (build 22): frame details always go over the network (frame info before each frame, the small
    /// record in the left eye's rows). A full record that changes per frame drops the glasses out of host render.
    private static func networkOnly(_ o: PoseTiming.Options, perFrame: Bool? = nil) -> PoseTiming.Options {
        var o = o
        o.frameInfo = true
        o.smallRecordBothEyes = false
        if let perFrame { o.perFrame = perFrame }
        return o
    }

    /// Build 29: the factory's gyro matrix into the head fusion or out of it (PoseTiming.Options.factoryGyro), and a
    /// line in the log when what is in use changes.
    private func setFactoryGyro(_ on: Bool) {
        let matrix: [Double]? = on ? GlassesControl.shared.factoryCalibration?.gyroMatrix : nil
        let inUse: Bool = Probe.shared.setGyroMatrix(matrix)
        let said: String = !on ? "not asked for; the gyro as it reads"
            : inUse ? "in use on the raw gyro (as read earlier in this run of the app, from the glasses plugged in then)"
            : matrix == nil ? "asked for, but the glasses' calibration has not been read or has none; the gyro as it reads"
            : "asked for, but the glasses' is not near the identity; the gyro as it reads"
        guard said != factoryGyroSaid else { return }
        factoryGyroSaid = said
        AppLog.line("host render test: the factory's gyro matrix: \(said)")
    }

    private var factoryGyroSaid: String?

    func setTiming(_ o: PoseTiming.Options) {
        var o = Self.networkOnly(o)
        o.leadMs = min(max(o.leadMs, PoseTiming.Options.leadRange.lowerBound), PoseTiming.Options.leadRange.upperBound)
        guard o != timing else { return }
        timing = o
        AppLog.line("host render test: pose timing now \(o)\(running && streaming ? "" : " (applies when the test streams its poses)")")
        // The engine draws with them while the test has it, and applies them to the poses once they stream.
        if engine.owner == .test { engine.setOptions(o) }
        if running && streaming { setFactoryGyro(o.factoryGyro) }
    }

    /// The head's turn rate at each frame in the last 0.5 s (host seconds, degrees a second), for the drop log.
    private var recentSpeeds = [(Double, Double)]()
    /// Build 24: our streamed pose's roll across each quick turn (the scene was seen to tilt on one and stay tilted).
    private var turnWatch = TurnWatch()
    private var turnRecentres = -1
    /// The fusion's tilt hold counts when the poses began (build 26), for the run's own share at the end.
    private var tiltHoldAtStart: (held: Int, steps: Int, fusion: ObjectIdentifier)?
    /// Build 30: the fusion's pull steps as the poses started (Probe.pullSteps).
    private var pullAtStart: (followed: Int, gentle: Int, fusion: ObjectIdentifier)?
    /// Build 28: the tilt holds measured before the run's poses began (Probe.tiltReleases).
    private var tiltReleasesAtStart: (all: Int, fusion: ObjectIdentifier)?
    /// The 90 Hz re-entry is under way: its own scene 1 to 0 is not the glasses leaving host render.
    private var reentering = false
    /// The record last put in the picture, for the log when the glasses leave host render: its frame number, length,
    /// pose time, and when (host seconds).
    private var lastRecord: (frame: UInt64, bytes: Int, poseNs: UInt64, at: Double)?
    /// Records put in the picture since the glasses last entered host render, and how many changed length.
    private var recordsSince = 0
    private var lengthChangesSince = 0
    /// Build 20: records read back from their own image this run, those that didn't, and the last few put up.
    private var checkedRecords = 0
    private var badRecords = 0
    private var recentRecords = [(at: Double, frame: UInt64, bytes: [UInt8], q: Quat?, mode: String)]()
    /// The glasses left host render this many times this run (not the test's own scene mode 0).
    private var drops = 0
    private var liveHz: Int?
    private var liveHeld = false
    private var logOpen = true

    /// When the pose timing statistics were last taken (host seconds).
    private var timingAt = 0.0

    private enum Phase { case idle, asking3D, holding, ending }
    private var phase = Phase.idle
    private var stopWhy: String?
    private var links: Int {
        get { engine.links }
        set { engine.links = newValue }
    }
    private var seen = HostRenderTestPlan.Seen()
    private var sceneAsked = false
    /// This run's PoseTiming.Options.noSceneMode, read once at the start: scene mode 1 is not sent.
    private var noScene = false
    /// This run stopped because an earlier run's scene mode 1 may still be on (the link age step said so).
    private var sceneMayBeOn = false
    private var sceneAnswer: Int?
    /// The glasses read 3D side by side back (10273 = 1) after the test's 3D step.
    private var confirmed3D = false
    /// How long the control link must stay the same, after the screen is 3840x1080, before it is the test's: the
    /// display's re-plug after the 3D switch can close it a moment later.
    private static let linkSettleS = 3.0
    private var observers = [NSObjectProtocol]()

    private init() {}

    /// The button: starts the test, or stops it while it runs.
    func press() {
        if running { stop("the button was pressed again") } else { start() }
    }

    /// Ends the test early for [why] (scene mode 0 and the rest follow).
    func stop(_ why: String) {
        guard running, phase != .ending else { return }
        if stopWhy == nil {
            stopWhy = why
            AppLog.line("host render test: stopping: \(why)")
        }
        // A step queued and not yet run sends nothing now (but the end's scene mode 0).
        GlassesControl.shared.endTest()
    }

    /// Why the test can't start now, or nil.
    private func refusal() -> String? {
        let space = SpaceController.shared
        if GlassesSceneDelegate.screen == nil || GlassesSceneDelegate.glassesWindow == nil { return "the glasses are not connected as a screen" }
        if !GlassesControl.shared.linked { return "the glasses' control link is not open" }
        if !(Probe.shared.snapshot.axesOne && GlassesControl.shared.isOne) { return "the glasses picked are not of the XREAL One family" }
        if Probe.shared.snapshot.link != .streaming {
            return "the glasses' head tracking stream is not up (the record names their remote tracker, which needs the app's poses)"
        }
        if space.steady { return "Steady mode is on" }
        if space.desktop { return "Desktop mode is on" }
        if PcVrSession.shared.active { return "PC VR is running" }
        // Build 39: the field of view check has the glasses' log on, and wants their own picture.
        if FovCheck.shared.running { return "the field of view check is running" }
        return nil
    }

    private func start() {
        if let why = refusal() {
            AppLog.line("host render test: not started: \(why); nothing sent")
            status = String(format: L("Not started: %@"), why)
            return
        }
        running = true
        phase = .asking3D
        stopWhy = nil
        seen = HostRenderTestPlan.Seen()
        drops = 0
        liveHz = nil
        liveHeld = false
        logOpen = true
        glassesLine = ""
        sceneAsked = false
        sceneAnswer = nil
        confirmed3D = false
        noScene = timing.noSceneMode
        sceneMayBeOn = false
        let sceneSends = noScene
            ? "10281 empty at the end only (scene mode 0; scene mode 1 is not sent: the poses alone start host render, at the "
                + "glasses' own display rate)"
            : "10281 = 1 then empty (scene mode, empty first if it may have been left on; before the record and poses, and "
                + "once more empty then 1 if host render comes up at 60 Hz)"
        let boostSends = "; sets 10353 empty (Frame Rate Boost off) only if an earlier run of this test left it on"
        AppLog.line("host render test: start: 3D side by side 3840x1080, \(Int(HostRenderTestPlan.runS)) s of host render. Sends: "
                    + "reads 10273 (3D), 10404 (Spatial Anchor), 10277 (Ultrawide), 10397 and 10400 (the glasses' picture size and "
                    + "distance), 10396/10397 where the settings read the size; sets 10274 = 1 (3D, only if not in it), 10280 = 1 then "
                    + "empty (the glasses' log), \(sceneSends); reads 10078 (the display mode, "
                    + "read only) and 10352 (Frame Rate Boost, read only)\(boostSends); "
                    + "LSR (205 in device message 11000) and the head's poses (11000) on the poses' connection. Other settings "
                    + "changes are held until scene mode 0 has gone out")
        observers.append(NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil,
                                                                queue: .main) { _ in
            MainActor.assumeIsolated { HostRenderTest.shared.wentToBackground() }
        })
        observers.append(NotificationCenter.default.addObserver(forName: UIScreen.modeDidChangeNotification, object: nil,
                                                                queue: .main) { _ in
            MainActor.assumeIsolated { HostRenderTest.shared.screenModeChanged() }
        })
        Task { @MainActor in
            // The two never run together: "Glasses hold the Space" ends first if it runs (its scene mode 0 out, its record
            // and poses off) and stays off while running is true (HostRenderLivePlan.Block.testRunning).
            if HostRenderLive.shared.busy { self.status = L("Ending \"Glasses hold the Space\" first…") }
            await HostRenderLive.shared.stopForTest()
            if self.engine.claim(.test, options: self.timing) {
                self.engine.onFrame = { [unowned self] s, now in self.watchFrame(s, now: now) }
                self.engine.onRecord = { [unowned self] r in
                    self.noteRecord(r.bytes.count, poseNs: r.poseNs, frame: r.frame, bytes: r.bytes, image: r.image, q: nil, mode: r.mode)
                }
            } else {
                // Not expected: the live mode gave the engine back above.
                self.stopWhy = self.stopWhy ?? "host render's engine is busy"
                AppLog.line("host render test: stopping: \(self.stopWhy ?? "")")
            }
            // Every kept line of the glasses' log to Pocket XR's log, as always ("Glasses hold the Space" filters them).
            GlassesNetLog.shared.setFiltered(false)
            GlassesNetLog.shared.watch { line in
                DispatchQueue.main.async { MainActor.assumeIsolated { HostRenderTest.shared.took(line) } }
            }
            GlassesControl.shared.beginTest()
            await self.phases()
            await self.finish()
        }
    }

    /// The glasses' screen went away (sceneDidDisconnect): the record is gone, so scene mode 1 may no longer go out.
    func screenGone() {
        guard running else { return }
        if engine.owner == .test { GlassesControl.shared.setTestRecordShown(false) }
        // Also once scene mode 1 may have gone out before the record ("Scene mode before the poses").
        if recordsDrawn || sceneAsked { stop("the glasses' screen went away") }
    }

    private func screenModeChanged() {
        guard running, recordsDrawn || sceneAsked else { return }
        let size = GlassesSceneDelegate.screen?.currentMode?.size ?? .zero
        if !HostRenderTestPlan.isSideBySide(width: Int(size.width), height: Int(size.height)) {
            if engine.owner == .test { GlassesControl.shared.setTestRecordShown(false) }
            stop("the glasses' screen changed to \(Int(size.width))x\(Int(size.height))")
        }
    }

    /// A kept line of the glasses' own log: its status read, and the part of each frame they read (src) logged plainly.
    private func took(_ line: String) {
        seen.take(line)
        guard running else { return }
        if let rate = HostRenderTestPlan.displayRate(line) {
            liveHz = rate.hz
            liveHeld = rate.perception == 100
            updateGlassesLine()
        }
        if let change = HostRenderTestPlan.sceneChangeFrom(line) {
            if change == 1, HostRenderTestPlan.sceneChange(line) == 0, recordsDrawn, phase != .ending, !reentering {
                drops += 1
                let now = ProcessInfo.processInfo.systemUptime
                let last = lastRecord.map {
                    String(format: "frame %llu, %ld bytes, pose time %llu ns, put up %.0f ms before", $0.frame, $0.bytes, $0.poseNs,
                           (now - $0.at) * 1000)
                } ?? "none"
                AppLog.line("host render test: the glasses left host render (drop \(drops)); records since they entered: "
                            + "\(recordsSince), \(lengthChangesSince) of them a different length; the last record: \(last); "
                            + "\(dropSpeed(at: now)); the last records:"
                            + recentRecordsText(now: now))
                liveHeld = false
                updateGlassesLine()
            } else if change == 0 {
                recordsSince = 0
                lengthChangesSince = 0
            }
        }
        guard let st = HostRenderTestPlan.status(line) else { return }
        if let hz = HostRenderTestPlan.displayHz(fps: st.fps) { liveHz = hz }
        liveHeld = st.scene == 1 && st.percep == 100
        updateGlassesLine()
        var size = "not given"
        if let src = st.src {
            switch HostRenderTestPlan.srcFull(src) {
            case true?: size = "\(src) (full size)"
            case false?: size = "\(src) (SHRUNK, not the whole input)"
            case nil: size = src
            }
        }
        let held = st.scene == 1 && st.percep == 100 ? "; host render held" : ""
        let display = HostRenderTestPlan.displayHz(fps: st.fps).map { " (display \($0) Hz)" } ?? ""
        AppLog.line("host render test: glasses status: src \(size), scene \(Self.show(st.scene)), percep \(Self.show(st.percep)), "
                    + "fps \(st.fps ?? "?")\(display)\(held)")
    }

    /// The head's turn rate around a drop seen at host time [at] (when the glasses' log line came, a little after the
    /// drop): the newest sample's, and the fastest in the 0.5 s of frames kept.
    private func dropSpeed(at: Double) -> String {
        let newest = HostRenderLink.shared.newestSample.map { String(format: "%.0f", ($0.rate * $0.rate).sum().squareRoot() * 180 / .pi) } ?? "?"
        let peak = recentSpeeds.map(\.1).max().map { String(format: "%.0f", $0) } ?? "?"
        return "head turning \(newest) deg/s when the glasses' line came, at most \(peak) deg/s in the 0.5 s before"
    }

    private func updateGlassesLine() {
        var parts = [String]()
        if !logOpen { parts.append(L("The glasses' log is not open: no display rate this run")) }
        if let hz = liveHz { parts.append(String(format: L("Glasses display: %ld Hz"), hz)) }
        if recordsDrawn { parts.append(liveHeld ? L("host render held") : L("host render not held")) }
        if drops > 0 { parts.append(String(format: L("left it %ld times"), drops)) }
        glassesLine = parts.joined(separator: ", ")
    }

    private func wentToBackground() {
        guard running else { return }
        // Time to send scene mode 0 before iOS suspends the app.
        engine.beginBackground("host render test")
        stop("Pocket XR went to the background")
    }

    // MARK: The steps

    private func phases() async {
        // Stopped already (pressed again while "Glasses hold the Space" was ending, or the engine busy): nothing sent.
        guard stopWhy == nil else { return }
        // 2. 3D side by side, then the screen as 3840x1080.
        status = L("Asking the glasses for 3D side by side…")
        let st = await GlassesControl.shared.testStep(.stereo, timeoutS: 30)
        if let st {
            AppLog.line("host render test: 3D side by side \(st.ok ? "done" : "not done"); the glasses read 3D \(Self.show(st.stereo))")
        } else {
            AppLog.line("host render test: 3D side by side: no answer from the settings thread in 30 s")
        }
        guard stopWhy == nil else { return }
        // Ultrawide is 3840x1080 too, but one wide canvas: only 3D read back as 1 goes on.
        guard let answer3D = st, answer3D.ok, answer3D.stereo == 1 else {
            stopWhy = "3D side by side was not confirmed (the glasses read 3D \(Self.show(st?.stereo)))"
            return
        }
        confirmed3D = true
        guard await waitForScreen() else {
            if stopWhy == nil {
                let picked = AppModel.shared.screenMode.map { "; Screen size in Settings is \($0), not Automatic" } ?? ""
                stopWhy = "the glasses' screen did not come back as 3840x1080 in \(Int(HostRenderTestPlan.screenWaitS)) s (it is \(screenText()))\(picked)"
            }
            return
        }
        phase = .holding
        guard await waitForSteadyLink() else {
            stopWhy = stopWhy ?? "the control link did not stay the same for \(Int(Self.linkSettleS)) s after the screen came back"
            return
        }
        logScreen()

        // 3. The glasses' own log.
        status = L("Turning on the glasses' log…")
        let log = await GlassesControl.shared.testStep(.netLogOn(link: links), timeoutS: 20)
        if let log {
            AppLog.line("host render test: the glasses' log " + (log.ok ? "on" : "not on (result \(Self.show(log.result))); the test goes on without it"))
            logOpen = log.ok
            updateGlassesLine()
        } else {
            AppLog.line("host render test: the glasses' log: no answer from the settings thread; the test goes on without it")
            logOpen = false
            updateGlassesLine()
        }
        guard healthy() else { return }

        // 3b. Build 27: Frame Rate Boost read (the glasses' log names what the read ran). Never set on now (asked for
        // with Anchor off it blacked the picture); set off only if a run of builds 27 to 30 left it on.
        if await GlassesControl.shared.testStep(.boost(link: links), timeoutS: 25) == nil {
            AppLog.line("host render test: Frame Rate Boost: no answer from the settings thread; the test goes on")
        }
        guard healthy() else { return }

        // 4. Android's 30 s guard, from the control link's age.
        guard let age = await GlassesControl.shared.testStep(.linkAge, timeoutS: 10), let open = age.linkOpenS else {
            stopWhy = stopWhy ?? "the control link's age could not be read"
            return
        }
        guard healthy() else { return }
        if noScene, age.sceneHeld == true {
            // An earlier run's scene mode 1 may still be set (its closing 0 went unanswered on this same link): the
            // glasses would come up at 90 Hz. The run stops here; its end sends scene mode 0, as for any run that may
            // have left scene mode 1 on.
            sceneMayBeOn = true
            stopWhy = "scene mode 1 may still be on from an earlier run, so the glasses would not keep their own display rate; "
                + "scene mode 0 goes out now: run the test again, and if this repeats, unplug the glasses and plug them in again"
            return
        }
        let wait = HostRenderTestPlan.guardWaitS(linkOpenS: open)
        if wait > 0 {
            AppLog.line(String(format: "host render test: iOS can't read the glasses' uptime; \(noScene ? "the poses wait" : "scene mode 1 waits") until the control link has been open %.0f s (open %.1f s, %.1f s more), as Android's guard waits for glasses up %.0f s",
                               HostRenderTestPlan.minUpS, open, wait, HostRenderTestPlan.minUpS))
            guard await watch(wait, { left in String(format: L("Waiting for the glasses to settle: %ld s"), Int(left.rounded(.up))) }) else { return }
        } else {
            AppLog.line(String(format: "host render test: the control link has been open %.1f s (at least %.0f s, Android's guard; iOS can't read the glasses' uptime)", open, HostRenderTestPlan.minUpS))
        }

        // 5. The record and the poses, and scene mode 1 and LSR: scene mode 1 first ("Scene mode before the poses"), so
        // the glasses know a host is in charge when the poses start host render and pick their host display rate (90 Hz)
        // then; else after them, as xreal-spatial-desk's hostrender.py.
        // Build 23, "the glasses' own rate": scene mode 1 not sent at all. The poses alone start host render, and with
        // no scene mode set the glasses keep their own display rate at every entry, also after a drop.
        let sceneFirst = timing.sceneFirst && !noScene
        let recordsAt = ProcessInfo.processInfo.systemUptime
        if noScene {
            AppLog.line("host render test: scene mode 1 not sent: the poses alone start host render, at the glasses' own display rate")
        }
        if sceneFirst {
            AppLog.line("host render test: scene mode 1 before the record and the poses")
            guard await sceneOne(beforeRecord: true) else { return }
        }
        guard drawRecords() else {
            stopWhy = stopWhy ?? "the record could not be drawn"
            return
        }
        pullAtStart = Probe.shared.pullSteps()
        setFactoryGyro(timing.factoryGyro)
        let biasAtStart = Probe.shared.biasState()
        AppLog.line(HostRenderTestPlan.biasLine(biasAtStart.state, sinceOpen: biasAtStart.sinceOpen, when: "as the poses start",
                                                legacySeed: biasAtStart.legacySeed))
        tiltHoldAtStart = Probe.shared.tiltHold()
        let measured = Probe.shared.tiltReleases()
        tiltReleasesAtStart = (measured.all, measured.fusion)
        // The poses with the timing in force, and the tilt held in a turn and levelled gently as it asks (the engine).
        engine.setOptions(timing)
        engine.startPoses()
        timingAt = ProcessInfo.processInfo.systemUptime
        AppLog.line("host render test: pose timing \(timing)")
        // The connection may still be dialling: a little longer if they haven't arrived (the engine's wait).
        let fed = await engine.waitForPoses { [unowned self] s in await self.watch(s, { _ in L("Drawing the record…") }) }
        guard let fed else { return }
        guard fed else {
            stopWhy = "the head's poses are not reaching the glasses, so the record's named tracker would have none"
            return
        }
        if !sceneFirst && !noScene {
            guard await sceneOne(beforeRecord: false) else { return }
        }
        guard healthy() else { return }
        let lsr = engine.sendLateWarpAgain()
        AppLog.line("host render test: glasses mode LSR (205) \(lsr ? "sent again" : "not sent (the poses' connection is not up)") on the poses' connection")
        // From when the record went up (or scene mode 1 before it): the glasses enter host render as soon as the poses
        // reach them, and log the display rate then.
        if !noScene {
            guard await reenterFor90(since: recordsAt) else { return }
        }

        // 6. Hold it.
        let holdStart = ProcessInfo.processInfo.systemUptime
        var statsAt = holdStart
        let held = await watch(HostRenderTestPlan.runS, { [unowned self] left in
            let now = ProcessInfo.processInfo.systemUptime
            if now - statsAt >= 10 {
                let p = HostRenderLink.shared.takeStats()
                let t = HostRenderLink.shared.takeTiming()
                let fi = HostRenderLink.shared.takeFrameInfoStats()
                let since = now - self.timingAt
                self.timingAt = now
                AppLog.line(String(format: "host render test: poses at %.0f s: ", now - holdStart) + t.stats.line(seconds: since, options: t.options)
                            + String(format: "; %ld not sent", p.failed)
                            + (fi.sent + fi.failed > 0 ? String(format: "; frame info %ld sent, %ld not", fi.sent, fi.failed) : ""))
                statsAt = now
            }
            let scene = self.seen.held ? L("held (scene 1, tracker 100)") : self.seen.scene1 ? L("scene 1 seen") : L("no scene 1 yet")
            return String(format: L("Running: %ld s left; %@"), Int(left.rounded(.up)), scene)
        })
        if held { stopWhy = "the \(Int(HostRenderTestPlan.runS)) s ended" }
    }

    /// Scene mode 1 (SettingsControl.TestStep.sceneOn); false, with stopWhy set, if not taken.
    private func sceneOne(beforeRecord: Bool) async -> Bool {
        status = L("Scene mode 1…")
        sceneAsked = true
        let scene = await GlassesControl.shared.testStep(.sceneOn(link: links, beforeRecord: beforeRecord), timeoutS: 20)
        sceneAnswer = scene?.result
        if scene?.ok != true {
            stopWhy = stopWhy ?? (scene?.result.map { "the glasses refused scene mode 1 (result \($0))" } ?? "scene mode 1 was not answered")
            return false
        }
        AppLog.line("host render test: scene mode 1 accepted")
        return healthy()
    }

    /// How long after scene mode 1 the display rate is read, and how long the re-entry waits for 90 Hz after its 0.
    private static let rateCheckS = 3.2
    private static let reenterWaitS = 1.5

    /// With PoseTiming.Options.reenterFor90: reads the display rate the glasses gave since the record went up
    /// ([since]: when the record went up, as the glasses can enter host render from it alone); at 60 Hz, scene mode 0 and 1 again once (SettingsControl.TestStep.sceneReenter), then LSR again,
    /// and the rate read once more. False if the test is to stop.
    private func reenterFor90(since: Double) async -> Bool {
        guard timing.reenterFor90 else { return true }
        guard await watch(Self.rateCheckS, { _ in L("Reading the glasses' display rate…") }) else { return false }
        let rate = GlassesNetLog.shared.displayRate(since: since)
        guard let r = rate, r.perception == 100 else {
            AppLog.line("host render test: the glasses' log gave no display rate under host render since the record went up (or scene mode 1 before it)"
                        + "\(rate.map { " (newest: \($0))" } ?? ""); no re-entry")
            return true
        }
        if r.hz >= 90 {
            AppLog.line("host render test: host render entered with the display at \(r); no re-entry needed")
            return true
        }
        AppLog.line("host render test: host render entered with the display at \(r); scene mode 0 and 1 again for 90 Hz")
        status = L("Re-entering host render for 90 Hz…")
        // Taken before the step: the glasses log the new rate within milliseconds of the 1.
        let at = ProcessInfo.processInfo.systemUptime
        reentering = true
        defer { reentering = false }
        let again = await GlassesControl.shared.testStep(.sceneReenter(link: links, waitS: Self.reenterWaitS), timeoutS: 20)
        guard let again else {
            stopWhy = stopWhy ?? "the re-entry for 90 Hz got no answer from the settings thread"
            return false
        }
        if !again.ok {
            if again.sceneHeld == true {
                // Scene mode 1 still (or again) taken: host render goes on at whatever rate it has; the run goes on.
                AppLog.line("host render test: re-entry not done (result \(Self.show(again.result))); host render still on, the run goes on at 60 Hz")
                return true
            }
            stopWhy = stopWhy ?? "the re-entry for 90 Hz did not get scene mode 1 back (result \(Self.show(again.result)))"
            return false
        }
        let lsr = HostRenderLink.shared.sendLateWarp()
        AppLog.line("host render test: re-entered; LSR (205) \(lsr ? "sent again" : "not sent")")
        guard await watch(Self.rateCheckS, { _ in L("Reading the glasses' display rate…") }) else { return false }
        let after = GlassesNetLog.shared.displayRate(since: at)
        let held = after.map { $0.perception == 100 ? $0.description : "\($0) (not under host render)" }
        AppLog.line("host render test: after the re-entry the display reads \(held ?? "nothing new")")
        return true
    }

    /// Waits up to [screenWaitS] for the glasses' screen as 3840x1080.
    private func waitForScreen() async -> Bool {
        let end = ProcessInfo.processInfo.systemUptime + HostRenderTestPlan.screenWaitS
        while ProcessInfo.processInfo.systemUptime < end {
            if stopWhy != nil { return false }
            if let s = GlassesSceneDelegate.screen, GlassesSceneDelegate.glassesWindow != nil, let m = s.currentMode,
               HostRenderTestPlan.isSideBySide(width: Int(m.size.width), height: Int(m.size.height)) {
                return true
            }
            status = L("Waiting for the glasses' screen as 3840x1080…")
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        return false
    }

    /// Waits for the control link to stay the same (open, no new one) for [linkSettleS] with the screen 3840x1080, up
    /// to 20 s; that link becomes the test's (links).
    private func waitForSteadyLink() async -> Bool {
        let end = ProcessInfo.processInfo.systemUptime + 20
        var since = ProcessInfo.processInfo.systemUptime
        var seenLink = GlassesControl.shared.state.linksOpened
        while ProcessInfo.processInfo.systemUptime < end {
            if stopWhy != nil { return false }
            let now = ProcessInfo.processInfo.systemUptime
            let n = GlassesControl.shared.state.linksOpened
            let size = GlassesSceneDelegate.screen?.currentMode?.size ?? .zero
            if !GlassesControl.shared.linked || n != seenLink
                || !HostRenderTestPlan.isSideBySide(width: Int(size.width), height: Int(size.height)) {
                seenLink = n
                since = now
            } else if now - since >= Self.linkSettleS {
                links = n
                AppLog.line(String(format: "host render test: control link number %ld steady for %.0f s; it is the test's", n, Self.linkSettleS))
                return true
            }
            status = L("Waiting for the glasses to settle in 3D…")
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        return false
    }

    /// Waits [seconds], checking every quarter second that nothing has gone; [say] gives the phone's line from the
    /// seconds left. False if the test is stopping.
    private func watch(_ seconds: Double, _ say: (Double) -> String) async -> Bool {
        let end = ProcessInfo.processInfo.systemUptime + seconds
        while true {
            let left = end - ProcessInfo.processInfo.systemUptime
            if left <= 0 { return true }
            guard healthy() else { return false }
            status = say(left)
            try? await Task.sleep(nanoseconds: UInt64(min(left, 0.25) * 1e9))
        }
    }

    /// Whether the test can go on: not stopping, the screen still 3840x1080 in the same window, and the same control link
    /// open. [baseline]: the control link now is the one to keep.
    private func healthy() -> Bool {
        if stopWhy != nil { return false }
        let space = SpaceController.shared
        // These would change the glasses' mode under scene mode 1; their settings jobs are held until it is off.
        if space.steady { stopWhy = "Steady mode was turned on (its change waits until scene mode 0 has gone out)"; return false }
        if space.desktop { stopWhy = "Desktop mode was turned on (its change waits until scene mode 0 has gone out)"; return false }
        if PcVrSession.shared.active { stopWhy = "PC VR started (its change waits until scene mode 0 has gone out)"; return false }
        // The screen, its window and the control link (the engine's checks, shared with "Glasses hold the Space").
        if let why = engine.problem() {
            stopWhy = why
            return false
        }
        return true
    }

    // MARK: The record

    /// The fixed record on the glasses' picture (HostRenderEngine.drawRecords), and the test's diagnostics started afresh.
    private func drawRecords() -> Bool {
        guard engine.drawRecords() else { return false }
        let record = HostRenderTestPlan.record()
        lastRecord = (HostRenderTestPlan.frame, record.count, 0, ProcessInfo.processInfo.systemUptime)
        recentSpeeds = []
        turnWatch = TurnWatch()
        recordsSince = 0
        lengthChangesSince = 0
        checkedRecords = 0
        badRecords = 0
        recentRecords = []
        updateGlassesLine()
        return true
    }

    /// Each frame while the record is drawn (HostRenderEngine.onFrame), with the newest head sample [s] at host time
    /// [now]: the head's turn rate kept for the drop log, and our streamed pose's roll watched across quick turns.
    private func watchFrame(_ s: HeadSample, now: Double) {
        let degS = (s.rate * s.rate).sum().squareRoot() * 180 / .pi
        recentSpeeds.append((now, degS))
        recentSpeeds.removeAll { now - $0.0 > 0.5 }
        // The head against the level room (as the wallpaper is drawn), from a sample that isn't stale.
        guard streaming, !engine.ending, phase != .ending, now - s.hostTime < 0.5 else { return }
        if s.recentres != turnRecentres {
            turnRecentres = s.recentres
            turnWatch.headingMoved()
        }
        let tilt = Probe.shared.recentreTilt()
        let level = (tilt * s.orientation).normalized
        if let line = turnWatch.add(level, degS: degS, t: now) {
            // Build 25: the roll in the windows' own frame as well (it is what tilts them against the display,
            // and what "roll left out" takes out), and how far up straight ahead was set: a level head reads
            // a roll in that frame that grows with its heading when it was set looking up or down.
            let ahead = tilt.rotate(SIMD3(0, 0, -1))
            let setUp = asin(max(-1, min(1, ahead.y))) * 180 / .pi
            let inFrame = TurnWatch.rollDeg(s.orientation)
            AppLog.line("host render test: \(line)" + String(format: "; in the windows' frame the roll now reads %.1f deg (straight ahead was set %.1f deg up)", inFrame, setUp))
        }
    }

    private func noteRecord(_ count: Int, poseNs: UInt64, frame: UInt64, bytes: [UInt8]? = nil, image: CGImage? = nil,
                            q: Quat? = nil, mode: String = "") {
        if let last = lastRecord, last.bytes != count { lengthChangesSince += 1 }
        recordsSince += 1
        let now = ProcessInfo.processInfo.systemUptime
        lastRecord = (frame, count, poseNs, now)
        guard let bytes else { return }
        // Build 20, an encoder self-check: the image we hand Core Animation, read back by the glasses' rules, must say
        // exactly the record. It checks our bytes and our image, not what Core Animation or the display link send.
        if let image { checkedRecords += 1 }
        if let image, let why = Self.readBack(image, expecting: bytes) {
            badRecords += 1
            if badRecords <= 5 {
                AppLog.line("host render test: encoder self-check: frame \(frame)'s record doesn't read back from its own image: \(why); "
                            + "record \(HostRenderTestPlan.hex(bytes, count: bytes.count))")
            }
        }
        recentRecords.append((now, frame, bytes, q, mode))
        if recentRecords.count > 5 { recentRecords.removeFirst(recentRecords.count - 5) }
    }

    /// nil when [image]'s pixels read back (HostRender.decodeRow) as exactly [expecting]; else why not.
    private static func readBack(_ image: CGImage, expecting: [UInt8]) -> String? {
        guard image.bitsPerPixel == 32, let data = image.dataProvider?.data, let p = CFDataGetBytePtr(data) else {
            return "its pixels can't be read"
        }
        let row = Array(UnsafeBufferPointer(start: p, count: min(CFDataGetLength(data), image.width * 4)))
        let r = HostRender.decodeRow(row, width: image.width)
        guard let payload = r.payload else { return r.why }
        return payload == expecting ? nil : "it reads as \(payload.count) other bytes"
    }

    /// The last few records put up, for the log at a drop-out: in full, and how the pose moved between them.
    private func recentRecordsText(now: Double) -> String {
        var lines = [String]()
        var prev: Quat?
        for r in recentRecords {
            var pose = r.mode + ", no pose in it"
            if let q = r.q {
                pose = r.mode + String(format: ", q (w %.4f, x %.4f, y %.4f, z %.4f)", q.w, q.x, q.y, q.z)
                if let p = prev {
                    let dot = p.w * q.w + p.x * q.x + p.y * q.y + p.z * q.z
                    pose += String(format: ", %.2f deg from the one before", Self.angleDeg(p, q))
                    if dot < 0 { pose += ", SIGN FLIPPED (q and -q, the same turn)" }
                }
                prev = q
            } else {
                prev = nil
            }
            lines.append(String(format: "  frame %llu, %.0f ms before: %@; %@", r.frame, (now - r.at) * 1000, pose,
                                HostRenderTestPlan.hex(r.bytes, count: r.bytes.count)))
        }
        return lines.isEmpty ? " (none kept)" : "\n" + lines.joined(separator: "\n")
    }

    private static func angleDeg(_ a: Quat, _ b: Quat) -> Double {
        let dot = abs(a.w * b.w + a.x * b.x + a.y * b.y + a.z * b.z)
        return 2 * acos(min(1, dot)) * 180 / .pi
    }

    // MARK: Logging

    private static func show(_ v: Int?) -> String { v.map { "\($0)" } ?? "?" }

    private func screenText() -> String {
        guard let s = GlassesSceneDelegate.screen else { return "not connected" }
        let m = s.currentMode?.size ?? .zero
        return "\(Int(m.width))x\(Int(m.height))"
    }

    private func logScreen() {
        guard let s = GlassesSceneDelegate.screen else { return }
        let m = s.currentMode
        let overscan: String
        switch s.overscanCompensation {
        case .scale: overscan = "scale"
        case .insetBounds: overscan = "insetBounds"
        case .none: overscan = "none"
        @unknown default: overscan = "\(s.overscanCompensation.rawValue)"
        }
        let i = s.overscanCompensationInsets
        let safe = GlassesSceneDelegate.glassesWindow?.safeAreaInsets ?? .zero
        let size = m?.size ?? .zero
        let mode = "currentMode \(Int(size.width))x\(Int(size.height)) (pixel aspect \(m?.pixelAspectRatio ?? 0))"
        let native = "nativeBounds \(Int(s.nativeBounds.width))x\(Int(s.nativeBounds.height))"
        let points = "bounds \(Int(s.bounds.width))x\(Int(s.bounds.height)) pt, scale \(s.scale), nativeScale \(s.nativeScale)"
        let rate = "maximumFramesPerSecond \(s.maximumFramesPerSecond)"
        let insets = "overscanCompensation \(overscan), overscan insets \(i.top) \(i.left) \(i.bottom) \(i.right), "
            + "window safe area \(safe.top) \(safe.left) \(safe.bottom) \(safe.right)"
        var notes = ""
        if s.maximumFramesPerSecond != 60 && s.maximumFramesPerSecond != 72 { notes += "; the glasses read records only at 60 or 72 Hz" }
        if i != .zero { notes += "; overscan insets not zero: iOS may scale the picture, so the record may not be pixel exact" }
        AppLog.line("host render test: the glasses' screen: \(mode), \(native), \(points), \(rate), \(insets)\(notes)")
    }

    // MARK: The end

    private func finish() async {
        phase = .ending
        let why = stopWhy ?? "stopped"
        status = L("Ending: scene mode 0…")
        let mine = engine.owner == .test
        // The poses were started in this run (they may have stopped since, the screen gone).
        let streamed = mine && engine.posesStarted
        // The engine's end, first half: the fixed record back on screen (the next frames), then scene mode 0 with the
        // record still drawn; the settings thread sends it only if scene mode 1 may have been taken or the poses alone
        // ran host render on this control link, then turns the glasses' log off.
        // With scene mode 1 never sent the poses alone started host render: scene mode 0 goes out all the same.
        let off: SettingsControl.TestAnswer?
        if mine {
            off = await engine.leave(posesOnLink: streamed && !sceneAsked ? links : nil)
        } else {
            // The engine never became the test's: nothing was drawn or streamed; the step still ends this run's hold.
            GlassesControl.shared.endTest()
            off = await GlassesControl.shared.testStep(.sceneOff(tries: HostRenderTestPlan.sceneOffTries, posesOnLink: nil), timeoutS: 30)
        }
        let posesOnly = "scene mode 1 was never sent, and the glasses leave host render when the record and the poses stop"
        if let off, let r = off.result {
            AppLog.line("host render test: scene mode 0 answered, result \(r)")
        } else if off != nil {
            AppLog.line("host render test: scene mode 0: " + (sceneAsked || sceneMayBeOn ? "not answered or not sent; the next control link turns it off if needed"
                : streamed ? "not answered or not sent; \(posesOnly)" : "not needed"))
        } else if !sceneAsked && !sceneMayBeOn && streamed {
            AppLog.line("host render test: scene mode 0: no answer from the settings thread; \(posesOnly)")
        } else {
            AppLog.line("host render test: scene mode 0: no answer from the settings thread; the next control link turns it off if needed")
        }
        if mine { engine.removeRecords() }
        if streamed {
            let t = HostRenderLink.shared.takeTiming()
            let since = ProcessInfo.processInfo.systemUptime - timingAt
            if t.stats.sends > 0 { AppLog.line("host render test: poses, last window: " + t.stats.line(seconds: since, options: t.options)) }
            let fi = HostRenderLink.shared.takeFrameInfoStats()
            if fi.sent + fi.failed > 0 { AppLog.line("host render test: frame info, last window: \(fi.sent) sent, \(fi.failed) not") }
        }
        // The pose stream stopped and back as it always was, and the fusion's tilt as it always was (the engine's).
        if mine { engine.stopPoses() }
        if let began = tiltHoldAtStart {
            let now = Probe.shared.tiltHold()
            let steps = now.steps - began.steps
            let held = now.held - began.held
            if now.fusion != began.fusion {
                AppLog.line("host render test: the head tracking was started afresh during the run; how often the tilt was held is not known")
            } else if steps > 0, held >= 0, held <= steps, held > 0 || timing.holdTilt {
                AppLog.line("host render test: the tilt followed the gyro alone in \(held) of the head tracking's \(steps) steps while the poses went (\(held * 100 / steps)%; the whole run, whatever the option was set to in it): above \(Int(PoseTiming.tiltHoldDegS)) deg/s and \(HeadFusion.tiltHoldAfterNs / 1_000_000) ms after, \(HeadFusion.tiltHoldMaxNs / 1_000_000_000) s in one go at most")
            }
        }
        tiltHoldAtStart = nil
        if let began = tiltReleasesAtStart {
            let now = Probe.shared.tiltReleases()
            if now.fusion == began.fusion, now.all >= began.all {
                let mine = Array(now.kept.suffix(min(now.all - began.all, now.kept.count)))
                AppLog.line(HostRenderTestPlan.tiltReleasesLine(mine, all: now.all - began.all))
            }
        }
        tiltReleasesAtStart = nil
        let biasAtEnd = Probe.shared.biasState()
        AppLog.line(HostRenderTestPlan.biasLine(biasAtEnd.state, sinceOpen: biasAtEnd.sinceOpen, when: "as the test ends",
                                                legacySeed: biasAtEnd.legacySeed))
        if let began = pullAtStart {
            let now = Probe.shared.pullSteps()
            let followed: Int = now.followed - began.followed
            let gentle: Int = now.gentle - began.gentle
            if now.fusion != began.fusion {
                AppLog.line("host render test: the head tracking was made anew during the run; the pull's steps not counted")
            } else if followed > 0, gentle >= 0, gentle <= followed {
                AppLog.line(HostRenderTestPlan.pullLine(followed: followed, gentle: gentle, asked: timing.gentleTilt))
            }
        }
        pullAtStart = nil
        Probe.shared.setGyroMatrix(nil)
        factoryGyroSaid = nil
        GlassesNetLog.shared.watch(nil)
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers.removeAll()
        // The status lines still on their way to the main queue are taken before the summary.
        await Task.yield()
        AppLog.line("host render test: 3D side by side \(confirmed3D ? "was confirmed (10273 read 1)" : "was not confirmed"); the glasses are "
                    + "left in whatever mode they are in now (screen \(screenText())), no 2D asked; only scene mode and the glasses' log "
                    + "were put back (and Frame Rate Boost set off, if an earlier run had left it on: the lines above), and the settings jobs "
                    + "held during the test now run")
        let summary = HostRenderTestPlan.summary(seen, sceneAnswer: sceneAnswer, sceneSent: sceneAsked, confirmed3D: confirmed3D, why: why,
                                                 noSceneMode: noScene)
        AppLog.line("host render test: done: \(summary)")
        if checkedRecords > 0 {
            AppLog.line("host render test: encoder self-check (our bytes and image, not what leaves the phone): \(checkedRecords) records, "
                        + (badRecords == 0 ? "all exactly as encoded" : "\(badRecords) NOT as encoded"))
        }
        if streamed { AppLog.line("host render test: \(turnWatch.summary)") }
        let result: String
        if !sceneAsked && !streamed && !seen.scene1 {
            result = L("Host render was not tried.")
        } else if seen.held {
            result = L("The glasses took host render in 3D (scene 1, tracker 100).")
        } else if seen.scene1 {
            result = L("The glasses went to scene 1, but never with their remote tracker.")
        } else {
            result = L("No scene 1 seen: the glasses did not take host render.")
        }
        let src = seen.srcSizes.isEmpty ? "" : " src " + seen.srcSizes.joined(separator: ", ")
            + " (" + String(format: L("full size: %@"), HostRenderTestPlan.srcVerdict(seen)) + ")"
        status = result + " " + String(format: L("Ended: %@."), why) + src
        if mine { engine.release() }
        running = false
        phase = .idle
        engine.endBackground()
        // "Glasses hold the Space" may start again now.
        HostRenderLive.shared.update()
    }
}
