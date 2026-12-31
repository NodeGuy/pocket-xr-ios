import Darwin
import Foundation
import PocketXRCore

/// What the probe has found so far. Read by the phone screen, the glasses picture and the self-test.
struct ProbeState: Codable, Equatable {
    enum Link: String, Codable { case looking, connecting, streaming, lost }

    var link: Link = .looking
    var via = ""
    var lastError = ""
    var tries = 0
    var interfaces = ""
    var routes = [String]()
    var reports = 0
    var imuReports = 0
    var imuRateHz = 0.0
    /// IMU reports a second since this sensor stream opened. imuRateHz is the last second only, which swings widely
    /// on a busy machine (the CI simulator read 61 to 3098 in one-second windows of the same steady stream).
    var imuAvgHz = 0.0
    var yawDeg = 0.0
    var pitchDeg = 0.0
    var yawMinDeg = 0.0
    var yawMaxDeg = 0.0
    var biasReady = false
    /// 0.1.1: the sensor axes in use are the One family's.
    var axesOne = false
    /// 0.2.1: no glasses link after a few tries (LinkSearch): these glasses give no head tracking on iPhone and iPad
    /// (only the XREAL One family's do), so the Space stays still. The probe keeps trying, slowly.
    var noLink = false
}

/// 0.1.1: the glasses kept between launches. "setup.glasses" is the setup check's pick ("aura", "one", "air", ...);
/// "setup.glasses.picked" is true once the user picked the Aura or the One there or with the axes switch, which then
/// wins over gravity. Before 0.1.1 the axes always started as the Aura's and the switch was forgotten at each launch.
enum GlassesChoice {
    static let key = "setup.glasses"
    static let pickedKey = "setup.glasses.picked"
    /// The setup check's picks that use the One family's axes. 0.2.0 (Android 1.6.24): the One Pro and One Pro+ are
    /// picks of their own, as their sensor sits tilted in the frame.
    static let oneFamily: Set<String> = ["one", "onepro", "oneproplus"]

    static var model: String { UserDefaults.standard.string(forKey: key) ?? "aura" }
    static var axes: HeadFusion.Axes { oneFamily.contains(model) ? .one : .aura }
    static var picked: Bool { UserDefaults.standard.bool(forKey: pickedKey) }

    /// The glasses' vertical field of view for the Space, degrees, by the pick: the Aura's measured 38, else the
    /// published diagonal the core uses for the model (GlassesOptics: One Pro and Pro+ 57, Air 46, the One, 1S and
    /// anything else 50). iOS can't read the glasses' model, so until this the Space was drawn at the Aura's 38 on every
    /// pair: on a One or 1S (about 26 degrees tall) a head-tracked window then turned less than the head and slid with it.
    /// Build 40: for the pick the One and 1S use ("one") this is the fallback; with their size factor read the Space
    /// follows the glasses' own picture instead (SpaceFov.decide, from SpaceController.useGlassesFov). The One Pro and
    /// Pro+ keep this: the measurement was on a 1S, and their optics differ.
    static var fovYDeg: Double {
        switch model {
        case "aura": return GlassesOptics.auraFovYDeg
        case "onepro", "oneproplus": return GlassesOptics.fovYDeg(diagonalDeg: GlassesOptics.oneProDiagonalDeg)
        case "one": return GlassesOptics.fovYDeg(diagonalDeg: GlassesOptics.oneDiagonalDeg)
        case "air": return GlassesOptics.fovYDeg(diagonalDeg: GlassesOptics.airDiagonalDeg)
        default: return GlassesOptics.fovYDeg(diagonalDeg: GlassesOptics.unknownDiagonalDeg)
        }
    }

    /// Android 1.6.24's GlassesModel.defaultMountPitchDeg: the sensor's usual tilt in the frame, degrees. The One Pro's
    /// is a tester's saved level (thejoeba, issue 30), the One Pro+'s the middle of its tester's readings.
    static func mountPitchDeg(_ m: String) -> Double {
        switch m {
        case "onepro": return -30.44
        case "oneproplus": return -40
        default: return 0
        }
    }

