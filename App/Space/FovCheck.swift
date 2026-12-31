import PocketXRCore
import UIKit

/// Build 39: the field of view check (Settings, Developer, "Field of view check (60 s)"; PocketXRCore's FovCheckPlan and
/// FovCheckLog, docs/FIELD-OF-VIEW.md): 60 s in which the wearer changes the picture size and distance in the glasses'
/// own menu, in 2D and 3D, while the app logs what the glasses draw (their compositor's status line: the virtual screen,
/// its size and distance, and the fov factor) beside the model of it (GlassesOptics.monitorQuad) and the angle the app
/// draws at, so the report shows how tall the glasses' own picture really is in their normal mode. It changes nothing
/// the app draws.
///
/// Build 40: the app now draws the Space at the angle this check measured (GlassesOptics.monitorFovYDeg, from the size
/// factor the settings thread keeps reading outside the check too); the check's "app draws" is that angle as in use.
///
/// Commands: reads of 10425 (the menu's diagonal), 10397 (size factor), 10400 (distance), 10421 (space mode), 10277
/// (Ultrawide) and 10273 (3D) every 3 s (SettingsControl.readForFovCheck); the glasses' log on as host render turns it
/// on (the phone listens, then 10280 = 1; SettingsControl.netLogStart), and off at the end (10280 empty, the listener
/// closed; netLogStop). Nothing else is set. Only on the One family with the control link open, and only while neither
/// the host render test nor a run of "Glasses hold the Space" is under way; "Glasses hold the Space" stays paused while
/// it runs (HostRenderLivePlan.Block.fovCheck) and the test refuses to start.
///
/// It ends after 60 s, on a second press, when the control link is lost or a new one opens, when the app goes to the
/// background, or when the glasses' screen goes. A link lost mid-check leaves the glasses' log to the next link, which
/// turns it off (SettingsControl.netLogLeftOn).
@MainActor
final class FovCheck: ObservableObject {
    static let shared = FovCheck()

    @Published private(set) var running = false
    /// A short line for the phone: what the check is doing, then how it ended.
    @Published private(set) var status = ""
    /// Why the button can't start the check now (shown under it, the button disabled), or nil.
    @Published private(set) var unavailable: String?

    private var log: FovCheckLog?
    private var startedAt = 0.0
    /// The control link (SettingsControl.State.linksOpened) and the settings thread's run number the check is on.
    private var links = 0
    private var run = 0
    private var stopWhy: String?
    private var ending = false
    private var timer: Timer?
    private var observers = [NSObjectProtocol]()
    private var background = UIBackgroundTaskIdentifier.invalid

    private init() {}

