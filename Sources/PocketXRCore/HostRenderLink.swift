import Darwin
import Foundation

/// Host render's own connection to the glasses' control port (52999), for the head poses (HostRender): a second one
/// beside the settings link, as xreal-spatial-desk keeps one beside its control link. Every fused sample is sent as it
/// comes (about 1000 a second) without ever waiting: a full buffer drops that pose, and a pose sent in part would break
/// the stream, so the connection is closed and dialled again. What the glasses send on it (a pose request now and
/// then) is read and dropped, so it never backs up. Ported from xreal-spatial-desk's desk/hostrender.c (MIT).
public final class HostRenderLink: @unchecked Sendable {
    public static let shared = HostRenderLink()

    /// The poses count as reaching the glasses while one went out this recently (the desk's FED_NS).
    public static let fedS = 0.1

    private let lock = NSLock()
    // All below with the lock held.
    private var wanted = false
    private var running = false
    private var fd: Int32 = -1
    private var sent = 0
    private var failed = 0
    private var infoSent = 0
    private var infoFailed = 0
    private var lastSentAt: Double = 0
    private var lastDeviceNs: UInt64 = 0
    /// The host render test's pose timing (PoseTiming); the baseline sends exactly what this always has.
    private var options = PoseTiming.Options.baseline
    private var stamper = PoseTiming.Stamper()
    private var newest: HeadSample?
    /// The recent orientations, for a lead with a fitted rate (PoseTiming.RateFit).
    private var fit = PoseTiming.RateFit()
    /// The recentre count of the last sample fitted: a recentre turns the orientations' frame, so the fit starts again.
    private var fitRecentres = -1
    private var timing = PoseTiming.Stats()
    private var ticking = false
    /// Steady sending: the newest sample is not re-sent once it is older than this (the stream stalled).
    static let steadyStaleS = 0.1

    /// Starts streaming: the connection is dialled (and dialled again after a loss) on a thread of its own.
    public func start() {
        lock.lock()
        wanted = true
        // A fresh stamper each start: a test run's lead or steady sending leaves the last stamp ahead of the glasses'
        // clock, and the plain stream after it must send exactly each sample's own stamp, never one turned forward.
        stamper = PoseTiming.Stamper()
        fit.reset()
        fitRecentres = -1
        let spawn = !running
        if spawn { running = true }
        let tick = options.steady && !ticking
        if tick { ticking = true }
        lock.unlock()
        if tick { startTicker() }
        guard spawn else { return }
        let t = Thread { [weak self] in self?.run() }
        t.name = "Pocket XR host render poses"
        t.qualityOfService = .userInteractive
        t.start()
    }

    /// Stops streaming. The connection closes within the read timeout (0.5 s); nothing more is sent at once.
    public func stop() {
        lock.lock(); wanted = false; lock.unlock()
    }

    /// The host render test's pose timing, live; PoseTiming.Options.baseline puts the stream back as it always was.
    public func setOptions(_ o: PoseTiming.Options) {
        lock.lock()
        options = o
        let spawn = o.steady && wanted && !ticking
        if spawn { ticking = true }
        lock.unlock()
        if spawn { startTicker() }
    }

    /// One fused sample, on the head tracking thread: sent as a pose while streaming (in bursts, as it comes), or kept
    /// for the steady sender.
    public func take(_ s: HeadSample) {
        guard s.deviceNs != 0 else { return }
        lock.lock(); defer { lock.unlock() }
        newest = s
        if s.recentres != fitRecentres {
            fit.reset()
            fitRecentres = s.recentres
        }
        fit.add(s.orientation, ns: s.deviceNs)
        guard wanted, fd >= 0, !options.steady else { return }
        let lead = UInt64(max(0, options.leadMs)) * 1_000_000
        guard let frame = PoseTiming.pose(s, leadNs: lead, options: options, stamper: &stamper,
                                          leadRate: PoseTiming.leadRate(options, fit: fit, sample: s)) else { return }
        sendLocked(frame, stamp: stamper.sent, sampleTime: s.hostTime)
    }

    /// Steady sending: every millisecond the newest sample, turned forward to the send time plus the lead.
    private func startTicker() {
        let t = Thread { [weak self] in self?.tick() }
        t.name = "Pocket XR host render steady poses"
        t.qualityOfService = .userInteractive
        t.start()
    }

    private func tick() {
        plog("host render: steady 1 kHz pose sending on")
        var next = DispatchTime.now().uptimeNanoseconds
        while true {
            lock.lock()
            let go = wanted && options.steady
            if !go { ticking = false }
            if go, fd >= 0, let s = newest {
                let now = ProcessInfo.processInfo.systemUptime
                let age = max(0, now - s.hostTime)
                if age < Self.steadyStaleS {
                    let lead = UInt64((age + Double(max(0, options.leadMs)) / 1000) * 1e9)
                    if let frame = PoseTiming.pose(s, leadNs: lead, options: options, stamper: &stamper,
                                                   leadRate: PoseTiming.leadRate(options, fit: fit, sample: s)) {
                        sendLocked(frame, stamp: stamper.sent, sampleTime: s.hostTime)
                    }
                }
            }
            lock.unlock()
            if !go {
                plog("host render: steady 1 kHz pose sending off")
                return
            }
            next += 1_000_000
            let now = DispatchTime.now().uptimeNanoseconds
            if next > now {
                usleep(useconds_t((next - now) / 1000))
            } else if now - next > 5_000_000 {
                next = now // fell well behind (the phone was busy): start the beat again, don't catch up in a burst
            }
        }
    }

