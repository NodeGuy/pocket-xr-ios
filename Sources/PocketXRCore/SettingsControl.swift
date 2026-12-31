import Foundation

/// The glasses' own settings, kept right for "window in space" and for Steady mode, as Pocket XR does on the phone
/// and the Deck. Ported from the Deck's settingsctl.py and, for Steady mode, from Pocket XR's SteadyMode and
/// GlassesDisplayControl.
///
/// Runs on its own thread. Only commands Pocket XR has proven are sent (ControlWire.sendable), one at a time, at least
/// 3 s apart, each read back (on the Deck a Spatial Anchor set sent within a second of Ultrawide was refused).
///
///   On the Aura:  Spatial Anchor off, Ultrawide off (the app does the head tracking), follow mode, then 3D.
///   Steady mode:  2D, Ultrawide on, Ultrawide's largest screen size, then (6DoF on the Aura) Spatial Anchor on, last.
///                 The glasses then hold one flat canvas themselves, so the app draws head locked (State.steady).
///   Leaving it:   Spatial Anchor off first, Ultrawide off, the screen size and 3D as they were before.
///   Quit:         Steady mode left first, then only what this app changed is put back, then 2 s of waiting.
///
/// Steady mode has been run on the Aura with the phone and the Deck, never yet on a Mac, and never on the One series.
public final class SettingsControl: @unchecked Sendable {
    public struct State: Equatable, Sendable {
        public var link = false
        public var stereo: Int?
        /// Build 40, review: the glasses' 3D (10273) only from an answer with result 0 and the usual shape, for the
        /// Space's field of view (SpaceFov.decide): stereo above reads a refusal (or an answer of another shape) as 0,
        /// which would look like 2D and hold the angle on a side by side screen. Set by read() and the reads of the
        /// glasses' picture (readFlags); nil when refused, on a new link and with no link; an unanswered read leaves it.
        public var stereoRead: Int?
        public var anchor: Int?
        public var ultrawide: Int?
        public var busy = false
        /// Steady mode is on and its whole sequence has completed: the glasses hold the canvas, so the app draws head
        /// locked. False again once it has been left (or could not start and was put back).
        public var steady = false
        /// The glasses' screen size (10397), where the model has it: read on the Aura, and on the One series once Steady
        /// mode has been used.
        public var sizeFactor: Double?
        /// The largest screen size of the mode the glasses are in (10396).
        public var sizeMax: Double?
        /// The glasses' space mode (10421): true follow, false hover. Read on the Aura only.
        public var spaceFollow: Bool?
        /// Something the user has to do in the glasses' own menu for Steady mode (6DoF on the One series), else nil.
        public var steadyNote: String?
        /// Android 1.6.29: Steady mode was ended because these glasses restart when Ultrawide is turned on and come back
        /// without it; the app turns its switch off and forgets it. Counts up each time, so each one is seen once.
        public var steadyNotKept = 0
        /// Control links opened so far: a new number is a new link (host render stops on one).
        public var linksOpened = 0
        /// Build 42: how the newest control link was reached (ControlLink.via), for a second connection on the same
        /// interface (the Eye video probe's, GlassesNet.open(port:asControlLink:)). Empty before any link.
        public var linkVia = ""
        /// The One's space mode (10421, read only) as last read: at link open and, since build 35, every few seconds
        /// while "Glasses hold the Space" is on. Build 36: it is the menu's Anchor (build 35 on the 1S): 0 Anchor on, 1
        /// off (Follow). nil until answered with result 0 on this link (a refusal or no answer is not 0).
        public var oneSpaceMode: Int?
        /// Build 39, read only, the One family: the glasses' own picture as their menu sets it, read once on each link
        /// (once what the new link queued has run) and every few seconds during the field of view check (FovCheckPlan): the menu's diagonal in inches (10425)
        /// and its range (10424), the size factor (10397) and the distance in metres (10400). Each nil until a plain
        /// answer on this link (plainFloat, plainRange), when refused, on a new link and with no link. sizeFactor above
        /// stays Steady mode's own. Build 40: the diagonal, size factor and distance are also read every few seconds
        /// outside the check (keepPictureRead), and the app draws the Space's field of view from the size factor
        /// (GlassesOptics.monitorFovYDeg).
        public var oneDiagonalInches: Double?
        public var oneDiagonalMin: Double?
        public var oneDiagonalMax: Double?
        public var oneSize: Double?
        public var oneDistance: Double?
        /// Build 40: the reference diagonal (the screen at size factor 1.00 and 4 m) derived from those readings on this
        /// link, the best kept (GlassesOptics.monitorReference(keeping:pending:new:)): the height limit of the field of
        /// view. nil until the diagonal, size factor and distance have been read together, on a new link and with no link.
        public var oneReference: GlassesOptics.MonitorReference?
        /// Build 40, review: a reference from the last read that disagreed with the kept one, waiting for the next read
        /// to confirm it (GlassesOptics.monitorReference(keeping:pending:new:)); nil when none, on a new link, with no link.
        var oneReferencePending: GlassesOptics.MonitorReference?
        /// Build 40: reads of the glasses' picture that got the size factor (10397) answered so far by this control (the
        /// first on each link, the check's and keepPictureRead's), on every link: never counted back, not even on a new
        /// link. The app waits for it to pass the number readPictureSoon gave before it believes the size factor is the
        /// new screen mode's (SpaceFov.decide's fresh). Build 40, review: the state goes to the app at each count
        /// (PictureReadBook.passEnds), and only passes that got 10397 answered count.
        public var pictureReads = 0
        /// Build 40, third review: the size factor (10397) refused on this link (or answered with no number): nothing
        /// will read it, so the Space's field of view goes to the published figure rather than holding the last
        /// measured angle for the whole link (SpaceFov.decide's sizeRefused). False on a new link.
        public var oneSizeRefused = false
        public init() {}

        /// Build 39: the glasses' own picture, as not known (a new link, or none).
        mutating func forgetPicture() {
            oneDiagonalInches = nil
            oneDiagonalMin = nil
            oneDiagonalMax = nil
            oneSize = nil
            oneDistance = nil
            oneReference = nil
            oneReferencePending = nil
            stereoRead = nil
            oneSizeRefused = false
        }

        var pictureKnown: Bool {
            oneDiagonalInches != nil || oneDiagonalMin != nil || oneDiagonalMax != nil || oneSize != nil || oneDistance != nil
                || oneReference != nil
        }
    }

    static let setGapS = 3.0
    static let followReadS = 1.5
    static let followRetryS = 3.0
    static let followTries = 3
    static let followCheckS = 5.0
    static let followSettleS = 3.0
    static let sbsTries = 2
    static let sbsDropWindowS = 20.0
    static let tries = 2
    // Steady mode (Pocket XR's GlassesDisplayCommands: STILL_TRIES, ANCHOR_TRIES, STILL_READ_MS).
    static let steadySets = 8
    static let steadyAnchorTries = 2
    static let steadyReadS = 1.0
    /// Pocket XR gives a change 25 s on the phone; here a re-plugged display's link is waited for inside the change, so
    /// it gets longer.
    static let steadyGiveUpS = 75.0
    static let steadyLinkWaitS = 30.0
    /// How long the screen size is waited for in Ultrawide before Steady mode goes on without changing it.
    static let steadySizeWaitS = 6.0

    private enum Job {
        /// sceneOff: scene mode 0 for a scene mode 1 that may have been left on (sceneLeftOn): a quit, a crash or a link
        /// lost while the host render test had sent it.
        case apply, restore(() -> Void), steady(Bool), recentre, sceneOff
        case test(TestStep, Int, @Sendable (TestAnswer) -> Void)
        /// Build 39: the field of view check's glasses' log on (for control link number link, in check run run) or off,
        /// and whether it was done.
        case fovLog(on: Bool, link: Int, run: Int, done: @Sendable (Bool) -> Void)
        /// Build 42: the Eye video probe's 10113 (on, for control link number link in probe run run) or 10114 (off), and
        /// what was done.
        case eyeVideo(on: Bool, link: Int, run: Int, why: String, done: @Sendable (EyeVideoSend) -> Void)

        /// What a job held during host render is, for the log.
        var held: String {
            switch self {
            case .apply: return "the glasses' settings put right (3D or 2D)"
            case .steady(let on): return "Steady mode \(on ? "on" : "off")"
            case .recentre: return "the canvas recentre"
            case .restore: return "the glasses put back for a quit"
            case .sceneOff: return "scene mode 0"
            case .test: return "a host render step"
            case .fovLog(let on, _, _, _): return "the field of view check's log \(on ? "on" : "off")"
            case .eyeVideo(let on, _, _, _, _): return "the Eye's video \(on ? "on" : "off")"
            }
        }
    }

    private let glasses: Glasses
    private let onState: @Sendable (State) -> Void
    private let jobsLock = NSLock()
    private let calibrationLock = NSLock()
    private var calibration: FactoryCalibration?
    /// Build 43: one was read but had nothing the app keeps (FactoryCalibration.hasParts). With calibrationLock.
    private var calibrationDropped = false
    /// The calibration reads this control has sent (the settings thread only), the most there may be, and the control
    /// link (State.linksOpened) the last one went out on: one try a link, so two tries never go to one dead link.
    private var calibrationTriesUsed = 0
    static let calibrationTriesMax = 2
    private var calibrationTriedOnLink = 0
    /// The link has to have been open this long before the read, so what a new link sets up goes first.
    static let calibrationAfterS = 3.0
    private var jobs = [Job]()
    private var link: ControlLink?
    private var stopped = false
    private var state = State()
    private var followTriesUsed = 0
    private var lastFollowCheck = Date.distantPast
    private var followSentAt = Date.distantPast
    private var sbsTriesUsed = 0
    private var sbsFirstAt: Date?
    private var weSet3D = false
    /// The last set of any kind, so two are never closer than [setGapS].
    private var lastSetAt = Date.distantPast
    private var linkOpenedAt = Date.distantPast
    // Steady mode. All of it is touched on the settings thread only.
    /// Steady mode is asked for (being entered, or held).
    private var steadyWanted = false
    /// Its sequence completed and the glasses hold the canvas.
    private var steadyHeld = false
    /// The kind it was entered as: coming in the setting decides, going out the kind it was decides.
    private var steadySix = false
    /// Steady mode was used this run, so these glasses' screen size is read too (the One series is otherwise left alone).
    private var steadyUsed = false
    private var before: SteadyPlan.Before?
    private var weChangedSize = false
    private var lastDropAt: Date?
    /// The glasses refused or never answered the screen size on this link: not asked again, nothing there to change.
    private var sizeUnanswered = false
    private var sizeSilent = 0
    /// Android 1.6.29: when Pocket XR last turned Ultrawide on (Steady mode on, or put back after a re-plug), until it
    /// holds on a settled link (SteadyPlan.replugLoop).
    private var lastPutBackAt: Date?
    /// Android 1.6.38: when Steady mode was last turned off, and how many times Ultrawide was turned off again since
    /// (a turn on that the glasses took late, after the off).
    private var steadyOffAt: Date?
    private var lateUltrawideFixes = 0

    /// The app's "3D side by side" setting.
    public var want3D: @Sendable () -> Bool = { true }
    /// Build 29: the head tracking stream of the glasses plugged in now is sending its reports. The factory
    /// calibration is read only while it is (readCalibrationIfDue); never, unless the app says so.
    public var trackingReporting: @Sendable () -> Bool = { false }
    /// The app's "Steady mode in 6DoF" setting. Used only on glasses that can ([Glasses.sixDofCapable]).
    public var steadySixDof: @Sendable () -> Bool = { true }

    public init(glasses: Glasses, onState: @escaping @Sendable (State) -> Void) {
        self.glasses = glasses
        self.onState = onState
    }

    public func start() {
        let t = Thread { [weak self] in self?.run() }
        t.name = "Pocket XR glasses settings"
        t.start() // each new link applies the settings (open)
    }

    /// Puts the settings right again (after the 3D setting changed).
    public func apply() { enqueue(.apply) }

    /// Puts the glasses back for normal use, then calls [done] (on the settings thread).
    public func restore(done: @escaping () -> Void) {
        // Quitting: setting the glasses up no longer matters, and must not run first. Seen on Windows, 17 Nov 2026:
        // the glasses reconnected a second before a quit, and the set-up it queued asked for 3D after the quit.
        jobsLock.lock()
        leaving = true
        jobs.removeAll(where: { (j: Job) -> Bool in
            switch j {
            case .apply, .steady, .sceneOff: return true
            default: return false
            }
        })
        jobs.insert(.restore(done), at: 0)
        // Build 42: and before it, 10114 if the Eye's video is on.
        endEyeProbeLocked("the app is quitting")
        jobsLock.unlock()
    }

    /// The glasses are being put back for a quit: a new link sets nothing up.
    private var leaving = false

    /// Queues entering or leaving Steady mode. State.steady turns true when the whole sequence has completed, and
    /// false when it has been left. Only on glasses that are offered it ([Glasses.steadyCapable]); elsewhere nothing
    /// is sent. An earlier request still waiting is replaced.
    public func setSteady(_ on: Bool) {
        jobsLock.lock()
        jobs.removeAll(where: { (j: Job) -> Bool in
            if case .steady = j { return true }
            return false
        })
        jobs.append(.steady(on))
        jobsLock.unlock()
    }

    /// In Steady mode: the glasses' own recentre (10279), which slides their canvas in front of the head. Does nothing
    /// outside Steady mode.
    public func recentreCanvas() {
        jobsLock.lock()
        jobs.removeAll(where: { (j: Job) -> Bool in
            if case .recentre = j { return true }
            return false
        })
        jobs.append(.recentre)
        jobsLock.unlock()
    }

    /// Whether scene mode 1 was sent on this link (settings thread): only the host render test sends it, and only with
    /// its "90 Hz" option. Build 34: "Glasses hold the Space" no longer sends it (the poses alone start host render).
    private var sceneSent = false