    /// [model]: the setup check's pick; without it the One family's axes keep a One Pro or One Pro+ pick as it is.
    static func save(_ a: HeadFusion.Axes, picked: Bool, model m: String? = nil) {
        let value = m ?? (a == .one ? (oneFamily.contains(model) ? model : "one") : "aura")
        UserDefaults.standard.set(value, forKey: key)
        if picked { UserDefaults.standard.set(true, forKey: pickedKey) }
    }
}

/// The glasses' sensor stream over their USB network: TCP 52998 on 169.254.2.1 (NCM) or 169.254.1.1 (ECM), found and
/// opened the same way as on the Mac (PocketXRCore's GlassesNet). Whether iOS brings that network up for the XREAL
/// Aura and One family at all is what phase 0 is for; until it is tried on a USB-C iPhone it is unknown.
///
/// For the Simulator, `-PXRProbeHost 127.0.0.1` points the probe at Tools/FakeGlasses on the Mac instead.
final class Probe: @unchecked Sendable {
    static let shared = Probe()

    private let lock = NSLock()
    private var state = ProbeState(axesOne: GlassesChoice.axes == .one)
    private var started = false
    private var axes: HeadFusion.Axes = GlassesChoice.axes
    private var mountDeg = GlassesChoice.mountPitchDeg(GlassesChoice.model)
    private var fusion = Probe.makeFusion(axes: GlassesChoice.axes, mountPitchDeg: GlassesChoice.mountPitchDeg(GlassesChoice.model))

    /// Build 38: the head tracking's tilt in every mode, not only while host render's poses go: held through a quick
    /// turn (HeadFusion.setTiltHold at PoseTiming.tiltHoldDegS) and levelled gently once the gyro's offset is known
    /// (HeadFusion.setGentlePull, as Android since 0.5.11). Builds 24 to 30 found the hard pull at any speed tilts the
    /// picture after a quick turn; normal mode, Steady and PC VR draw from this same fusion. The host render test may
    /// set them otherwise for a run (its Tilt pickers); its end puts these back (restoreNormalTilt).
    static let normalTiltHoldDegS = PoseTiming.tiltHoldDegS
    static let normalGentlePull = true

    private static func makeFusion(axes: HeadFusion.Axes, mountPitchDeg: Double) -> HeadFusion {
        let f = HeadFusion(axes: axes, mountPitchDeg: mountPitchDeg)
        f.setTiltHold(rateDegS: normalTiltHoldDegS)
        f.setGentlePull(normalGentlePull)
        return f
    }

    /// The tilt hold and gentle pull back to every mode's own (build 38), after the host render test set them.
    func restoreNormalTilt() {
        setTiltHold(rateDegS: Self.normalTiltHoldDegS)
        setGentlePull(Self.normalGentlePull)
    }
    /// The drawing pose: prediction to the frame's light, draw smoothing, the Still lock, Smooth Follow (the same
    /// chain as on the Mac and Steam Deck, PocketXRCore's HeadPose).
    private lazy var pose = Probe.makePose(fusion)

    /// A HeadPose whose every sample also goes to host render's pose stream (sent only while it streams).
    private static func makePose(_ f: HeadFusion) -> HeadPose {
        let p = HeadPose(fusion: f)
        p.setTap { s in HostRenderLink.shared.take(s) }
        return p
    }

    /// Called on the main queue whenever the state changes, at most about 30 times a second.
    var onChange: ((ProbeState) -> Void)?

    var snapshot: ProbeState {
        lock.lock(); defer { lock.unlock() }
        return state
    }

    /// The head's orientation now, for the glasses picture.
    func view() -> Quat {
        lock.lock()
        let f = fusion
        lock.unlock()
        return f.view()
    }

    /// Build 30, the host render test: the fusion's gentle pull (HeadFusion.setGentlePull), kept for a fusion made
    /// later.
    func setGentlePull(_ on: Bool) {
        lock.lock()
        gentlePull = on
        let f = fusion
        lock.unlock()
        f.setGentlePull(on)
    }

