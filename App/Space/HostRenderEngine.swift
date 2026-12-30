import PocketXRCore
import QuartzCore
import UIKit

/// Host render's engine (build 34), shared by the host render test (HostRenderTest) and "Glasses hold the Space"
/// (HostRenderLive), which never run together: whichever has claimed it owns the record on the glasses' picture, the
/// head's pose stream (HostRenderLink) and the pose timing in force. Moved out of the test unchanged, so the live mode
/// runs exactly what the test proved:
///
///   - the record: the fixed one (no turn, frame 1) at x = 0 and x = 1920 of the top two rows; with frames drawn per
///     frame, each frame's details over the network (frame info before the frame) and the small record in the left
///     eye's top rows, the fixed record back for any frame whose details can't go out;
///   - the poses: started with the options in force, the tilt held in a turn and levelled gently as they ask, then
///     waited for at the glasses, and glasses mode LSR (205) sent again once they arrive;
///   - the end, in the test's order: the fixed record back with frames straight ahead, scene mode 0 (10281 empty), then
///     the record off and the poses stopped;
///   - the background task that gives the end its time when the app goes to the background.
///
/// The test adds its time limit, the glasses' own log, its options and its diagnostics (onFrame, onRecord) on top.
@MainActor
final class HostRenderEngine {
    static let shared = HostRenderEngine()

    enum Owner { case test, live }

    /// Who has the engine now; nil when free.
    private(set) var owner: Owner?
    /// The pose timing in force (PoseTiming): the test's options, or PoseTiming.Options.proven for the live mode;
    /// read each frame by the Space's drawing while the record is drawn.
    private(set) var options = PoseTiming.Options.baseline
    /// The control link number (SettingsControl.State.linksOpened) the run is on: a step for it never goes out on another.
    var links = 0

    /// The record is on the glasses' picture: the Space is drawn with the record's field of view, from straight ahead (the
    /// fixed record) or, with frames drawn per frame, from the head with each frame's details over the network.
    private(set) var recordsDrawn = false
    /// The head's pose stream is running (started by startPoses, until stopPoses).
    private(set) var streaming = false
    /// The poses were started in this run (stays true after they stop, for the end's scene mode 0).
    private(set) var posesStarted = false
    /// The end has begun: every frame takes the fixed record from now on, drawn straight ahead.
    private(set) var ending = false

    /// The test's diagnostics: each frame, the newest head sample and the time (host seconds), before its details go.
    var onFrame: ((HeadSample, Double) -> Void)?
    /// The test's diagnostics: each record put in the picture.
    struct RecordPut {
        let frame: UInt64
        let bytes: [UInt8]
        let image: CGImage?
        let poseNs: UInt64
        let mode: String
    }
    var onRecord: ((RecordPut) -> Void)?

    /// The Space is to be drawn per frame (PoseTiming.Options.perFrame) while the record is up: SpaceController then
    /// draws from the head and placeRecords sends each frame's details.
    /// Only while frame details are going out ([infoUp]) and not while the run ends: any other frame takes the fixed
    /// record (no turn), so it must be drawn straight ahead. The one frame whose send fails is already drawn turned.
    var drawsPerFrame: Bool { recordsDrawn && options.perFrame && !ending && infoUp }
    /// The last frame's details went out over the network. False before the pose connection is up and through an
    /// outage: frames are then drawn straight ahead with the fixed record, and each still tries its frame info.
    private var infoUp = false
    /// Times this run frame details stopped going out (the log names the first five).
    private(set) var infoOutages = 0
    /// The frames' number, counting up from 1 each run.
    private var frameNumber: UInt64 = 0
    /// What the layers show now: the fixed record, or the small record with frame info sent.
    private enum Shown { case fixed, network }
    private var shown = Shown.fixed
    private var fixedImage: CGImage?
    private var fixedRecord = [UInt8]()
    private var blankImage: CGImage?
    private var infoFailSaid = false
    private var networkSaid = false
    /// The glasses' clock minus the host's, taken at the run's first frame info.
    private var clockOffset: Int64?
    private var layers = [CALayer]()
    private var layerWindow: UIWindow?
    private var background = UIBackgroundTaskIdentifier.invalid