    /// Scene mode 1 may have been taken and no 0 answered since, kept across launches: a quit, a crash or a link lost
    /// while host render ran leaves the glasses in it (their menu stopped), so the next One link turns it off. Set
    /// before 1 is sent (an answer may never come back); cleared by any answer to 0, refused or not, or after
    /// [sceneOffTries] links with no answer, so a pair that won't answer isn't asked on every link forever.
    static let sceneLeftOnKey = "PXRSceneModeLeftOn"
    static let sceneOffTries = 3
    private static var sceneLeftOn: Bool {
        get { UserDefaults.standard.bool(forKey: sceneLeftOnKey) }
        set { UserDefaults.standard.set(newValue, forKey: sceneLeftOnKey) }
    }
    private var sceneOffUnanswered = 0
    /// Build 27: an off for Frame Rate Boost is due in this run (settings thread): set by the boost step, cleared by
    /// testBoostOff as it starts.
    private var boostSetByTest = false
    /// A run of builds 27 to 30 set Frame Rate Boost on and its off was not confirmed since, kept across launches (a
    /// lost link, a quit). The next run of the test that gets a plain answer to its read sets it off, whether it reads
    /// on or off (the read is not known to follow the set). The test no longer sets it on, so nothing sets this now.
    static let boostLeftOnKey = "PXRFrameRateBoostLeftOn"
    private static var boostLeftOn: Bool {
        get { UserDefaults.standard.bool(forKey: boostLeftOnKey) }
        set { UserDefaults.standard.set(newValue, forKey: boostLeftOnKey) }
    }
    /// The glasses' net log was turned on on this link (host render), to be turned off with it.
    private var netLogOn = false
    /// Build 35, review: the glasses' net log was turned on (10280 = 1) and no 10280 empty has been answered since, kept
    /// across links and launches: a link lost mid-run turns off only the phone's side, so the next link on the One
    /// family sends 10280 empty once (openLink).
    static let netLogLeftOnKey = "PXRNetLogLeftOn"
    private static var netLogLeftOn: Bool {
        get { UserDefaults.standard.bool(forKey: netLogLeftOnKey) }
        set { UserDefaults.standard.set(newValue, forKey: netLogLeftOnKey) }
    }
    /// The host render test has ended (jobsLock): its steps still queued send nothing, but scene mode 0.
    private var testOver = true
    /// The host render test's run (jobsLock), counted up by beginTest: a step queued in an earlier run never sends in a
    /// later one.
    private var testRun = 0
    /// The host render test is live (jobsLock): other jobs are held (nextJob). Also live host render ("Glasses hold the
    /// Space", build 34) from its start step (TestStep.liveStart) until its scene mode 0.
    private var testLive = false
    /// The session is live host render's (jobsLock), not the test's: a job held asks the app to end host render now
    /// (onHeldJob), so it waits only for scene mode 0, not for as long as host render runs.
    private var liveSession = false
    /// The run (testRun) whose hold testLive is (jobsLock): only that run's scene mode 0 step ends it (review, build 34:
    /// a run begun while an earlier one's step still waited must not let the jobs it held go on before that step).
    private var holdRun = 0
    /// onHeldJob was called in this hold (jobsLock).
    private var heldSaid = false
    /// Live host render holds a settings job (on the settings thread, with what it is and the run holding it): the app
    /// ends host render, whose scene mode 0 step lets the job go on. Called once a hold.
    public var onHeldJob: @Sendable (String, Int) -> Void = { _, _ in }
    /// Build 34, review: "Glasses hold the Space" is on (jobsLock; setWatch). Spatial Anchor and Ultrawide are read
    /// again every watchS while it is (on the One family, never during the test), so a change in the glasses' own menu
    /// is seen: Ultrawide ends host render, and Anchor sets how the Space is drawn (unconfirmed, build 35). Build 35: the
    /// One's space mode (10421, read only) too, with each change of it and of 10404 logged.
    private var watching = false
    static let watchS = 3.0
    private var lastWatchAt = Date.distantPast
    /// 10404 and 10421 as last logged (settings thread), so each change is logged once.
    private var anchorSaid: Int?
    private var spaceModeSaid: Int?
    /// Build 39: the field of view check runs (jobsLock; beginFovCheck, endFovCheck): the glasses' own picture is read
    /// every FovCheckPlan.readEveryS (readForFovCheck), and its log may be turned on for run [fovRun] only.
    private var fovWatching = false
    /// Build 41: counts forgetPendingReference's calls, under jobsLock; notedReferenceEpoch is the last one
    /// noteReference saw (the settings thread's own).
    private var referenceEpoch = 0
    private var notedReferenceEpoch = 0
    private var fovRun = 0
    /// Build 42: the Eye video probe (jobsLock; beginEyeProbe, eyeVideoStop): run [eyeRun] may send 10113 while
    /// eyeWanted; eyeSentLink is the control link (State.linksOpened) 10113 went out on, set before it is sent and 0
    /// once its 10114 is on its way or that link has closed.
    private var eyeWanted = false
    /// Build 42, review: whether the phone's connection to 52995 is still open, asked just before 10113 is sent (the
    /// job may have waited behind others, and the glasses may have closed the connection meanwhile). The probe's own.
    private var eyeAlive: (@Sendable () -> Bool)?
    private var eyeRun = 0
    private var eyeSentLink = 0
    /// When the check's reads last ended, and for which run (settings thread): a new run reads at once.
    private var lastFovReadAt = Date.distantPast
    private var fovReadRun = 0
    /// Build 39: the check's reads given up on this link, refused or twice unanswered, so a pair that doesn't know one
    /// isn't asked every 3 s (each unanswered read waits 3 s). Build 40: keepPictureRead's rules beside them, the passes
    /// and their count (State.pictureReads) and the app's ask for one soon (readPictureSoon). Build 40, review: kept in a
    /// PictureReadBook (jobsLock, as readPictureSoon comes from the app's thread), which the unit tests check.
    private var pictureBook = PictureReadBook()
    /// Build 39 (settings thread): the control link (State.linksOpened) the glasses' own picture was last read on.
    private var pictureReadOnLink = 0
    /// Build 40 (settings thread): when keepPictureRead's reads last ended.
    private var lastPictureKeepAt = Date.distantPast
    /// The app has the test's record on the glasses' screen now (jobsLock): scene mode 1 needs it.
    private var testRecordShown = false
    /// A 0 with no answer was already counted on this link.
    private var sceneOffCountedOnLink = false

    /// One scene mode request; its answer, or nil.
    private func sceneRequest(_ l: ControlLink, _ on: Bool) -> ControlWire.Answer? {
        let what = "scene mode \(on ? 1 : 0), host render \(on ? "on" : "off")"
        let a: ControlWire.Answer? = (try? l.request(what) { try ControlWire.sceneModeFrame($0, on: on) }) ?? nil
        if let a, a.result != 0 { plog("settings: \(what): refused, result \(a.result)") }
        return a
    }

    /// Scene mode 0, if scene mode 1 may have been taken (on this link, or left on: sceneLeftOn), then the glasses' log
    /// off if it was on. Build 34: the old "Glasses hold the Space" (2D, scene mode 1 with the glasses' log, never held
    /// on a 1S) is gone, and with it the on half of this; the off stays for a scene mode 1 the test may have left on.
    private func sendSceneModeOff() {
        // Host render is for the One family only: an Aura is never sent scene mode, on or off.
        guard glasses.family == .one, let l = link, !l.closed else { return }
        // Scene mode 0 first, as xreal-spatial-desk, then the glasses' log off.
        defer { netLogStop(l) }
        guard sceneSent || Self.sceneLeftOn else { return }
        if sceneRequest(l, false) != nil {
            sceneOffUnanswered = 0
            Self.sceneLeftOn = false
        } else if !sceneOffCountedOnLink {
            // Counted once a link, so a link that is closing (an unplug) doesn't use up the tries.
            sceneOffCountedOnLink = true
            sceneOffUnanswered += 1
            if sceneOffUnanswered >= Self.sceneOffTries {
                plog("settings: scene mode 0 got no answer on \(sceneOffUnanswered) links; no longer asked")
                Self.sceneLeftOn = false
            }
        }
        sceneSent = false
    }

    public func stop() {
        jobsLock.lock()
        stopped = true
        // The thread ends without running what is queued: the host render test's steps are answered now, unsent.
        var unanswered = [@Sendable (TestAnswer) -> Void]()
        var fovUnanswered = [@Sendable (Bool) -> Void]()
        var eyeUnanswered = [@Sendable (EyeVideoSend) -> Void]()
        for j in jobs {
            if case .test(_, _, let done) = j { unanswered.append(done) }
            if case .fovLog(_, _, _, let done) = j { fovUnanswered.append(done) }
            if case .eyeVideo(_, _, _, _, let done) = j { eyeUnanswered.append(done) }
        }
        jobs.removeAll(where: { (j: Job) -> Bool in
            switch j {
            case .test, .fovLog, .eyeVideo: return true
            default: return false
            }
        })
        fovWatching = false
        eyeWanted = false
        let eyeOn = eyeSentLink != 0
        eyeSentLink = 0
        jobsLock.unlock()
        // Build 42: the link is still open, so 10114 goes out on it before it is closed here. From this thread, as the
        // settings thread may be in the middle of something; half a second at most.
        if eyeOn, let l = link, !l.closed {
            _ = try? l.request("Eye video stop, as the control link is being closed", wait: 0.5) { try ControlWire.eyeVideoFrame($0, on: false) }
        }
        for done in eyeUnanswered { done(.notSent("the control link was stopped")) }
        for done in unanswered { done(TestAnswer(ok: false)) }
        for done in fovUnanswered { done(false) }
        // The link goes without the off path (a switch of glasses model): at least the phone stops listening.
        GlassesNetLog.shared.stop()
        link?.close()
    }

    private func enqueue(_ j: Job) {
        jobsLock.lock(); jobs.append(j); jobsLock.unlock()
    }

    private func nextJob() -> Job? {
        jobsLock.lock()
        guard testLive else {
            let next: Job? = jobs.isEmpty ? nil : jobs.removeFirst()
            jobsLock.unlock()
            return next
        }
        // While host render is live (the test, or "Glasses hold the Space") only its own steps, a quit's restore and
        // scene mode 0 run; the rest (3D or 2D, Steady mode, Ultrawide) is held, in order, until host render's scene mode 0
        // has gone out. Scene mode 0 is never held: it is the safe direction.
        // Build 39: the field of view check's log on or off too (it never starts while host render runs, and its on
        // sends nothing while testLive is set: runFovLog). Build 42: and the Eye video probe's, by the same rule
        // (runEyeVideoStart): its 10114 goes out ahead of host render's steps (endEyeProbeLocked).
        func allowed(_ j: Job) -> Bool {
            switch j {
            case .test, .restore, .sceneOff, .fovLog, .eyeVideo: return true
            default: return false
            }
        }
        // Build 34, live host render: the first job held asks the app to end host render now, so the job waits only for
        // its scene mode 0. The test holds its jobs until it ends by itself (3 minutes at most).
        var notify: String?
        let run = holdRun
        if liveSession, !heldSaid, let held = jobs.first(where: { !allowed($0) }) {
            heldSaid = true
            notify = held.held
        }
        var next: Job?
        if let i = jobs.firstIndex(where: allowed) { next = jobs.remove(at: i) }
        jobsLock.unlock()
        if let notify {
            plog("host render: a settings job waits (\(notify)); host render is asked to stop first (scene mode 0), then it runs")
            onHeldJob(notify, run)
        }
        return next
    }

    /// The host render test is live (jobsLock): from beginTest until its scene mode 0 step has run.
    private var isTestLive: Bool { jobsLock.lock(); defer { jobsLock.unlock() }; return testLive }

    private var isStopped: Bool { jobsLock.lock(); defer { jobsLock.unlock() }; return stopped }

    /// "Glasses hold the Space" is on, or its run holds the other jobs, and not the test: time for watchAnchorAndUltrawide.
    private var watchDue: Bool {
        jobsLock.lock()
        let on = testLive ? liveSession : watching
        jobsLock.unlock()
        return on && glasses.family == .one && Date().timeIntervalSince(lastWatchAt) >= Self.watchS
    }

    /// Build 34, review: Spatial Anchor (10404) and Ultrawide (10277) read again, nothing set (both are read as the test
    /// starts too); build 35, the space mode (10421) too (read at each link open). Changes go to the app.
    private func watchAnchorAndUltrawide() {
        // From when the reads end: glasses slow to answer are not read again at once (the jobs go first either way).
        defer { lastWatchAt = Date() }
        guard let l = link, !l.closed else { return }
        let anchor: Int? = l.get(ControlWire.anchorGet)?.flag
        let wide: Int? = l.get(ControlWire.ultrawideGet)?.flag
        // Build 35: and the One's space mode (10421, read only, as at link open): build 36, the menu's Anchor.
        let mode = Self.spaceMode(l.get(ControlWire.spaceModeGet))
        var changed = false
        // Every change of 10404 and 10421 logged, also one another read caught first.
        if let anchor, anchor != anchorSaid {
            plog("settings: 10404 reads \(anchor) now")
            anchorSaid = anchor
        }
        if let mode, mode != spaceModeSaid {
            plog("settings: 10421 (space mode) reads \(mode) now" + (mode == 0 ? ": Anchor on" : mode == 1 ? ": Anchor off (Follow)" : ""))
            spaceModeSaid = mode
        }
        if let anchor, anchor != state.anchor {
            state.anchor = anchor
            changed = true
        }
        if let mode, mode != state.oneSpaceMode {
            state.oneSpaceMode = mode
            changed = true
        }
        if let wide, wide != state.ultrawide {
            plog("settings: Ultrawide reads \(wide) now (10277)")
            state.ultrawide = wide
            changed = true
        }
        if changed { publish() }
    }

    /// The space mode (10421) in [a]: its flag only when answered with result 0 (an empty value is a real 0, proto3
    /// leaving zero out); nil for no answer or a refusal, which must not read as 0, Anchor on.
    static func spaceMode(_ a: ControlWire.Answer?) -> Int? {
        // Review, build 36: only an answer of the usual shape (an unparsed or text answer also reads result 0, no value).
        guard let a, a.result == 0, a.shaped, a.text == nil, a.value2 == nil else { return nil }
        return a.flag
    }

    /// "Glasses hold the Space" on or off (watching): while on, Spatial Anchor, Ultrawide and the space mode (10421) are read every few seconds.
    public func setWatch(_ on: Bool) {
        jobsLock.lock(); watching = on; jobsLock.unlock()
    }

    private func run() {
        while !isStopped {
            if link == nil || link!.closed {
                if !open() {
                    Thread.sleep(forTimeInterval: 2)
                    continue
                }
            }
            guard let job = nextJob() else {
                // Build 39: the glasses' own picture, once a link, once what the new link queued has run (readPictureIfDue).
                if !isTestLive { readPictureIfDue() }
                // Build 29: the factory calibration, read once nothing else waits and never during the test.
                if !isTestLive { readCalibrationIfDue() }
                // Nothing kept up by itself while the host render test is live (no 3D ask, no follow, no Ultrawide).
                if !isTestLive, Date().timeIntervalSince(lastFollowCheck) >= Self.followCheckS {
                    if steadyWanted {
                        // No follow and no 3D ask while Steady mode is held: either takes the Aura out of Ultrawide.
                        keepSteady()
                    } else {
                        keepUltrawideOff()
                        keepFollow()
                        keep3D()
                    }
                }
                if watchDue { watchAnchorAndUltrawide() }
                if fovReadDue { readForFovCheck() }
                // Build 40: the size factor, diagonal, distance, Ultrawide and 3D kept current for the Space's field of view.
                if pictureKeepDue { keepPictureRead() }
                Thread.sleep(forTimeInterval: 0.25)
                continue
            }
            state.busy = true
            publish()
            switch job {
            case .apply: applyWindowInSpace()
            case .restore(let done):
                restoreGlasses()
                done()
            case .steady(let on):
                if on { enterSteady(fromUser: true) } else { leaveSteady(quitting: false) }
            case .recentre: recentreNow()
            case .sceneOff: sendSceneModeOff()
            case .test(let step, let run, let done): done(runTest(step, run: run))
            case .fovLog(let on, let want, let run, let done): done(runFovLog(on: on, link: want, run: run))
            case .eyeVideo(let on, let want, let run, let why, let done):
                done(on ? runEyeVideoStart(link: want, run: run) : runEyeVideoStop(why))
            }
            state.busy = false
            publish()
        }
    }

    private func open() -> Bool { openLink(queueApply: true) }

