import Foundation

/// Build 42: the XREAL Eye's colour video as the glasses send it on TCP 52995 once 10113 (ControlWire.eyeVideoStart) has
/// gone out, for the Eye video probe (App/Space/EyeProbe.swift, docs/EYE.md). The format is xreal-spatial-desk's finding
/// (tools/linux/eye_rgb.py, MIT; run there on a 1S on firmware 2.1.0); written afresh here.
///
///     27 85 | length u32 big endian | body
///
/// In the body, little endian: the width (u32 at 12), the height (u32 at 16), the capture time in ns on the glasses' IMU
/// clock (u64 at 24), a frame counter (at 44, read as u32), and from 97 one HEVC access unit (Annex B, the VPS, SPS and
/// PPS before each key frame). What the rest of the 97 bytes is isn't known.
public enum EyeVideo {
    public static let port: UInt16 = 52995
    /// 0x2785: a frame of the colour camera.
    public static let frameMagic = 0x2785
    /// Where the HEVC starts in a frame's body.
    public static let headerBytes = 97
    /// A message said to be longer than this isn't one: the stream has lost its place.
    public static let maxLength = 4 << 20
    /// How much of a frame's HEVC is kept for its NAL types: the parameter sets and the first slice come first.
    public static let scanBytes = 4096

    /// One frame, without its picture: what its header says, how long its HEVC is and what kinds of NAL unit it opens with.
    public struct Frame: Equatable, Sendable {
        public var width: Int
        public var height: Int
        /// The capture time, ns on the glasses' IMU clock (HeadSample.deviceNs's).
        public var captureNs: UInt64
        public var counter: UInt32
        public var hevcBytes: Int
        /// The NAL unit types in the first scanBytes of the access unit, in order.
        public var nalTypes: [Int]
        /// The body's first 96 bytes as 12 little endian u64 words, as xreal-spatial-desk's frames.csv has them.
        public var headerWords: [UInt64]

        public var hasVps: Bool { nalTypes.contains(32) }
        public var hasSps: Bool { nalTypes.contains(33) }
        public var hasPps: Bool { nalTypes.contains(34) }
        /// It holds a picture a decoder can start from (HEVC's BLA, IDR and CRA slices, 16 to 21).
        public var isKeyFrame: Bool { nalTypes.contains { (16...21).contains($0) } }
    }

    public enum Message: Equatable, Sendable {
        case frame(Frame)
        /// Any other message, or a frame too short for its header: skipped.
        case other(magic: Int, length: Int)
        /// Too long to be a message: the parser has stopped for good.
        case desync(magic: Int, length: Int)
    }

    /// The types of the NAL units in [b] (Annex B): each start code (00 00 01, a zero before it or not) and the byte after
    /// it, whose bits 1 to 6 are the type. HEVC's escaping keeps start codes out of the units themselves.
    public static func nalTypes(_ b: [UInt8]) -> [Int] {
        var out = [Int]()
        var i = 0
        while i + 3 < b.count {
            if b[i] == 0, b[i + 1] == 0, b[i + 2] == 1 {
                out.append(Int(b[i + 3] >> 1) & 0x3F)
                i += 3
            } else {
                i += 1
            }
        }
        return out
    }
}

/// Splits 52995's stream, fed in pieces of any size, into messages. Of a frame it keeps only the header and the first
/// EyeVideo.scanBytes of its HEVC, and of anything else nothing: the rest is counted off as it comes, so it never holds
/// more than about 4 KB.
public struct EyeVideoParser: Sendable {
    /// Set by a desync: nothing more is read.
    public private(set) var failed = false
    /// The message's own 6 bytes, as they come.
    private var head = [UInt8]()
    /// In a message's body: how long it is, how much of it is still to come, and what is kept of it.
    private var length = 0
    private var left = 0
    private var inFrame = false
    private var kept = [UInt8]()

    public init() {}

    /// The bytes held now.
    public var held: Int { head.count + kept.count }

