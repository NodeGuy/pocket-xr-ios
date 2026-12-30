import Darwin
import Foundation

/// The glasses' own log while host render runs (from xreal-spatial-desk, `hostrender.py` NetLog): with the net log on
/// (ControlWire.netLog, 0x2828 { 1: 1 }) the glasses' modules connect to the phone on TCP [port] and write lines. Only
/// the lines that say whether the frames' records are read go to Pocket XR's log: the compositor's status line every
/// 1000 frames (`space:… scene:… percep:… src/read_…`), scene mode changes and metadata or warp errors.
/// Host render is held when the status says scene 1 with tracker 100; scene 0 with tracker 2 means the records aren't
/// being read, and `src/read_…` says which part of each frame the glasses read.
public final class GlassesNetLog: @unchecked Sendable {
    public static let port: UInt16 = 51989
    public static let shared = GlassesNetLog()

    private let lock = NSLock()
    private var server: Int32 = -1
    private var conns = Set<Int32>()
    private var shown = 0
    private var windowStart = 0.0

    static let pattern = try! NSRegularExpression(
        pattern: "scene_mode changed|not_shown|space:\\d+ scene|Warp error|invalid scene|unsupported|unexpected metadata|"
            + "metadata_internal|metadata_size|change glasses mode|perception_type|Switch perception|pose_error|SetPoseGuid|LSR|"
            + "dp edid|GetDpCurrentEdid end|vo info resolution|low_delay_config enable|dpu0 fps|recenter costs"
            // Build 22: why a frame's record or its details were refused (a drop-out), or a frame not shown (a flash).
            + "|bw.decode|Wrong magic|Failed to deserialize|EmbeddedInfoTwin|Failed to get metadata|populate metadata|"
            + "usb_transfer_time|meta data too close|padding color|not shown reason|frame_id inconsistent"
            // Build 27: whatever the glasses say of Frame Rate Boost's read and set (not "boost" alone: the usage
            // statistics every 10 s name it too).
            + "|FrameRateBoost"
            // 31 Dec: who orders an exit from host render, and what came just before. On an Aura (upstream Android's
            // logs) Dove's FlingerCtrl::SetSceneMode 0 came 4 ms before Flinger's "scene_mode changed", after
            // StartDpRender and PerceptionRecenter; and the poses' connection logs a keepalive check as it opens.
            // SetGlassesSceneMode is the glasses' own echo of ours, to tell our exit from theirs. Each came once in
            // build 30's 53 s run (none among its 30 most common kinds), so they cannot flood the log.
            + "|SetSceneMode|SetGlassesSceneMode|StartDpRender|StopDpRender|DpRender Stopped|PerceptionRecenter|"
            + "check keepalive|LeopardServer new connection",
        options: [.caseInsensitive])

    /// Whether [line] is one worth keeping.
    public static func keeps(_ line: String) -> Bool {
        pattern.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
    }

    /// The phone's and the glasses' addresses in a link's `via` ("en3 (169.254.2.10 -> 169.254.2.1)"), if it names them.
    /// [allowUnbound]: for a link that came up unbound, the interface that reaches its address now (a guess, so only
    /// the host render test asks for it).
    public static func addresses(via: String, allowUnbound: Bool = false) -> (local: String, glasses: String)? {
        let re = try! NSRegularExpression(pattern: "\\((169\\.254\\.\\d+\\.\\d+) -> (169\\.254\\.\\d+\\.\\d+)\\)")
        if let m = re.firstMatch(in: via, range: NSRange(via.startIndex..., in: via)),
           let a = Range(m.range(at: 1), in: via), let b = Range(m.range(at: 2), in: via) {
            return (String(via[a]), String(via[b]))
        }
        // A link that came up unbound ("169.254.1.1, unbound", before the interface was ready): the interface that
        // reaches that address now.
        guard allowUnbound else { return nil }
        return unbound(via, routes: GlassesNet.routes().map { ($0.local, $0.glasses) })
    }

    /// For "<glasses address>, unbound": the (local, glasses) pair among [routes] with that glasses address; else nil.
    static func unbound(_ via: String, routes: [(local: String, glasses: String)]) -> (local: String, glasses: String)? {
        guard via.hasSuffix(", unbound") else { return nil }
        let host = String(via.dropLast(", unbound".count))
        return routes.first { $0.glasses == host }
    }

