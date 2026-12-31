import Foundation

/// Build 29: the glasses' own factory calibration, the JSON they answer control request 10015 with (about 200 KB:
/// the IMU's and the displays' calibration, the cameras'). Pocket XR for Android reads it from the Aura and the One
/// family (0.5.65, FactoryCalibration.kt; since 1.6.40 only once the head tracking stream reports, and not again
/// while a copy is saved) and xreal-spatial-desk from a 1S (xreal.py, calibration); the keys named here are the
/// ones those two read.
///
/// What is taken from it:
/// - [gyroMatrix]: `IMU.device_1.imu_intrinsics.gyro_calib_mat`, 3x3 row-major, which Android applies to the raw
///   gyro. Its off-diagonal terms are the gyro's axes against each other: build 28 measured a degree or two of that
///   kind after quick turns.
/// - [displayLeft], [displayRight]: `display.target_q_left_display` and `target_q_right_display`, the displays'
///   orientation in the IMU's frame (when `display.target_type` is "IMU"), as given: x, y, z, w. Logged only: what
///   the glasses' warp does with them under host render is not known.
/// - [displayFx]: build 39, the mean of `display.k_left_display[0]` and `k_right_display[0]` (the displays' focal
///   length across, pixels; one alone if only one is there), for the field of view check's model of the glasses' own
///   picture (GlassesOptics.monitorQuad). Nothing the app draws depends on it.
/// - [accelBias]: build 43, `IMU.device_1.accel_bias` (or, if not there, `IMU.device_1.imu_intrinsics.accel_bias`), the
///   accelerometer's offset, m/s2, as given. Not applied to anything: only what the accelerometer check compares its
///   own measurement with (AccelCheck, docs/CALIBRATION.md).
/// - [lines]: the IMU's and the displays' small values as they are, for the log, so a report shows what else there
///   is (an accelerometer matrix, offsets). The serial is left out. Build 42: the XREAL Eye's cameras too, when on.
public struct FactoryCalibration: Equatable, Sendable {
    public var gyroMatrix: [Double]?
    public var displayLeft: [Double]?
    public var displayRight: [Double]?
    public var targetType: String?
    public var lines: [String]
    /// Build 39: the displays' focal length across, pixels (see the type's comment); nil when not given or not believable.
    public var displayFx: Double? = nil
    /// Build 43: the accelerometer's offset, x, y, z, m/s2 (see the type's comment); nil when not given or not believable.
    /// Not in [hasParts], which decides whether a calibration is kept: that stays as it was.
    public var accelBias: [Double]? = nil

    /// Whether it has anything this app can use: a gyro matrix or a display's orientation.
    public var hasParts: Bool { gyroMatrix != nil || displayLeft != nil || displayRight != nil }

    /// The longest a log line of [lines] is, characters.
    static let lineLength = 900
    /// A list of numbers is written out up to this many; a longer one is only counted.
    static let numbersShown = 16

