import Foundation

/// The XREAL control link, 169.254.2.1:52999, ported from Pocket XR for Steam Deck's control.py (itself rewritten
/// from Pocket XR's GlassesWire).
///
/// Frame: u16 type, u32 body length (both big endian), body. An RPC body is a u32 big endian id (top bit set on
/// requests) and a protobuf with the request in field 3 and the answer in field 4 (answer field 1 = result, 0 for done;
/// field 2 = the value; field 3 = a second value).
///
/// Only commands Pocket XR has proven on the Aura (or, for host render, xreal-spatial-desk on a 1S) are here, and `sendable` refuses anything else.
/// Never 10079 (EDID), never 10325 to 10328 (firmware update), never a guessed id. Build 39 adds two reads named by
/// XREAL's own Android library and not yet seen answered (diagonalInchesGet, diagonalRangeGet): empty requests only.
public enum ControlWire {
    public static let host = "169.254.2.1"
    public static let port: UInt16 = 52999

    public static let heartbeat = 10000
    public static let stereoGet = 10273, stereoSet = 10274 // 2D (0) / 3D side by side (1)
    public static let ultrawideGet = 10277, ultrawideSet = 10278
    public static let sizeRange = 10396, sizeGet = 10397, sizeSet = 10398
    public static let anchorGet = 10404, anchorSet = 10405 // Spatial Anchor
    public static let serialGet = 10025
    /// Build 29, read only: the glasses' factory calibration, a JSON of about 200 KB (FactoryCalibration). Pocket XR
    /// for Android reads it from the Aura and the One family (0.5.65) and xreal-spatial-desk from a 1S. Sent only
    /// while the head tracking stream reports (SettingsControl.readCalibrationIfDue).
    public static let calibrationGet = 10015
    public static let spaceModeGet = 10421 // 1 follow, 0 (left out) hover
    public static let spaceMode = 10284 // set { 1: mode }: 1 follow
    public static let spaceFollow = 1
    public static let recenter = 10279 // empty request: in Ultrawide the glasses bring their canvas in front
    /// Host render's scene mode (0x2829): { 1: 1 } on, an empty request off. From xreal-spatial-desk, proven on a 1S on
    /// firmware 2.1.0 (HostRender). It tells the glasses' system host render is on (their menu stops, their own recentre
    /// refuses); the frames' records switch the picture itself.
    public static let sceneMode = 10281
    /// The glasses' net log (0x2828): { 1: 1 } makes their modules connect to the phone on TCP 51989 and write their
    /// log (GlassesNetLog), an empty request stops it. From xreal-spatial-desk (hostrender.py), used there with host
    /// render on a 1S on firmware 2.1.0. Only turned on while host render runs, to see whether the records are read.
    public static let netLog = 10280
    /// The glasses' own picture distance (0x28A0), metres: read only, logged when host render starts, as a small picture of
    /// their own was seen to go with records not read (xreal-spatial-desk).
    public static let distanceGet = 10400
    /// The glasses' current display mode number (0x275E, "get current EDID"): read only, logged when the host render
    /// test starts, to see which mode the glasses are in (it decides their display rate under host render). Read by
    /// XREAL's own SDK and by Pocket XR for Android. Setting it (10079) stays refused.
    public static let displayModeGet = 10078
    /// Build 27, the host render test only. "Frame Rate Boost" as XREAL's Android library names the pair
    /// (GetDpFrameRateBoostEnable / SetDpFrameRateBoostEnable, read from that library by the user's own analysis; not
    /// seen in any capture). A Boolean: the read is an empty request, the set is field 1 = 1 or an empty request for
    /// off, as every other flag here. What it does on a One, if anything, is not known: on another model the name is
    /// a higher display rate bought with half the rows. The test reads it and sets it only as SettingsControl's
    /// TestStep.boost says.
    public static let boostGet = 10352, boostSet = 10353
    /// Build 39, read only: the glasses' virtual screen diagonal in inches, as their own menu shows it (146", 154"...),
    /// 0x28B9. XREAL's ControlGlasses Android library names it NRSpaceScreenGetDiagonalInches (read from that library by
    /// the user's own analysis; not seen in any capture). An empty request; the answer's field 2 is a float (fixed32).
    /// Read when a One family control link opens and during the field of view check, to find how the menu's size maps
    /// to the picture the glasses show (docs/FIELD-OF-VIEW.md). Build 40: answered on a 1S, and read every 3 s on a One
    /// family link, with sizeGet and distanceGet, for the Space's field of view (SettingsControl.keepPictureRead).
    /// Never sent with a value.
    public static let diagonalInchesGet = 10425
    /// Build 39, read only: the range the menu's diagonal can take, in inches, 0x28B8 (NRSpaceScreenGetDiagonalRangeInches
    /// in the same library). An empty request; the answer's field 2 is the smallest, field 3 the largest, both floats.
    /// Read when a One family control link opens. Never sent with a value.
    public static let diagonalRangeGet = 10424

