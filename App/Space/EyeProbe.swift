import Darwin
import PocketXRCore
import UIKit

/// Build 42: the Eye video probe (Settings, Developer, "Eye video probe (10 s)"; PocketXRCore's EyeVideoParser and
/// EyeVideoStats, docs/EYE.md): with the XREAL Eye clipped on, its colour video is read over the glasses' USB network for
/// 10 s and what arrives is logged: its size, rate, timing against the head tracking's clock, and the first frame's
/// header. Nothing is decoded, shown or saved, and the picture isn't logged (see sayNew for the few bytes that are). The first step to using the camera as the
/// ground truth for the head tracking's calibration.
///
/// The recipe is xreal-spatial-desk's (tools/linux/eye_rgb.py, MIT; run there on a 1S on firmware 2.1.0): the phone
/// connects to TCP 52995 first, on the control link's own interface, then 10113 goes out on the control link, whose
/// stream it then is.
///
/// Commands: 10113 and 10114, both empty requests, and nothing else (SettingsControl.runEyeVideoStart,
/// runEyeVideoStop). 10114 goes out at every end once 10113 may have reached the glasses, while the control link is
/// open. Only on the One family with the control link open, and only while neither the host render test, a run of
/// "Glasses hold the Space" nor the field of view check is under way; one that starts ends the probe, and the settings
/// thread sends 10114 ahead of its steps. The glasses needn't be connected as a screen.
///
/// It ends after 10 s of reading, on a second press, when the video's connection closes or is silent for 3 s, when the
/// stream loses its place, when the control link is lost or a new one opens, or when the app goes to the background.
@MainActor
final class EyeProbe: ObservableObject {
    static let shared = EyeProbe()

    @Published private(set) var running = false
    /// A short line for the phone: what the probe is doing, then how it ended.
    @Published private(set) var status = ""
    /// Why the button can't start the probe now (shown under it, the button disabled), or nil.
    @Published private(set) var unavailable: String?

    private enum Phase { case connecting, asking, reading }

    private var phase = Phase.connecting
    private var reader: EyeVideoReader?
    /// The control link (SettingsControl.State.linksOpened) and the settings thread's run number the probe is on.
    private var links = 0
    private var run = 0
    /// Host seconds: when 10113 went out, and since when the video is read for (its answer).
    private var startSentAt: Double?
    private var readingSince = 0.0
    private var linedAt = 0.0
    private var framesLined = 0
    private var firstSaid = false
    private var stopWhy: String?
    private var ending = false
    private var timer: Timer?
    private var observers = [NSObjectProtocol]()
    private var background = UIBackgroundTaskIdentifier.invalid

    private init() {}