    public mutating func feed(_ chunk: [UInt8]) -> [EyeVideo.Message] {
        var out = [EyeVideo.Message]()
        var i = 0
        while i < chunk.count, !failed {
            if left > 0 {
                let n = min(left, chunk.count - i)
                if inFrame {
                    let room = EyeVideo.headerBytes + EyeVideo.scanBytes - kept.count
                    if room > 0 { kept.append(contentsOf: chunk[i..<(i + min(n, room))]) }
                }
                left -= n
                i += n
                if left == 0, inFrame {
                    out.append(.frame(frame()))
                    inFrame = false
                    kept.removeAll(keepingCapacity: true)
                }
                continue
            }
            head.append(chunk[i])
            i += 1
            guard head.count == 6 else { continue }
            let magic = Int(head[0]) << 8 | Int(head[1])
            let n = Int(ImuFramer.u32be(head, 2))
            head.removeAll(keepingCapacity: true)
            guard n <= EyeVideo.maxLength else {
                failed = true
                out.append(.desync(magic: magic, length: n))
                break
            }
            length = n
            left = n
            inFrame = magic == EyeVideo.frameMagic && n >= EyeVideo.headerBytes
            if !inFrame { out.append(.other(magic: magic, length: n)) }
        }
        return out
    }

    /// The frame whose body is in: [kept] has its whole header.
    private func frame() -> EyeVideo.Frame {
        EyeVideo.Frame(width: Int(ImuFramer.u32le(kept, 12)), height: Int(ImuFramer.u32le(kept, 16)),
                       captureNs: ImuFramer.u64le(kept, 24), counter: ImuFramer.u32le(kept, 44),
                       hevcBytes: length - EyeVideo.headerBytes,
                       nalTypes: EyeVideo.nalTypes(Array(kept[EyeVideo.headerBytes...])),
                       headerWords: (0..<12).map { ImuFramer.u64le(kept, $0 * 8) })
    }
}

/// What a run of the Eye's video came to: counts and times, never a picture.
public struct EyeVideoStats: Sendable {
    public struct Size: Equatable, Sendable {
        public var width: Int
        public var height: Int
    }

    /// At most this many of each kind of measurement is kept (10 s is about 600 frames).
    static let kept = 5000

    public private(set) var frames = 0
    /// The first and the last frame's arrival, host seconds (ProcessInfo.systemUptime).
    public private(set) var firstAt: Double?
    public private(set) var lastAt: Double?
    /// Each picture size seen, in the order first seen (8 at most).
    public private(set) var sizes = [Size]()
    public private(set) var bytes = 0
    private var firstBytes = 0
    public private(set) var keyFrames = 0
    /// Steps of the counter by more than 1, and the frames they skip.
    public private(set) var gaps = 0
    public private(set) var dropped = 0
    /// Steps of the counter by nothing or backwards.
    public private(set) var counterBack = 0
    public private(set) var firstCounter: UInt32?
    public private(set) var lastCounter: UInt32?
    private var lastCaptureNs: UInt64?
    private var lastKey: (frame: Int, captureNs: UInt64)?
    private var intervals = [Double]()
    private var keyFrameSteps = [Double]()
    private var keyIntervals = [Double]()
    private var latencies = [Double]()

    public init() {}

    /// One frame that arrived at [at], host seconds. [clockOffset]: the host's clock less the glasses' IMU clock, seconds
    /// (HeadSample.hostTime less deviceNs), when known: its latency is counted then.
    public mutating func add(_ f: EyeVideo.Frame, at: Double, clockOffset: Double? = nil) {
        frames += 1
        bytes += f.hevcBytes
        if firstAt == nil {
            firstAt = at
            firstBytes = f.hevcBytes
            firstCounter = f.counter
        }
        lastAt = at
        let size = Size(width: f.width, height: f.height)
        if !sizes.contains(size), sizes.count < 8 { sizes.append(size) }
        if let was = lastCaptureNs { Self.keep(&intervals, Self.seconds(from: was, to: f.captureNs)) }
        lastCaptureNs = f.captureNs
        if let was = lastCounter {
            let step = Int32(bitPattern: f.counter &- was)
            if step > 1 {
                gaps += 1
                dropped += Int(step) - 1
            } else if step < 1 {
                counterBack += 1
            }
        }
        lastCounter = f.counter
        if f.isKeyFrame {
            keyFrames += 1
            if let was = lastKey {
                Self.keep(&keyFrameSteps, Double(frames - was.frame))
                Self.keep(&keyIntervals, Self.seconds(from: was.captureNs, to: f.captureNs))
            }
            lastKey = (frames, f.captureNs)
        }
        if let o = clockOffset { Self.keep(&latencies, at - (Double(f.captureNs) / 1e9 + o)) }
    }

    private static func keep(_ list: inout [Double], _ v: Double) {
        if list.count < kept, v.isFinite { list.append(v) }
    }

    private static func seconds(from a: UInt64, to b: UInt64) -> Double { Double(Int64(bitPattern: b &- a)) / 1e9 }