    /// Opens a new control link and reads the settings on it. [queueApply] false inside a Steady mode change, which
    /// carries on by itself on the new link.
    private func openLink(queueApply: Bool) -> Bool {
        guard let l = try? ControlLink() else {
            // Review, build 36: no link, no known space mode (another pair of glasses may come next).
            // Build 39: nor the glasses' own picture.
            if state.link || state.oneSpaceMode != nil || state.pictureKnown {
                state.link = false
                state.oneSpaceMode = nil
                state.forgetPicture()
                publish()
            }
            return false
        }
        link = l
        linkOpenedAt = Date()
        state.linksOpened += 1
        state.linkVia = l.via
        // Build 42: the Eye's video belonged to the link that closed.
        jobsLock.lock()
        let eyeLost = eyeSentLink != 0
        eyeSentLink = 0
        jobsLock.unlock()
        if eyeLost {
            plog("eye probe: the control link 10113 went out on has closed, so 10114 was not sent (the video ends with that link)")
        }
        // Build 36: the space mode (Anchor) is not known on a new link until it answers. Build 39: nor the glasses' own
        // picture, and the field of view check's reads start afresh.
        state.oneSpaceMode = nil
        state.forgetPicture()
        withPictureBook { $0.newLink() }
        sizeUnanswered = false
        sizeSilent = 0
        plog("settings: control link open via \(l.via)")
        followTriesUsed = 0
        sbsTriesUsed = 0
        sbsFirstAt = nil
        let st = read()
        // 0.2.1: what the glasses said on a new link, so a report shows it (reads only; nothing is set here).
        plog("settings: on the link: 3D \(Self.show(st.stereo)), Spatial Anchor \(Self.show(st.anchor)), Ultrawide \(Self.show(st.ultrawide))")
        if glasses.family == .one {
            // 0.2.1, read only: the space mode (10421), which reads 1 in follow on the Aura. Build 36: on the One family
            // it is the menu's Anchor, 0 on and 1 off (Follow), as build 35 found on the 1S.
            let mode: ControlWire.Answer? = l.get(ControlWire.spaceModeGet)
            plog("settings: the One's space mode (10421, read only): \(mode.map { "result \($0.result), value \($0.flag)" } ?? "no answer")")
            state.oneSpaceMode = Self.spaceMode(mode)
            publish()
        }
        // What the watch logs a change from (build 35).
        anchorSaid = st.anchor
        spaceModeSaid = state.oneSpaceMode
        sceneSent = false
        sceneOffCountedOnLink = false
        // A new link: the phone's listener from the old one (maybe another interface) goes; host render opens it again.
        if netLogOn { GlassesNetLog.shared.stop(); netLogOn = false }
        // Build 35, review: the last link went while the glasses' log was on (or no off was answered): 10280 empty once
        // on this one, as host render's end sends it. The One family only (the only glasses it is ever turned on for).
        jobsLock.lock()
        let going = leaving
        jobsLock.unlock()
        if glasses.family == .one, Self.netLogLeftOn, !going {
            paceSet()
            let a: ControlWire.Answer? = (try? l.request("net log off (10280, empty), left on by an earlier link") {
                try ControlWire.netLogFrame($0, on: false)
            }) ?? nil
            lastSetAt = Date()
            plog("settings: the glasses' log may have been left on by an earlier link (lost or quit while host render had it on); "
                 + "10280 empty sent: \(a.map { "result \($0.result)" } ?? "no answer")")
            if a != nil { Self.netLogLeftOn = false }
        }
        // Decided and queued under one lock, so a job landing between can't be overtaken.
        jobsLock.lock()
        let quitting = leaving
        if queueApply && !quitting { jobs.append(.apply) }
        if !quitting && glasses.family == .one && Self.sceneLeftOn {
            jobs.removeAll(where: { (j: Job) -> Bool in
                if case .sceneOff = j { return true }
                return false
            })
            plog("settings: host render's scene mode may have been left on (a quit or a lost link); turning it off")
            jobs.append(.sceneOff)
        }
        jobsLock.unlock()
        return true
    }

    /// The open link, opening a new one if the old one closed (a display re-plug closes it), for up to [waitS].
    private func liveLink(waitS: Double) -> ControlLink? {
        let end = Date().addingTimeInterval(waitS)
        while !isStopped {
            if let l = link, !l.closed { return l }
            if openLink(queueApply: false) { continue }
            if Date() >= end { return nil }
            Thread.sleep(forTimeInterval: 2)
        }
        return nil
    }

    @discardableResult
    private func read() -> State {
        guard let l = link else { return state }
        state.link = !l.closed
        let stereo: ControlWire.Answer? = l.get(ControlWire.stereoGet)
        state.stereo = stereo?.flag
        // Build 40, review: stereo above keeps its meaning for Steady mode and the rest (a refusal reads 0); the Space's
        // field of view takes only a plain reading.
        if let a = stereo { state.stereoRead = Self.stereoReading(a) }
        state.anchor = l.get(ControlWire.anchorGet)?.flag
        if glasses.managed || steadyUsed { readSize(l) }
        // Ultrawide is read last: when it says on, the size range read beside it is already Ultrawide's own.
        state.ultrawide = l.get(ControlWire.ultrawideGet)?.flag
        publish()
        return state
    }

    /// The screen size and its range (10397, 10396). Glasses that refuse them, or never answer, are not asked again on
    /// this link: they have nothing here to change, and the rest goes on without it.
    private func readSize(_ l: ControlLink) {
        if sizeUnanswered {
            state.sizeFactor = nil
            state.sizeMax = nil
            return
        }
        let range: ControlWire.Answer? = l.get(ControlWire.sizeRange)
        let size: ControlWire.Answer? = l.get(ControlWire.sizeGet)
        guard let r = range, let s = size else {
            state.sizeFactor = nil
            state.sizeMax = nil
            if !l.closed {
                sizeSilent += 1
                if sizeSilent >= 2 {
                    sizeUnanswered = true
                    plog("settings: the glasses do not answer the screen size; it is left alone on this link")
                }
            }
            return
        }
        sizeSilent = 0
        if r.result != 0 || s.result != 0 {
            sizeUnanswered = true
            state.sizeFactor = nil
            state.sizeMax = nil
            plog("settings: the glasses refuse the screen size (results \(r.result), \(s.result)); it is left alone on this link")
            return
        }
        if let v = s.value, v.isFinite { state.sizeFactor = v } else { state.sizeFactor = nil }
        state.sizeMax = ControlWire.believableSize(r.value2)
    }

    /// Build 29, read only: the glasses' factory calibration (10015), asked for once by this control (twice at most,
    /// if the first gives none, and then on another control link; a new pick of glasses or axes makes a new control,
    /// which reads again), logged (FactoryCalibration.lines) and kept (factoryCalibration). Nothing is set and nothing
    /// in the tracking changes by it here.
    ///
    /// When: from the settings thread's idle turn, so after everything a new link sets up, never begun while the host
    /// render test is live (one begun just before may still be waiting for its answer, 6 s at most, as the test's
    /// first step waits), with the link open calibrationAfterS, and only while the head tracking stream is sending
    /// (trackingReporting). Outside the test it may hold one settings job back by those 6 s. Android 1.6.40 (an Aura): the 225 KB read sent 20 ms after the tracking stream connected,
    /// before its first report, left that stream silent until a re-plug; Android has waited for the first report
    /// since. The One family only (as the axes say: an Aura taken for a One would get it too, which Android sends an
    /// Aura as well). A second pair plugged in while this control lives keeps the first pair's: the calibration is not
    /// tied to a pair (Android compares serials since 0.5.91; this app does not read the serial).
    private func readCalibrationIfDue() {
        guard glasses.family == .one, calibrationTriesUsed < Self.calibrationTriesMax,
              calibrationTriedOnLink != state.linksOpened, let l = link, !l.closed,
              Date().timeIntervalSince(linkOpenedAt) >= Self.calibrationAfterS else { return }
        calibrationLock.lock()
        let have = calibration != nil
        calibrationLock.unlock()
        guard !have, trackingReporting() else { return }
        calibrationTriesUsed += 1
        calibrationTriedOnLink = state.linksOpened
        let began = Date()
        guard let a = l.get(ControlWire.calibrationGet, wait: 6) else {
            plog("settings: factory calibration (10015, read only), try \(calibrationTriesUsed) of \(Self.calibrationTriesMax): no answer")
            return
        }
        let took: String = String(format: "%.2f s", Date().timeIntervalSince(began))
        let bytes: Int = a.text?.utf8.count ?? 0
        guard a.result == 0, let cal = FactoryCalibration.parse(text: a.text) else {
            let shape: String = a.text.map { $0.hasPrefix("{") ? "starts as a JSON object but does not parse" : "not a JSON object" } ?? "no text"
            plog("settings: factory calibration (10015, read only), try \(calibrationTriesUsed) of \(Self.calibrationTriesMax): result \(a.result), \(bytes) bytes in \(took), \(shape)")
            return
        }
        plog("settings: factory calibration (10015, read only): \(bytes) bytes read in \(took)")
        for line in cal.lines { plog("settings: factory calibration: \(line)") }
        guard cal.hasParts else {
            plog("settings: factory calibration: neither a gyro matrix nor a display orientation in it; not kept")
            calibrationLock.lock()
            calibrationDropped = true
            calibrationLock.unlock()
            return
        }
        calibrationLock.lock()
        calibration = cal
        calibrationLock.unlock()
        // Build 40: the app reads the displays' fx from it for the Space's field of view, on a state it is sent.
        publish()
    }

    /// Build 29: the factory calibration read on a link in this run of the app, nil until one has been.
    public var factoryCalibration: FactoryCalibration? {
        calibrationLock.lock(); defer { calibrationLock.unlock() }
        return calibration
    }

    /// Build 43: a factory calibration was read but not kept, for want of anything the app uses in it.
    public var factoryCalibrationDropped: Bool {
        calibrationLock.lock(); defer { calibrationLock.unlock() }
        return calibrationDropped
    }

    private func publish() {
        var s = state
        s.link = link.map { !$0.closed } ?? false
        onState(s)
    }

    /// Waits until [setGapS] has passed since the last set.
    private func paceSet() {
        let wait = Self.setGapS - Date().timeIntervalSince(lastSetAt)
        if wait > 0 { Thread.sleep(forTimeInterval: wait) }
    }

    /// Sets a value, then reads it back until it holds or [setGapS] has passed; tries twice.
    @discardableResult
    private func setAndCheck(_ what: String, get: Int, want: Int, tries: Int = SettingsControl.tries,
                             _ build: @escaping (UInt32) throws -> [UInt8]) -> Bool {
        return setAndHold(what, tries: tries, build, holds: { (l: ControlLink) -> Bool in
            l.get(get)?.flag == want
        })
    }

    /// Sends one set, then asks [holds] until it says yes or [setGapS] has passed; [tries] times at most.
    private func setAndHold(_ what: String, tries: Int, _ build: @escaping (UInt32) throws -> [UInt8],
                            holds: (ControlLink) -> Bool) -> Bool {
        guard let l = link else { return false }
        for attempt in 1...max(1, tries) {
            paceSet()
            plog("settings: \(what) (try \(attempt))")
            _ = try? l.request(what, build)
            lastSetAt = Date()
            let end = Date().addingTimeInterval(Self.setGapS)
            while Date() < end {
                if l.closed {
                    plog("settings: the control link closed after \(what) (the display re-plugging?)")
                    return false
                }
                if holds(l) {
                    // The display may still be re-plugging: the rest of the gap is waited out.
                    Thread.sleep(forTimeInterval: max(0, end.timeIntervalSinceNow))
                    return true
                }
                Thread.sleep(forTimeInterval: 0.5)
            }
        }
        plog("settings: \(what) did not read back")
        return false
    }

    /// Sets the glasses' screen size (10398) and reads it back (10397).
    @discardableResult
    private func setSize(_ size: Double, _ what: String) -> Bool {
        guard ControlWire.believableSize(size) != nil else {
            plog("settings: screen size \(size) is not believed; not sent")
            return false
        }
        let asFloat = Float(size)
        return setAndHold(what, tries: 1, { (id: UInt32) throws -> [UInt8] in
            try ControlWire.sizeSetFrame(id, size: asFloat)
        }, holds: { (l: ControlLink) -> Bool in
            guard let a = l.get(ControlWire.sizeGet), a.result == 0, let v = a.value else { return false }
            return abs(v - size) <= SteadyPlan.sizeSame
        })
    }

    private func applyWindowInSpace() {
        if steadyWanted {
            // A new link in Steady mode (the glasses came back from a re-plug, perhaps without Ultrawide): Steady mode is
            // put back, and none of the settings for normal tracking below may fight it.
            if read().ultrawide == 0, SteadyPlan.replugLoop(nowS: Date().timeIntervalSinceReferenceDate,
                                                            lastPutBackS: lastPutBackAt?.timeIntervalSinceReferenceDate) {
                endSteadyRestartLoop()
                return
            }
            lastPutBackAt = Date()
            enterSteady(fromUser: false)
            return
        }
        let st = read()
        if glasses.managed {
            // 3DoF: the app tracks the head, so the glasses' own hold must be off.
            if st.anchor == 1 {
                setAndCheck("Spatial Anchor off for 3DoF", get: ControlWire.anchorGet, want: 0) { try ControlWire.anchorSetFrame($0, on: false) }
            }
            if st.ultrawide == 1 {
                setAndCheck("Ultrawide off for 3DoF", get: ControlWire.ultrawideGet, want: 0) { try ControlWire.ultrawideSetFrame($0, on: false) }
            }
            keepFollow()
        }
        depth(fresh: true)
        read()
    }

    /// 3D side by side for the Space, or 2D if the user turned it off.
    private func depth(fresh: Bool) {
        guard link != nil, !steadyWanted else { return } // Steady mode needs 2D: a 3D request would switch Ultrawide off
        let st = read()
        if st.ultrawide == 1 { return } // Ultrawide is the user's; a 3D request would switch it off
        if !want3D() {
            if st.stereo == 1 && weSet3D {
                if setAndCheck("2D (3D turned off)", get: ControlWire.stereoGet, want: 0, { try ControlWire.stereoSetFrame($0, sbs: false) }) {
                    weSet3D = false
                    // The app can want 3D again later (iOS: back from Desktop mode to the Space): ask afresh then.
                    sbsTriesUsed = 0
                    sbsFirstAt = nil
                }
            }
            return
        }
        if st.stereo == 1 { return }
        if sbsTriesUsed >= Self.sbsTries && (!fresh || sbsFirstAt != nil) { return } // asked already: the mode is the user's
        let wait = Self.followSettleS - Date().timeIntervalSince(followSentAt)
        if wait > 0 { Thread.sleep(forTimeInterval: wait) }
        sbsTriesUsed += 1
        if sbsFirstAt == nil { sbsFirstAt = Date() }
        if setAndCheck("3D side by side (ask \(sbsTriesUsed))", get: ControlWire.stereoGet, want: 1, { try ControlWire.stereoSetFrame($0, sbs: true) }) {
            weSet3D = true
        }
    }

    /// If the glasses drop 3D straight after taking it (the Aura can, 1 to 5 s after a plug-in), ask once more.
    private func keep3D() {
        guard !steadyWanted else { return }
        guard let first = sbsFirstAt, Date().timeIntervalSince(first) <= Self.sbsDropWindowS else { return }
        if sbsTriesUsed < Self.sbsTries && want3D() { depth(fresh: false) }
    }

    /// On the Aura: follow mode, so the glasses do not hold the picture against the app's tracking. Never in Steady
    /// mode or in Ultrawide: a follow takes the Aura out of Ultrawide.
    private func keepFollow() {
        lastFollowCheck = Date()
        guard glasses.managed, !steadyWanted, let l = link, !l.closed else { return }
        guard followTriesUsed < Self.followTries, state.ultrawide != 1 else { return }
        let mode: Int? = l.get(ControlWire.spaceModeGet)?.flag
        noteSpaceMode(mode)
        if mode == ControlWire.spaceFollow { return }
        followTriesUsed += 1
        paceSet()
        plog("settings: the glasses are in hover; follow mode (try \(followTriesUsed))")
        _ = try? l.request("follow") { try ControlWire.followFrame($0) }
        followSentAt = Date()
        lastSetAt = followSentAt
        Thread.sleep(forTimeInterval: Self.followReadS)
        let after: Int? = l.get(ControlWire.spaceModeGet)?.flag
        noteSpaceMode(after)
        if after == ControlWire.spaceFollow {
            plog("settings: follow mode holds")
        } else {
            Thread.sleep(forTimeInterval: max(0, Self.followRetryS - Self.followReadS))
        }
    }