    private var gentlePull = Probe.normalGentlePull

    /// The fusion's steps that followed the accelerometer and those at a gentle pull (HeadFusion.pullSteps), and
    /// which fusion.
    func pullSteps() -> (followed: Int, gentle: Int, fusion: ObjectIdentifier) {
        lock.lock()
        let f = fusion
        lock.unlock()
        let p = f.pullSteps
        return (p.followed, p.gentle, ObjectIdentifier(f))
    }

    /// Build 26, the host render test: the fusion's tilt hold (HeadFusion.setTiltHold), kept for a fusion made later.
    func setTiltHold(rateDegS: Double) {
        lock.lock()
        tiltHoldDegS = rateDegS
        let f = fusion
        lock.unlock()
        f.setTiltHold(rateDegS: rateDegS)
    }

    /// The steps the tilt hold left the accelerometer out of and all the fusion's steps (HeadFusion.tiltHold), and
    /// which fusion they are: a fusion made later counts from nothing.
    func tiltHold() -> (held: Int, steps: Int, fusion: ObjectIdentifier) {
        lock.lock()
        let f = fusion
        lock.unlock()
        let t = f.tiltHold
        return (t.held, t.steps, ObjectIdentifier(f))
    }

    /// Build 28: the tilt holds measured so far (HeadFusion.tiltReleases), and which fusion they are.
    func tiltReleases() -> (all: Int, kept: [HeadFusion.TiltRelease], fusion: ObjectIdentifier) {
        lock.lock()
        let f = fusion
        lock.unlock()
        let t = f.tiltReleases
        return (t.all, t.kept, ObjectIdentifier(f))
    }

    private var tiltHoldDegS = Probe.normalTiltHoldDegS

    /// Build 29, the host render test: the factory's gyro matrix for the fusion (HeadFusion.setGyroMatrix), nil for
    /// none, kept for a fusion made later. True if [m] is in use after the call.
    @discardableResult
    func setGyroMatrix(_ m: [Double]?) -> Bool {
        lock.lock()
        gyroMatrix = m
        let f = fusion
        lock.unlock()
        return f.setGyroMatrix(m)
    }

    private var gyroMatrix: [Double]?
    /// The still spells already seen, of which fusion, the offset then, whether its saving has been logged, and the
    /// fusion's fresh measurements (HeadFusion.BiasState.remeasures) then (the sensor stream's thread only).
    /// The fusion itself is held, not its address: a later fusion could be given a freed one's.
    private var biasSeen: (rests: Int, fusion: HeadFusion?, radS: SIMD3<Double>, said: Bool, remeasures: Int) =
        (0, nil, SIMD3(0, 0, 0), false, 0)
    /// Build 33: the fusion whose offset was started from one saved by build 32 or earlier (the old still check's),
    /// nil for none (under [lock]).
    private var legacySeedOf: HeadFusion?
    /// Two still spells one after the other agree when the offset moved by less than this on every axis, rad/s (0.1
    /// deg/s). Since build 33 a later spell only goes into the offset within HeadFusion.biasTrust of it (0.11 deg/s)
    /// and moves it by HeadFusion.biasStepPerS a second at most, so a second spell all but always agrees: what the
    /// saving waits for is two still spells of four seconds that share no time, the second confirming the first.
    private static let biasAgreeRadS = 0.1 * Double.pi / 180

    /// Build 29: the gyro's offset in the fusion now (HeadFusion.biasState), and how many of its still spells came
    /// since the sensor stream last opened (the fusion outlives a re-plug of the glasses). Build 33: and whether it was
    /// started from an offset saved by build 32 or earlier.
    func biasState() -> (state: HeadFusion.BiasState, sinceOpen: Int, legacySeed: Bool) {
        lock.lock()
        let f = fusion
        let at = biasAtOpen
        let legacy: Bool = legacySeedOf === f
        lock.unlock()
        let b = f.biasState
        // A fusion made since the stream opened (other axes) has all its spells since then.
        let since: Int = at.fusion === f ? max(0, b.rests - at.rests) : b.rests
        return (b, since, legacy)
    }