    /// Once, as the app starts: why the button can't start the check, kept up to date, and the check's own ticks.
    func setUp() {
        guard timer == nil else { return }
        observers.append(NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil,
                                                                queue: .main) { _ in
            MainActor.assumeIsolated { FovCheck.shared.wentToBackground() }
        })
        let t = Timer(timeInterval: 0.5, repeats: true) { _ in
            MainActor.assumeIsolated { FovCheck.shared.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// The button: starts the check, or ends it while it runs.
    func press() {
        if running { stop("the button was pressed again") } else { start() }
    }

    /// Why the check can't start now, or nil.
    private func refusal() -> String? {
        let glasses = GlassesControl.shared
        // Review, build 39: the link first, as isOne needs a control link (a One without the USB network was told
        // "Only with XREAL One family glasses").
        if !Probe.shared.snapshot.axesOne { return L("Only with XREAL One family glasses") }
        if !glasses.linked { return L("Needs the glasses' control link") }
        if !glasses.isOne { return L("Only with XREAL One family glasses") }
        if GlassesSceneDelegate.screen == nil || GlassesSceneDelegate.glassesWindow == nil {
            return L("Needs the glasses connected as a screen")
        }
        if HostRenderTest.shared.running { return L("Off while the host render test runs") }
        if HostRenderLive.shared.busy { return L("Off while host render runs (Glasses hold the Space)") }
        return nil
    }

    private func tick() {
        if !running {
            let why = refusal()
            if why != unavailable { unavailable = why }
            return
        }
        guard !ending else { return }
        let glasses = GlassesControl.shared
        let now = ProcessInfo.processInfo.systemUptime
        if now - startedAt >= FovCheckPlan.runS { stop("the \(Int(FovCheckPlan.runS)) s ended"); return }
        if !glasses.isOne { stop("the glasses picked are no longer of the One family"); return }
        if !glasses.linked { stop("the control link was lost"); return }
        if glasses.state.linksOpened != links { stop("a new control link opened (the old one closed)"); return }
        if GlassesSceneDelegate.screen == nil { stop("the glasses' screen went away"); return }
        takeReadings(now: now)
        let left = max(1, Int((FovCheckPlan.runS - (now - startedAt)).rounded(.up)))
        let seen = log?.statusLines ?? 0
        status = String(format: L("Running: %ld s left; %ld status lines from the glasses"), left, seen)
    }

    /// What the control link read lately (the settings thread reads it every 3 s), logged when it changes.
    private func takeReadings(now: Double) {
        guard var l = log else { return }
        for line in l.readings(readings(), now: now) { AppLog.line(line) }
        log = l
    }

    private func readings() -> FovCheckPlan.Readings {
        let s = GlassesControl.shared.state
        return FovCheckPlan.Readings(diagonalInches: s.oneDiagonalInches, size: s.oneSize, distance: s.oneDistance,
                                     spaceMode: s.oneSpaceMode, ultrawide: s.ultrawide, stereo: s.stereo)
    }

    /// What a status line is set beside: the displays' fx (from the factory calibration when it has been read), the
    /// angle the Space is drawn at, the glasses' screen and the readings.
    private func context() -> FovCheckPlan.Context {
        let fx = GlassesControl.shared.factoryCalibration?.displayFx
        let size = GlassesSceneDelegate.screen?.currentMode?.size ?? .zero
        return FovCheckPlan.Context(fx: fx ?? GlassesOptics.monitorFallbackFx, fxFromCalibration: fx != nil,
                                    appFovYDeg: drawnFovYDeg, screenWidth: Int(size.width), screenHeight: Int(size.height),
                                    readings: readings())
    }

    /// Build 40: the angle the Space is drawn at now (SpaceController.useGlassesFov), no longer always the published one.
    /// Host render's own angle never applies here: the check doesn't run with it.
    private var drawnFovYDeg: Double { SpaceController.shared.view.fovYDeg }

    private func start() {
        if let why = refusal() {
            AppLog.line("fov check: not started: \(why); nothing sent")
            status = String(format: L("Not started: %@"), why)
            return
        }
        let glasses = GlassesControl.shared
        guard let number = glasses.beginFovCheck() else { return }
        // From here "Glasses hold the Space" stays paused (HostRenderLivePlan.Block.fovCheck) and the test refuses.
        running = true
        ending = false
        stopWhy = nil
        run = number
        links = glasses.state.linksOpened
        let now = ProcessInfo.processInfo.systemUptime
        startedAt = now
        log = FovCheckLog(start: now)
        HostRenderLive.shared.update()
        let fx = glasses.factoryCalibration?.displayFx
        let fxText = fx.map { String(format: "fx %.2f from the glasses' factory calibration", $0) }
            ?? String(format: "fx %.3f (the factory calibration not read yet; a 1S's)", GlassesOptics.monitorFallbackFx)
        AppLog.line("fov check: start: \(Int(FovCheckPlan.runS)) s on control link number \(links). Sends: reads of 10425 (the menu's "
                    + "diagonal), 10397 (size factor), 10400 (distance), 10421 (space mode), 10277 (Ultrawide) and 10273 (3D) every "
                    + "\(Int(FovCheckPlan.readEveryS)) s; 10280 = 1 then empty (the glasses' log). Nothing else is set. The Space is "
                    + String(format: "drawn %.1f° tall now (in 3D it follows the size factor read, in 2D not since build 41); the model uses %@. ",
                             drawnFovYDeg, fxText)
                    + "Change the picture size and distance in the glasses' menu, in 2D and 3D")
        status = L("Turning on the glasses' log…")
        // Only the parsed fields go to the log (FovCheckLog), never a raw line.
        GlassesNetLog.shared.setFiltered(true)
        GlassesNetLog.shared.watch { line in
            DispatchQueue.main.async { MainActor.assumeIsolated { FovCheck.shared.took(line) } }
        }
        takeReadings(now: now)
        let mine = number
        let link = links
        Task { @MainActor in
            let on = await GlassesControl.shared.fovCheckLog(on: true, link: link, run: mine, timeoutS: 20)
            guard self.running, !self.ending, self.run == mine else { return }
            if on == true {
                AppLog.line("fov check: the glasses' log on; their status line comes every 1000 frames (about 8 s at 120 Hz)")
            } else if on == false {
                AppLog.line("fov check: the glasses' log not on; the check goes on with the control link's reads only")
            } else {
                AppLog.line("fov check: the glasses' log: no answer from the settings thread in 20 s; the check goes on")
            }
        }
    }

    /// A kept line of the glasses' own log (on a reader thread, then here): only a status line that changed is logged,
    /// as parsed fields.
    private func took(_ line: String) {
        guard running, !ending, var l = log else { return }
        let lines = l.take(line, now: ProcessInfo.processInfo.systemUptime, context: context())
        log = l
        for out in lines { AppLog.line(out) }
    }

    /// The glasses' screen went away (sceneDidDisconnect).
    func screenGone() {
        stop("the glasses' screen went away")
    }

    private func wentToBackground() {
        guard running else { return }
        // Time to turn the glasses' log off before iOS suspends the app.
        if background == .invalid {
            background = UIApplication.shared.beginBackgroundTask(withName: "fov check") {
                MainActor.assumeIsolated { FovCheck.shared.endBackground() }
            }
        }
        stop("Pocket XR went to the background")
    }

    private func endBackground() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
    }

    /// Ends the check for [why]: no more reads, the glasses' log off, the last line.
    func stop(_ why: String) {
        guard running, !ending else { return }
        ending = true
        stopWhy = why
        AppLog.line("fov check: stopping: \(why)")
        Task { @MainActor in await self.finish() }
    }

    private func finish() async {
        let why = stopWhy ?? "stopped"
        let glasses = GlassesControl.shared
        // No more reads; an "on" still queued sends nothing (its "off" below still runs).
        glasses.endFovCheck()
        GlassesNetLog.shared.watch(nil)
        status = L("Ending: the glasses' log off…")
        // The off is queued behind anything before it on the settings thread, and ahead of whatever host render queues
        // after the check. With no control link it waits there for the next one, which turns the log off by itself
        // (netLogLeftOn), so it isn't waited for.
        // Going to the background, it is waited for longer (the background task's expiry is the backstop), so the off goes
        // out before iOS suspends the app.
        let linked = glasses.linked
        let wait: Double = !linked ? 0.5 : (background != .invalid ? 25.0 : 10.0)
        let off = await glasses.fovCheckLog(on: false, link: links, run: run, timeoutS: wait)
        let now = ProcessInfo.processInfo.systemUptime
        if var l = log {
            for line in l.readings(readings(), now: now) { AppLog.line(line) }
            log = l
            AppLog.line(l.summary(now: now, why: why))
        }
        AppLog.line(off == true ? "fov check: the glasses' log off (10280 empty, if it was on) and the phone stopped listening"
                    : "fov check: the glasses' log off: no answer from the settings thread in time"
                        + (linked ? "; the off is still queued and goes out on this link when the thread is free"
                           : " (no control link); the next control link turns it off if it was left on"))
        let statusLines = log?.statusLines ?? 0
        let changes = (log?.statusChanges ?? 0) + (log?.settingChanges ?? 0)
        log = nil
        running = false
        ending = false
        stopWhy = nil
        status = String(format: L("Done: %ld status lines, %ld changes. Ended: %@. Send the report."), statusLines, changes, why)
        endBackground()
        // "Glasses hold the Space" may start again now.
        HostRenderLive.shared.update()
    }
}
