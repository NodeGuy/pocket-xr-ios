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
    private var lastSentAt: Double = 0
    private var lastDeviceNs: UInt64 = 0

    /// Starts streaming: the connection is dialled (and dialled again after a loss) on a thread of its own.
    public func start() {
        lock.lock()
        wanted = true
        let spawn = !running
        if spawn { running = true }
        lock.unlock()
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

    /// One fused sample, on the head tracking thread: sent as a pose while streaming.
    public func take(_ s: HeadSample) {
        lock.lock()
        let on = wanted && fd >= 0
        lock.unlock()
        guard on, s.deviceNs != 0 else { return }
        send(HostRender.poseFrame(s.orientation, deviceNs: s.deviceNs), deviceNs: s.deviceNs)
    }

    private func send(_ frame: [UInt8], deviceNs: UInt64) {
        lock.lock(); defer { lock.unlock() }
        guard wanted, fd >= 0 else { return }
        let n = frame.withUnsafeBytes { Darwin.send(fd, $0.baseAddress, frame.count, MSG_DONTWAIT) }
        if n == frame.count {
            sent += 1
            lastSentAt = ProcessInfo.processInfo.systemUptime
            lastDeviceNs = deviceNs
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

    /// One went out in the last 0.1 s.
    public var fed: Bool {
        lock.lock(); defer { lock.unlock() }
        return lastSentAt > 0 && ProcessInfo.processInfo.systemUptime - lastSentAt < Self.fedS
    }

    /// The newest pose sent, ns on the glasses' clock (0 before any).
    public var newestDeviceNs: UInt64 {
        lock.lock(); defer { lock.unlock() }
        return lastDeviceNs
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
