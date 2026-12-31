import Foundation
import PocketXRCore

/// The glasses' own settings over their USB network (the Aura and the One family), with PocketXRCore's
/// SettingsControl, ported from the Steam Deck and used by the Mac: for head tracking, Spatial Anchor and Ultrawide
/// off and follow mode; for Steady mode, Ultrawide on and the glasses' Spatial Anchor, so the glasses hold one wide
/// canvas themselves.
///
/// iOS cannot read which glasses are plugged in (no USB access), so the model follows the sensor axes chosen in the
/// probe screen: the Aura, or the One family. Whether iOS brings up the USB network at all is untested
/// (docs/STATUS.md); without it this never starts, and Steady mode is drawn by the app alone, for glasses that hold
/// the picture themselves (the One series in Anchor mode, the VITURE Beast).
@MainActor
final class GlassesControl {
    static let shared = GlassesControl()

    private var control: SettingsControl?
    private var one = false
    private(set) var state = SettingsControl.State()
    var onState: ((SettingsControl.State) -> Void)?
    /// Build 40: the settings controls started so far: a new number is a new control, whose State.pictureReads counts
    /// from 0 again (SpaceController counts the readings after a screen change against the control it asked).
    private(set) var controlRun = 0

    /// Starts once the glasses' sensor stream is up over their USB network (not the Simulator's test host).
    func startIfLinked(one: Bool) {
        guard control == nil, UserDefaults.standard.string(forKey: "PXRProbeHost") == nil else { return }
        let glasses = one ? Glasses(name: "XREAL One", family: .one, vendor: Glasses.xreal, product: 0x0437)
                          : Glasses(name: "XREAL Aura", family: .aura, vendor: Glasses.xreal, product: 0x043A)
        // Build 40, review: the number this control will have, so a state it sends after it was stopped (its thread ends
        // only at its next turn) is dropped: its pictureReads would count against the new control's.
        let run = controlRun + 1
        let c = SettingsControl(glasses: glasses) { s in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard GlassesControl.shared.controlRun == run, GlassesControl.shared.control != nil else { return }
                    let ended = s.steadyNotKept > GlassesControl.shared.state.steadyNotKept
                    GlassesControl.shared.state = s
                    GlassesControl.shared.onState?(s)
                    // Build 40: the Space's field of view follows the glasses' size factor and Ultrawide.
                    SpaceController.shared.useGlassesFov()
                    // Android 1.6.29: the glasses restart in Ultrawide, so Steady mode ended; the app forgets it too.
                    if ended { SpaceController.shared.steadyNotKept() }
                }
            }
        }
        // PC VR's two eyes want 3D, and so does the Space since per-window depth (18 Dec 2026, Mike: Full SBS);
        // Desktop and Steady mode draw one flat picture and stay in 2D.
        c.want3D = { PcVrSession.wants3D || SpaceStereo.wanted }
        // Build 29: the factory calibration is read only while the head tracking stream reports (Android 1.6.40).
        c.trackingReporting = { Probe.shared.streamReporting }
        // Build 34: a settings job held while "Glasses hold the Space" runs ends host render first (HostRenderLive).
        c.onHeldJob = { what, run in
            DispatchQueue.main.async { MainActor.assumeIsolated { HostRenderLive.shared.settingsJobWaiting(what, run: run) } }
        }
        // Spatial Anchor and Ultrawide read every few seconds while "Glasses hold the Space" is on (setWatch).
        c.setWatch(watch)
        control = c
        controlRun = run
        self.one = one
        c.start()
        AppLog.line("glasses: control link started for the \(glasses.name)")
        // 18 Dec 2026, Mike's iPhone + Aura (build 18): Steady mode came back on at start before the link was up, so
        // nothing reached the glasses, the link then put them in 3DoF, and the Space was drawn held to the head. Steady
        // mode already on is sent to the glasses as soon as the link starts.
        if SpaceController.shared.steady {
            AppLog.line("glasses: Steady mode was on before the link: asking the glasses for it now")
            c.setSteady(true)
        }
        // 0.2.1 (Android 1.1.9, issue 31; the first iPhone report): the One's own Anchor mode turns the picture back a
        // second time, so its setup steps show by themselves the first time a One family pair is found.
        if GlassesSetup.showOnPlug(family: glasses.family, seen: UserDefaults.standard.bool(forKey: GlassesSetup.seenKey)),
           !AppModel.shared.glassesSetupCard {
            AppModel.shared.glassesSetupCard = true
            AppLog.line("glasses: setup card shown on the phone (Follow mode, not Anchor; Stabilizer off)")
        }
    }

    /// 0.1.1: the glasses turned out to be the other model (the axes switch, or gravity): the link starts again as it.
    func use(one: Bool) {
        guard let c = control, self.one != one else { return }
        c.stop()
        control = nil
        state = SettingsControl.State()
        AppLog.line("glasses: control link stopped, to start again as the \(one ? "XREAL One" : "XREAL Aura")")
        // Build 40: nothing read now: the Space's field of view goes back to the published one, or holds the last measured
        // angle for the same pick and screen until the new control has read the size factor (SpaceFov.decide).
        SpaceController.shared.useGlassesFov()
        startIfLinked(one: one)
    }

    /// Steady mode in the glasses (Ultrawide and their Spatial Anchor). Nothing is sent without the control link.
    func setSteady(_ on: Bool) { control?.setSteady(on) }

    var linked: Bool { control != nil && state.link }

    /// Build 29: the glasses' factory calibration, once a control link has read it (SettingsControl.readCalibrationIfDue).
    var factoryCalibration: FactoryCalibration? { control?.factoryCalibration }

    /// Build 43: one was read but not kept (SettingsControl.factoryCalibrationDropped).
    var factoryCalibrationDropped: Bool { control?.factoryCalibrationDropped ?? false }

    /// The control link was started for the One family (host render's glasses).
    var isOne: Bool { control != nil && one }

    /// Build 40: the glasses' picture read at the settings thread's next idle turn, after the glasses' screen changed
    /// (SettingsControl.readPictureSoon): the number State.pictureReads has to pass for a reading taken after it, nil with
    /// no control.
    func readPictureSoon() -> Int? { control?.readPictureSoon() }
    /// Build 41: a reference waiting to be confirmed is dropped (SettingsControl.forgetPendingReference).
    func forgetPendingReference() { control?.forgetPendingReference() }

    // MARK: Host render: the test (HostRenderTest) and "Glasses hold the Space" (HostRenderLive)

    /// The test is starting (its steps may send) or has ended (a step still queued sends nothing but scene mode 0).
    func beginTest() { control?.beginTest() }
    func endTest() { control?.endTest() }
    /// "Glasses hold the Space" is starting a run (SettingsControl.beginLive); endTest ends it as it ends the test.
    /// Its run's number (nil with no control link), for releaseLiveHold.
    func beginLive() -> Int? { control?.beginLive() }
    /// A hold of run [run] with no run of the live mode's under way to end it: it ends now (SettingsControl).
    func releaseLiveHold(run: Int) { control?.releaseLiveHold(run: run) }
    /// "Glasses hold the Space" on: Spatial Anchor and Ultrawide re-read every few seconds; kept for a later link.
    private var watch = false
    func setWatch(_ on: Bool) {
        guard on != watch else { return }
        watch = on
        control?.setWatch(on)
    }
    /// The test's record is on the glasses' screen (scene mode 1 is refused without it).
    func setTestRecordShown(_ shown: Bool) { control?.setTestRecordShown(shown) }

    /// Runs one step of host render (the test's, or the live mode's) on the settings thread and waits up to [timeoutS] for what it did; nil with
    /// no control link or no answer in time (the step may still run later: endTest keeps it from sending).
    func testStep(_ step: SettingsControl.TestStep, timeoutS: Double) async -> SettingsControl.TestAnswer? {
        guard let c = control else { return nil }
        return await withCheckedContinuation { (k: CheckedContinuation<SettingsControl.TestAnswer?, Never>) in
            let once = ResumeOnce(k)
            c.hostRenderTest(step) { a in once.resume(a) }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeoutS) { once.resume(nil) }
        }
    }

    /// Queues one step of host render on the settings thread now, its answer not waited for (in order with the steps
    /// before and after it).
    func queueStep(_ step: SettingsControl.TestStep) { control?.hostRenderTest(step) { _ in } }

    /// Puts the glasses' settings right again (after PC VR asks for 3D or ends).
    func apply() { control?.apply() }

    // MARK: Build 39: the field of view check (FovCheck)

    /// The check is starting: the glasses' own picture is read every few seconds (SettingsControl.beginFovCheck). Its
    /// run number, nil with no control link.
    func beginFovCheck() -> Int? { control?.beginFovCheck() }
    /// The check has ended: no more reads, and an "on" for its log still queued sends nothing.
    func endFovCheck() { control?.endFovCheck() }

    /// The check's glasses' log on (for control link number [link], check run [run]) or off, on the settings thread in
    /// turn with everything else; waits up to [timeoutS] for whether it was done. nil with no control link or no answer
    /// in time (the job may still run later).
    func fovCheckLog(on: Bool, link: Int, run: Int, timeoutS: Double) async -> Bool? {
        guard let c = control else { return nil }
        return await withCheckedContinuation { (k: CheckedContinuation<Bool?, Never>) in
            let once = ResumeOnce(k)
            c.fovCheckLog(on: on, link: link, run: run) { ok in once.resume(ok) }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeoutS) { once.resume(nil) }
        }
    }

    // MARK: Build 42: the Eye video probe (EyeProbe)

    /// The probe is starting (SettingsControl.beginEyeProbe): its run number, nil when it may not or with no control link.
    func beginEyeProbe() -> Int? { control?.beginEyeProbe() }

    /// 10113 (for control link number [link], probe run [run]) on the settings thread in turn with everything else; waits up
    /// to [timeoutS] for what was done. nil with no control link or no answer in time (the job may still run later, and
    /// sends nothing once eyeVideoStop was called).
    /// [alive]: whether the phone's connection to 52995 is still open, asked on the settings thread just before the send.
    func eyeVideoStart(link: Int, run: Int, timeoutS: Double,
                       alive: @escaping @Sendable () -> Bool) async -> SettingsControl.EyeVideoSend? {
        guard let c = control else { return nil }
        return await withCheckedContinuation { (k: CheckedContinuation<SettingsControl.EyeVideoSend?, Never>) in
            let once = ResumeOnce(k)
            c.eyeVideoStart(link: link, run: run, alive: alive) { r in once.resume(r) }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeoutS) { once.resume(nil) }
        }
    }

    /// The probe has ended: 10114 next on the settings thread, if it is due; waited for as eyeVideoStart is.
    func eyeVideoStop(run: Int, timeoutS: Double) async -> SettingsControl.EyeVideoSend? {
        guard let c = control else { return nil }
        return await withCheckedContinuation { (k: CheckedContinuation<SettingsControl.EyeVideoSend?, Never>) in
            let once = ResumeOnce(k)
            c.eyeVideoStop(run: run) { r in once.resume(r) }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeoutS) { once.resume(nil) }
        }
    }
}

/// Whether the Space wants the glasses in 3D side by side (read on the glasses' settings thread).
enum SpaceStereo {
    nonisolated(unsafe) static var wanted = false
}

/// A continuation resumed once: by the first of an answer and a timeout.
final class ResumeOnce<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var k: CheckedContinuation<T, Never>?

    init(_ k: CheckedContinuation<T, Never>) { self.k = k }

    func resume(_ value: T) {
        lock.lock()
        let k = self.k
        self.k = nil
        lock.unlock()
        k?.resume(returning: value)
    }
}