    private func sendLocked(_ frame: [UInt8], stamp: UInt64, sampleTime: Double) {
        guard wanted, fd >= 0 else { return }
        let n = frame.withUnsafeBytes { Darwin.send(fd, $0.baseAddress, frame.count, MSG_DONTWAIT) }
        if n == frame.count {
            sent += 1
            lastSentAt = ProcessInfo.processInfo.systemUptime
            lastDeviceNs = stamp
            timing.add(time: lastSentAt, sampleTime: sampleTime)
        } else {
            failed += 1
            // Nothing sent for a full buffer leaves the stream whole; part of a frame, or an error, doesn't. The fd is
            // only closed by the reader after it takes the lock, so shutting it down here is safe.
            if n >= 0 || (errno != EAGAIN && errno != EWOULDBLOCK) { shutdown(fd, SHUT_RDWR) }
        }
    }

    /// Glasses mode LSR (HostRender.lateWarpFrame) again on the poses' connection, as xreal-spatial-desk's
    /// hostrender.py sends it right after scene mode 1 is answered (the connection already sent one when it opened).
    /// False if not streaming or not sent whole (the connection is then dialled again, as for a pose).
    @discardableResult
    public func sendLateWarp() -> Bool {
        let frame = HostRender.lateWarpFrame()
        lock.lock(); defer { lock.unlock() }
        guard wanted, fd >= 0 else { return false }
        let n = frame.withUnsafeBytes { Darwin.send(fd, $0.baseAddress, frame.count, MSG_DONTWAIT) }
        if n == frame.count { return true }
        if n >= 0 || (errno != EAGAIN && errno != EWOULDBLOCK) { shutdown(fd, SHUT_RDWR) }
        return false
    }

    /// Frame info (HostRender.frameInfo) for the host render test, on the poses' connection, never waiting. False if
    /// not streaming or not sent whole (nothing sent leaves the stream whole; part of it closes the connection).
    public func sendFrameInfo(_ frame: [UInt8]) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard wanted, fd >= 0 else { infoFailed += 1; return false }
        let n = frame.withUnsafeBytes { Darwin.send(fd, $0.baseAddress, frame.count, MSG_DONTWAIT) }
        if n == frame.count { infoSent += 1; return true }
        infoFailed += 1
        if n >= 0 || (errno != EAGAIN && errno != EWOULDBLOCK) { shutdown(fd, SHUT_RDWR) }
        return false
    }

    /// Frame info messages sent and not sent since the last call.
    public func takeFrameInfoStats() -> (sent: Int, failed: Int) {
        lock.lock(); defer { lock.unlock() }
        let out = (infoSent, infoFailed)
        infoSent = 0
        infoFailed = 0
        return out
    }

    /// One went out in the last 0.1 s.
    public var fed: Bool {
        lock.lock(); defer { lock.unlock() }
        return lastSentAt > 0 && ProcessInfo.processInfo.systemUptime - lastSentAt < Self.fedS
    }

    /// The newest fused sample taken (streaming or not), for the time a frame's pose is predicted for.
    public var newestSample: HeadSample? {
        lock.lock(); defer { lock.unlock() }
        return newest
    }

    /// The newest pose sent, ns on the glasses' clock (0 before any).
    public var newestDeviceNs: UInt64 {
        lock.lock(); defer { lock.unlock() }
        return lastDeviceNs
    }

    /// The pose timing statistics since the last call, and the options now.
    public func takeTiming() -> (stats: PoseTiming.Stats, options: PoseTiming.Options) {
        lock.lock(); defer { lock.unlock() }
        let out = (timing, options)
        timing = PoseTiming.Stats()
        return out
    }

    /// Poses sent and not sent since the last call.
    public func takeStats() -> (sent: Int, failed: Int) {
        lock.lock(); defer { lock.unlock() }
        let out = (sent, failed)
        sent = 0
        failed = 0
        return out
    }

    private var isWanted: Bool { lock.lock(); defer { lock.unlock() }; return wanted }

    private func run() {
        var said = false
        var buf = [UInt8](repeating: 0, count: 65536)
        while true {
            if isWanted, let opened = try? GlassesNet.open(port: ControlWire.port, log: { line in
                if !said { plog("host render: \(line)"); said = true }
            }) {
                let (s, via) = opened
                said = false
                // Glasses mode LSR first, as XREAL's software and the desk send it (the 1S is in it already).
                try? GlassesNet.send(s, HostRender.lateWarpFrame())
                lock.lock()
                fd = s
                lock.unlock()
                plog("host render: streaming the head's poses to the glasses via \(via)")
                while isWanted {
                    guard GlassesNet.receive(s, &buf) != nil else { break }
                }
                lock.lock()
                fd = -1
                lock.unlock()
                close(s)
                if isWanted { plog("host render: the poses' connection closed; dialling again") }
            }
            lock.lock()
            if !wanted {
                running = false
                lock.unlock()
                plog("host render: pose stream stopped")
                return
            }
            lock.unlock()
            Thread.sleep(forTimeInterval: 1)
        }
    }
}