    private init() {}

    private var logName: String { owner == .live ? "host render" : "host render test" }

    /// Takes the engine for [o] with pose timing [options]; false if the other has it.
    func claim(_ o: Owner, options: PoseTiming.Options) -> Bool {
        guard owner == nil else { return false }
        owner = o
        self.options = options
        links = 0
        ending = false
        posesStarted = false
        infoOutages = 0
        return true
    }

    /// Gives the engine back, once the end has run (stopPoses and removeRecords).
    func release() {
        owner = nil
        options = .baseline
        ending = false
        onFrame = nil
        onRecord = nil
    }

    /// The pose timing, changed live (the test's controls): applied to the pose stream and the head tracking at once if
    /// it runs, else when it starts.
    func setOptions(_ o: PoseTiming.Options) {
        options = o
        guard streaming else { return }
        HostRenderLink.shared.setOptions(o)
        Probe.shared.setTiltHold(rateDegS: o.holdTilt ? PoseTiming.tiltHoldDegS : 0)
        Probe.shared.setGentlePull(o.gentleTilt)
    }

    // MARK: The poses

    /// Starts the head's pose stream with the options in force, and the head tracking's tilt hold and gentle pull as
    /// they ask (both on in every mode since build 38; the test's pickers may turn them off for its run).
    func startPoses() {
        HostRenderLink.shared.setOptions(options)
        Probe.shared.setTiltHold(rateDegS: options.holdTilt ? PoseTiming.tiltHoldDegS : 0)
        Probe.shared.setGentlePull(options.gentleTilt)
        streaming = true
        posesStarted = true
        HostRenderLink.shared.start()
        _ = HostRenderLink.shared.takeStats()
        _ = HostRenderLink.shared.takeTiming()
        _ = HostRenderLink.shared.takeFrameInfoStats()
    }

    /// Waits for the poses to reach the glasses: HostRenderTestPlan.recordsBeforeSceneS, and 3 s more while the
    /// connection may still be dialling. [wait] waits so long, false if the run is stopping. True when they arrive,
    /// false when they don't, nil when the run stopped while waiting.
    func waitForPoses(_ wait: (Double) async -> Bool) async -> Bool? {
        guard await wait(HostRenderTestPlan.recordsBeforeSceneS) else { return nil }
        if !HostRenderLink.shared.fed {
            guard await wait(3) else { return nil }
        }
        return HostRenderLink.shared.fed
    }

    /// Glasses mode LSR (205) again on the poses' connection, as xreal-spatial-desk's hostrender.py sends it once host
    /// render goes on (the connection sent one when it opened). False if not sent.
    func sendLateWarpAgain() -> Bool { HostRenderLink.shared.sendLateWarp() }

    /// The pose stream stopped now, the end still to come: the glasses' screen went away (no frame can carry its
    /// details now) or the record left it.
    func stopPosesNow() {
        HostRenderLink.shared.stop()
        GlassesControl.shared.setTestRecordShown(false)
    }

    /// The pose stream stopped and put back as it always was, and the head tracking's tilt as every mode has it
    /// (build 38: held in a quick turn and levelled gently, as while host render runs).
    func stopPoses() {
        HostRenderLink.shared.stop()
        HostRenderLink.shared.setOptions(.baseline)
        Probe.shared.restoreNormalTilt()
        streaming = false
    }

    // MARK: The end

    /// The first half of the end, as the test has always ended: every frame from now takes the fixed record, drawn
    /// straight ahead; a step still queued sends nothing (endTest); then, with the record still drawn, scene mode 0, as
    /// xreal-spatial-desk leaves host render (upstream Android stopped its records first, then sent scene mode 0; its
    /// version never held on a 1S, so not followed here). The settings thread sends it only if scene mode 1 may have been
    /// taken or the poses alone ran host render on control link number [posesOnLink], and that step ends the hold on the
    /// other settings jobs. Its answer, or nil with none in 30 s.
    func leave(posesOnLink: Int?) async -> SettingsControl.TestAnswer? {
        ending = true
        GlassesControl.shared.endTest()
        // The fixed record back on screen (the next frames) before scene mode 0, as host render has always been left.
        try? await Task.sleep(nanoseconds: 100_000_000)
        return await GlassesControl.shared.testStep(.sceneOff(tries: HostRenderTestPlan.sceneOffTries, posesOnLink: posesOnLink),
                                                    timeoutS: 30)
    }

