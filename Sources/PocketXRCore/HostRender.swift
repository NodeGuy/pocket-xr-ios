import Foundation

/// Host render: the XREAL One family's glasses hold still what the app draws, as XREAL's own SDK has them do.
///
/// Ported from xreal-spatial-desk (Pablo Collantes, MIT; tools/linux/desk/hostrender.c and tools/linux/hostrender.py
/// at 2a5f88e, credited in README.md), which worked it out from the One and 1S firmware 2.1.0 and proved it on a
/// 1S (its docs/research/notes-lsr-host-render.md, 30 Nov 2026). Two parts:
///
/// - **The record.** Every frame carries, in its top two rows, the head pose it was drawn from (a protobuf
///   FrameEmbeddedInfo written as a pixel code). A frame whose record the glasses read puts them in host render by
///   itself; a frame without one takes them out at once, and is shown as an ordinary picture.
/// - **The poses.** In host render the glasses stop their own trackers and take the app's head poses, streamed to
///   their "remote" tracker on the control port (device message 0x2AF8), on their own IMU's clock. They carry the
///   newest pose on to each 32-line strip of the display with their 1 kHz IMU and turn the strip from the pose in the
///   record to that one, so what the app drew lands where the head is when the strip lights up: the app's latency and
///   prediction errors drop out.
///
/// Rotation only (the remote tracker's 3DoF consumer), one picture for both eyes (2D), the warp's plane far away, as
/// XREAL's SDK sends it. Pure: the bytes only; the app sends and draws them.
public enum HostRender {
    /// The device message that carries the poses and render messages (11000), not an RPC.
    public static let deviceMessage = 0x2AF8
    /// The device message's category for the perception plugins (the poses).
    static let perception: UInt64 = 0x10
    /// The device message's category for render messages (glasses mode).
    static let rendering: UInt64 = 32
    /// The tracker the poses go to.
    static let remote = "nr_perception_head_tracking_remote"
    /// The remote tracker's 3DoF consumer: poses with times in ns on the IMU's clock.
    static let definition3DoF: UInt64 = 1
    /// Any value; the GUID's low part (field 5) is the definition. xreal-spatial-desk's.
    static let guidHigh: UInt64 = 0x5844_4553_0000_0001
    /// Render message 205, glasses mode 2 (LSR, the late warp), as XREAL's software sends it.
    static let setGlassesMode = 205
    static let lsr: UInt8 = 2
    /// Render message 102, frame info: a frame's details sent over the network instead of drawn in it, as XREAL's SDK
    /// and RealWarp send it (both seen in recordings on a Mac, Dec 2026).
    static let frameInfoMessage = 102
    /// The small record that goes in the picture instead of the full one when frame info is sent: framed like the full
    /// record with its own magic (read from XREAL's SDK, not seen on the wire: it is in the pixels).
    static let simpleMagic: UInt32 = 0x7B63_0EBB
    static let simpleMagicLow: UInt32 = 0xB8D4_7410

    /// The record's rows, the same row in both.
    public static let recordRows = 2
    static let pixelsPerByte = 9
    static let framing = 4
    static let magic: UInt32 = 0x5AF4_8B7B
    static let magicLow: UInt32 = 0xB2DC_F8E6
    /// warp_mode 2: the full late warp.
    static let warpPlane: UInt64 = 2
    /// buffer_mode 1: side by side, an entry per eye (0 is one picture and one entry for both eyes).
    static let sideBySide: UInt64 = 1
    /// The warp's plane, metres ahead. XREAL's SDK sends 100 km: the warp turns the picture and nothing else. Nearer,
    /// the glasses shift each eye for a plane that near, which a picture drawn once from between the eyes doesn't match.
    static let planeFarM: Float = 100_000

    // MARK: protobuf, as much as the two messages need

    /// Zero is left out, as proto3 and the glasses' parser expect.
    static func pbVarint(_ field: Int, _ v: UInt64) -> [UInt8] {
        v == 0 ? [] : ControlWire.varint(UInt64(field << 3)) + ControlWire.varint(v)
    }