    /// Once, as the app starts: why the button can't start the probe, kept up to date, and the probe's own ticks.
    func setUp() {
        guard timer == nil else { return }
        observers.append(NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil,
                                                                queue: .main) { _ in
            MainActor.assumeIsolated { EyeProbe.shared.wentToBackground() }
        })
        let t = Timer(timeInterval: 0.25, repeats: true) { _ in
            MainActor.assumeIsolated { EyeProbe.shared.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// The button: starts the probe, or ends it while it runs.
    func press() {
        if running { stop("the button was pressed again") } else { start() }
    }

    /// Why the probe can't start now, or nil.
    private func refusal() -> String? {
        let glasses = GlassesControl.shared
        if !Probe.shared.snapshot.axesOne { return L("Only with XREAL One family glasses") }
        if !glasses.linked { return L("Needs the glasses' control link") }
        if !glasses.isOne { return L("Only with XREAL One family glasses") }
        if HostRenderTest.shared.running { return L("Off while the host render test runs") }
        if HostRenderLive.shared.busy { return L("Off while host render runs: turn off \"Glasses hold the Space\" first") }
        if FovCheck.shared.running { return L("Off while the field of view check runs") }
        return nil
    }

    private func start() {
        if let why = refusal() {
            AppLog.line("eye probe: not started: \(why); nothing sent")
            status = String(format: L("Not started: %@"), why)
            return
        }
        let glasses = GlassesControl.shared
        guard let number = glasses.beginEyeProbe() else {
            AppLog.line("eye probe: not started: the settings thread is still busy with host render or the field of view check; nothing sent")
            status = String(format: L("Not started: %@"), L("the glasses' settings are busy; try again in a moment"))
            return
        }
        running = true
        ending = false
        stopWhy = nil
        phase = .connecting
        run = number
        links = glasses.state.linksOpened
        startSentAt = nil
        framesLined = 0
        firstSaid = false
        let via = glasses.state.linkVia
        // Build 42, review: the camera is shared with the glasses' own features (xreal-spatial-desk saw 10113 refused,
        // -3, right after their 6DoF was turned off), so what Spatial Anchor read is said for reading a refusal.
        let anchor = glasses.state.anchor.map { "\($0)" } ?? "not read"
        AppLog.line("eye probe: the glasses' Spatial Anchor (10404) last read \(anchor)")
        AppLog.line("eye probe: start: \(Int(EyeProbePlan.runS)) s on control link number \(links), via \(via). Connects to TCP "
                    + "\(EyeVideo.port) there first; then sends 10113 (the Eye's colour video on, an empty request), and at the end 10114 "
                    + "(off, an empty request). Nothing else is sent, and no video is kept, shown or logged")
        status = L("Connecting to the glasses' video…")
        let r = EyeVideoReader(via: via)
        reader = r
        r.start()
    }

    private func tick() {
        if !running {
            let why = refusal()
            if why != unavailable { unavailable = why }
            return
        }
        guard !ending, let reader else { return }
        let glasses = GlassesControl.shared
        if HostRenderTest.shared.running { stop("the host render test started"); return }
        if HostRenderLive.shared.busy { stop("host render (Glasses hold the Space) started"); return }
        if FovCheck.shared.running { stop("the field of view check started"); return }
        if !glasses.isOne { stop("the glasses picked are no longer of the One family"); return }
        if !glasses.linked { stop("the control link was lost"); return }
        if glasses.state.linksOpened != links { stop("a new control link opened (the old one closed)"); return }
        let now = ProcessInfo.processInfo.systemUptime
        let r = reader.report()
        switch phase {
        case .connecting:
            switch r.connection {
            case .pending: return
            case .failed(let why):
                stop("the video's connection failed (\(why)); 10113 not sent")
                return
            case .open(let tookS):
                AppLog.line(String(format: "eye probe: connected to \(EyeVideo.port) in %.0f ms, on the control link's interface", tookS * 1000))
                phase = .asking
                status = L("Starting the Eye's video…")
                askForVideo()
            }
        case .asking:
            if let why = r.ended { stop(why) }
        case .reading:
            sayNew(r)
            if let why = r.ended { stop(why); return }
            if now - readingSince >= EyeProbePlan.runS { stop("the \(Int(EyeProbePlan.runS)) s ended"); return }
            if now - max(readingSince, r.lastDataAt ?? readingSince) >= EyeProbePlan.quietS {
                stop("no data for \(Int(EyeProbePlan.quietS)) s" + (r.stats.frames == 0 ? " (is the XREAL Eye clipped on?)" : ""))
                return
            }
            if now - linedAt >= EyeProbePlan.lineEveryS {
                linedAt = now
                AppLog.line(String(format: "eye probe: %.0f s: +%ld frames; so far ", now - readingSince, r.stats.frames - framesLined)
                            + r.stats.line)
                framesLined = r.stats.frames
            }
            let left = max(1, Int((EyeProbePlan.runS - (now - readingSince)).rounded(.up)))
            status = String(format: L("Reading the Eye's video: %ld s left; %ld frames"), left, r.stats.frames)
        }
    }

    /// 10113, on the settings thread in turn with everything else, once the video's connection is open.
    private func askForVideo() {
        let mine = run
        let link = links
        guard let video = reader else { return }
        // Build 42, review: asked on the settings thread just before 10113 goes out, which may be seconds from now.
        let alive: @Sendable () -> Bool = { video.isOpen }
        Task { @MainActor in
            let sent = await GlassesControl.shared.eyeVideoStart(link: link, run: mine, timeoutS: 20, alive: alive)
            guard self.running, self.run == mine else { return }
            var refused: Int?
            if case .sent(let at, let result)? = sent {
                self.startSentAt = at
                AppLog.line("eye probe: 10113 (the Eye's colour video on) answered: "
                            + (result.map { "result \($0)" } ?? "no answer; the video may come all the same"))
                if let result, result != 0 { refused = result }
            }
            guard !self.ending else { return }
            switch sent {
            case nil: self.stop("no answer from the settings thread in 20 s")
            case .notSent(let why)?: self.stop("10113 not sent: \(why)")
            case .sent?:
                if let refused {
                    self.stop("the glasses refused 10113 (result \(refused))")
                    return
                }
                let now = ProcessInfo.processInfo.systemUptime
                self.phase = .reading
                self.readingSince = now
                self.linedAt = now
            }
        }
    }

    /// The first frame, and the messages that aren't frames, each logged once. What reaches the log from the stream: the
    /// first frame's 97 header bytes (before the picture; their meaning is mostly unknown, which is why they are logged),
    /// its NAL types, and for at most five messages that aren't frames their two type bytes and length.
    private func sayNew(_ r: EyeVideoReader.Report) {
        if !firstSaid, let f = r.firstFrame {
            firstSaid = true
            AppLog.line("eye probe: " + EyeProbePlan.firstFrameLine(f, delayS: startSentAt.flatMap { r.stats.firstDelay(since: $0) }))
        }
        for line in reader?.takeOthers() ?? [] { AppLog.line("eye probe: " + line) }
    }

    private func wentToBackground() {
        guard running else { return }
        // Time to send 10114 before iOS suspends the app.
        if background == .invalid {
            background = UIApplication.shared.beginBackgroundTask(withName: "eye video probe") {
                MainActor.assumeIsolated { EyeProbe.shared.endBackground() }
            }
        }
        stop("Pocket XR went to the background")
    }

    private func endBackground() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
    }

    /// Ends the probe for [why]: the video off, its connection closed, the last lines.
    private func stop(_ why: String) {
        guard running, !ending else { return }
        ending = true
        stopWhy = why
        AppLog.line("eye probe: stopping: \(why)")
        Task { @MainActor in await self.finish() }
    }

    private func finish() async {
        let why = stopWhy ?? "stopped"
        let glasses = GlassesControl.shared
        status = L("Ending: the Eye's video off…")
        // What came after this doesn't count, but the connection is still read (and emptied) until 10114 is answered.
        reader?.freeze()
        // Next on the settings thread, ahead of anything queued. With no control link it waits there for the next one, on
        // which nothing is sent, so it isn't waited for. Going to the background it is waited for longer (the background
        // task's expiry is the backstop), so 10114 goes out before iOS suspends the app.
        let linked = glasses.linked && glasses.state.linksOpened == links
        let wait: Double = !linked ? 0.5 : (background != .invalid ? 25.0 : 12.0)
        let off = await glasses.eyeVideoStop(run: run, timeoutS: wait)
        reader?.stop()
        switch off {
        case .sent(_, let result)?:
            AppLog.line("eye probe: 10114 (the Eye's colour video off) answered: \(result.map { "result \($0)" } ?? "no answer")")
        case .notSent(let reason)?:
            AppLog.line("eye probe: 10114 not sent: \(reason)")
        case nil:
            AppLog.line("eye probe: 10114: " + (linked ? "no answer from the settings thread in time; it is still queued there and goes out when the thread is free, if it is due"
                                                : "the control link is gone, so it can't be sent on it; the video ends with that link"))
        }
        var frames = 0
        if let r = reader?.report() {
            sayNew(r)
            frames = r.stats.frames
            AppLog.line("eye probe: done: \(why). \(r.stats.line); \(r.others) messages that aren't frames")
        }
        reader = nil
        running = false
        ending = false
        stopWhy = nil
        status = String(format: L("Done: %ld frames. Ended: %@. Send the report."), frames, why)
        endBackground()
    }
}

/// The Eye's video read off TCP 52995 on a thread of its own, into EyeVideoStats; never a picture kept. The thread opens
/// the socket and is the only one to close it.
private final class EyeVideoReader: @unchecked Sendable {
    enum Connection: Sendable {
        case pending, failed(String)
        /// Open, after so many seconds.
        case open(Double)
    }