    /// Build 42, the Eye video probe only (docs/EYE.md): the XREAL Eye's colour video started, 0x2781 (RgbCameraStart in
    /// XREAL's own names). An empty request: the glasses then send HEVC on TCP 52995 (EyeVideoParser) to the phone's
    /// connection there, which has to be open already, and the stream belongs to the control connection this went out on.
    /// From xreal-spatial-desk (tools/linux/eye_rgb.py, MIT), run there on a 1S on firmware 2.1.0. Approved by the user
    /// on 31 Dec 2026, as an empty request only (emptyOnly). Never after 10110 and 10112 (forbidden).
    public static let eyeVideoStart = 10113
    /// Build 42: the Eye's colour video stopped, 0x2782 (RgbCameraStop), from the same place, approved the same day, an
    /// empty request only. Sent whenever eyeVideoStart may have reached the glasses and its link is still open
    /// (SettingsControl.runEyeVideoStop).
    public static let eyeVideoStop = 10114

    public static let sendable: Set<Int> = [
        heartbeat, stereoGet, stereoSet, ultrawideGet, ultrawideSet, sizeRange, sizeGet, sizeSet,
        anchorGet, anchorSet, serialGet, recenter, spaceModeGet, spaceMode, sceneMode, netLog, distanceGet,
        displayModeGet, boostGet, boostSet, calibrationGet, diagonalInchesGet, diagonalRangeGet,
        eyeVideoStart, eyeVideoStop,
    ]
    /// Build 42: 10110 (0x277E, RgbCameraCreate) and 10112 (0x2780, InitSetImageResolution) too: the one after the other
    /// restarted a 1S on firmware 2.1.0 in xreal-spatial-desk. The Eye's video starts without them.
    public static let forbidden: Set<Int> = [10079, 10110, 10112, 10325, 10326, 10327, 10328]
    /// Build 42: sent as empty requests or not at all: rpc refuses them with a value.
    public static let emptyOnly: Set<Int> = [eyeVideoStart, eyeVideoStop]
    public static let sets: Set<Int> = [stereoSet, ultrawideSet, sizeSet, anchorSet, recenter, spaceMode, sceneMode, netLog, boostSet,
                                        eyeVideoStart, eyeVideoStop]

    public enum WireError: Error { case notSendable(Int) }

    // MARK: protobuf, just enough

    static func varint(_ value: UInt64) -> [UInt8] {
        var v = value
        var out = [UInt8]()
        repeat {
            let b = UInt8(v & 0x7F)
            v >>= 7
            out.append(v != 0 ? b | 0x80 : b)
        } while v != 0
        return out
    }

    /// Zero is left out, as proto3 and Pocket XR's ProtoWriter do: "off" is an empty request.
    public static func pbVarint(_ field: Int, _ v: Int) -> [UInt8] {
        v == 0 ? [] : varint(UInt64(field << 3)) + varint(UInt64(v))
    }

    public static func pbFloat(_ field: Int, _ f: Float) -> [UInt8] {
        let bits = f.bitPattern
        if bits == 0 { return [] }
        return varint(UInt64(field << 3 | 5)) + (0..<4).map { UInt8(truncatingIfNeeded: bits >> (8 * UInt32($0))) }
    }

    public static func pbMessage(_ field: Int, _ body: [UInt8]) -> [UInt8] {
        varint(UInt64(field << 3 | 2)) + varint(UInt64(body.count)) + body
    }