    private func noteSpaceMode(_ mode: Int?) {
        let follow: Bool? = mode.map { $0 == ControlWire.spaceFollow }
        if follow != state.spaceFollow {
            state.spaceFollow = follow
            publish()
        }
    }

    // MARK: Steady mode

    /// Enters Steady mode, or puts it back on a new link. [fromUser] true for the user's own request, where the
    /// "Steady mode in 6DoF" setting decides the kind again.
    private func enterSteady(fromUser: Bool) {
        guard glasses.steadyCapable else {
            plog("settings: Steady mode is not offered on \(glasses.name); nothing sent")
            return
        }
        steadyUsed = true
        let first = !steadyWanted
        if first || fromUser { steadySix = steadySixDof() && glasses.sixDofCapable }
        if fromUser {
            lastPutBackAt = Date()
            steadyOffAt = nil
            lateUltrawideFixes = 0
        }
        if first {
            // What was there before, so leaving puts it back.
            let st = read()
            before = SteadyPlan.Before(stereo: st.stereo, ultrawide: st.ultrawide, size: st.sizeFactor, our3D: weSet3D)
            lastDropAt = nil
            weChangedSize = false
            let plan: [SteadyPlan.Step] = SteadyPlan.steps(entering: true, sixDof: steadySix, state: st, appAnchor: glasses.appAnchor)
            let kind: String = steadySix ? "6DoF" : "3DoF"
            plog("settings: Steady mode on (\(kind)) for \(glasses.name); plan \(Self.names(plan))")
        }
        steadyWanted = true
        state.steadyNote = nil
        if runSteady(on: true) {
            steadyHeld = true
            state.steady = true
            // On the One series the user turns the glasses' own 6DoF on; Pocket XR has no confirmed command for it.
            if steadySix && !glasses.appAnchor { state.steadyNote = SteadyPlan.turnOn6DoF }
            let st = read()
            plog("settings: Steady mode on: done (Ultrawide \(Self.show(st.ultrawide)), screen size \(Self.show(st.sizeFactor)), Spatial Anchor \(Self.show(st.anchor)))")
        } else {
            plog("settings: Steady mode did not start; putting the glasses back")
            leaveSteady(quitting: false)
        }
    }

    /// Leaves Steady mode: Spatial Anchor off first (6DoF on the Aura), Ultrawide off, then the screen size and 3D as
    /// they were before. [quitting] leaves out follow mode and the usual 3D ask.
    private func leaveSteady(quitting: Bool) {
        guard steadyWanted || steadyHeld else {
            plog("settings: Steady mode is not on; nothing sent")
            return
        }
        let was = before
        var st = read()
        let plan: [SteadyPlan.Step] = SteadyPlan.steps(entering: false, sixDof: steadySix, state: st, appAnchor: glasses.appAnchor, before: was)
        plog("settings: Steady mode off; plan \(Self.names(plan))")
        // Ultrawide was on before, with a size of its own: that size goes back while the glasses are still in Ultrawide.
        if weChangedSize, let b = was, b.ultrawide == 1, st.ultrawide == 1,
           let old = SteadyPlan.sizeToPutBack(before: b.size, now: st.sizeFactor) {
            if setSize(old, String(format: "screen size back to %.2f, as before Steady mode", old)) { weChangedSize = false }
        }
        let left = runSteady(on: false)
        st = read()
        if !left || st.ultrawide == 1 {
            plog("settings: Steady mode off: the change did not complete (Ultrawide \(Self.show(st.ultrawide)))")
            if st.ultrawide == 1 {
                // The glasses still hold the canvas, so the app goes on drawing for it.
                steadyWanted = true
                steadyHeld = true
                state.steady = true
                publish()
                return
            }
        }
        steadyWanted = false
        steadyHeld = false
        state.steady = false
        lastPutBackAt = nil
        if !quitting {
            steadyOffAt = Date()
            lateUltrawideFixes = 0
        }
        state.steadyNote = (steadySix && !glasses.appAnchor && !quitting) ? SteadyPlan.turnOff6DoF : nil
        if weChangedSize, let b = was, b.ultrawide != 1,
           let old = SteadyPlan.sizeToPutBack(before: b.size, now: st.sizeFactor) {
            // Each mode keeps its own size on the Aura, so this is seldom needed.
            setSize(old, String(format: "screen size back to %.2f, as before Steady mode", old))
        }
        weChangedSize = false
        before = nil
        // Coming out, follow and 3D are asked for again as on a new plug-in.
        followTriesUsed = 0
        sbsTriesUsed = 0
        sbsFirstAt = nil
        if !quitting {
            if glasses.managed { keepFollow() }
            depth(fresh: true)
        }
        // 3D that was the user's own before Steady mode (not asked for by this app) goes back, and stays theirs.
        if let b = was, b.stereo == 1, !b.our3D {
            let now = read()
            if now.stereo != 1 && now.ultrawide != 1 {
                let wait = Self.followSettleS - Date().timeIntervalSince(followSentAt)
                if wait > 0 { Thread.sleep(forTimeInterval: wait) }
                setAndCheck("3D side by side, as before Steady mode", get: ControlWire.stereoGet, want: 1) { try ControlWire.stereoSetFrame($0, sbs: true) }
            }
            weSet3D = false
        }
        let end = read()
        plog("settings: Steady mode off: done (Ultrawide \(Self.show(end.ultrawide)), 2D / 3D \(Self.show(end.stereo)), Spatial Anchor \(Self.show(end.anchor)))")
    }

    /// One Steady mode change, a set at a time: the settings are read, the next step decided from them
    /// (SteadyPlan.next), that one set sent and read back, and so on until nothing is left. A step that will not hold
    /// is sent again from the next reading, up to [steadySets] sets in all. True when the glasses read as wanted.
    private func runSteady(on: Bool) -> Bool {
        let sixDof = steadySix
        let appAnchor = glasses.appAnchor
        let started = Date()
        var sets = 0
        var anchorTries = 0
        var sizeWaitFrom: Date?
        var sizeSkipLogged = false
        while !isStopped {
            guard liveLink(waitS: Self.steadyLinkWaitS) != nil else {
                plog("settings: Steady mode \(on ? "on" : "off"): no control link for \(Int(Self.steadyLinkWaitS)) s")
                return false
            }
            var r = read()
            // Past its tries, Spatial Anchor counts as set the way this change wants it, so the change can finish.
            if anchorTries >= Self.steadyAnchorTries { r.anchor = (on && sixDof) ? 1 : 0 }
            if on && r.ultrawide == 1 && (r.sizeFactor == nil || r.sizeMax == nil) {
                let from = sizeWaitFrom ?? Date()
                sizeWaitFrom = from
                if sizeUnanswered || Date().timeIntervalSince(from) >= Self.steadySizeWaitS {
                    if !sizeSkipLogged {
                        sizeSkipLogged = true
                        plog("settings: the screen size was not read; Steady mode goes on with the size as it is")
                    }
                    r.sizeFactor = 1
                    r.sizeMax = 1
                }
            }
            let step = SteadyPlan.next(on: on, state: r, sixDof: sixDof, appAnchor: appAnchor)
            if step == .done { return true }
            if Date().timeIntervalSince(started) > Self.steadyGiveUpS || (step != .wait && sets >= Self.steadySets) {
                plog("settings: Steady mode \(on ? "on" : "off"): gave up at step \(step.rawValue) after \(sets) sets")
                return false
            }
            if step == .wait {
                Thread.sleep(forTimeInterval: Self.steadyReadS)
                continue
            }
            sets += 1
            switch step {
            case .anchorOff:
                anchorTries += 1
                setAndCheck("Spatial Anchor off (10405 = 0)", get: ControlWire.anchorGet, want: 0, tries: 1) { try ControlWire.anchorSetFrame($0, on: false) }
            case .anchorOn:
                anchorTries += 1
                setAndCheck("Spatial Anchor on (10405 = 1), Steady mode in 6DoF", get: ControlWire.anchorGet, want: 1, tries: 1) { try ControlWire.anchorSetFrame($0, on: true) }
            case .leave3D:
                if setAndCheck("2D (10274 = 0), on the way to Ultrawide", get: ControlWire.stereoGet, want: 0, tries: 1, { try ControlWire.stereoSetFrame($0, sbs: false) }) {
                    weSet3D = false
                }
            case .ultrawideOn:
                setAndCheck("Ultrawide on (10278 = 1)", get: ControlWire.ultrawideGet, want: 1, tries: 1) { try ControlWire.ultrawideSetFrame($0, on: true) }
            case .ultrawideOff:
                setAndCheck("Ultrawide off (10278 = 0)", get: ControlWire.ultrawideGet, want: 0, tries: 1) { try ControlWire.ultrawideSetFrame($0, on: false) }
            case .screenMax:
                if let top = r.sizeMax {
                    if setSize(top, String(format: "screen size %.2f, Ultrawide's largest (10398)", top)) { weChangedSize = true }
                }
            case .wait, .done, .sizeBack, .stereoBack:
                break
            }
        }
        return false
    }

    /// Every few seconds in Steady mode: Ultrawide gone off without Pocket XR asking (the glasses' button pressed
    /// twice, or a re-plug) is put back once, and a second time within 30 s ends Steady mode properly, as the user
    /// then wants out (SteadyMode.dropped).
    private func keepSteady() {
        lastFollowCheck = Date()
        guard steadyHeld, let l = link, !l.closed else { return }
        guard let uw = l.get(ControlWire.ultrawideGet)?.flag else { return }
        if uw == 1 {
            // Ultrawide held on a settled link, so the last put-back worked (Android 1.6.29).
            if lastPutBackAt != nil, Date().timeIntervalSince(linkOpenedAt) >= SteadyPlan.replugS { lastPutBackAt = nil }
            return
        }
        state.ultrawide = uw
        let now = Date()
        let what = SteadyPlan.dropped(nowS: now.timeIntervalSinceReferenceDate,
                                      lastDropS: lastDropAt?.timeIntervalSinceReferenceDate,
                                      linkOpenedS: linkOpenedAt.timeIntervalSinceReferenceDate)
        // A re-plug is not the user's button, so it does not count toward leaving.
        if what != .replug { lastDropAt = now }
        state.busy = true
        publish()
        switch what {
        case .replug:
            if SteadyPlan.replugLoop(nowS: now.timeIntervalSinceReferenceDate, lastPutBackS: lastPutBackAt?.timeIntervalSinceReferenceDate) {
                endSteadyRestartLoop()
            } else {
                plog("settings: Steady mode: the glasses came back from a re-plug without Ultrawide; putting Steady mode back")
                lastPutBackAt = now
                enterSteady(fromUser: false)
            }
        case .backIn:
            plog("settings: Steady mode: the glasses left Ultrawide by themselves (their button?); putting it back")
            enterSteady(fromUser: false)
        case .leave:
            plog("settings: Steady mode: the glasses left Ultrawide again within \(Int(SteadyPlan.secondDropS)) s; ending Steady mode properly")
            leaveSteady(quitting: false)
        }
        state.busy = false
        publish()
    }

    /// Android 1.6.29 (an XREAL 1S on firmware 2.10: Ultrawide on made the glasses restart, and they came back without
    /// it, every time): coming back from a re-plug without Ultrawide soon after Pocket XR turned it on is that loop.
    /// Steady mode ends, the glasses are left as they came back, and the app forgets Steady mode (steadyNotKept).
    private func endSteadyRestartLoop() {
        let since = lastPutBackAt.map { Int(Date().timeIntervalSince($0)) } ?? 0
        plog("settings: Steady mode: the glasses came back from a re-plug without Ultrawide \(since) s after Pocket XR last turned it on; they restart when it is turned on, so Steady mode ends and is not remembered")
        lastPutBackAt = nil
        steadyWanted = false
        steadyHeld = false
        before = nil
        weChangedSize = false
        state.steady = false
        state.steadyNotKept += 1
        publish()
    }

    /// Android 1.6.38 (Steady mode on, then off 1.4 s later; the on was taken 14 s later, after the display re-plugged,
    /// and the glasses stayed in Ultrawide with Steady mode off, so nothing showed): Ultrawide seen on within 30 s of
    /// Steady mode going off is turned off again, at most twice, so the glasses' own Ultrawide is left alone after.
    private func keepUltrawideOff() {
        guard let offAt = steadyOffAt, let l = link, !l.closed else { return }
        guard let uw = l.get(ControlWire.ultrawideGet)?.flag, uw == 1 else { return }
        let since = Date().timeIntervalSince(offAt)
        guard since < SteadyPlan.lateUltrawideS, lateUltrawideFixes < SteadyPlan.lateUltrawideFixes else {
            steadyOffAt = nil
            return
        }
        lateUltrawideFixes += 1
        plog("settings: Steady mode: the glasses went into Ultrawide \(Int(since)) s after Steady mode was turned off (the turn on was taken late): turning it off again (\(lateUltrawideFixes) of \(SteadyPlan.lateUltrawideFixes))")
        if l.get(ControlWire.anchorGet)?.flag == 1 {
            setAndCheck("Spatial Anchor off (late Steady mode on)", get: ControlWire.anchorGet, want: 0) { try ControlWire.anchorSetFrame($0, on: false) }
        }
        setAndCheck("Ultrawide off (late Steady mode on)", get: ControlWire.ultrawideGet, want: 0) { try ControlWire.ultrawideSetFrame($0, on: false) }
        state.ultrawide = read().ultrawide
    }

    /// The glasses' own recentre of their Ultrawide canvas. It has no value to read back; its answer is logged.
    private func recentreNow() {
        guard steadyHeld, let l = link, !l.closed else {
            plog("settings: the canvas recentre is for Steady mode only; nothing sent")
            return
        }
        guard l.get(ControlWire.ultrawideGet)?.flag == 1 else {
            plog("settings: the glasses are not in Ultrawide; no canvas recentre sent")
            return
        }
        paceSet()
        plog("settings: recentre (10279), the Ultrawide canvas")
        _ = try? l.request("recentre the canvas") { try ControlWire.recenterFrame($0) }
        lastSetAt = Date()
    }

    private static func names(_ steps: [SteadyPlan.Step]) -> String {
        let words: [String] = steps.map { $0.rawValue }
        return words.isEmpty ? "nothing to do" : words.joined(separator: ", ")
    }

    private static func show(_ v: Int?) -> String { v.map { "\($0)" } ?? "not read" }
    private static func show(_ v: Double?) -> String { v.map { String(format: "%.2f", $0) } ?? "not read" }

    private func restoreGlasses() {
        guard let first = link, !first.closed else { return }
        sendSceneModeOff()
        var changed = false
        if steadyWanted || steadyHeld {
            leaveSteady(quitting: true)
            changed = true
        }
        guard let l = link, !l.closed else { return }
        let st = read()
        if st.stereo == 1 && weSet3D {
            setAndCheck("2D", get: ControlWire.stereoGet, want: 0) { try ControlWire.stereoSetFrame($0, sbs: false) }
            changed = true
        }
        weSet3D = false
        read()
        // Held a moment after a change, as Pocket XR does, so the glasses keep it.
        if changed { Thread.sleep(forTimeInterval: 2) }
    }
}

/// Steady mode's steps as pure functions, ported from Pocket XR's SteadyMode: what to send next from what the glasses
/// last answered. Nothing here touches a link.
public enum SteadyPlan {
    public enum Step: String, Equatable, Sendable {
        /// A setting the step depends on is not read yet.
        case wait
        case anchorOff, anchorOn, leave3D, ultrawideOn, screenMax, ultrawideOff
        /// Putting back what was there before Steady mode (only in [steps], with its `before`).
        case sizeBack, stereoBack
        case done
    }