    struct Report: Sendable {
        var connection = Connection.pending
        var firstFrame: EyeVideo.Frame?
        var stats = EyeVideoStats()
        /// Messages that weren't frames.
        var others = 0
        /// When bytes last came, host seconds.
        var lastDataAt: Double?
        /// Why the reading ended by itself; nil while it goes on.
        var ended: String?
    }

    private let via: String
    private let lock = NSLock()
    // All below with the lock held.
    private var state = Report()
    private var otherLines = [String]()
    private var frozen = false
    private var stopped = false

    init(via: String) { self.via = via }

    func start() {
        let t = Thread { [self] in read() }
        t.name = "Pocket XR Eye video probe"
        t.qualityOfService = .userInitiated
        t.start()
    }

    /// The thread closes the socket and ends, within the read timeout.
    func stop() { lock.lock(); stopped = true; lock.unlock() }

    /// Nothing more is counted; the stream is still read off.
    func freeze() { lock.lock(); frozen = true; lock.unlock() }

    func report() -> Report { lock.lock(); defer { lock.unlock() }; return state }

    /// Connected, and neither ended by itself nor told to stop: from any thread.
    var isOpen: Bool {
        lock.lock(); defer { lock.unlock() }
        guard !stopped, state.ended == nil, case .open = state.connection else { return false }
        return true
    }