    /// The calibration in [json]; nil when it is not a JSON object.
    public static func parse(_ json: Data) -> FactoryCalibration? {
        guard let root = (try? JSONSerialization.jsonObject(with: json, options: [])) as? [String: Any] else { return nil }
        let imu: [String: Any]? = (root["IMU"] as? [String: Any])?["device_1"] as? [String: Any]
        let display: [String: Any]? = root["display"] as? [String: Any]
        let matrix: [Double]? = numbers((imu?["imu_intrinsics"] as? [String: Any])?["gyro_calib_mat"])
        let left: [Double]? = unit(numbers(display?["target_q_left_display"]))
        let right: [Double]? = unit(numbers(display?["target_q_right_display"]))
        let type: String? = display?["target_type"] as? String
        let fxLeft: Double? = focal(display?["k_left_display"])
        let fxRight: Double? = focal(display?["k_right_display"])
        let fxs: [Double] = [fxLeft, fxRight].compactMap { $0 }
        let fx: Double? = fxs.isEmpty ? nil : fxs.reduce(0, +) / Double(fxs.count)

        var lines = [String]()
        let version: String = (root["glasses_version"] as? NSNumber).map { "\($0)" } ?? "?"
        let modified: String = (root["last_modified_time"] as? String).map { String($0.prefix(40)) } ?? "no date"
        lines.append("\(json.count) bytes of JSON, version \(version), \(modified); top level: \(root.keys.sorted().joined(separator: ", "))")
        if let imu {
            lines += wrapped("IMU.device_1: ", items(imu, prefix: "", depth: 2))
        } else {
            lines.append("no IMU.device_1")
        }
        if let display {
            lines += wrapped("display: ", items(display, prefix: "", depth: 1))
        } else {
            lines.append("no display")
        }
        // Build 42: with the XREAL Eye clipped on, its cameras' calibration too (the colour camera, and the grey tracking
        // camera with its pose in the IMU's frame), logged only (docs/EYE.md).
        for camera in ["RGB_camera", "SLAM_camera"] {
            if let part = root[camera] as? [String: Any], let device = part["device_1"] as? [String: Any] {
                lines += wrapped("\(camera).device_1: ", items(device, prefix: "", depth: 2, textOnlyFor: ["camera_model"]))
            } else {
                lines.append("no \(camera).device_1" + (root[camera] == nil ? " (there with the XREAL Eye clipped on)" : ""))
            }
        }
        if let m = matrix, m.count == 9 {
            lines.append(matrixLine(m))
        } else {
            lines.append("no gyro matrix (IMU.device_1.imu_intrinsics.gyro_calib_mat)")
        }
        let relative: String = type.map { "relative to \($0)" } ?? "no target_type"
        if let l = left { lines.append("left display in the IMU's frame (\(relative)): " + turnLine(l)) }
        if let r = right { lines.append("right display in the IMU's frame (\(relative)): " + turnLine(r)) }
        if let l = left, let r = right {
            var dot: Double = 0
            for i in 0..<4 { dot += l[i] * r[i] }
            let apart: Double = 2 * acos(min(1, abs(dot))) * 180 / .pi
            lines.append(String(format: "the two displays are %.2f deg apart", apart))
        }
        if left == nil && right == nil { lines.append("no display orientation (display.target_q_left_display, target_q_right_display)") }
        if let fx {
            func show(_ v: Double?) -> String { v.map { String(format: "%.2f", $0) } ?? "not given" }
            lines.append("the displays' fx (k_left_display[0], k_right_display[0]): \(show(fxLeft)), \(show(fxRight)); "
                         + String(format: "%.2f used by the field of view check", fx))
        }
        return FactoryCalibration(gyroMatrix: matrix.flatMap { $0.count == 9 ? $0 : nil }, displayLeft: left, displayRight: right,
                                  targetType: type, lines: lines, displayFx: fx,
                                  accelBias: offset(imu?["accel_bias"]) ?? offset((imu?["imu_intrinsics"] as? [String: Any])?["accel_bias"]))
    }

    /// An accelerometer offset this large or larger on an axis isn't believed, m/s2 (a tenth of gravity: 6 degrees).
    static let accelBiasMax = 1.0

    /// Three believable numbers, else nil.
    static func offset(_ v: Any?) -> [Double]? {
        guard let b = numbers(v), b.count == 3, b.allSatisfy({ abs($0) < accelBiasMax }) else { return nil }
        return b
    }

    /// The believable range of a display's fx, pixels (a 1S's are about 2484 on 1920 x 1200).
    static let fxRange = 500.0...20000.0

    /// The first number of a display's intrinsics list (`k_left_display`: fx, fy, cx, cy), if believable.
    static func focal(_ v: Any?) -> Double? {
        guard let k = numbers(v), let fx = k.first, fxRange.contains(fx) else { return nil }
        return fx
    }

    /// The calibration in an answer to 10015: the JSON is the response's field 2, which the framer hands on as text.
    public static func parse(text: String?) -> FactoryCalibration? {
        guard let text, !text.isEmpty else { return nil }
        return parse(Data(text.utf8))
    }

    /// A JSON list of numbers, nil if it is anything else.
    static func numbers(_ v: Any?) -> [Double]? {
        guard let list = v as? [Any], !list.isEmpty else { return nil }
        var out = [Double]()
        for e in list {
            guard !(e is String), let n = e as? NSNumber, n.doubleValue.isFinite else { return nil }
            out.append(n.doubleValue)
        }
        return out
    }

    /// Four numbers as a unit quaternion (x, y, z, w), nil unless they are four of a length near 1.
    static func unit(_ q: [Double]?) -> [Double]? {
        guard let q, q.count == 4 else { return nil }
        var sum: Double = 0
        for v in q { sum += v * v }
        let n: Double = sum.squareRoot()
        guard n > 0.5, n < 1.5 else { return nil }
        return q.map { $0 / n }
    }