    /// The fusion's still spells when the sensor stream last opened, and which fusion.
    private var biasAtOpen: (rests: Int, fusion: HeadFusion?) = (0, nil)

    /// Build 29: the sensor stream open now has sent its reports: 250 of them, the last within half a second. The
    /// factory calibration is read only then (SettingsControl.trackingReporting).
    var streamReporting: Bool {
        lock.lock(); defer { lock.unlock() }
        return streamSamples >= 250 && ProcessInfo.processInfo.systemUptime - streamLastAt < 0.5
    }

    private var streamSamples = 0
    private var streamLastAt = -Double.infinity

    /// Build 43, the accelerometer check (AccelCheckRun): called on the sensor stream's thread with each read's
    /// plausible samples, raw, after the head tracking has had them, and the seconds since the stream opened. Nil (off)
    /// but while the check runs: all it costs then is one look at it a read, under the lock taken there anyway. While it
    /// is set, taps on the glasses aren't looked for.
    private var sampleWatch: (@Sendable ([ImuSample], Double) -> Void)?

    /// Sets [sampleWatch], or nil to end it. A read under way may still call the old one once.
    func watchSamples(_ watch: (@Sendable ([ImuSample], Double) -> Void)?) {
        lock.lock(); defer { lock.unlock() }
        sampleWatch = watch
        if watch != nil { checkedThisRun = true }
    }

    /// Build 43, for AxesRuling (under [lock]): the accelerometer check has been started in this run of the app; and these
    /// glasses are known for a One in it, picked or read so by gravity. An Aura picked by hand takes that back.
    private var checkedThisRun = false
    private var knownOne = false

    /// Build 29: the gyro's offset is kept between runs of the app, per kind of glasses (the fusion's axes), and the
    /// fusion starts from it (HeadFusion.seedBias) until the head has been still for four seconds. A fresh fusion
    /// otherwise runs on the raw gyro until then, which a head that is worn may take minutes to give.
    /// Build 33: saved under new keys; the old keys hold what build 32 and earlier saved, learnt by the old still check
    /// (build 32's own run saved one a worn head's slow turn had moved), and are read only when there is no new one.
    private static func biasKey(_ a: HeadFusion.Axes) -> String { a == .aura ? "PXRGyroBiasAura33" : "PXRGyroBiasOne33" }
    private static func legacyBiasKey(_ a: HeadFusion.Axes) -> String { a == .aura ? "PXRGyroBiasAura" : "PXRGyroBiasOne" }

    private static func savedBias(forKey key: String) -> SIMD3<Double>? {
        guard let v = UserDefaults.standard.array(forKey: key) as? [Double], v.count == 3 else { return nil }
        return SIMD3(v[0], v[1], v[2])
    }

    /// Starts [f]'s offset from the one saved for [a]. Nil if none was taken; else whether it was the old still
    /// check's (saved by build 32 or earlier).
    private static func seedBias(_ f: HeadFusion, axes a: HeadFusion.Axes) -> Bool? {
        var legacy = false
        var saved: SIMD3<Double>? = savedBias(forKey: biasKey(a))
        if saved == nil {
            saved = savedBias(forKey: legacyBiasKey(a))
            legacy = saved != nil
        }
        guard let v = saved, f.seedBias(v) else { return nil }
        let d: SIMD3<Double> = f.biasState.radS * (180 / Double.pi)
        let source: String = legacy ? " (saved by build 32 or earlier, by the old still check)" : ""
        let value: String = String(format: "x %+.3f, y %+.3f, z %+.3f deg/s", d.x, d.y, d.z)
        AppLog.line("probe: the gyro's offset starts from the one saved last time\(source), \(value), until four still seconds measure it afresh (eight if they read it more than 0.11 deg/s apart)")
        return legacy
    }