    /// A parsed protobuf value: a varint, a 32 bit float, a 64 bit double, or bytes.
    public enum PbValue: Equatable, Sendable {
        case int(Int), f32(Float), f64(Double), bytes([UInt8])

        public var number: Double? {
            switch self {
            case .int(let v): return Double(v)
            case .f32(let v): return Double(v)
            case .f64(let v): return v
            case .bytes: return nil
            }
        }
    }

    /// field -> values, or nil if malformed.
    public static func pbParse(_ b: [UInt8]) -> [Int: [PbValue]]? {
        var out = [Int: [PbValue]]()
        var i = 0
        func readVarint() -> UInt64? {
            var v: UInt64 = 0
            var shift: UInt64 = 0
            while i < b.count {
                let c = b[i]
                i += 1
                if shift < 64 { v |= UInt64(c & 0x7F) << shift }
                if c & 0x80 == 0 { return v }
                shift += 7
            }
            return nil
        }
        while i < b.count {
            guard let key = readVarint() else { return nil }
            let field = Int(key >> 3), wire = Int(key & 7)
            let value: PbValue
            switch wire {
            case 0:
                guard let v = readVarint() else { return nil }
                value = .int(Int(truncatingIfNeeded: v))
            case 5:
                guard i + 4 <= b.count else { return nil }
                value = .f32(Float(bitPattern: ImuFramer.u32le(b, i)))
                i += 4
            case 1:
                guard i + 8 <= b.count else { return nil }
                value = .f64(Double(bitPattern: ImuFramer.u64le(b, i)))
                i += 8
            case 2:
                guard let n = readVarint(), n <= UInt64(b.count - i) else { return nil }
                value = .bytes(Array(b[i..<i + Int(n)]))
                i += Int(n)
            default:
                return nil
            }
            out[field, default: []].append(value)
        }
        return out
    }

    // MARK: frames

    public static func header(_ type: Int, _ length: Int) -> [UInt8] {
        [UInt8(type >> 8 & 0xFF), UInt8(type & 0xFF),
         UInt8(length >> 24 & 0xFF), UInt8(length >> 16 & 0xFF), UInt8(length >> 8 & 0xFF), UInt8(length & 0xFF)]
    }

    /// The heartbeat request: kind 1, then the host's time in ns; 33 bytes little endian.
    public static func heartbeatFrame(_ t1Ns: UInt64) -> [UInt8] {
        var body = [UInt8](repeating: 0, count: 33)
        body[0] = 1
        for k in 0..<8 { body[1 + k] = UInt8(truncatingIfNeeded: t1Ns >> (8 * UInt64(k))) }
        return header(heartbeat, body.count) + body
    }

    /// The RPC id of request number [counter]: the top bit set for a request.
    public static func rpcId(_ counter: Int) -> UInt32 { UInt32((counter + 1) & 0x7FFF_FFFF) | 0x8000_0000 }

    public static func rpc(_ type: Int, _ id: UInt32, _ request: [UInt8] = []) throws -> [UInt8] {
        guard sendable.contains(type), !forbidden.contains(type) else { throw WireError.notSendable(type) }
        guard request.isEmpty || !emptyOnly.contains(type) else { throw WireError.notSendable(type) }
        let pb = pbMessage(3, request)
        let idBytes = [UInt8(id >> 24 & 0xFF), UInt8(id >> 16 & 0xFF), UInt8(id >> 8 & 0xFF), UInt8(id & 0xFF)]
        return header(type, 4 + pb.count) + idBytes + pb
    }