    /// The gyro matrix's rows, and what its terms say: each axis's scale, and each axis's reading of the other two as
    /// an angle (a term of 0.0175 is one degree of one axis leaning into the other).
    static func matrixLine(_ m: [Double]) -> String {
        func row(_ i: Int) -> String { String(format: "[%.5f %.5f %.5f]", m[i], m[i + 1], m[i + 2]) }
        let rows: String = row(0) + " " + row(3) + " " + row(6)
        func percent(_ i: Int) -> Double { (m[i] - 1) * 100 }
        let scale: String = String(format: "scale x %+.2f %%, y %+.2f %%, z %+.2f %%", percent(0), percent(4), percent(8))
        func deg(_ i: Int) -> Double { m[i] * 180 / Double.pi }
        let cross: String = String(format: "x reads %+.2f deg of y and %+.2f of z, y reads %+.2f of x and %+.2f of z, z reads %+.2f of x and %+.2f of y",
                                   deg(1), deg(2), deg(3), deg(5), deg(6), deg(7))
        let usable: String = HeadFusion.usableGyroMatrix(m) ? "usable (every term within 0.05 of the identity)" : "NOT usable (a term is more than 0.05 from the identity)"
        return "gyro matrix (raw axes, row-major) \(rows): \(scale); \(cross); \(usable)"
    }

    /// A unit quaternion (x, y, z, w) as given, and the turn it is: its angle, and that angle about each of the
    /// frame's axes (the rotation vector), degrees. Read the other way round (JPL for Hamilton) the three change sign.
    static func turnLine(_ q: [Double]) -> String {
        let s: Double = q[3] < 0 ? -1 : 1
        let x: Double = q[0] * s
        let y: Double = q[1] * s
        let z: Double = q[2] * s
        let sinHalf: Double = (x * x + y * y + z * z).squareRoot()
        let angleDeg: Double = 2 * atan2(sinHalf, abs(q[3])) * 180 / Double.pi
        // The rotation vector: the axis times the angle. No turn, no axis.
        let k: Double = sinHalf > 1e-9 ? angleDeg / sinHalf : 0
        let ax: Double = x * k
        let ay: Double = y * k
        let az: Double = z * k
        return String(format: "x %.5f y %.5f z %.5f w %.5f, a turn of %.2f deg: %+.2f about x, %+.2f about y, %+.2f about z",
                      q[0], q[1], q[2], q[3], angleDeg, ax, ay, az)
    }

    /// [d]'s values as "key = value", keys in order: numbers and short lists of numbers written out, text cut short,
    /// anything larger only counted. Objects are gone into [depth] levels, their keys prefixed. A serial is left out.
    /// Build 42, review: with [textOnlyFor], text is written only for those keys (lower case) and otherwise left out:
    /// the Eye's sections are new, and a camera's id or module number could sit under a key the filter doesn't know.
    static func items(_ d: [String: Any], prefix: String, depth: Int, textOnlyFor: Set<String>? = nil) -> [String] {
        var out = [String]()
        for key in d.keys.sorted() {
            let name: String = prefix + key
            let lower: String = key.lowercased()
            // Anything that may name this pair of glasses: a serial, an id, a code, an address.
            if lower.hasSuffix("sn") || lower.contains("serial") || lower == "id" || lower.hasSuffix("_id") || lower.contains("uuid")
                || lower.contains("code") || lower.contains("mac") || lower.contains("addr") {
                out.append("\(name) = (left out)")
                continue
            }
            guard let v = d[key] else { continue }
            if let text = v as? String {
                if let textOnlyFor, !textOnlyFor.contains(lower) {
                    out.append("\(name) = (text left out)")
                    continue
                }
                out.append("\(name) = \"\(text.prefix(40))\"")
            } else if let n = v as? NSNumber {
                out.append("\(name) = \(short(n.doubleValue))")
            } else if let list = v as? [Any] {
                if let nums = numbers(list), nums.count <= numbersShown {
                    out.append("\(name) = [" + nums.map { short($0) }.joined(separator: ", ") + "]")
                } else if let first = list.first as? [String: Any] {
                    out.append("\(name) = (\(list.count) entries, each with \(first.keys.sorted().joined(separator: ", ")))")
                } else {
                    out.append("\(name) = (\(list.count) entries)")
                }
            } else if let inner = v as? [String: Any] {
                if depth > 1 {
                    out += items(inner, prefix: name + ".", depth: depth - 1, textOnlyFor: textOnlyFor)
                } else {
                    out.append("\(name) = {\(inner.keys.sorted().prefix(12).joined(separator: ", "))\(inner.count > 12 ? ", ..." : "")}")
                }
            } else {
                out.append("\(name) = (other)")
            }
        }
        return out
    }

    static func short(_ v: Double) -> String { String(format: "%.6g", v) }

    /// [items] joined with "; " into lines of at most lineLength characters, each starting with [head].
    static func wrapped(_ head: String, _ items: [String]) -> [String] {
        var out = [String]()
        var line: String = head
        var empty = true
        for item in items {
            let piece: String = String(item.prefix(lineLength - head.count))
            if !empty && line.count + 2 + piece.count > lineLength {
                out.append(line)
                line = head
                empty = true
            }
            line += (empty ? "" : "; ") + piece
            empty = false
        }
        if !empty { out.append(line) }
        return out
    }
}