    /// What the glasses read before Steady mode was entered, so leaving can put it back.
    public struct Before: Equatable, Sendable {
        public var stereo: Int?
        public var ultrawide: Int?
        public var size: Double?
        /// The 3D that was on had been asked for by this app (so it is the app's to ask for again, not the user's).
        public var our3D: Bool

        public init(stereo: Int? = nil, ultrawide: Int? = nil, size: Double? = nil, our3D: Bool = false) {
            self.stereo = stereo
            self.ultrawide = ultrawide
            self.size = size
            self.our3D = our3D
        }
    }

    /// Two screen sizes closer than this are the same.
    public static let sizeSame = 0.005
    /// Ultrawide leaving by itself a second time within this long means the user wants out.
    public static let secondDropS = 30.0
    /// Ultrawide seen off within this long of a new link is the glasses coming back from a re-plug, not their button.
    public static let replugS = 15.0
    /// Android 1.6.29: coming back from a re-plug without Ultrawide within this long of Pocket XR turning it on is a
    /// restart loop (the tester's 1S: 30 to 125 s between them; the Aura comes back in Ultrawide and holds it).
    public static let replugLoopS = 180.0
    /// Android 1.6.38: Ultrawide seen on this soon after Steady mode went off is a late turn on.
    public static let lateUltrawideS = 30.0
    public static let lateUltrawideFixes = 2
    public static let notKept = "Steady mode is off: these glasses restart when Ultrawide is turned on and come back without it"

    public static func replugLoop(nowS: Double, lastPutBackS: Double?) -> Bool {
        guard let last = lastPutBackS else { return false }
        return nowS - last >= 0 && nowS - last < replugLoopS
    }

    public static let turnOn6DoF = "Steady mode in 6DoF: turn on 6DoF in your glasses' menu (Spatial Display) so the screen stays put as you move"
    public static let turnOff6DoF = "Steady mode is off: turn 6DoF off again in your glasses' menu, and use Follow mode with Stabilizer off"

    /// The one thing to do next (SteadyMode.next). Ultrawide can only be turned on from 2D. With [sixDof] the glasses'
    /// Spatial Anchor is turned on last, after Ultrawide and the screen size (each of those re-plugs the display), and
    /// off first on the way out. With [sixDof] on glasses where the user sets 6DoF ([appAnchor] false, the One series
    /// with the Eye) the anchor is neither read nor set.
    public static func next(on: Bool, state g: SettingsControl.State, sixDof: Bool = false, appAnchor: Bool = true) -> Step {
        guard let ultrawide = g.ultrawide else { return .wait }
        if sixDof && !appAnchor {
            if !on { return ultrawide == 1 ? .ultrawideOff : .done }
            guard let stereo = g.stereo else { return .wait }
            if stereo == 1 { return .leave3D }
            if ultrawide != 1 { return .ultrawideOn }
            guard let size = g.sizeFactor, let top = g.sizeMax else { return .wait }
            return size < top - sizeSame ? .screenMax : .done
        }
        if !on {
            if sixDof && g.anchor == 1 { return .anchorOff }
            return ultrawide == 1 ? .ultrawideOff : .done
        }
        guard let anchor = g.anchor else { return .wait }
        guard let stereo = g.stereo else { return .wait }
        if !sixDof && anchor == 1 { return .anchorOff }
        if stereo == 1 { return .leave3D }
        if ultrawide != 1 { return .ultrawideOn }
        guard let size = g.sizeFactor, let top = g.sizeMax else { return .wait }
        if size < top - sizeSame { return .screenMax }
        if sixDof && anchor != 1 { return .anchorOn }
        return .done
    }

    /// The whole change in order, from [state], taking each step as done once sent: for the log and the checks.
    /// SettingsControl itself decides each step afresh from a new reading ([next]). The list ends with `.wait` when
    /// a setting it needs is not read yet. Leaving with [before] adds what is put back: the screen size (sent only if
    /// it then reads different) and 3D that was the user's own.
    public static func steps(entering: Bool, sixDof: Bool, state: SettingsControl.State, appAnchor: Bool = true,
                             before: Before? = nil) -> [Step] {
        var s = state
        var out = [Step]()
        for _ in 0..<12 {
            let step = next(on: entering, state: s, sixDof: sixDof, appAnchor: appAnchor)
            if step == .done { break }
            if step == .wait {
                out.append(.wait)
                return out
            }
            if step == .ultrawideOff, let b = before, b.ultrawide == 1,
               sizeToPutBack(before: b.size, now: s.sizeFactor) != nil {
                out.append(.sizeBack)
                s.sizeFactor = b.size
            }
            out.append(step)
            switch step {
            case .anchorOff: s.anchor = 0
            case .anchorOn: s.anchor = 1
            case .leave3D: s.stereo = 0
            case .ultrawideOn: s.ultrawide = 1
            case .ultrawideOff: s.ultrawide = 0
            case .screenMax: s.sizeFactor = s.sizeMax
            case .wait, .done, .sizeBack, .stereoBack: break
            }
        }
        if !entering, let b = before {
            if b.ultrawide != 1, sizeToPutBack(before: b.size, now: s.sizeFactor) != nil { out.append(.sizeBack) }
            if b.stereo == 1 { out.append(.stereoBack) }
        }
        return out
    }

    /// The screen size to set again when leaving, or nil when it reads as before, or was never read, or cannot be
    /// believed.
    public static func sizeToPutBack(before: Double?, now: Double?) -> Double? {
        guard let old = ControlWire.believableSize(before), let cur = now, cur.isFinite else { return nil }
        return abs(cur - old) > sizeSame ? old : nil
    }

    /// What to do when the glasses leave Ultrawide by themselves in Steady mode (SteadyMode.dropped).
    public enum Dropped: Equatable, Sendable { case backIn, leave, replug }

    public static func dropped(nowS: Double, lastDropS: Double?, linkOpenedS: Double? = nil) -> Dropped {
        if let opened = linkOpenedS, nowS - opened >= 0, nowS - opened < replugS { return .replug }
        if let last = lastDropS, nowS - last >= 0, nowS - last < secondDropS { return .leave }
        return .backIn
    }
}

// MARK: The host render test

extension SettingsControl {
    /// One step of the host render test (the app's HostRenderTest, HostRenderTestPlan), run on the settings thread in
    /// turn with everything else, on the One family only. Each command and its answer goes to the log (ControlLink).
    public enum TestStep: Sendable, Equatable {
        /// 3D side by side (10274 = 1, read back with 10273), unless the glasses are in it already. Not in Ultrawide.
        case stereo
        /// Nothing sent: how long the control link has been open.
        case linkAge
        /// The glasses' own picture size and distance read (10397, 10400) and logged, as host render does; the phone
        /// listens for the glasses' log (GlassesNetLog) and asks for it (10280 = 1). Only on control link number [link]
        /// (State.linksOpened).
        case netLogOn(link: Int)
        /// Build 27. Frame Rate Boost read (10352) and logged, after the glasses' log is on so their own lines name
        /// what the read ran. Never set on: build 27 to 30 could ask for it, and asked for with Anchor off it blacked
        /// the picture (30 Dec). Only set off (10353, empty), and only while an off from one of those runs is not
        /// confirmed (boostLeftOn), on a read that is a plain flag (plainFlag). Only on control link number [link].
        case boost(link: Int)
        /// Scene mode 1 (10281 = 1), after a 0 if it may have been left on (xreal-spatial-desk: 1 again after a drop is
        /// a silent no-op). Only on control link number [link], open at least HostRenderTestPlan.minUpS, with 3D read
        /// back as 1 and Ultrawide as 0 just before, and the record on the glasses' screen (setTestRecordShown), unless
        /// [beforeRecord]: then it goes out before the record and the poses, so the glasses know a host is in charge when
        /// host render starts and pick their host display rate (90 Hz) then; the poses start host render, not this.
        case sceneOn(link: Int, beforeRecord: Bool)
        /// Once host render holds with the display at 60 Hz: scene mode 0, then, once the glasses' log says the display is
        /// back at 90 Hz under their own tracker (or [waitS] has passed), scene mode 1 again, with no set gap between
        /// them, so host render is entered again at 90 Hz. Under the same guards as sceneOn, checked before the 0 and
        /// again before the 1; the 1 is not sent if the test ended meanwhile (the end's scene mode 0 then has nothing
        /// to turn off).
        case sceneReenter(link: Int, waitS: Double)
        /// Scene mode 0 (10281, an empty request), up to [tries] times until answered, then the glasses' log off (10280,
        /// an empty request) and the listener closed, as host render's own off. Runs even after endTest. Scene mode 0
        /// goes out only if scene mode 1 may have been taken, or with [posesOnLink]: the test streamed its poses
        /// without ever sending scene mode 1 (PoseTiming.Options.noSceneMode), and they alone start host render. That
        /// counts only while the control link is still number [posesOnLink]: on a later link (a re-plug since) those
        /// poses are long gone and nothing is on.
        case sceneOff(tries: Int, posesOnLink: Int?)
        /// Build 34, live host render ("Glasses hold the Space"; the app's HostRenderLive) as it starts: reads 3D (10273),
        /// Spatial Anchor (10404) and Ultrawide (10277), as the test's 3D step reads them, and nothing is set. Only on
        /// control link number [link], and only after beginLive. Every job queued before it has run by now; from here
        /// other jobs are held, as during the test, but the first one held asks the app to end host render
        /// (onHeldJob), so it waits only until the sceneOff step that ends every run.
        case liveStart(link: Int)
    }

    /// What a step did. [ok]: done as asked (for scene mode, answered with result 0).
    public struct TestAnswer: Sendable, Equatable {
        public var ok: Bool
        /// The glasses' result for the step's set; nil for none sent or no answer.
        public var result: Int?
        /// 2D / 3D as last read (10273).
        public var stereo: Int?
        /// Seconds the control link has been open; nil with no link.
        public var linkOpenS: Double?

        /// The re-entry: whether scene mode 1 is taken (or may be) after it. linkAge and liveStart: whether scene mode 1
        /// may be on now (taken, or left on by an earlier run whose closing 0 went unanswered).
        public var sceneHeld: Bool?
        /// liveStart: Spatial Anchor (10404) and Ultrawide (10277) as read; nil not read.
        public var anchor: Int?
        public var ultrawide: Int?
        public init(ok: Bool, result: Int? = nil, stereo: Int? = nil, linkOpenS: Double? = nil) {
            self.ok = ok
            self.result = result
            self.stereo = stereo
            self.linkOpenS = linkOpenS
        }
    }

    /// Queues one step of the host render test; [done] is called on the settings thread with what it did (also when it
    /// is not run: a quit, the link stopped, or the test already ended).
    public func hostRenderTest(_ step: TestStep, done: @escaping @Sendable (TestAnswer) -> Void) {
        jobsLock.lock()
        jobs.append(.test(step, testRun, done))
        jobsLock.unlock()
    }

    /// The test is starting: its steps queued from now on may send.
    public func beginTest() {
        jobsLock.lock()
        testRun += 1; testOver = false; testLive = true; holdRun = testRun; testRecordShown = false; liveSession = false
        heldSaid = false
        endEyeProbeLocked("the host render test is starting")
        jobsLock.unlock()
    }

    /// Build 34: live host render is starting (a run of its own, as beginTest): its steps queued from now on may send.
    /// Unlike the test, other jobs are not held yet: the hold begins when its liveStart step runs, after every job
    /// queued before it, and the first job held then asks the app to stop (onHeldJob). endTest and the sceneOff step
    /// end it as they end the test. A hold an earlier run left (its scene mode 0 step not yet run) stays until that step
    /// runs, which is before this run's own steps. The run's number, for releaseLiveHold.
    @discardableResult
    public func beginLive() -> Int {
        jobsLock.lock()
        testRun += 1; testOver = false; liveSession = true
        if !testLive { testRecordShown = false; heldSaid = false }
        endEyeProbeLocked("host render (Glasses hold the Space) is starting")
        let run = testRun
        jobsLock.unlock()
        return run
    }

    /// Build 34, review: a job is held for live host render run [run] with no run of the app's under way to end it (not
    /// expected): the hold ends now, if it is still that run's. Nothing is sent (live host render never sends scene
    /// mode 1).
    public func releaseLiveHold(run: Int) {
        jobsLock.lock()
        let held = testLive && liveSession && holdRun == run && testRun == run
        if held { testLive = false; testRecordShown = false; heldSaid = false }
        let waiting = jobs.count
        jobsLock.unlock()
        if held { plog("host render: a hold with no run under way ended; \(waiting) settings jobs go on now") }
    }

    /// Whether the app has the test's record on the glasses' screen now; cleared when the screen goes or changes.
    public func setTestRecordShown(_ shown: Bool) {
        jobsLock.lock(); testRecordShown = shown; jobsLock.unlock()
    }

    /// The test has ended: a step still queued sends nothing (it answers not done), except scene mode 0.
    public func endTest() {
        jobsLock.lock(); testOver = true; jobsLock.unlock()
    }
}