    /// A still spell has gone into the offset [b] of the fusion [id]. The first for that fusion is logged. Each later
    /// one that agrees with the offset before it is saved for the next run: one spell alone may be a slow steady
    /// turn that the still check took for the gyro's offset (since build 33 only a turn steady to a few hundredths of
    /// a degree a second for four seconds passes it, and a fusion with nothing saved still takes its first spell
    /// whole), and saved, that would start every later run wrong.
    /// Build 33: a fusion started from the old still check's offset saves its first measured one at once: that is
    /// confirmed already (a window within 0.11 deg/s of the saved one, or two windows four seconds apart in one
    /// unbroken still spell that agree), and the old one is worse than it. A fresh measurement (two such windows that
    /// agreed with each other but not with the offset) is logged, and saved once a spell after it agrees.
    private func noteBias(_ b: HeadFusion.BiasState, fusion f: HeadFusion, axes a: HeadFusion.Axes, sinceOpenS: Double) {
        let d: SIMD3<Double> = b.radS * (180 / Double.pi)
        let value: String = String(format: "x %+.3f, y %+.3f, z %+.3f deg/s", d.x, d.y, d.z)
        let finite: Bool = b.radS.x.isFinite && b.radS.y.isFinite && b.radS.z.isFinite
        if f !== biasSeen.fusion {
            AppLog.line(String(format: "probe: the gyro's offset measured in four still seconds, %.1f s after the sensor stream opened: ", sinceOpenS) + value)
            lock.lock()
            let legacy: Bool = legacySeedOf === f
            lock.unlock()
            var said = false
            if legacy, finite {
                UserDefaults.standard.set([b.radS.x, b.radS.y, b.radS.z], forKey: Probe.biasKey(a))
                said = true
                AppLog.line("probe: the gyro's offset, \(value), saved for the next run at once (the one it started from was saved by build 32 or earlier, by the old still check)")
            }
            biasSeen = (b.rests, f, b.radS, said, b.remeasures)
            return
        }
        if b.remeasures != biasSeen.remeasures {
            let was: SIMD3<Double> = biasSeen.radS * (180 / Double.pi)
            AppLog.line(String(format: "probe: the gyro's offset measured afresh, eight still seconds agreeing with each other but not with x %+.3f, y %+.3f, z %+.3f deg/s: ", was.x, was.y, was.z) + value)
            // Saved again (and said so) once a spell after it agrees.
            biasSeen = (b.rests, f, b.radS, false, b.remeasures)
            return
        }
        let moved: SIMD3<Double> = b.radS - biasSeen.radS
        let agrees: Bool = abs(moved.x) < Probe.biasAgreeRadS && abs(moved.y) < Probe.biasAgreeRadS && abs(moved.z) < Probe.biasAgreeRadS
        var said = biasSeen.said
        if agrees, finite {
            UserDefaults.standard.set([b.radS.x, b.radS.y, b.radS.z], forKey: Probe.biasKey(a))
            if !said {
                said = true
                AppLog.line("probe: the gyro's offset, \(value), saved for the next run (two still spells agree)")
            }
        }
        biasSeen = (b.rests, f, b.radS, said, b.remeasures)
    }

    /// The last recentre's tilt (Android 1.6.41): the wallpaper is drawn with it taken back off, so it stays level.
    func recentreTilt() -> Quat {
        lock.lock()
        let f = fusion
        lock.unlock()
        return f.recentreTilt
    }