    /// The lines about messages that aren't frames since the last call (EyeProbePlan.othersLogged at most in all).
    func takeOthers() -> [String] {
        lock.lock(); defer { lock.unlock() }
        let out = otherLines
        otherLines.removeAll()
        return out
    }

    private var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }

    private func end(_ why: String) {
        lock.lock()
        if state.ended == nil, !frozen { state.ended = why }
        lock.unlock()
    }

    private func read() {
        let began = ProcessInfo.processInfo.systemUptime
        let fd: Int32
        do {
            fd = try GlassesNet.open(port: EyeVideo.port, asControlLink: via, timeoutS: EyeProbePlan.connectS, readTimeoutS: 0.25)
        } catch {
            let why = "\(error)"
            lock.lock(); state.connection = .failed(why); lock.unlock()
            return
        }
        defer { close(fd) }
        let took = ProcessInfo.processInfo.systemUptime - began
        lock.lock(); state.connection = .open(took); lock.unlock()
        var parser = EyeVideoParser()
        var buf = [UInt8](repeating: 0, count: 65536)
        while !isStopped {
            guard let chunk = GlassesNet.receive(fd, &buf) else {
                end("the glasses closed the video's connection, or it failed")
                return
            }
            if chunk.isEmpty { continue }
            let at = ProcessInfo.processInfo.systemUptime
            let messages = parser.feed(chunk)
            // The host's clock less the glasses' IMU clock, from the newest head sample: its host time is the glasses' stamp
            // carried over by ImuClock, as host render uses it.
            var offset: Double?
            if let s = HostRenderLink.shared.newestSample, s.deviceNs != 0, abs(at - s.hostTime) < 5 {
                offset = s.hostTime - Double(s.deviceNs) / 1e9
            }
            take(messages, at: at, offset: offset)
            if parser.failed { return }
        }
    }

    private func take(_ messages: [EyeVideo.Message], at: Double, offset: Double?) {
        lock.lock(); defer { lock.unlock() }
        guard !frozen else { return }
        state.lastDataAt = at
        for m in messages {
            switch m {
            case .frame(let f):
                if state.firstFrame == nil { state.firstFrame = f }
                state.stats.add(f, at: at, clockOffset: offset)
            case .other(let magic, let length):
                state.others += 1
                if state.others <= EyeProbePlan.othersLogged {
                    otherLines.append(String(format: "a message that isn't a frame: 0x%04lx, %ld bytes; skipped", magic, length)
                                      + (state.others == EyeProbePlan.othersLogged ? " (no more of these are logged, only counted)" : ""))
                }
            case .desync(let magic, let length):
                if state.ended == nil {
                    state.ended = String(format: "the video stream lost its place (a message 0x%04lx of %ld bytes, over the limit)", magic, length)
                }
            }
        }
    }
}