extension SettingsControl {
    /// Runs one host render test step on the settings thread.
    private func runTest(_ step: TestStep, run: Int) -> TestAnswer {
        jobsLock.lock()
        let over = testOver || run != testRun, quitting = leaving, recordShown = testRecordShown
        // Whose step it is, for the log.
        let name = liveSession ? "host render" : "host render test"
        jobsLock.unlock()
        // Whatever happens to it, the test's scene mode 0 step ends the hold on the other jobs.
        defer { if case .sceneOff = step { endLive(run) } }
        var answer = TestAnswer(ok: false, stereo: state.stereo)
        guard let l = link, !l.closed else {
            if case .sceneOff = step {
                // No link to send on: the phone stops listening; a new link turns scene mode off (sceneLeftOn) and the
                // glasses' log too (netLogLeftOn).
                netLogStop(nil)
                if boostSetByTest {
                    boostSetByTest = false
                    plog("host render test: Frame Rate Boost: no control link to set it off on; it may be left on. The next run of the test sets it off")
                }
            }
            plog("\(name): \(step): no control link; nothing sent")
            return answer
        }
        answer.linkOpenS = Date().timeIntervalSince(linkOpenedAt)
        if case .linkAge = step {
            answer.ok = true
            answer.sceneHeld = sceneSent || Self.sceneLeftOn
            return answer
        }
        // Host render is for the One family only; a quit's restore already put the glasses back.
        guard glasses.family == .one else {
            plog("\(name): these glasses are not of the One family; nothing sent")
            return answer
        }
        if quitting {
            plog("\(name): \(step): the app is putting the glasses back for a quit; nothing more sent")
            return answer
        }
        if case .sceneOff(let tries, let posesOnLink) = step {
            if let on = posesOnLink, on != state.linksOpened {
                plog("\(name): the poses ran while control link number \(on) was open, this is number \(state.linksOpened); no scene mode 0 for them")
            }
            answer.result = testSceneOff(l, tries: tries, byPoses: posesOnLink == state.linksOpened)
            answer.ok = answer.result == 0
            return answer
        }
        // A step for one control link never goes out on another (a re-plug opened a new one since).
        switch step {
        case .netLogOn(let want), .boost(let want), .sceneOn(let want, _), .sceneReenter(let want, _), .liveStart(let want):
            if want != state.linksOpened {
                plog("\(name): \(step): the control link is number \(state.linksOpened), not \(want); not sent")
                return answer
            }
        default:
            break
        }
        if over {
            plog("\(name): \(step): \(name == "host render" ? "the run has ended" : "the test has ended"); not sent")
            return answer
        }
        switch step {
        case .stereo:
            let st = read()
            answer.stereo = st.stereo
            if st.ultrawide == 1 {
                plog("host render test: the glasses are in Ultrawide; 3D side by side not asked (it would end Ultrawide)")
                return answer
            }
            if st.stereo == 1 {
                plog("host render test: the glasses are in 3D side by side already")
                answer.ok = true
                return answer
            }
            if setAndCheck("3D side by side for the host render test (10274 = 1)", get: ControlWire.stereoGet, want: 1, tries: 1,
                           { try ControlWire.stereoSetFrame($0, sbs: true) }) {
                // Asked by this app, as the Space's own ask: a quit puts 2D back.
                weSet3D = true
                answer.ok = true
            }
            answer.stereo = link.flatMap { $0.closed ? nil : $0.get(ControlWire.stereoGet)?.flag }
        case .netLogOn:
            let size = l.get(ControlWire.sizeGet)?.value, distance = l.get(ControlWire.distanceGet)?.value
            plog("\(name): the glasses' own picture: size \(size.map { String(format: "%.2f", $0) } ?? "?"), "
                 + "distance \(distance.map { String(format: "%.1f m", $0) } ?? "?")")
            // Read only: which display mode the glasses are in (it decides their display rate under host render).
            if let mode = l.get(ControlWire.displayModeGet) {
                plog("\(name): the glasses' display mode (10078, read only): result \(mode.result), value \(mode.value.map { String(format: "%.0f", $0) } ?? "none (0)")")
            } else {
                plog("\(name): the glasses' display mode (10078, read only): no answer")
            }
            // Build 39: the phone's listener and 10280 = 1, shared with the field of view check (netLogStart).
            guard case .sent(let a) = netLogStart(l, name: name) else { return answer }
            answer.result = a?.result
            answer.ok = a?.result == 0
            // As xreal-spatial-desk: their modules connect before anything else goes out, so their first lines are seen.
            if answer.ok { Thread.sleep(forTimeInterval: 1.5) }
        case .boost:
            guard let before = l.get(ControlWire.boostGet) else {
                plog("host render test: Frame Rate Boost (10352, read only): no answer; nothing set")
                return answer
            }
            let readValue: String = before.value.map { String(format: "%.0f", $0) } ?? "none (0)"
            let readShape: String = before.shaped ? "" : ", not the usual shape of answer"
            let readText: String = before.text == nil ? "" : ", a text or message where the flag would be"
            let readSecond: String = before.value2 == nil ? "" : ", a second value"
            plog("host render test: Frame Rate Boost (10352, read only): result \(before.result), value \(readValue)" + readShape + readText + readSecond)
            answer.result = before.result
            guard Self.plainFlag(before) != nil else {
                plog("host render test: Frame Rate Boost: the read is not a plain off or on; nothing set, and nothing more asked of it")
                return answer
            }
            if before.flag == 1 {
                guard Self.boostLeftOn else {
                    plog("host render test: Frame Rate Boost reads on already, not by this app; left as it is")
                    return answer
                }
                plog("host render test: Frame Rate Boost was left on by an earlier run of this test; setting it off")
                boostSetByTest = true
                testBoostOff(l)
                return answer
            }
            // Read off. A set of ours that an earlier run could not confirm off stays noted all the same: the read is
            // not known to follow the set, so only an answered off (testBoostOff) clears it.
            if Self.boostLeftOn {
                plog("host render test: Frame Rate Boost reads off, but an earlier run's off was not confirmed; setting it off once more")
                boostSetByTest = true
                testBoostOff(l)
            }
            return answer
        case .sceneOn(_, let beforeRecord):
            let age = Date().timeIntervalSince(linkOpenedAt)
            guard age >= HostRenderTestPlan.minUpS else {
                plog(String(format: "host render test: the control link has been open %.1f s, under %.0f s; scene mode 1 not sent", age, HostRenderTestPlan.minUpS))
                return answer
            }
            guard recordShown || beforeRecord else {
                plog("host render test: the record is not on the glasses' screen; scene mode 1 not sent")
                return answer
            }
            // 3D side by side read back now, and not Ultrawide (also 3840x1080, but one wide canvas): else nothing is sent.
            let stereo: Int? = l.get(ControlWire.stereoGet)?.flag
            let wide: Int? = l.get(ControlWire.ultrawideGet)?.flag
            answer.stereo = stereo
            guard stereo == 1, wide == 0 else {
                plog("host render test: 3D reads \(Self.show(stereo)), Ultrawide \(Self.show(wide)); scene mode 1 needs 3D 1 and Ultrawide 0; not sent")
                return answer
            }
            paceSet()
            // Again after the wait: the record still on screen and the test not stopped, else nothing is sent.
            jobsLock.lock()
            let still = (testRecordShown || beforeRecord) && !testOver && run == testRun && !leaving
            jobsLock.unlock()
            guard still, !l.closed else {
                plog("host render test: the record left the screen, the test stopped or the app is quitting while waiting; scene mode 1 not sent")
                return answer
            }
            // xreal-spatial-desk's notes: after a drop, sending 1 again is a silent no-op; 0 then 1 brings it back.
            if sceneSent || Self.sceneLeftOn { _ = sceneRequest(l, false) }
            Self.sceneLeftOn = true
            let a = sceneRequest(l, true)
            lastSetAt = Date()
            sceneSent = a?.result == 0
            if a != nil { sceneOffUnanswered = 0 }
            answer.result = a?.result
            answer.ok = a?.result == 0
        case .sceneReenter(_, let waitS):
            // Whatever happens, the answer says whether scene mode 1 is still (or again) taken.
            // (Each early exit breaks out of the switch, so this runs before the answer is returned.)
            var heldUnsure = false
            defer { answer.sceneHeld = heldUnsure ? false : sceneSent }
            guard sceneSent else {
                plog("host render test: re-entry: scene mode 1 was not taken; nothing sent")
                break
            }
            guard recordShown, l.get(ControlWire.stereoGet)?.flag == 1, l.get(ControlWire.ultrawideGet)?.flag == 0 else {
                plog("host render test: re-entry: the record is not on screen, or the glasses are not in 3D side by side; nothing sent")
                break
            }
            // The usual gap after the last set (sceneOn's 1); only the 0 and the 1 that follows it go out with none.
            paceSet()
            if !stillTesting(run) || l.closed {
                plog("host render test: re-entry: the test ended while waiting to send; nothing sent")
                break
            }
            let sentAt = ProcessInfo.processInfo.systemUptime
            guard let off = sceneRequest(l, false) else {
                // Unanswered: it may or may not have been taken; the end's scene mode 0 goes out as before.
                plog("host render test: re-entry: scene mode 0 not answered; scene mode 1 not sent again")
                heldUnsure = true // it may have been taken: not counted as held (the end's 0 still goes out)
                break
            }
            lastSetAt = Date()
            sceneOffUnanswered = 0
            guard off.result == 0 else {
                plog("host render test: re-entry: scene mode 0 refused (result \(off.result)); scene mode 1 not sent again")
                break
            }
            sceneSent = false
            Self.sceneLeftOn = false
            // The glasses' log says when the display is set up again for their own tracker; 90 Hz there is the sign.
            // Lines from [sentAt] on count (one may come before the 0's answer); the wait counts from the answer.
            let answeredAt = ProcessInfo.processInfo.systemUptime
            var seen: HostRenderTestPlan.DisplayRate?
            while ProcessInfo.processInfo.systemUptime - answeredAt < waitS, stillTesting(run), !l.closed {
                if let r = GlassesNetLog.shared.displayRate(since: sentAt), r.perception != 100 {
                    seen = r
                    if r.hz >= 90 { break }
                }
                Thread.sleep(forTimeInterval: 0.005)
            }
            let waited = ProcessInfo.processInfo.systemUptime - sentAt
            guard stillTesting(run), !l.closed else {
                plog(String(format: "host render test: re-entry: the test ended, the app is quitting or the record left the screen during the %.0f ms wait; scene mode 1 not sent again", waited * 1000))
                break
            }
            // The glasses' own menu works at scene mode 0: still 3D side by side and not Ultrawide, else no 1.
            let stereo: Int? = l.get(ControlWire.stereoGet)?.flag
            let wide: Int? = l.get(ControlWire.ultrawideGet)?.flag
            guard stereo == 1, wide == 0, stillTesting(run), !l.closed else {
                plog("host render test: re-entry: 3D reads \(Self.show(stereo)), Ultrawide \(Self.show(wide)) after scene mode 0 (or the test ended); scene mode 1 not sent again")
                break
            }
            plog(String(format: "host render test: re-entry: after scene mode 0 the glasses' display read %@ after %.0f ms; scene mode 1 again",
                        seen.map { $0.description } ?? "nothing", waited * 1000))
            Self.sceneLeftOn = true
            let a = sceneRequest(l, true)
            lastSetAt = Date()
            // Unanswered: may be on; the end turns it off.
            sceneSent = a == nil || a?.result == 0
            answer.result = a?.result
            answer.ok = a?.result == 0
        case .liveStart:
            // Read only, as the test's 3D step reads them (read: 3D, Spatial Anchor, Ultrawide).
            let st = read()
            answer.stereo = st.stereo
            answer.anchor = st.anchor
            answer.ultrawide = st.ultrawide
            answer.sceneHeld = sceneSent || Self.sceneLeftOn
            answer.linkOpenS = Date().timeIntervalSince(linkOpenedAt)
            jobsLock.lock()
            // Only for the run still current and not ended (a stop while this waited in the queue): else no hold.
            let current = liveSession && run == testRun && !testOver && !leaving
            if current { testLive = true; holdRun = run; heldSaid = false }
            jobsLock.unlock()
            answer.ok = current && !l.closed
            if !current { plog("host render: the start was called off while waiting; nothing held") }
        case .linkAge, .sceneOff:
            break
        }
        return answer
    }

    /// Whether test run [run] may still send: current, not ended, the record on screen, the app not quitting.
    private func stillTesting(_ run: Int) -> Bool {
        jobsLock.lock(); defer { jobsLock.unlock() }
        return testRecordShown && !testOver && run == testRun && !leaving
    }

    /// The test's (or live host render's) scene mode 0 has run: the jobs held for it go on (only for the run still
    /// current).
    private func endLive(_ run: Int) {
        jobsLock.lock()
        let held = testLive && run == holdRun
        let live = liveSession
        if held { testLive = false; testRecordShown = false; heldSaid = false }
        let waiting = jobs.count
        jobsLock.unlock()
        guard held else { return }
        if live {
            if waiting > 0 { plog("host render: off; \(waiting) settings jobs held go on now") }
        } else {
            plog("host render test: over; \(waiting) settings jobs held during it go on now")
        }
    }

    /// Build 27: Frame Rate Boost off again (10353, an empty request) and read back, if an earlier run left it on: after the
    /// usual gap between sets, up to boostOffTries times. Off taken with result 0 and read back as a plain off,
    /// boostLeftOn is cleared; else it stays, and the next run of the test sets it off again.
    /// True when an off went out (so the next set waits its gap).
    @discardableResult
    private func testBoostOff(_ l: ControlLink) -> Bool {
        guard boostSetByTest else { return false }
        boostSetByTest = false
        var sent = false
        for attempt in 1...Self.boostOffTries {
            guard !l.closed else {
                plog("host render test: Frame Rate Boost: the control link is closed; it may be left on. The next run of the test sets it off")
                return sent
            }
            // The usual gap after the last set: a set sent sooner was refused before.
            paceSet()
            let a: ControlWire.Answer? = (try? l.request("Frame Rate Boost off (10353, empty)", wait: 2) { try ControlWire.boostSetFrame($0, on: false) }) ?? nil
            lastSetAt = Date()
            sent = true
            let after = l.closed ? nil : l.get(ControlWire.boostGet, wait: 2)
            // Off only when the off itself was taken and the read agrees.
            let off = a?.result == 0 && after.flatMap({ Self.plainFlag($0) }) == 0
            if off { Self.boostLeftOn = false }
            plog("host render test: Frame Rate Boost set off (try \(attempt) of \(Self.boostOffTries)): result \(Self.show(a?.result)); read back: result \(Self.show(after?.result)), value \(Self.show(after?.flag))"
                 + (off ? "" : "; not confirmed off"))
            if off { return sent }
        }
        plog("host render test: Frame Rate Boost may be left on; the next run of the test sets it off again")
        return sent
    }

    static let boostOffTries = 2

    /// An answer that is a plain flag: result 0, the usual shape, nothing but an absent value (0) or 0 or 1. Its
    /// value, else nil. An answer of any other shape reads as result 0 with no value too, and is not one.
    public static func plainFlag(_ a: ControlWire.Answer) -> Int? {
        guard a.result == 0, a.shaped, a.text == nil, a.value2 == nil else { return nil }
        guard let v = a.value else { return 0 }
        return v == 0 ? 0 : (v == 1 ? 1 : nil)
    }

    /// Scene mode 0 up to [tries] times on [l] until answered, then the glasses' log off; the glasses' result, or nil.
    private func testSceneOff(_ l: ControlLink, tries: Int, byPoses: Bool) -> Int? {
        // Build 27: Frame Rate Boost off first, if one is still due, while the glasses' log is still on. Before scene
        // mode 0, not after: the poses still go until this step is done, and they alone would start host render again.
        // (Since build 31 the boost step sends its off straight away, so none is due here; kept as a guard.)
        let boostOffSent = testBoostOff(l)
        defer { netLogStop(l) }
        jobsLock.lock()
        let name = liveSession ? "host render" : "host render test"
        jobsLock.unlock()
        guard sceneSent || Self.sceneLeftOn || byPoses else {
            plog("\(name): scene mode 1 was never taken; no scene mode 0 needed")
            return nil
        }
        if !sceneSent && !Self.sceneLeftOn {
            plog("\(name): scene mode 1 was never sent, but the poses alone start host render; scene mode 0 all the same")
        }
        // After a Frame Rate Boost off just before, the usual gap: a set sent sooner was refused before.
        if boostOffSent { paceSet() }
        var result: Int?
        for attempt in 1...max(1, tries) {
            if l.closed { break }
            if let a = sceneRequest(l, false) {
                result = a.result
                sceneOffUnanswered = 0
                Self.sceneLeftOn = false
                break
            }
            plog("\(name): scene mode 0 not answered (try \(attempt) of \(max(1, tries)))")
        }
        // Unanswered: sceneLeftOn stays set, so the next link turns it off (openLink).
        sceneSent = false
        lastSetAt = Date()
        return result
    }
}

// MARK: Build 39: the field of view check

extension SettingsControl {
    /// What netLogStart did.
    enum NetLogStart: Equatable {
        /// The phone couldn't listen (no address for the link, or the port busy): nothing sent.
        case notOpened
        /// No longer wanted after the gap between sets: nothing sent, the listener closed.
        case notWanted
        /// 10280 = 1 sent, and its answer (nil: none).
        case sent(ControlWire.Answer?)
    }

    /// The glasses' log on, as host render turns it on (TestStep.netLogOn): the phone listens on
    /// the glasses' link (GlassesNetLog), then, after the usual gap between sets, 10280 = 1. Once sent it may be on even
    /// with no answer, so netLogOn and netLogLeftOn are set and the end turns it off either way (netLogStop). Build 39:
    /// shared with the field of view check, which asks [stillWanted] again after the gap.
    func netLogStart(_ l: ControlLink, name: String, stillWanted: () -> Bool = { true }) -> NetLogStart {
        guard let at = GlassesNetLog.addresses(via: l.via, allowUnbound: true),
              GlassesNetLog.shared.start(local: at.local, glasses: at.glasses) else {
            plog("\(name): the glasses' log not opened (link \(l.via))")
            return .notOpened
        }
        paceSet()
        guard stillWanted(), !l.closed else {
            // The phone's side only was opened: closed again, unless the glasses' log is on for someone else.
            if !netLogOn { GlassesNetLog.shared.stop() }
            plog("\(name): the glasses' log not asked for: no longer wanted after the wait (or the link closed)")
            return .notWanted
        }
        let a: ControlWire.Answer? = (try? l.request("net log on (10280 = 1)") { try ControlWire.netLogFrame($0, on: true) }) ?? nil
        lastSetAt = Date()
        // Sent: maybe on even with no answer, so it is turned off at the end either way.
        netLogOn = true
        Self.netLogLeftOn = true
        return .sent(a)
    }