    /// [picked]: the user chose them (the axes switch or the setup check), so gravity no longer decides.
    func setAxes(_ a: HeadFusion.Axes, picked: Bool, model: String? = nil) {
        GlassesChoice.save(a, picked: picked, model: model)
        let mount = GlassesChoice.mountPitchDeg(GlassesChoice.model)
        lock.lock()
        let mountChanged = mount != mountDeg
        let changed = axes != a
        axes = a
        if picked { knownOne = a == .one }
        mountDeg = mount
        if changed || mountChanged {
            fusion = HeadFusion(axes: a, mountPitchDeg: mount)
            fusion.setTiltHold(rateDegS: tiltHoldDegS)
            fusion.setGentlePull(gentlePull)
            fusion.setGyroMatrix(gyroMatrix)
            if let legacy = Probe.seedBias(fusion, axes: a) { legacySeedOf = legacy ? fusion : nil }
            pose = Probe.makePose(fusion)
            state.yawMinDeg = 0
            state.yawMaxDeg = 0
        }
        state.axesOne = a == .one
        let s = state
        lock.unlock()
        DispatchQueue.main.async { [weak self] in self?.onChange?(s) }
        if mountChanged { AppLog.line("probe: the sensor's tilt in the frame is \(mount) deg (\(GlassesChoice.model))") }
        DispatchQueue.main.async { MainActor.assumeIsolated { SpaceController.shared.useGlassesFov() } }
        guard changed else { return }
        AppLog.line("probe: sensor axes set to \(a == .aura ? "Aura" : "One family")\(picked ? " (picked)" : "")")
        DispatchQueue.main.async { MainActor.assumeIsolated { GlassesControl.shared.use(one: a == .one) } }
    }

    private var currentAxes: HeadFusion.Axes {
        lock.lock(); defer { lock.unlock() }
        return axes
    }

    /// Build 41: the straight ahead the last recentre set (HeadFusion.reference), with the fusion it belongs to (a new
    /// fusion, made when the axes change, has its own room frame, so a reference is only put back into its own).
    func reference() -> (reference: HeadFusion.Reference, fusion: HeadFusion) {
        lock.lock()
        let f = fusion
        lock.unlock()
        return (f.reference, f)
    }

    /// Build 41: puts [r] back into [owner] if it is still the fusion in use (HeadFusion.restore); whether it was.
    func restore(_ r: HeadFusion.Reference, into owner: HeadFusion) -> Bool {
        lock.lock()
        let f = fusion
        lock.unlock()
        guard f === owner else { return false }
        f.restore(r)
        return true
    }

    func recentre(followTilt: Bool = true) {
        lock.lock()
        let p = pose
        lock.unlock()
        p.recentre(yawDeg: 0, followTilt: followTilt)
    }

    /// The pose to draw the next frame with, from HeadPose.
    func drawPose(now: Double, framePeriod: Double, options: TrackingOptions) -> Quat {
        lock.lock()
        let p = pose
        lock.unlock()
        return p.drawPose(now: now, framePeriod: framePeriod, options: options)
    }

    /// Whether the Still lock holds the picture now.
    var held: Bool {
        lock.lock()
        let p = pose
        lock.unlock()
        return p.held
    }

    func start() {
        lock.lock()
        guard !started else { lock.unlock(); return }
        started = true
        lock.unlock()
        let t = Thread { [weak self] in self?.run() }
        t.name = "glasses-probe"
        t.qualityOfService = .userInteractive
        t.start()
    }

    private func update(_ change: (inout ProbeState) -> Void) {
        lock.lock()
        change(&state)
        let s = state
        lock.unlock()
        DispatchQueue.main.async { [weak self] in self?.onChange?(s) }
    }