    static func median(_ v: [Double]) -> Double? {
        guard !v.isEmpty else { return nil }
        let s = v.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    /// Seconds from [start] (host seconds) to the first frame's arrival; nil before one.
    public func firstDelay(since start: Double) -> Double? { firstAt.map { $0 - start } }

    /// Frames a second, by the median time between two captures; nil before two, or when the times don't rise.
    public var fps: Double? {
        guard let m = Self.median(intervals), m > 0 else { return nil }
        return 1 / m
    }

    /// The video's bytes a second, over the time between the first and the last arrival (the first frame's left out).
    public var bytesPerSecond: Double? {
        guard let a = firstAt, let b = lastAt, b > a else { return nil }
        return Double(bytes - firstBytes) / (b - a)
    }

    /// From a key frame to the next, medians: frames, and seconds by the captures.
    public var keyInterval: (frames: Double, seconds: Double)? {
        guard let f = Self.median(keyFrameSteps), let s = Self.median(keyIntervals) else { return nil }
        return (f, s)
    }

    /// From capture to arrival here, seconds, of the frames with a clock offset.
    public var latency: (min: Double, median: Double, max: Double)? {
        guard let lo = latencies.min(), let mid = Self.median(latencies), let hi = latencies.max() else { return nil }
        return (lo, mid, hi)
    }

    /// The believable range of the latency: outside it the capture times aren't on the IMU's clock (or the mapping is off).
    public static let plausibleLatency = 0.0...0.5

    /// Whether the capture times look like the IMU's clock (the median latency is believable); nil with no latency.
    public var onImuClock: Bool? { latency.map { Self.plausibleLatency.contains($0.median) } }

    /// The run so far, for the log.
    public var line: String {
        guard frames > 0 else { return "no frames" }
        let size = sizes.map { "\($0.width)x\($0.height)" }.joined(separator: ", ")
        var out = "\(frames) frames, \(size), "
        out += fps.map { String(format: "%.1f fps by the capture times, ", $0) } ?? "no frame rate, "
        out += bytesPerSecond.map { String(format: "%.0f KB/s, ", $0 / 1000) } ?? ""
        out += "\(keyFrames) key frames"
        if let k = keyInterval { out += String(format: " (every %.0f frames, %.2f s)", k.frames, k.seconds) }
        out += "; counter \(firstCounter ?? 0) to \(lastCounter ?? 0), \(gaps) gaps (\(dropped) frames missing)"
        if counterBack > 0 { out += ", \(counterBack) steps not forward" }
        if let l = latency {
            out += String(format: "; capture to here %.1f / %.1f / %.1f ms (least, median, most)", l.min * 1000, l.median * 1000, l.max * 1000)
            out += onImuClock == true ? ", so the capture times look to be on the IMU's clock"
                : ", not between 0 and 500 ms, so the capture times do not look to be on the IMU's clock"
        } else {
            out += "; no latency (no head sample to map the clock with)"
        }
        return out
    }
}

/// The Eye video probe's times (App/Space/EyeProbe.swift).
public enum EyeProbePlan {
    /// How long the video is read for, from the answer to 10113.
    public static let runS = 10.0
    /// No bytes for this long ends it.
    public static let quietS = 3.0
    /// A line on the video every so often.
    public static let lineEveryS = 2.0
    /// The wait for the connection to 52995.
    public static let connectS = 3.0
    /// Messages that aren't frames, logged at most.
    public static let othersLogged = 5

    /// The first frame's line: how long after Start, what it is, and its header for working the layout out (the 97
    /// bytes before the picture: a size, times and counters as far as is known; nothing of the picture).
    public static func firstFrameLine(_ f: EyeVideo.Frame, delayS: Double?) -> String {
        let delay = delayS.map { String(format: "%.0f ms after Start was sent", $0 * 1000) } ?? "with Start's answer not in"
        let shown = f.nalTypes.prefix(16).map { "\($0)" }.joined(separator: " ")
        let sets = [f.hasVps ? "VPS" : nil, f.hasSps ? "SPS" : nil, f.hasPps ? "PPS" : nil].compactMap { $0 }.joined(separator: " ")
        let words = f.headerWords.map { "0x" + String($0, radix: 16) }.joined(separator: " ")
        return "first frame \(delay): \(f.width)x\(f.height), \(f.hevcBytes) bytes of HEVC, NAL types \(shown.isEmpty ? "none found" : shown) "
            + "(\(sets.isEmpty ? "no parameter sets" : sets); \(f.isKeyFrame ? "a key frame" : "not a key frame")); its header as 12 "
            + "little endian words: \(words)"
    }
}