    /// The glasses' log off (10280, an empty request) if it was turned on, then the phone's listener closed, as host
    /// render's end has always done; netLogLeftOn cleared once an off is answered. With no open link [l], the phone's
    /// side only: netLogLeftOn stays, so the next link on the One family sends the off (openLink). Build 39: shared
    /// with the field of view check.
    func netLogStop(_ l: ControlLink?) {
        guard netLogOn else { return }
        if let l, !l.closed {
            let a: ControlWire.Answer? = (try? l.request("net log off (10280, empty)") { try ControlWire.netLogFrame($0, on: false) }) ?? nil
            if a != nil { Self.netLogLeftOn = false }
        }
        netLogOn = false
        GlassesNetLog.shared.stop()
    }

    /// Build 39: a float the glasses answered (10425's diagonal, 10397's size factor, 10400's distance), only from a
    /// plain answer: result 0, the usual shape, no text, no second value, and a finite value. An empty answer reads
    /// nil here (proto3 leaves a 0 out; none of these is 0), as does a refusal, so neither passes for a number.
    public static func plainFloat(_ a: ControlWire.Answer?) -> Double? {
        guard let a, a.result == 0, a.shaped, a.text == nil, a.value2 == nil, let v = a.value, v.isFinite else { return nil }
        return v
    }

    /// Build 39: a range the glasses answered (10424: field 2 the smallest, field 3 the largest), only from a plain
    /// answer: result 0, the usual shape, no text, both values there and finite.
    public static func plainRange(_ a: ControlWire.Answer?) -> (min: Double, max: Double)? {
        guard let a, a.result == 0, a.shaped, a.text == nil, let lo = a.value, let hi = a.value2, lo.isFinite, hi.isFinite else {
            return nil
        }
        return (lo, hi)
    }

    /// Build 39: what a read of the glasses' own picture got, for the log: its value ([show]), "not read (result N)"
    /// for a refusal, "no answer", or "not a plain answer".
    static func pictureText(_ a: ControlWire.Answer?, _ value: Double?, _ show: (Double) -> String) -> String {
        guard let a else { return "no answer" }
        if a.result != 0 { return "not read (result \(a.result))" }
        return value.map(show) ?? "not a plain answer"
    }

    /// Build 39, read only, once on each One family link: the glasses' own picture (readPicture). From the settings
    /// thread's idle turn, as the factory calibration, so whatever the new link queued (the settings put right, scene mode
    /// 0 or the glasses' log off left on by an earlier link) goes first and isn't held up by reads glasses may not
    /// answer; never begun while the host render test is live.
    private func readPictureIfDue() {
        // Review, build 39: not after a quit's restore (reads only, but nothing more is wanted then).
        guard glasses.family == .one, !leaving, pictureReadOnLink != state.linksOpened, let l = link, !l.closed else { return }
        pictureReadOnLink = state.linksOpened
        withPictureBook { $0.passBegins(keep: false) }
        let sizeAnswered = readPicture(l)
        state.pictureReads = withPictureBook { book in
            if sizeAnswered { book.sizeAnswered() }
            _ = book.passEnds()
            return book.reads
        }
        // Build 40: keepPictureRead's next reads come FovCheckPlan.readEveryS after these, not straight after.
        lastPictureKeepAt = Date()
        publish()
    }

    /// Build 39, read only: the glasses' own picture as their menu sets it, the menu's diagonal (10425) and its range
    /// (10424), the size factor (10397) and the distance (10400), kept in the state and logged in one line. Nothing is
    /// set. 10425 and 10424 are new to this app, so they wait 1.5 s at most for an answer, not the usual 3. Build 40:
    /// whether the size factor was answered (State.pictureReads).
    @discardableResult
    func readPicture(_ l: ControlLink) -> Bool {
        let epoch = currentReferenceEpoch
        let diagonal: ControlWire.Answer? = l.get(ControlWire.diagonalInchesGet, wait: 1.5)
        let range: ControlWire.Answer? = l.closed ? nil : l.get(ControlWire.diagonalRangeGet, wait: 1.5)
        let size: ControlWire.Answer? = l.closed ? nil : l.get(ControlWire.sizeGet)
        let distance: ControlWire.Answer? = l.closed ? nil : l.get(ControlWire.distanceGet)
        state.oneDiagonalInches = Self.plainFloat(diagonal)
        let r = Self.plainRange(range)
        state.oneDiagonalMin = r?.min
        state.oneDiagonalMax = r?.max
        state.oneSize = Self.plainFloat(size)
        state.oneDistance = Self.plainFloat(distance)
        _ = noteReference(read: Self.allPlain(diagonal, size, distance), epoch: epoch)
        // The check's reads don't ask again what this link refused. Build 40: nor keepPictureRead's (PictureReadBook).
        for (type, a) in [(ControlWire.diagonalInchesGet, diagonal), (ControlWire.sizeGet, size), (ControlWire.distanceGet, distance)] {
            if let a, Self.pictureRefusal(type, a) {
                withPictureBook { $0.refuse(type) }
                if type == ControlWire.sizeGet { state.oneSizeRefused = true }
            }
        }
        let rangeText: String
        if let range, range.result != 0 {
            rangeText = "not read (result \(range.result))"
        } else if let r {
            rangeText = String(format: "%.0f to %.0f in", r.min, r.max)
        } else {
            rangeText = range == nil ? "no answer" : "not a plain answer"
        }
        let diagonalText: String = Self.pictureText(diagonal, state.oneDiagonalInches, { String(format: "%.0f in", $0) })
        let sizeText: String = Self.pictureText(size, state.oneSize, { String(format: "%.2f", $0) })
        let distanceText: String = Self.pictureText(distance, state.oneDistance, { String(format: "%.1f m", $0) })
        plog("settings: the glasses' picture (read only): diagonal \(diagonalText) (10425), range \(rangeText) (10424), "
             + "size factor \(sizeText) (10397), distance \(distanceText) (10400)")
        return size != nil
    }

    /// Build 39: the field of view check is starting: the glasses' own picture is read every few seconds from now on,
    /// and its log may be turned on (fovCheckLog). The check's run number, for fovCheckLog.
    @discardableResult
    public func beginFovCheck() -> Int {
        jobsLock.lock()
        fovRun += 1
        fovWatching = true
        endEyeProbeLocked("the field of view check is starting")
        let run = fovRun
        jobsLock.unlock()
        return run
    }

    /// Build 39: the field of view check has ended: no more reads, and an "on" for its log still queued sends nothing
    /// (its "off" still runs).
    public func endFovCheck() {
        jobsLock.lock(); fovWatching = false; jobsLock.unlock()
    }

    /// Build 39: queues the field of view check's glasses' log on (for control link number [link], in check run [run])
    /// or off; [done] is called on the settings thread with whether it was done (also when it is not run: the link
    /// stopped). In order with everything else, and never held by host render (it can't run with it).
    public func fovCheckLog(on: Bool, link: Int, run: Int, done: @escaping @Sendable (Bool) -> Void) {
        jobsLock.lock()
        jobs.append(.fovLog(on: on, link: link, run: run, done: done))
        jobsLock.unlock()
    }

    /// Whether field of view check run [run] may still turn the glasses' log on: current, not ended, not quitting, and
    /// host render not holding the settings (it has the log then).
    private func fovStillWanted(_ run: Int) -> Bool {
        jobsLock.lock(); defer { jobsLock.unlock() }
        return fovWatching && run == fovRun && !leaving && !testLive
    }

    /// Build 39: the field of view check's log on or off (fovCheckLog), with host render's own steps (netLogStart,
    /// netLogStop). The One family only, and on only on control link number [want].
    private func runFovLog(on: Bool, link want: Int, run: Int) -> Bool {
        guard on else {
            netLogStop(link)
            return true
        }
        guard fovStillWanted(run) else {
            plog("fov check: the glasses' log not turned on: the check has ended, the app is quitting or host render holds the settings")
            return false
        }
        guard glasses.family == .one, let l = link, !l.closed, want == state.linksOpened else {
            plog("fov check: the glasses' log not turned on: no One family control link number \(want) (now number \(state.linksOpened))")
            return false
        }
        guard case .sent(let a) = netLogStart(l, name: "fov check", stillWanted: { self.fovStillWanted(run) }) else { return false }
        plog("fov check: the glasses' log on (10280 = 1): \(a.map { "result \($0.result)" } ?? "no answer")")
        return a?.result == 0
    }

    /// The field of view check runs and its reads are due (One family only).
    private var fovReadDue: Bool {
        jobsLock.lock()
        let on = fovWatching, run = fovRun
        jobsLock.unlock()
        return on && !leaving && glasses.family == .one && (run != fovReadRun || Date().timeIntervalSince(lastFovReadAt) >= FovCheckPlan.readEveryS)
    }

    /// Build 39, read only, every FovCheckPlan.readEveryS while the field of view check runs: the menu's diagonal
    /// (10425), the size factor (10397), the distance (10400), the space mode (10421), Ultrawide (10277) and 3D (10273),
    /// into the state; the app logs each change (FovCheckLog). A read refused, or twice unanswered, on this link isn't
    /// asked again on it. An unanswered read leaves the value as it was; a refusal or an answer of another shape
    /// makes it not known. Build 40: a float answered in another shape is given up as a refusal is (pictureRefusal),
    /// a refusal here stops keepPictureRead's reads of it too, and a pass that got the size factor answered counts in
    /// State.pictureReads, as keepPictureRead's do.
    private func readForFovCheck() {
        // From when the reads end, as the watch: glasses slow to answer are not read again at once.
        jobsLock.lock()
        let run = fovRun
        jobsLock.unlock()
        defer {
            lastFovReadAt = Date()
            fovReadRun = run
        }
        guard let l = link, !l.closed else { return }
        /// The answer, or nil when skipped or unanswered.
        func ask(_ type: Int) -> ControlWire.Answer? {
            // A check that ended mid-pass reads no more, so its log's off (queued behind this) goes out promptly.
            askPicture(l, type, by: .check) {
                self.jobsLock.lock(); defer { self.jobsLock.unlock() }
                return self.fovWatching && self.fovRun == run
            }
        }
        // Build 40: a reading of the size factor here counts as keepPictureRead's would (State.pictureReads).
        withPictureBook { $0.passBegins(keep: false) }
        let values = readPictureValues(ask)
        var changed = values.changed
        let stereoBefore = state.stereoRead
        if let a = ask(ControlWire.spaceModeGet) {
            let mode = Self.spaceMode(a)
            if mode != state.oneSpaceMode { state.oneSpaceMode = mode; changed = true }
        }
        // Ultrawide and 3D as read() takes them, but only from an answer with result 0.
        if readFlags(ask) { changed = true }
        if notePassReference(values, stereoBefore: stereoBefore) { changed = true }
        if picturePassEnds() { changed = true }
        if changed { publish() }
    }

    /// Build 40: Ultrawide (10277) and 3D (10273) read with [ask] into the state as the check has read them since build
    /// 39 (read() takes them the same way, but only from an answer with result 0 here), and 3D's plain reading
    /// (State.stereoRead, build 40 review); whether any changed.
    private func readFlags(_ ask: (Int) -> ControlWire.Answer?) -> Bool {
        var changed = false
        if let a = ask(ControlWire.ultrawideGet), a.result == 0, a.flag != state.ultrawide { state.ultrawide = a.flag; changed = true }
        if let a = ask(ControlWire.stereoGet) {
            if a.result == 0, a.flag != state.stereo { state.stereo = a.flag; changed = true }
            let plain = Self.stereoReading(a)
            if plain != state.stereoRead { state.stereoRead = plain; changed = true }
        }
        return changed
    }

    /// Build 40, review: the glasses' 3D (10273) for State.stereoRead: its flag from an answer with result 0 and the
    /// usual shape, else nil (a refusal, or an answer of another shape, which read() would take as 0).
    static func stereoReading(_ a: ControlWire.Answer) -> Int? {
        a.result == 0 && a.shaped ? a.flag : nil
    }

    /// Build 40: [body] on the picture reads' bookkeeping, under jobsLock. Never with a read under way: [body] only
    /// notes and decides.
    @discardableResult
    private func withPictureBook<T>(_ body: (inout PictureReadBook) -> T) -> T {
        jobsLock.lock(); defer { jobsLock.unlock() }
        return body(&pictureBook)
    }

    /// Build 40: an answer to a read of the glasses' picture that gives up [type] for the link
    /// (PictureReadBook.refusal): a refusal, or for the floats an answer of another shape.
    static func pictureRefusal(_ type: Int, _ a: ControlWire.Answer) -> Bool { PictureReadBook.refusal(type, a) }

    /// Build 40: the wait for each read of keepPictureRead's: 10425 1.5 s, as readPicture gives it (new to this app;
    /// build 40, review: a pass waits out one silence at most), the rest the usual 3.
    static func keepWait(_ type: Int) -> Double { type == ControlWire.diagonalInchesGet ? 1.5 : 3 }

    /// Build 39, the field of view check's give-up rules; build 40, keepPictureRead's too (PictureReadBook): one read of
    /// [type] on [l] by [reader] while [still] says it is wanted; nil when skipped or unanswered. A read refused on this
    /// link isn't asked again on it by either. Unanswered: the check gives it up for the link the second time, as in
    /// build 39 (it runs 60 s); keepPictureRead's pass stops there (build 40, review), the read is asked again
    /// PictureReadBook.retryS later at the soonest (the value read before stays meanwhile), and 10425 and 10400 are
    /// given up for the link the third time in a row. An answer clears both readers' counts.
    private func askPicture(_ l: ControlLink, _ type: Int, by reader: PictureReadBook.Reader,
                            still: () -> Bool) -> ControlWire.Answer? {
        guard still(), !l.closed, withPictureBook({ $0.mayAsk(type, by: reader, now: Date()) }) else { return nil }
        let who = reader == .check ? "fov check" : "the glasses' picture"
        let a: ControlWire.Answer? = reader == .keep ? l.get(type, wait: Self.keepWait(type)) : l.get(type)
        let closed = l.closed
        let events = withPictureBook { $0.note(type, a, by: reader, now: Date()) }
        for e in events {
            switch e {
            case .unanswered:
                // Said once a run of silences, not at each retry of it; not for a link that has just gone.
                if !closed {
                    plog("settings: \(who): \(type) unanswered; asked again every \(Int(PictureReadBook.retryS)) s until it "
                         + "answers, the value read before kept meanwhile")
                }
            case .gaveUp(let n):
                plog("settings: \(who): \(type) unanswered \(n == 2 ? "twice" : "\(n) times in a row"); not asked again on this link")
            case .answersAgain:
                plog("settings: \(who): \(type) answers again")
            case .refused(let result):
                if type == ControlWire.sizeGet { state.oneSizeRefused = true }
                plog("settings: \(who): \(type) refused (result \(result)); not asked again on this link")
            case .otherShape:
                if type == ControlWire.sizeGet { state.oneSizeRefused = true }
                plog("settings: \(who): \(type) answered in another shape (no number in it); not asked again on this link")
            }
        }
        return a
    }