    private func run() {
        let overrideHost = UserDefaults.standard.string(forKey: "PXRProbeHost")
        if let h = overrideHost { AppLog.line("probe: using test host \(h) instead of the glasses") }
        var lastLogged = ""
        var search = LinkSearch()
        while true {
            let interfaces = GlassesNet.describeInterfaces()
            let routes = GlassesNet.routes()
            let now = ProcessInfo.processInfo.systemUptime
            // 0.2.1: after a few failed tries, look only every 15 s, or at once when a glasses link comes up.
            guard overrideHost != nil || search.shouldTry(now: now, haveRoute: !routes.isEmpty) else {
                Thread.sleep(forTimeInterval: 2)
                continue
            }
            search.tried(now: now)
            update {
                $0.interfaces = interfaces
                $0.routes = routes.map { $0.description }
                $0.tries += 1
                $0.link = .connecting
            }
            do {
                let fd: Int32
                let via: String
                if let h = overrideHost {
                    fd = try GlassesNet.connect(host: h, port: ImuFramer.port, route: nil, timeoutS: 2)
                    via = "\(h):\(ImuFramer.port) (test host)"
                } else {
                    (fd, via) = try GlassesNet.open(port: ImuFramer.port) { AppLog.line("probe: \($0)") }
                }
                AppLog.line("probe: sensor stream open via \(via)")
                search.connected()
                update { $0.link = .streaming; $0.via = via; $0.lastError = ""; $0.noLink = false }
                read(fd, control: overrideHost == nil)
                close(fd)
                AppLog.line("probe: sensor stream closed")
                update { $0.link = .lost }
            } catch {
                let msg = "\(error)"
                if msg != lastLogged {
                    AppLog.line("probe: \(msg); interfaces: \(interfaces)")
                    lastLogged = msg
                }
                let wasNoLink = search.noLink
                search.failed()
                let noLink = search.noLink
                if noLink && !wasNoLink {
                    AppLog.line("probe: no glasses link after \(LinkSearch.quickTries) tries; head tracking on iPhone and iPad needs XREAL One glasses. Trying every \(Int(LinkSearch.slowGapS)) s")
                }
                update { $0.link = .looking; $0.lastError = msg; $0.noLink = noLink }
            }
            Thread.sleep(forTimeInterval: 2)
        }
    }

    /// How long the sensor stream may stay silent before it is taken as gone and opened again.
    static let silentS = 2.0