    /// The newest display rate the glasses' log gave (HostRenderTestPlan.displayRate), and when (host seconds).
    private var rate: (HostRenderTestPlan.DisplayRate, Double)?

    /// The newest display rate seen at or after [since] (host seconds), or nil.
    public func displayRate(since: Double = 0) -> HostRenderTestPlan.DisplayRate? {
        lock.lock(); defer { lock.unlock() }
        guard let (r, at) = rate, at >= since else { return nil }
        return r
    }

    private var peer = ""
    private var bound = ""
    /// Build 24: the kinds of line the glasses write (LineKinds), and how many first lines of a kind were shown.
    private var kinds = LineKinds()
    private var newShown = 0
    private var newWindowStart = 0.0
    private var newInWindow = 0
    /// Lines are counted only between start and stop, so a reader still emptying its buffer after stop adds nothing.
    private var counting = false
    /// Kinds whose first line came while the per-second allowance was used up: shown at their next line.
    private var waiting = Set<String>()
    /// First lines of a kind shown: the first [newFree] as they come (the glasses' start-up), then at most
    /// [newPerSecond] a second (so a kind first seen at a head turn still shows), [maxNewShown] in all, so an endless
    /// variety can't fill Pocket XR's log.
    static let newFree = 40
    static let newPerSecond = 3
    static let maxNewShown = 150
    static let tallyTop = 30
    private var watcher: (@Sendable (String) -> Void)?
    /// Build 35, "Glasses hold the Space": the lines go only to the watcher (HostRenderLiveLog filters them), none to
    /// Pocket XR's log from here, nor the kinds' tally as it stops: hours of running would fill it.
    private var filtered = false

    /// Filtered (true, the live mode) or every kept line logged (false, the host render test), from the next line on.
    public func setFiltered(_ on: Bool) {
        lock.lock(); filtered = on; lock.unlock()
    }

    /// Every kept line (keeps) as it comes, on a reader's thread, even past the log's 20 a second: the host render test
    /// reads the glasses' status from them. nil for none.
    public func watch(_ w: (@Sendable (String) -> Void)?) {
        lock.lock(); watcher = w; lock.unlock()
    }
    private static let maxConnections = 8

    /// Listens on [port] at the phone's address on the glasses' link [local] only (not Wi-Fi), taking connections from
    /// [glasses] alone; true if listening (already or now).
    @discardableResult
    public func start(local: String, glasses: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if server >= 0 {
            if local == bound && glasses == peer { return true }
            // Another link (en3 / en4): listen again at its address.
            for c in conns { shutdown(c, SHUT_RDWR) }
            Darwin.close(server)
            server = -1
        }
        let s = socket(AF_INET, SOCK_STREAM, 0)
        guard s >= 0 else { plog("glasses log: no socket (\(errno))"); return false }
        var one: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = Self.port.bigEndian
        guard inet_pton(AF_INET, local, &addr.sin_addr) == 1 else { Darwin.close(s); return false }
        let bindResult = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bindResult == 0, listen(s, 8) == 0 else {
            plog("glasses log: can't listen on \(Self.port) (\(errno))")
            Darwin.close(s)
            return false
        }
        server = s
        peer = glasses
        rate = nil
        kinds = LineKinds()
        newShown = 0
        newInWindow = 0
        waiting = []
        counting = true
        bound = local
        let t = Thread { [weak self] in self?.accept(s) }
        t.name = "glasses-log"
        t.start()
        plog("glasses log: listening on \(local):\(Self.port)")
        return true
    }

    /// Stops listening and shuts the glasses' connections; their reader threads close them (under the lock, so a number
    /// reused by another socket is never shut here).
    public func stop() {
        lock.lock()
        let s = server
        server = -1
        for c in conns { shutdown(c, SHUT_RDWR) }
        if s >= 0 { Darwin.close(s) }
        let seen = kinds
        kinds = LineKinds()
        newShown = 0
        counting = false
        let unshown = waiting.count
        waiting = []
        let quiet = filtered
        lock.unlock()
        guard seen.lines > 0, !quiet else { return }
        if unshown > 0 { plog("glasses log kinds: \(unshown) kinds came once, faster than they are shown, and were not shown") }
        plog("glasses log kinds: \(seen.kinds) kinds in \(seen.lines) lines"
            + (seen.other > 0 ? " (\(seen.other) more lines of kinds past the first \(LineKinds.maxKinds))" : "")
            + "; the \(min(Self.tallyTop, seen.kinds)) most common:")
        for line in seen.tally(top: Self.tallyTop) { plog("  \(line)") }
    }