    /// x y z w, the glasses' order.
    static func rotation(_ q: Quat) -> [UInt8] {
        ControlWire.pbFloat(1, Float(q.x)) + ControlWire.pbFloat(2, Float(q.y)) +
            ControlWire.pbFloat(3, Float(q.z)) + ControlWire.pbFloat(4, Float(q.w))
    }

    /// A Transform: an empty position (rotation only) and the rotation.
    static func transform(_ q: Quat) -> [UInt8] {
        ControlWire.pbMessage(1, []) + ControlWire.pbMessage(2, rotation(q))
    }

    static func le32(_ v: UInt32) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: v >> (8 * UInt32($0))) } }
    static func be32(_ v: UInt32) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: v >> (8 * UInt32(3 - $0))) } }
    static func le64(_ v: UInt64) -> [UInt8] { (0..<8).map { UInt8(truncatingIfNeeded: v >> (8 * UInt64($0))) } }

    /// A device message: the 32-byte little endian header (category at 0, the description's length at 16, the
    /// message's at 28), the description, the message; framed as any control frame.
    static func device(category: UInt64, description: String, message: [UInt8]) -> [UInt8] {
        let desc = Array(description.utf8)
        var head = [UInt8](repeating: 0, count: 32)
        head.replaceSubrange(0..<8, with: le64(category))
        head.replaceSubrange(16..<20, with: le32(UInt32(desc.count)))
        head.replaceSubrange(28..<32, with: le32(UInt32(message.count)))
        let body = head + desc + message
        return ControlWire.header(deviceMessage, body.count) + body
    }

    // MARK: the poses

    /// One head pose for the glasses' remote tracker: head -> world [q] (x right, y up, z back, the Space's own frame:
    /// the same as the records'), taken at [deviceNs] on the glasses' IMU clock (the sample's own stamp).
    /// PerceptionMsg {1 GUID {1, 2 definition}, 3 definition, 4 DevicePose {1 Transform, 2 time}}; type 0, a pose.
    /// [extras]: further DevicePose fields (field number, message body) after the time, in field order (the host render
    /// test's PoseTiming: a Vector3f angular velocity in 6 or 7, the gyro bias in 9); none by default.
    public static func poseFrame(_ q: Quat, deviceNs: UInt64, extras: [(Int, [UInt8])] = []) -> [UInt8] {
        let guid = pbVarint(1, guidHigh) + pbVarint(2, definition3DoF)
        var pose = ControlWire.pbMessage(1, transform(q)) + pbVarint(2, deviceNs)
        for (field, body) in extras { pose += ControlWire.pbMessage(field, body) }
        let msg = ControlWire.pbMessage(1, guid) + pbVarint(3, definition3DoF) + ControlWire.pbMessage(4, pose)
        return device(category: perception, description: remote, message: msg)
    }

    /// Glasses mode LSR (render message 205 in a device message), as XREAL's software sends it before host render.
    /// The 1S is in it already. No answer comes.
    public static func lateWarpFrame() -> [UInt8] {
        let inner = ControlWire.header(setGlassesMode, 2) + [0x18, lsr]
        return device(category: rendering, description: "", message: inner)
    }

    // MARK: the record

    /// FrameEmbeddedInfo for one picture for both eyes (buffer mode 0): the pose [q] the frame was drawn from, the half
    /// angle tangents of the whole picture [tanX] x [tanY] (signed for the glasses: left < 0 < right, bottom < 0 < top;
    /// they skip the record's rows themselves), the plane far away, [poseNs] when the pose holds on the glasses' clock
    /// (their latency statistics only), frame number [frame]. [named]: the GUID that hands the glasses' warp to the
    /// remote tracker; without it they warp with no pose and [q] must be no turn. Framed: magic, length (big endian),
    /// magic's low word, the protobuf.
    ///
    /// [eyes] 2: side by side (buffer mode 1, field 6), an entry per eye numbered 0 and 1 (field 1), each with the same
    /// pose and tangents (now [tanX] x [tanY] of one eye's half), as xreal-spatial-desk's lsrcard writes it for the
    /// glasses' 3D input (tools/linux/lsr/lsrcard.c, `payload`). Eye 0's number and buffer mode 0 are zero and left
    /// out, so [eyes] 1 gives exactly the one picture record.
    public static func record(_ q: Quat, tanX: Float, tanY: Float, poseNs: UInt64, frame: UInt64, named: Bool,
                              eyes: Int = 1) -> [UInt8] {
        let stereo = eyes == 2
        var body = pbVarint(3, warpPlane) + pbVarint(6, stereo ? sideBySide : 0) + pbVarint(7, poseNs)
        if named { body += pbVarint(4, guidHigh) + pbVarint(5, definition3DoF) }
        for i in 0..<(stereo ? 2 : 1) { body += ControlWire.pbMessage(8, eyeEntry(i, q, tanX: tanX, tanY: tanY)) }
        body += pbVarint(9, frame)
        return le32(magic) + be32(UInt32(body.count)) + le32(magicLow) + body
    }

    /// One eye's entry, the same in the record (field 8) and in frame info (field 11): its number (0 left out), the pose
    /// [q] (no position), the signed half angle tangents, the plane far away (a point on it and its normal).
    static func eyeEntry(_ i: Int, _ q: Quat, tanX: Float, tanY: Float) -> [UInt8] {
        let fov = ControlWire.pbFloat(1, -tanX) + ControlWire.pbFloat(2, tanX) + ControlWire.pbFloat(3, tanY) + ControlWire.pbFloat(4, -tanY)
        let point = ControlWire.pbFloat(3, -planeFarM)
        let normal = ControlWire.pbFloat(3, 1)
        return pbVarint(1, UInt64(i)) + ControlWire.pbMessage(2, transform(q)) + ControlWire.pbMessage(3, fov)
            + ControlWire.pbMessage(4, point) + ControlWire.pbMessage(5, normal)
    }

    // MARK: frame details over the network

    /// Frame info (render message 102 in a device message, category 32) for side by side frame number [frame]: the
    /// pose [q] it was drawn from, each eye's tangents [tanX] x [tanY], in the layout XREAL's SDK and RealWarp send:
    /// 3 frame number, 4 warp mode 2, 5 and 6 the pose stream's GUID, 7 buffer mode 1, 8 [poseNs] the time the pose is
    /// for on the glasses' clock, 9 [poseHostNs] the same time on the host's clock, 10 [dataNs] the newest sensor time
    /// (glasses' clock), 11 an entry per eye (as the record's), 12 [dataNs] again, 13 [clockOffsetNs] the glasses'
    /// clock minus the host's (RealWarp's is constant through a session and matches 8 minus 9; the meanings of 9, 12 and
    /// 13 are read from values, not documented). It must reach the glasses before the frame that names [frame].
    public static func frameInfo(_ q: Quat, tanX: Float, tanY: Float, frame: UInt64, poseNs: UInt64, poseHostNs: UInt64,
                                 dataNs: UInt64, clockOffsetNs: Int64) -> [UInt8] {
        var body = pbVarint(3, frame) + pbVarint(4, warpPlane) + pbVarint(5, guidHigh) + pbVarint(6, definition3DoF)
            + pbVarint(7, sideBySide) + pbVarint(8, poseNs) + pbVarint(9, poseHostNs) + pbVarint(10, dataNs)
        for i in 0..<2 { body += ControlWire.pbMessage(11, eyeEntry(i, q, tanX: tanX, tanY: tanY)) }
        body += pbVarint(12, dataNs) + pbVarint(13, UInt64(bitPattern: clockOffsetNs))
        let inner = ControlWire.header(frameInfoMessage, body.count) + body
        return device(category: rendering, description: "", message: inner)
    }

    /// The small record drawn in the picture while frame info carries the rest: the frame number [frame] (which frame
    /// info to use) and a time [timeNs]; framed as the full record with its own magic. Drawn once, at the top left of
    /// the left eye's half.
    public static func simpleRecord(frame: UInt64, timeNs: UInt64) -> [UInt8] {
        let body = pbVarint(3, frame) + pbVarint(4, timeNs)
        return le32(simpleMagic) + be32(UInt32(body.count)) + le32(simpleMagicLow) + body
    }

    /// What [row] (RGBA pixels, as row() makes them, [width] wide) says, read the way the glasses read it: a pixel is
    /// white when its red is over half; each byte's 8 bits then its parity pixel (white for an even number of ones),
    /// the framing [length low] [length high] [low + high + 0x3F] and the sum after the payload. nil, with why, when
    /// a check fails.
    public static func decodeRow(_ row: [UInt8], width: Int) -> (payload: [UInt8]?, why: String) {
        guard width > 0, row.count >= width * 4 else { return (nil, "the row is \(row.count) bytes, not \(width * 4)") }
        func byte(_ i: Int) -> (UInt8, Bool)? {
            let base = i * pixelsPerByte
            guard base + 8 < width else { return nil }
            var v: UInt8 = 0
            var ones = 0
            for bit in 0..<8 where row[(base + bit) * 4] > 127 {
                v |= 1 << UInt8(bit)
                ones += 1
            }
            let parityWhite = row[(base + 8) * 4] > 127
            return (v, parityWhite == (ones % 2 == 0))
        }
        guard let (lo, p0) = byte(0), let (hi, p1) = byte(1), let (check, p2) = byte(2) else { return (nil, "too narrow") }
        guard p0, p1, p2 else { return (nil, "a parity pixel is wrong in the framing") }
        let n = Int(lo) | Int(hi) << 8
        guard check == UInt8(truncatingIfNeeded: n + (n >> 8) + 0x3F) else { return (nil, "the framing's check byte is wrong") }
        var out = [UInt8]()
        out.reserveCapacity(n)
        for i in 0..<n {
            guard let (b, ok) = byte(3 + i) else { return (nil, "the length \(n) runs past the row") }
            guard ok else { return (nil, "byte \(i)'s parity pixel is wrong") }
            out.append(b)
        }
        guard let (sum, ok) = byte(3 + n), ok else { return (nil, "the sum byte is missing or its parity is wrong") }
        guard sum == UInt8(truncatingIfNeeded: out.reduce(0) { $0 + Int($1) }) else { return (nil, "the sum is wrong") }
        return (out, "")
    }

    /// [payload] as one RGBA row [width] pixels wide, black after it: 9 pixels a byte, bit 0 leftmost, white for a one,
    /// then a parity pixel, white when the byte has an even number of ones; framed as [length low] [length high]
    /// [low + high + 0x3F] payload [sum]. nil if it doesn't fit.
    public static func row(_ payload: [UInt8], width: Int) -> [UInt8]? {
        let n = payload.count
        guard width > 0, n <= width / pixelsPerByte - framing else { return nil }
        var out = [UInt8](repeating: 0, count: width * 4)
        for i in 0..<width { out[i * 4 + 3] = 255 }
        var framed = [UInt8(truncatingIfNeeded: n), UInt8(truncatingIfNeeded: n >> 8), UInt8(truncatingIfNeeded: n + (n >> 8) + 0x3F)]
        framed += payload
        framed.append(UInt8(truncatingIfNeeded: payload.reduce(0) { $0 + Int($1) }))
        func white(_ px: Int) { out[px * 4] = 255; out[px * 4 + 1] = 255; out[px * 4 + 2] = 255 }
        for (i, byte) in framed.enumerated() {
            var ones = 0
            for bit in 0..<8 where byte >> bit & 1 == 1 {
                white(i * pixelsPerByte + bit)
                ones += 1
            }
            if ones % 2 == 0 { white(i * pixelsPerByte + 8) }
        }
        return out
    }
}