    /// Build 40: the menu's diagonal (10425), the size factor (10397) and the distance (10400) read with [ask] into the
    /// state, then the reference derived from them (noteReference); whether any of it changed, and whether the size
    /// factor was answered. An unanswered read leaves the value as it was; a refusal or an answer of another shape
    /// makes it not known. Build 40, review: a keepPictureRead pass stops at its first silence (askPicture), so what
    /// follows it is not asked (nil, as skipped).
    private func readPictureValues(_ ask: (Int) -> ControlWire.Answer?)
        -> (changed: Bool, sizeAnswered: Bool, plain: Bool, epoch: Int) {
        var changed = false
        func update(_ value: inout Double?, _ new: Double?) {
            if new != value { value = new; changed = true }
        }
        // Build 40, review: the size factor first, as it carries the angle: a keep pass stops at its first silence,
        // so a silent diagonal no longer delays the reading the app waits for after a screen change.
        let epoch = currentReferenceEpoch
        let size = ask(ControlWire.sizeGet)
        if let a = size { update(&state.oneSize, Self.plainFloat(a)) }
        let diagonal = ask(ControlWire.diagonalInchesGet)
        if let a = diagonal { update(&state.oneDiagonalInches, Self.plainFloat(a)) }
        let distance = ask(ControlWire.distanceGet)
        if let a = distance { update(&state.oneDistance, Self.plainFloat(a)) }
        // Build 40, third review: a reference only from a read that answered all three plainly. A pass that answered
        // fewer (it stops at its first silence; a read backed off or given up isn't asked) would derive one from the
        // values an earlier pass left, and two such passes agree with each other, confirming a stale reference.
        // Build 41, second review: the reference is noted after the pass's 3D read (notePassReference), not here.
        return (changed, size != nil, Self.allPlain(diagonal, size, distance), epoch)
    }

    /// Build 41, second review (settings thread): the pass's reference, noted once its 3D read (readFlags) is in: a
    /// pass whose 3D reading differs from the last one's ([stereoBefore], the state's before readFlags) is one the
    /// glasses switched modes during or just before, so it drops any reference waiting to be confirmed and gives none
    /// (forgetPendingReference, here at once rather than when the main thread sees the change). Whether it changed.
    private func notePassReference(_ values: (changed: Bool, sizeAnswered: Bool, plain: Bool, epoch: Int),
                                   stereoBefore: Int?) -> Bool {
        if let was = stereoBefore, let now = state.stereoRead, was != now { forgetPendingReference() }
        return noteReference(read: values.plain, epoch: values.epoch)
    }

    /// Build 40 (settings thread): a read of the glasses' picture has ended; whether it counted (got the size factor
    /// answered: State.pictureReads one more), when the state has to go to the app (build 40, review: at every count,
    /// at most every few seconds, so the app waiting for a reading after a screen change never misses it).
    private func picturePassEnds() -> Bool {
        let (counted, reads) = withPictureBook { book in (book.passEnds(), book.reads) }
        state.pictureReads = reads
        return counted
    }

    /// Build 40, thread safe, read only: the app asks for the glasses' picture (with Ultrawide and 3D) to be read at the
    /// settings thread's next idle turn, not up to FovCheckPlan.readEveryS later, after the glasses' screen changed (the
    /// size factor belongs to each mode: 2D at 1 m reads 3.80, 3D 1.00). Only when keepPictureRead may read
    /// (pictureKeepWanted; the check's own reads count too), and with its rules (a read refused, given up or waiting out
    /// its silence is not asked). The number State.pictureReads has to pass for a reading begun after this: one more
    /// when a read is under way now, as its size factor may be from before the change.
    public func readPictureSoon() -> Int {
        withPictureBook { $0.readSoon() }
    }

    /// Build 41, thread safe: the glasses' screen (or their 3D reading) changed, so a reference waiting to be confirmed
    /// (State.oneReferencePending) is dropped, and a read under way now gives no reference: readings taken while the
    /// glasses switch between 3D and 2D can be mixed (the 3D picture's inches with 2D's size factor gave 278.8 in,
    /// confirmed by two passes either side of the switch, in build 40's log), so a reference needs two agreeing passes
    /// begun after the change.
    public func forgetPendingReference() {
        jobsLock.lock(); defer { jobsLock.unlock() }
        referenceEpoch &+= 1
    }

    /// Build 41: referenceEpoch now, read when a pass begins.
    private var currentReferenceEpoch: Int {
        jobsLock.lock(); defer { jobsLock.unlock() }
        return referenceEpoch
    }

    /// Build 40, third review: the menu's diagonal, the size factor and the distance all answered in this read, each
    /// with a plain number (noteReference's read).
    static func allPlain(_ diagonal: ControlWire.Answer?, _ size: ControlWire.Answer?, _ distance: ControlWire.Answer?) -> Bool {
        plainFloat(diagonal) != nil && plainFloat(size) != nil && plainFloat(distance) != nil
    }

    /// Build 40: the reference diagonal from the state's readings now, kept or replaced as
    /// GlassesOptics.monitorReference(keeping:pending:new:) says, logged when it changes; whether it changed. Build 40,
    /// review: only after a read that got one of the three answered ([read]): a pass that got none of them would give
    /// the last pass's values again, and count as a second reading confirming a disagreeing one.
    private func noteReference(read: Bool, epoch: Int) -> Bool {
        let now = currentReferenceEpoch
        if now != notedReferenceEpoch {
            notedReferenceEpoch = now
            if let p = state.oneReferencePending {
                plog(String(format: "settings: the glasses' reference screen read as %.1f in dropped: the screen changed "
                            + "before it was confirmed", p.inches))
                state.oneReferencePending = nil
            }
        }
        // Build 41: a pass begun before the screen changed may mix the two modes' readings: no reference from it.
        guard read, epoch == now else { return false }
        let new = GlassesOptics.monitorReference(inches: state.oneDiagonalInches, sizeFactor: state.oneSize,
                                                 distance: state.oneDistance)
        let (next, pending) = GlassesOptics.monitorReference(keeping: state.oneReference,
                                                             pending: state.oneReferencePending, new: new)
        if pending != state.oneReferencePending, let p = pending {
            plog(String(format: "settings: the glasses' reference screen read as %.1f in (from %.0f in at size factor %.2f and "
                        + "%.1f m), against %.1f in kept: kept until the next read agrees", p.inches, p.readInches,
                        state.oneSize ?? 0, state.oneDistance ?? 0, state.oneReference?.inches ?? 0))
        }
        state.oneReferencePending = pending
        guard next != state.oneReference else { return false }
        state.oneReference = next
        if let r = next {
            plog(String(format: "settings: the glasses' reference screen (size factor 1.00 at 4 m): %.1f in, from %.0f in "
                        + "at size factor %.2f and %.1f m", r.inches, r.readInches, state.oneSize ?? 0, state.oneDistance ?? 0))
        }
        return true
    }

    /// Build 40: whether keepPictureRead may read now: the One family, not quitting, the host render test (or live
    /// host render) not holding the settings, and the field of view check not running (it reads these itself).
    private var pictureKeepWanted: Bool {
        jobsLock.lock(); defer { jobsLock.unlock() }
        // Build 40, third review: and no job queued: a keep pass gives way between reads to the wearer's 3D or 2D,
        // Steady and host render steps rather than holding them for its reads (a silence waits up to 3 s).
        return glasses.family == .one && !leaving && !testLive && !fovWatching && jobs.isEmpty
    }

    /// Build 40: keepPictureRead is due: wanted, this link's first read of the picture done (readPictureIfDue), and
    /// FovCheckPlan.readEveryS since these reads and the check's last ended, or at once when the app asked for it
    /// (readPictureSoon; PictureReadBook.keepDue).
    private var pictureKeepDue: Bool {
        guard pictureKeepWanted, pictureReadOnLink == state.linksOpened, let l = link, !l.closed else { return false }
        let (last, check) = (lastPictureKeepAt, lastFovReadAt)
        return withPictureBook { $0.keepDue(now: Date(), lastKeepAt: last, lastCheckAt: check, every: FovCheckPlan.readEveryS) }
    }

    /// Build 40, read only, every FovCheckPlan.readEveryS on a One family link outside the field of view check (at
    /// once when the app asks: readPictureSoon): the menu's diagonal (10425), the size factor (10397), the distance
    /// (10400), Ultrawide (10277) and 3D (10273), so the Space's field of view follows the size the wearer sets in the
    /// glasses' menu, and the mode the size factor belongs to is known. askPicture's rules: a read refused isn't asked
    /// again on the link, an unanswered one not for PictureReadBook.retryS (10425 and 10400 given up for the link the
    /// third time in a row), and the pass stops at its first silence. Nothing is set, and the state goes to the app
    /// only when a value changed or the pass counted (State.pictureReads). Not begun, and stopped between reads, while
    /// the host render test or live host render holds the settings, while the check runs, or once quitting.
    private func keepPictureRead() {
        // From when the reads end, as the watch: glasses slow to answer are not read again at once.
        defer { lastPictureKeepAt = Date() }
        guard let l = link, !l.closed else { return }
        let ask: (Int) -> ControlWire.Answer? = { self.askPicture(l, $0, by: .keep) { self.pictureKeepWanted } }
        let wasSoon = withPictureBook { book -> Bool in
            let s = book.soon
            book.passBegins(keep: true)
            return s
        }
        let values = readPictureValues(ask)
        var changed = values.changed
        let stereoBefore = state.stereoRead
        if readFlags(ask) { changed = true }
        if notePassReference(values, stereoBefore: stereoBefore) { changed = true }
        let counted = picturePassEnds()
        if counted { changed = true }
        // Build 40, fourth review: cut short by a queued job before it counted: the app's ask stands again.
        if wasSoon, !counted, !pictureKeepWanted { withPictureBook { $0.passGaveWay() } }
        if changed { publish() }
    }
}

// MARK: Build 42: the Eye video probe

extension SettingsControl {
    /// What became of 10113 or 10114.
    public enum EyeVideoSend: Equatable, Sendable {
        /// It went out at [at] (host seconds, ProcessInfo.systemUptime); [result] is the glasses' answer, nil for none.
        case sent(at: Double, result: Int?)
        /// Nothing was sent, and why.
        case notSent(String)
    }

    /// The Eye video probe is starting (EyeProbe): its 10113 may be sent (eyeVideoStart) until eyeVideoStop, or until
    /// host render, its test, the field of view check or a quit begins. The probe's run number; nil, and nothing may be
    /// sent, on glasses not of the One family and while any of those is under way.
    public func beginEyeProbe() -> Int? {
        jobsLock.lock(); defer { jobsLock.unlock() }
        guard glasses.family == .one, !stopped, !leaving, !testLive, testOver, !fovWatching else { return nil }
        eyeRun += 1
        eyeWanted = true
        return eyeRun
    }

    /// Queues 10113 (the Eye's colour video on) for control link number [link] in probe run [run], after whatever is
    /// queued already. The phone's connection to 52995 has to be open by now. [done] is called on the settings thread (or
    /// by stop()) with what was done. Build 42, review: [alive] says whether that connection is still open; it is asked
    /// on the settings thread just before the send, and 10113 isn't sent when it says no.
    public func eyeVideoStart(link: Int, run: Int, alive: @escaping @Sendable () -> Bool,
                              done: @escaping @Sendable (EyeVideoSend) -> Void) {
        jobsLock.lock()
        eyeAlive = alive
        jobs.append(.eyeVideo(on: true, link: link, run: run, why: "", done: done))
        jobsLock.unlock()
    }

    /// The probe has ended: a 10113 still queued sends nothing, and 10114 goes out next, ahead of everything queued, if
    /// 10113 went out and its link is still open. [done] as eyeVideoStart's.
    public func eyeVideoStop(run: Int, done: @escaping @Sendable (EyeVideoSend) -> Void) {
        jobsLock.lock()
        if run == eyeRun { eyeWanted = false }
        jobs.insert(.eyeVideo(on: false, link: 0, run: run, why: "", done: done), at: 0)
        jobsLock.unlock()
    }

    /// With jobsLock held: something the probe can't run beside is starting ([why]): no 10113 from now on, and a 10114 is
    /// queued ahead of everything (that something's own steps come after it), if one may be due. The app's EyeProbe sees
    /// the same and ends too; its own stop then finds nothing left to send.
    private func endEyeProbeLocked(_ why: String) {
        guard eyeWanted || eyeSentLink != 0 else { return }
        eyeWanted = false
        jobs.insert(.eyeVideo(on: false, link: 0, run: eyeRun, why: why, done: { _ in }), at: 0)
    }

    /// 10113, only for the probe run under way, on the One family's control link number [want], with none of what it
    /// can't run beside under way (looked at again after the gap between sets). From the moment before it goes out a 10114
    /// is due (eyeSentLink), whatever is answered.
    private func runEyeVideoStart(link want: Int, run: Int) -> EyeVideoSend {
        func wanted() -> Bool {
            jobsLock.lock(); defer { jobsLock.unlock() }
            return eyeWantedLocked(run)
        }
        let off = "the probe has ended, or something it can't run beside has started"
        guard wanted() else { return .notSent(off) }
        guard let l = link, !l.closed, want == state.linksOpened else {
            return .notSent("no control link number \(want) (now number \(state.linksOpened))")
        }
        paceSet()
        guard !l.closed else { return .notSent("the control link closed") }
        jobsLock.lock()
        let alive = eyeAlive
        eyeAlive = nil
        jobsLock.unlock()
        guard alive?() ?? false else { return .notSent("the video's connection (52995) is no longer open") }
        jobsLock.lock()
        let go = eyeWantedLocked(run)
        if go { eyeSentLink = want }
        jobsLock.unlock()
        guard go else { return .notSent(off) }
        let at = ProcessInfo.processInfo.systemUptime
        var a: ControlWire.Answer?
        do {
            a = try l.request("Eye video start (empty)") { try ControlWire.eyeVideoFrame($0, on: true) }
        } catch {
            plog("eye probe: 10113 could not be sent: \(error)")
        }
        lastSetAt = Date()
        return .sent(at: at, result: a?.result)
    }

    /// With jobsLock held: whether probe run [run] may send 10113.
    private func eyeWantedLocked(_ run: Int) -> Bool {
        eyeWanted && run == eyeRun && glasses.family == .one && !stopped && !leaving && !testLive && testOver && !fovWatching
    }

    /// 10114, if 10113 went out on the link open now and none has gone since: after the usual gap between sets, and once
    /// more if it isn't answered. [why]: what ended the probe, when it wasn't the app's own stop.
    private func runEyeVideoStop(_ why: String) -> EyeVideoSend {
        let nothing = EyeVideoSend.notSent("no 10113 is out (none was sent, its 10114 has gone already, or its link closed)")
        jobsLock.lock()
        let due = eyeSentLink
        jobsLock.unlock()
        guard due != 0 else { return nothing }
        if !why.isEmpty { plog("eye probe: \(why): the Eye's video is stopped first (10114)") }
        paceSet()
        jobsLock.lock()
        let sent = eyeSentLink
        eyeSentLink = 0
        jobsLock.unlock()
        guard sent != 0 else { return nothing }
        guard let l = link, !l.closed, sent == state.linksOpened else {
            plog("eye probe: the control link 10113 went out on has closed, so 10114 can't be sent (the video ends with that link)")
            return .notSent("the control link 10113 went out on has closed; the video ends with it")
        }
        let at = ProcessInfo.processInfo.systemUptime
        var result: Int?
        for _ in 1...2 where result == nil && !l.closed {
            do {
                result = try l.request("Eye video stop (empty)") { try ControlWire.eyeVideoFrame($0, on: false) }?.result
            } catch {
                plog("eye probe: 10114 could not be sent: \(error)")
            }
        }
        lastSetAt = Date()
        return .sent(at: at, result: result)
    }
}