    public static func stereoSetFrame(_ id: UInt32, sbs: Bool) throws -> [UInt8] { try rpc(stereoSet, id, pbVarint(1, sbs ? 1 : 0)) }
    public static func ultrawideSetFrame(_ id: UInt32, on: Bool) throws -> [UInt8] { try rpc(ultrawideSet, id, pbVarint(1, on ? 1 : 0)) }
    public static func anchorSetFrame(_ id: UInt32, on: Bool) throws -> [UInt8] { try rpc(anchorSet, id, pbVarint(1, on ? 1 : 0)) }
    public static func boostSetFrame(_ id: UInt32, on: Bool) throws -> [UInt8] { try rpc(boostSet, id, pbVarint(1, on ? 1 : 0)) }
    public static func sizeSetFrame(_ id: UInt32, size: Float) throws -> [UInt8] { try rpc(sizeSet, id, pbFloat(1, size)) }
    public static func followFrame(_ id: UInt32) throws -> [UInt8] { try rpc(spaceMode, id, pbVarint(1, spaceFollow)) }
    /// Recentre in Ultrawide (10279, an empty request): the glasses bring their own canvas in front of the head.
    public static func recenterFrame(_ id: UInt32) throws -> [UInt8] { try rpc(recenter, id) }
    public static func sceneModeFrame(_ id: UInt32, on: Bool) throws -> [UInt8] { try rpc(sceneMode, id, pbVarint(1, on ? 1 : 0)) }
    public static func netLogFrame(_ id: UInt32, on: Bool) throws -> [UInt8] { try rpc(netLog, id, pbVarint(1, on ? 1 : 0)) }

    /// Build 42: the Eye's colour video on (10113) or off (10114), both empty requests.
    public static func eyeVideoFrame(_ id: UInt32, on: Bool) throws -> [UInt8] { try rpc(on ? eyeVideoStart : eyeVideoStop, id) }

    /// Any screen size outside this is not believed, whatever range the glasses answer (Pocket XR's
    /// SCREEN_SIZE_LOWEST and SCREEN_SIZE_HIGHEST).
    public static let screenSizeLowest = 0.5
    public static let screenSizeHighest = 1.5

    /// A screen size the glasses answered (10397's value, or 10396's largest in its second value), if it can be
    /// believed: a number inside [screenSizeLowest, screenSizeHighest].
    public static func believableSize(_ v: Double?) -> Double? {
        guard let v = v, v.isFinite, v >= screenSizeLowest, v <= screenSizeHighest else { return nil }
        return v
    }

    /// An answer from the glasses.
    public struct Answer: Equatable, Sendable {
        public var type: Int
        public var id: UInt32
        public var result: Int
        public var value: Double?
        public var value2: Double?
        public var text: String?
        /// Build 27: the answer had its response (field 4) and both it and the message around it parsed. False for an
        /// answer of some other shape, which otherwise reads as result 0 with no value, just as a plain "off" does.
        public var shaped = true

        /// The value as a whole flag: an empty answer is 0 (proto3 leaves zero out).
        public var flag: Int { value.map { $0.isFinite && abs($0) < 1e9 ? Int($0) : 0 } ?? 0 }
    }

    /// Splits the control stream into answers, skipping heartbeats and the glasses' own requests.
    public final class Framer {
        private var buf = [UInt8]()
        public init() {}

        public func feed(_ chunk: [UInt8]) -> [Answer] {
            buf.append(contentsOf: chunk)
            var out = [Answer]()
            var pos = 0
            while buf.count - pos >= 6 {
                let type = Int(buf[pos]) << 8 | Int(buf[pos + 1])
                let n = Int(ImuFramer.u32be(buf, pos + 2))
                if n > 1 << 20 { pos += 1; continue }
                if buf.count - pos < 6 + n { break }
                let body = Array(buf[(pos + 6)..<(pos + 6 + n)])
                pos += 6 + n
                guard type != heartbeat, n >= 4 else { continue }
                let id = ImuFramer.u32be(body, 0)
                guard id & 0x8000_0000 == 0 else { continue } // answers have the top bit clear
                let outer = pbParse(Array(body[4...]))
                let fields = outer ?? [:]
                var resp = [Int: [PbValue]]()
                var shaped = false
                if case .bytes(let r)? = fields[4]?.last {
                    let inner = pbParse(r)
                    resp = inner ?? [:]
                    shaped = outer != nil && inner != nil
                }
                var result = 0
                if case .int(let r)? = resp[1]?.last { result = r }
                var text: String?
                if case .bytes(let t)? = resp[2]?.last { text = String(decoding: t, as: UTF8.self) }
                out.append(Answer(type: type, id: id, result: result, value: resp[2]?.last?.number,
                                  value2: resp[3]?.last?.number, text: text, shaped: shaped))
            }
            buf.removeFirst(pos)
            return out
        }
    }
}