    /// The whole end for the live mode: leave, then the record off and the poses stopped. Scene mode 0's answer.
    func end() async -> SettingsControl.TestAnswer? {
        let off = await leave(posesOnLink: posesStarted ? links : nil)
        removeRecords()
        stopPoses()
        return off
    }

    /// The end of a run that stopped as it started, with nothing drawn or streamed (the live mode): the same scene mode 0
    /// step, which ends a hold its start may have begun and sends scene mode 0 only if scene mode 1 may be on, queued
    /// but not waited for, so a stop with the control link down doesn't wait out its 30 s.
    func endUnwaited() {
        ending = true
        GlassesControl.shared.endTest()
        GlassesControl.shared.queueStep(.sceneOff(tries: HostRenderTestPlan.sceneOffTries, posesOnLink: nil))
        removeRecords()
        stopPoses()
    }

    // MARK: The background

    /// Time to send scene mode 0 before iOS suspends the app.
    func beginBackground(_ name: String) {
        guard background == .invalid else { return }
        background = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated { self?.endBackground() }
        }
    }

    func endBackground() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
    }

    // MARK: Whether it can go on

    /// Why the run can't go on, for what the screen and the control link say, or nil: the screen still 3840x1080 in the
    /// window the record went on, and the same control link (links) open.
    func problem() -> String? {
        guard let screen = GlassesSceneDelegate.screen, let window = GlassesSceneDelegate.glassesWindow else {
            GlassesControl.shared.setTestRecordShown(false)
            return "the glasses' screen went away"
        }
        let size = screen.currentMode?.size ?? .zero
        if !HostRenderTestPlan.isSideBySide(width: Int(size.width), height: Int(size.height)) {
            GlassesControl.shared.setTestRecordShown(false)
            return "the glasses' screen changed to \(Int(size.width))x\(Int(size.height))"
        }
        if let w = layerWindow, w !== window {
            GlassesControl.shared.setTestRecordShown(false)
            return "the glasses' window was made again (the screen re-plugged)"
        }
        if !GlassesControl.shared.linked { return "the control link closed" }
        if GlassesControl.shared.state.linksOpened != links { return "a new control link opened (the old one closed)" }
        return nil
    }

    // MARK: The record

    /// The fixed record, a copy at x = 0 of each eye's half over the top two rows of the glasses' window, pixel for pixel:
    /// one image pixel per screen pixel across, nearest filtering, opaque, black and white only, on the window's own
    /// layer (none of the Space's transforms), over everything.
    func drawRecords() -> Bool {
        guard let screen = GlassesSceneDelegate.screen, let window = GlassesSceneDelegate.glassesWindow, let mode = screen.currentMode else { return false }
        let record = HostRenderTestPlan.record()
        let t = HostRenderTestPlan.tangents(eyeWidth: HostRenderTestPlan.pictureWidth / 2, eyeHeight: HostRenderTestPlan.pictureHeight)
        guard let row = HostRenderTestPlan.eyeRow(record), let image = Self.image(row, width: HostRenderTestPlan.pictureWidth / 2) else {
            AppLog.line("\(logName): the \(record.count) byte record doesn't fit a \(HostRenderTestPlan.pictureWidth / 2) pixel row")
            return false
        }
        // Points to pixels: the screen's mode against the window's width.
        let pxPerPt = mode.size.width / max(window.bounds.width, 1)
        let rects = HostRenderTestPlan.rects()
        let whole = pxPerPt == pxPerPt.rounded() ? "" : "; not a whole number of pixels a point, so the record may not be pixel exact"
        if owner == .test {
            let used = HostRenderTestPlan.usedPixels(record)
            let first = HostRenderTestPlan.hex(record)
            AppLog.line("host render test: the record: \(record.count) bytes (\(used) pixels of each copy, black after), buffer mode 1, "
                        + "eyes 0 and 1, GUID named (3DoF), no turn, tangents ±\(t.x) x ±\(t.y), plane 100 km, frame 1; first bytes \(first)")
            let places = rects.map { $0.description }.joined(separator: " and ")
            AppLog.line("host render test: copies at \(places) (pixels), \(pxPerPt) pixels a point, "
                        + "window \(Int(window.bounds.width))x\(Int(window.bounds.height)) pt\(whole)")
        } else if !whole.isEmpty {
            AppLog.line("host render: the glasses' window is \(Int(window.bounds.width)) pt wide for \(Int(mode.size.width)) pixels\(whole)")
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for r in rects {
            let l = CALayer()
            l.contents = image
            l.contentsScale = pxPerPt
            l.contentsGravity = .resize
            l.magnificationFilter = .nearest
            l.minificationFilter = .nearest
            l.isOpaque = true
            l.allowsEdgeAntialiasing = false
            l.edgeAntialiasingMask = []
            l.anchorPoint = .zero
            l.zPosition = 200_000
            l.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
            l.frame = CGRect(x: CGFloat(r.x) / pxPerPt, y: CGFloat(r.y) / pxPerPt,
                             width: CGFloat(r.width) / pxPerPt, height: CGFloat(r.height) / pxPerPt)
            window.layer.addSublayer(l)
            layers.append(l)
        }
        CATransaction.commit()
        layerWindow = window
        fixedImage = image
        fixedRecord = record
        shown = .fixed
        frameNumber = 0
        infoFailSaid = false
        infoUp = false
        infoOutages = 0
        networkSaid = false
        clockOffset = nil
        recordsDrawn = true
        GlassesControl.shared.setTestRecordShown(true)
        return true
    }

    /// Each frame, inside the Space's drawing transaction: [head] the pose the frame was just drawn from (nil: drawn
    /// straight ahead, or flat: no turn) and [target] the host time it was predicted for. The frame's details go over
    /// the network; the fixed record is put back when they can't.
    func placeRecords(head: Quat?, target: Double) {
        guard recordsDrawn, layers.count == 2 else { return }
        if let onFrame, let s = HostRenderLink.shared.newestSample { onFrame(s, ProcessInfo.processInfo.systemUptime) }
        // Network only (build 22): frame info before each frame and the small record in the left eye's rows. A frame
        // whose frame info can't go out (before the pose stream is up, the run ending, a send that failed) gets the
        // fixed record, no turn; never a full record that changes per frame.
        if !ending, sendFrameDetails(head: head, target: target) {
            infoUp = true
            return
        }
        infoUp = false
        guard shown == .network else { return }
        if ending {
            showFixed("\(owner == .live ? "ending" : "the test ending"): the fixed record back, frames straight ahead")
        } else {
            infoOutages += 1
            showFixed(infoOutages <= 5 ? "frame details not sent (time \(infoOutages) this run): the fixed record and frames straight "
                + "ahead until they go again" : nil)
        }
    }

    /// Frame details over the network (PoseTiming.Options.frameInfo): frame info sent first, then this frame's small
    /// record (its number) drawn at the top left of the left eye and the right eye's rows black. False when frame info
    /// couldn't be sent (or the small record not drawn): the caller then shows the fixed record for this frame, so no
    /// frame names details the glasses never got.
    private func sendFrameDetails(head: Quat?, target: Double) -> Bool {
        // Not before the pose stream (and its connection) is up: those first frames take the fixed record.
        // Nor from a stale head sample (the sensor stream stalled): turned and straight-ahead frames then fail alike,
        // so they don't alternate (a turned frame's time can't be mapped from a sample 1 s old, a straight one's could).
        guard streaming, let s = HostRenderLink.shared.newestSample, s.deviceNs != 0,
              ProcessInfo.processInfo.systemUptime - s.hostTime < 0.5 else { return false }
        let q = head ?? .identity
        // Drawn per frame: the time the pose was predicted for; straight ahead (no turn): the newest sensor time.
        let poseNs = head == nil ? s.deviceNs : HostRenderTestPlan.deviceNs(atHost: target, sampleHost: s.hostTime, sampleDeviceNs: s.deviceNs)
        guard poseNs != 0 else { return false }
        let hostPoseS = head == nil ? s.hostTime : target
        // Never frame 1 over the network: the fixed full record the glasses read until now is frame 1.
        if frameNumber < 1 { frameNumber = 1 }
        let frame = nextFrame()
        let simple = HostRender.simpleRecord(frame: frame, timeNs: poseNs)
        let width = HostRenderTestPlan.pictureWidth / 2
        guard let row = HostRenderTestPlan.eyeRow(simple), let image = Self.image(row, width: width),
              let black = blankImage ?? Self.image(Self.blackRow(width), width: width) else { return false }
        blankImage = black
        let t = HostRenderTestPlan.tangents(eyeWidth: width, eyeHeight: HostRenderTestPlan.pictureHeight)
        // The clock offset once per run (RealWarp's is constant through a session).
        let offset = clockOffset ?? (Int64(bitPattern: s.deviceNs) &- Int64(s.hostTime * 1e9))
        clockOffset = offset
        let info = HostRender.frameInfo(q, tanX: t.x, tanY: t.y, frame: frame, poseNs: poseNs,
                                        poseHostNs: UInt64(max(0, hostPoseS * 1e9)), dataNs: s.deviceNs, clockOffsetNs: offset)
        guard HostRenderLink.shared.sendFrameInfo(info) else {
            if !infoFailSaid {
                infoFailSaid = true
                AppLog.line("\(logName): frame info for frame \(frame) not sent; that frame gets the fixed record, no turn, though it may be drawn turned (said once)")
            }
            return false
        }
        layers[0].contents = image
        layers[1].contents = black
        onRecord?(RecordPut(frame: frame, bytes: simple, image: image, poseNs: poseNs, mode: "small, the pose in frame info"))
        if shown != .network, !networkSaid {
            networkSaid = true
            AppLog.line("\(logName): frame details over the network: frame info (\(info.count) bytes) before each frame, "
                        + "a \(simple.count) byte record in the picture (\(HostRenderTestPlan.usedPixels(simple)) pixels of "
                        + "the left eye's top rows); frame \(frame), \(head == nil ? "drawn straight ahead" : "drawn per frame"), pose time \(poseNs) ns, "
                        + "clock offset \(offset) ns")
        }
        shown = .network
        return true
    }

    /// The next frame number, counting up from 1 each run (0 skipped).
    private func nextFrame() -> UInt64 {
        frameNumber &+= 1
        if frameNumber == 0 { frameNumber = 1 }
        return frameNumber
    }

    /// The fixed record back on both layers, if anything else is shown; [why] logged if given.
    private func showFixed(_ why: String?) {
        guard shown != .fixed, let image = fixedImage else { return }
        for l in layers { l.contents = image }
        shown = .fixed
        onRecord?(RecordPut(frame: HostRenderTestPlan.frame, bytes: fixedRecord, image: nil, poseNs: 0, mode: "the fixed record"))
        if let why { AppLog.line("\(logName): \(why)") }
    }

    /// A black opaque row [width] pixels wide (no record: the right eye's rows while frame info is sent).
    private static func blackRow(_ width: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: width * 4)
        for i in 0..<width { out[i * 4 + 3] = 255 }
        return out
    }

    /// The record off the glasses' picture: the next frames are ordinary pictures.
    func removeRecords() {
        GlassesControl.shared.setTestRecordShown(false)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for l in layers { l.removeFromSuperlayer() }
        CATransaction.commit()
        layers.removeAll()
        layerWindow = nil
        fixedImage = nil
        shown = .fixed
        infoUp = false
        recordsDrawn = false
    }

    /// One row of RGBA pixels as an image one pixel tall; the layer stretches it over both rows.
    static func image(_ rgba: [UInt8], width: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(rgba) as CFData) else { return nil }
        return CGImage(width: width, height: 1, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