    /// [control]: start the glasses' control link once the glasses are known (not with the Simulator's test host).
    private func read(_ fd: Int32, control: Bool) {
        let framer = ImuFramer()
        var skipped = 0
        var lastSkipLog = -Double.infinity
        // 0.1.1: the first quarter second tells an Aura from a One by gravity, unless the user picked them; the
        // control link starts after it, so the glasses are set up as what they are.
        var guess = AxesGuess()
        var known = false
        let picked = GlassesChoice.picked
        var buf = [UInt8](repeating: 0, count: 16384)
        // Build 29: a fusion whose offset has not been measured yet starts from the one saved last time.
        lock.lock()
        let fresh = fusion
        let freshAxes = axes
        streamSamples = 0
        streamLastAt = -Double.infinity
        lock.unlock()
        let seededLegacy: Bool? = Probe.seedBias(fresh, axes: freshAxes)
        let restsAtOpen: Int = fresh.biasState.rests
        lock.lock()
        biasAtOpen = (restsAtOpen, fresh)
        if let legacy = seededLegacy { legacySeedOf = legacy ? fresh : nil }
        lock.unlock()
        var windowStart = ProcessInfo.processInfo.systemUptime
        let opened = windowStart
        var windowImu = 0
        var lastPublish = 0.0
        var lastData = ProcessInfo.processInfo.systemUptime
        while true {
            let n = buf.withUnsafeMutableBytes { recv(fd, $0.baseAddress, $0.count, 0) }
            if n == 0 { return }
            if n < 0 {
                if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR {
                    // 18 Dec 2026, Mike's iPhone + Aura: the glasses' USB network came back on a new interface (en3 to
                    // en4) and this socket went silent without closing. It waited 8 minutes for the system to give up,
                    // with the windows stuck to the head all that time. The glasses send about 1000 reports a second,
                    // so a silence this long means the stream is gone: it is opened again.
                    let quiet = ProcessInfo.processInfo.systemUptime - lastData
                    if quiet >= Self.silentS {
                        AppLog.line(String(format: "probe: no reports for %.1f s, opening the sensor stream again", quiet))
                        return
                    }
                    continue
                }
                AppLog.line("probe: read failed: \(String(cString: strerror(errno)))")
                return
            }
            let now = ProcessInfo.processInfo.systemUptime
            lastData = now
            // Readings no head could give (ImuSample.plausible) are skipped, so one spike can't throw the pose.
            let all = framer.feed(Array(buf[0..<n]))
            let samples = all.filter { $0.plausible }
            if samples.count != all.count {
                skipped += all.count - samples.count
                if now - lastSkipLog >= 10 {
                    lastSkipLog = now
                    AppLog.line("probe: \(skipped) sensor reading(s) skipped so far as impossible (not finite, beyond the sensors' range, or all zeros)")
                }
            }
            lock.lock()
            let f = fusion
            let fAxes = axes
            streamSamples += samples.count
            if !samples.isEmpty { streamLastAt = now }
            let watch = sampleWatch
            lock.unlock()
            for s in samples {
                f.report(s, arrived: now)
                // Handling the glasses would count as taps on them.
                if watch == nil { TapReader.shared.feed(s) }
                guess.add(s)
            }
            if let watch, !samples.isEmpty { watch(samples, now - opened) }
            if !known && guess.done {
                known = true
                let inUse = currentAxes
                let name: (HeadFusion.Axes) -> String = { $0 == .aura ? "Aura" : "One family" }
                lock.lock()
                let ruling = AxesRuling.of(guess: guess.result, inUse: inUse, picked: picked, checked: checkedThisRun, knownOne: knownOne)
                // Not from a reading taken during or after the accelerometer check, nor against the wearer's pick.
                if guess.result == .one, !checkedThisRun, ruling == .agrees || ruling == .change(.one) { knownOne = true }
                lock.unlock()
                switch ruling {
                case .untold:
                    AppLog.line("probe: gravity did not tell the glasses' axes (moving or on their side); keeping the \(name(inUse))")
                case .agrees:
                    AppLog.line("probe: gravity reads like the \(name(inUse)) axes in use")
                case .picked:
                    AppLog.line("probe: gravity reads otherwise, but the \(name(inUse)) was picked; keeping it")
                case .checked:
                    AppLog.line("probe: gravity reads otherwise, but the accelerometer check has run since the app started, so the glasses may lie any way up; keeping the \(name(inUse))")
                case .knownOne:
                    AppLog.line("probe: gravity reads like the Aura, but these were known for a One since the app started, and a One upside down reads the same; keeping the One family. For an Aura, pick it in the setup check")
                case .change(let g):
                    AppLog.line("probe: gravity reads like the \(name(g)), not the \(name(inUse))")
                    setAxes(g, picked: false)
                }
                if control {
                    let one = currentAxes == .one
                    DispatchQueue.main.async { MainActor.assumeIsolated { GlassesControl.shared.startIfLinked(one: one) } }
                }
            }
            windowImu += samples.count
            if now - lastPublish >= 1.0 / 30 {
                lastPublish = now
                let q = f.view()
                let forward = q.rotate(SIMD3(0, 0, -1))
                let yaw = q.yaw * 180 / .pi
                let pitch = asin(max(-1, min(1, forward.y))) * 180 / .pi
                let elapsed = now - windowStart
                let rate: Double? = elapsed >= 1 ? Double(windowImu) / elapsed : nil
                if elapsed >= 1 { windowStart = now; windowImu = 0 }
                update {
                    $0.reports = framer.reports
                    $0.imuReports = framer.imu
                    if let r = rate { $0.imuRateHz = r }
                    if now - opened >= 1 { $0.imuAvgHz = Double(framer.imu) / (now - opened) }
                    $0.yawDeg = yaw
                    $0.pitchDeg = pitch
                    $0.yawMinDeg = min($0.yawMinDeg, yaw)
                    $0.yawMaxDeg = max($0.yawMaxDeg, yaw)
                    $0.biasReady = f.biasReady
                }
                // Build 29: each still spell's offset is looked at, and saved once two agree.
                let b = f.biasState
                if b.ready, b.rests != biasSeen.rests || f !== biasSeen.fusion {
                    noteBias(b, fusion: f, axes: fAxes, sinceOpenS: now - opened)
                }
            }
        }
    }
}