    /// Counts [line]'s kind; true when it is the first of a kind, isn't shown anyway ([shownAnyway]) and may still be
    /// shown.
    private func firstOfKind(_ line: String, shownAnyway: Bool) -> Bool {
        // Filtered (the live mode): no kinds counted, so none worked out.
        if isFiltered { return false }
        let kind = LineKinds.kind(String(line.prefix(400)))
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock(); defer { lock.unlock() }
        guard counting, !filtered else { return false }
        let first = kinds.add(kind: kind)
        guard first || waiting.contains(kind) else { return false }
        if shownAnyway {
            waiting.remove(kind)
            return false
        }
        guard newShown < Self.maxNewShown else { return false }
        if newShown >= Self.newFree {
            if now - newWindowStart >= 1 { newWindowStart = now; newInWindow = 0 }
            guard newInWindow < Self.newPerSecond else {
                if waiting.count < LineKinds.maxKinds { waiting.insert(kind) }
                return false
            }
            newInWindow += 1
        }
        waiting.remove(kind)
        newShown += 1
        return true
    }

    private func accept(_ s: Int32) {
        var n = 0
        while true {
            var from = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let c = withUnsafeMutablePointer(to: &from) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.accept(s, $0, &len) }
            }
            if c < 0 {
                let e = errno
                lock.lock()
                let live = server == s
                if live && e != EINTR && e != ECONNABORTED { server = -1; Darwin.close(s) } // broken: start may open again
                lock.unlock()
                if live && (e == EINTR || e == ECONNABORTED) { continue }
                return
            }
            var name = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            inet_ntop(AF_INET, &from.sin_addr, &name, socklen_t(INET_ADDRSTRLEN))
            let who = String(cString: name)
            lock.lock()
            let live = server == s
            let take = live && who == peer && conns.count < Self.maxConnections
            if take { conns.insert(c) }
            lock.unlock()
            guard take else {
                Darwin.close(c)
                if live { continue }
                return
            }
            n += 1
            let id = n
            var one: Int32 = 1
            setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            let t = Thread { [weak self] in self?.read(c, id) }
            t.name = "glasses-log-\(id)"
            t.start()
        }
    }

    private func read(_ c: Int32, _ id: Int) {
        var buf = [UInt8]()
        var chunk = [UInt8](repeating: 0, count: 16384)
        var lines = 0
        defer {
            lock.lock(); conns.remove(c); Darwin.close(c); lock.unlock()
        }
        while true {
            let k = chunk.withUnsafeMutableBytes { recv(c, $0.baseAddress, $0.count, 0) }
            if k <= 0 { break }
            buf.append(contentsOf: chunk[0..<k])
            while let nl = buf.firstIndex(of: 10) {
                let line = String(decoding: buf[..<nl], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                buf.removeSubrange(...nl)
                lines += 1
                let kept = Self.keeps(line)
                let first = firstOfKind(line, shownAnyway: lines == 1 || kept)
                if isFiltered {
                    // The watcher alone (the live mode's filter).
                } else if lines == 1 || kept {
                    if allow() { plog("glasses log [\(id)]: \(String(line.suffix(240)))") }
                } else if first {
                    plog("glasses log [\(id)], a new kind of line: \(String(line.suffix(240)))")
                }
                if kept {
                    let r = HostRenderTestPlan.displayRate(line)
                    lock.lock()
                    if let r { rate = (r, ProcessInfo.processInfo.systemUptime) }
                    let w = watcher
                    lock.unlock()
                    w?(line)
                }
            }
            if buf.count > 1 << 16 { buf.removeAll() } // no line ends: not a log
        }
        if !isFiltered, allow() { plog("glasses log [\(id)]: closed after \(lines) lines") }
    }

    private var isFiltered: Bool { lock.lock(); defer { lock.unlock() }; return filtered }

    /// At most 20 kept lines a second, so a flood of errors can't fill the log.
    private func allow() -> Bool {
        lock.lock(); defer { lock.unlock() }
        let now = Date().timeIntervalSince1970
        if now - windowStart >= 1 { windowStart = now; shown = 0 }
        shown += 1
        return shown <= 20
    }
}
