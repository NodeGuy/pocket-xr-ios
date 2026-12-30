import Foundation

/// "Glasses hold the Space" (build 34): host render as a mode of the app, always on while the switch is, with the recipe
/// the host render test proved (PoseTiming.Options.proven; docs/HOST-RENDER.md's summary). The app's HostRenderLive
/// runs it, with the engine it shares with the test (HostRenderEngine).
///
/// It runs whenever all of these hold, starts by itself when they come to, stops cleanly when any goes, and starts again
/// when they are back, with no time limit: the switch on; glasses of the One family with their control link open and
/// their head tracking stream up; their screen connected at 3840x1080 side by side (not Ultrawide, also 3840x1080 but
/// one canvas); the Space head tracked in the room (head tracking on, not Smooth Follow, Desktop, Steady or PC VR);
/// the app in front; the host render test not running (build 39: nor the field of view check). Build 35: no wait for the control link's age (the test's 30 s,
/// Android's guard against scene mode 1 reaching glasses up under 30 s, which reset an Aura once; this never sends scene
/// mode 1).
///
/// Pure: the conditions, why it doesn't run now, and the line the phone shows under the switch. The app gathers the
/// conditions, sends and draws.
public enum HostRenderLivePlan {
    /// After host render stopped for a settings change, this long before it starts again: the change runs first.
    public static let settingsPauseS = 3.0
    /// After a start that didn't come up, or a run that ended by itself with everything else still holding (the poses
    /// stopped reaching the glasses), this long before the next try.
    public static let retryS = 10.0
    /// Running, the poses not reaching the glasses for this long ends the run (a moment's gap, while their connection
    /// is dialled again, does not).
    public static let posesLostS = 3.0
    /// The poses' numbers are taken every statsWindowS, and logged at most every statsLogS unless something is off.
    public static let statsWindowS = 10.0
    public static let statsLogS = 60.0
    /// Starts that didn't come up, one after another, before it stops trying (review, build 34: each try flickers the
    /// record's rows and the field of view, and a scene mode 0 the glasses never answer would go out every try). The
    /// switch turned off and on, a new control link or the glasses' screen coming back starts the count again.
    public static let maxFailedStarts = 3

    /// What the app sees now.
    public struct Conditions: Equatable, Sendable {
        public var switchOn = false
        public var testRunning = false
        /// Build 39: the field of view check runs (it has the glasses' log on, and reads the glasses' own picture).
        public var fovCheck = false
        public var foreground = true
        /// The glasses picked are of the One family and the control link was started for them.
        public var oneFamily = false
        public var linkUp = false
        public var sensorStreaming = false
        public var headTracking = true
        public var smoothFollow = false
        public var desktop = false
        public var steady = false
        public var pcVr = false
        /// The glasses' screen and window are there.
        public var screenConnected = false
        public var screenWidth = 0
        public var screenHeight = 0
        /// A screen size is picked in Settings (not Automatic): the screen may never come up as 3840x1080.
        public var screenSizePicked = false
        /// Ultrawide as the glasses last read it (10277); nil not read.
        public var ultrawide: Int?
        /// The control link's number (SettingsControl.State.linksOpened): a new one starts the failed starts' count
        /// again.
        public var links = 0
        /// Build 36: the One's space mode (10421) as last read: 0 Anchor on in the glasses' menu, 1 off (Follow); nil not
        /// read on this link.
        public var spaceMode: Int?
        public init() {}
    }

    /// Why host render doesn't run now, the first that applies.
    public enum Block: Equatable, Sendable {
        case switchOff
        case testRunning
        /// Build 39: the field of view check runs: it needs the glasses' own picture (their normal mode, not host
        /// render) and has their log on; host render starts again by itself after it.
        case fovCheck
        case background
        case notOne
        case desktop
        case steady
        case pcVr
        case smoothFollow
        case headTrackingOff
        case noScreen
        case noLink
        case noSensor
        case ultrawide
        /// Build 37: the glasses' Follow (10421 reads 1). Build 36 on the 1S: in Follow the glasses take the picture back
        /// for their own tracker every 3 s or so (scene mode 1 to 0 and back in ~30 ms, perception 100 to 2 to 100, a
        /// recenter refused with error 4), a flash each time, and the display runs at 60 Hz. With Anchor on it held. So
        /// host render pauses in Follow and the app draws the head's turn itself, as with the switch off.
        case follow
        /// The screen isn't 3840x1080: 3D side by side asked for (as the Space always asks) and not come yet.
        case not3D(width: Int, height: Int, picked: Bool)

        /// For the log: why it stops or doesn't start.
        public var reason: String {
            switch self {
            case .switchOff: return "the switch is off"
            case .testRunning: return "the host render test runs"
            case .fovCheck: return "the field of view check runs"
            case .background: return "Pocket XR went to the background"
            case .notOne: return "the glasses are not of the XREAL One family"
            case .desktop: return "Desktop mode is on"
            case .steady: return "Steady mode is on"
            case .pcVr: return "PC VR runs"
            case .smoothFollow: return "Smooth Follow is on"
            case .headTrackingOff: return "head tracking is off"
            case .noScreen: return "the glasses' screen is not connected"
            case .noLink: return "the glasses' control link is closed"
            case .noSensor: return "the glasses' head tracking stream is down"
            case .ultrawide: return "the glasses are in Ultrawide"
            case .follow: return "the glasses are in Follow (10421 reads 1), where they take the picture back every few seconds"
            case let .not3D(w, h, picked):
                return "the glasses' screen is \(w)x\(h), not 3840x1080 side by side" + (picked ? " (a Screen size is picked in Settings)" : "")
            }
        }
    }

    /// The first reason host render can't run under [c], or nil when it can.
    public static func block(_ c: Conditions) -> Block? {
        if !c.switchOn { return .switchOff }
        if c.testRunning { return .testRunning }
        if c.fovCheck { return .fovCheck }
        if !c.foreground { return .background }
        if !c.oneFamily { return .notOne }
        if c.desktop { return .desktop }
        if c.steady { return .steady }
        if c.pcVr { return .pcVr }
        if c.smoothFollow { return .smoothFollow }
        if !c.headTracking { return .headTrackingOff }
        if !c.screenConnected { return .noScreen }
        if !c.linkUp { return .noLink }
        if !c.sensorStreaming { return .noSensor }
        if c.ultrawide == 1 { return .ultrawide }
        // Not read yet (nil) doesn't block, as with Ultrawide: the 3 s watch stops it within seconds if it reads 1.
        if c.spaceMode == 1 { return .follow }
        if !HostRenderTestPlan.isSideBySide(width: c.screenWidth, height: c.screenHeight) {
            return .not3D(width: c.screenWidth, height: c.screenHeight, picked: c.screenSizePicked)
        }
        return nil
    }

    /// The line under the switch: a format for the app's localisation and its one number, if any.
    public struct Status: Equatable, Sendable {
        public let format: String
        public let number: Int?
        public init(_ format: String, _ number: Int? = nil) {
            self.format = format
            self.number = number
        }
        /// In English, the number put in.
        public var text: String { number.map { String(format: format, $0) } ?? format }
        public static let none = Status("")
    }

    /// Where a run is.
    public enum Phase: Equatable, Sendable {
        /// Not running: [Machine.block] or a pause says why.
        case off
        /// The start: the glasses' settings read, the record drawn, the poses started, waiting for them to arrive.
        case starting
        /// The poses reach the glasses and every frame carries its details.
        case running
        /// Ending: the fixed record back, scene mode 0, then the record and the poses off.
        case stopping
    }

    /// Why a stopped run waits before the next start.
    public enum Pause: Equatable, Sendable {
        /// It stopped for a settings change, which runs first (settingsPauseS).
        case settings
        /// It didn't come up, or ended by itself (retryS).
        case retry
    }

    /// What the app does after an update.
    public enum Action: Equatable, Sendable {
        case none
        case start
        /// End the run, for this reason (the log's).
        case stop(String)
    }

    /// The decisions, from the conditions and the run's own events; times are host seconds.
    public struct Machine: Equatable, Sendable {
        public private(set) var phase = Phase.off
        /// Why it doesn't run, as of the last update (nil when it can).
        public private(set) var block: Block? = .switchOff
        /// Build 35: the display rate the glasses' own log gives for the run under way (HostRenderLiveLog), Hz; nil
        /// before a reading. (Build 34 went by Spatial Anchor, 10404, which read 0 through a run the wearer had Anchor
        /// on for: it may not be the menu's Anchor.)
        public private(set) var hz: Int?
        /// The space mode (10421) as of the last update, for the 60 Hz note: 1 is Anchor off.
        public private(set) var spaceMode: Int?
        /// Starts that didn't come up since the last one that did (or since the count started again).
        public private(set) var failedStarts = 0
        /// maxFailedStarts were reached: no more tries until the switch, the control link or the screen starts again.
        public var gaveUp: Bool { failedStarts >= HostRenderLivePlan.maxFailedStarts }
        /// The control link the failed starts were on.
        private var failedOnLink = 0
        /// Why the run that is ending ends with a pause after it, if it does.
        private var pending: Pause?
        /// No start before this, and why.
        public private(set) var pausedUntil = 0.0
        public private(set) var pause: Pause?
        /// Left of the pause as of the last update.
        private var pauseLeft = 0.0

        public init() {}

        /// The conditions now: start when they all hold (and no pause), stop when one goes.
        public mutating func update(_ c: Conditions, now: Double) -> Action {
            let b = HostRenderLivePlan.block(c)
            block = b
            spaceMode = c.spaceMode
            // The tries count again from the switch turned off and on, a new control link or the screen back.
            if failedStarts > 0, !c.switchOn || !c.screenConnected || !c.linkUp || c.links != failedOnLink {
                failedStarts = 0
            }
            switch phase {
            case .off:
                guard b == nil, !gaveUp else { return .none }
                if pause != nil, now < pausedUntil {
                    pauseLeft = pausedUntil - now
                    return .none
                }
                pause = nil
                pauseLeft = 0
                hz = nil
                failedOnLink = c.links
                phase = .starting
                return .start
            case .starting, .running:
                guard let b else { return .none }
                phase = .stopping
                pending = nil
                return .stop(b.reason)
            case .stopping:
                return .none
            }
        }

        /// The poses reach the glasses: the run holds the Space.
        public mutating func began() {
            guard phase == .starting else { return }
            phase = .running
            failedStarts = 0
        }

        /// The display rate the glasses' own log gives now (Hz), for the line under the switch.
        public mutating func measured(hz: Int?) {
            guard phase == .starting || phase == .running, let hz else { return }
            self.hz = hz
        }

        /// Live host render holds a settings job (SettingsControl.onHeldJob): a run that is starting or running ends,
        /// and the next waits settingsPauseS after it has stopped.
        public mutating func settingsJobWaiting(_ what: String) -> Action {
            guard phase == .starting || phase == .running else { return .none }
            end(.settings)
            return .stop("a settings change waits (\(what))")
        }

        /// The run ends for a reason of the app's own (it didn't come up, the poses stopped reaching the glasses, the
        /// screen went, the test is starting), with [pause] before the next start once it has stopped (nil: none, the
        /// conditions alone decide). Nothing if it is already ending or off.
        public mutating func end(_ pause: Pause?) {
            guard phase == .starting || phase == .running else { return }
            // A start that didn't come up (it ends by itself before the poses reached the glasses).
            if phase == .starting, pause == .retry { failedStarts += 1 }
            phase = .stopping
            pending = pause
        }

        /// The run has stopped (scene mode 0 has gone out, the record and the poses are off).
        public mutating func stopped(now: Double) {
            phase = .off
            if let p = pending {
                pause = p
                pausedUntil = now + (p == .settings ? HostRenderLivePlan.settingsPauseS : HostRenderLivePlan.retryS)
                pauseLeft = pausedUntil - now
            }
            pending = nil
        }

        /// The line under the switch.
        public var status: Status {
            switch phase {
            case .running:
                // Running means the poses reach the glasses (and each frame carries its details); the rate is the
                // glasses' own reading from their log.
                switch hz {
                case nil: return Status("Host render on")
                case 60?:
                    // Build 36: 10421 reads 1 with Anchor off in the glasses' menu (build 35, on the 1S).
                    return spaceMode == 1 ? Status("Host render on, 60 Hz (turn Anchor on in the glasses' menu for 120 Hz)")
                        : Status("Host render on, 60 Hz (120 Hz seen with Anchor on in the glasses' menu)")
                case let rate?: return Status("Host render on, %ld Hz", rate)
                }
            case .starting:
                return Status("Starting…")
            case .stopping:
                return Status("Stopping…")
            case .off:
                if let b = block { return HostRenderLivePlan.status(b) }
                if gaveUp { return Status(HostRenderLivePlan.gaveUpText) }
                switch pause {
                case .settings?: return Status("Paused for a settings change")
                case .retry?: return Status("Trying again in %ld s", max(1, Int(pauseLeft.rounded(.up))))
                case nil: return Status("Starting…")
                }
            }
        }
    }

    /// The line under the switch once it has stopped trying (maxFailedStarts).
    public static let gaveUpText = "Host render couldn't start; switch it off and on to try again"

    /// Build 34, review: with the switch on and Spatial Anchor on, the glasses hold the picture themselves whenever host
    /// render isn't running (a pause for a settings change, a retry, Smooth Follow or Desktop pinned), so the app's own
    /// head turn would move the windows twice. Then the Space is drawn head fixed, as in Steady mode. Never with the
    /// switch off (normal mode as it always was) or while the test runs; nor while host render's record is drawn (its
    /// own drawing), nor when the app doesn't draw the head's turn anyway ([headTurnDrawn] false: head tracking off,
    /// Steady, Desktop unpinned). Not while PC VR runs (SteamVR takes the app's head pose, which must keep moving) and not
    /// when the Space is on the phone's own screen (the glasses' Anchor holds only their picture).
    ///
    /// Build 36: Anchor is the One's space mode (10421) reading 0, as build 35 found on the 1S: Anchor turned off in the
    /// glasses' menu, 10421 read 1 (their display at 60 Hz), and 0 again with Anchor back on (120 Hz); builds 32 to 34
    /// agree. 10404 read 0 all through, so nothing depends on it. [spaceMode] nil (not read on this link, or refused) is
    /// not Anchor.
    public static func anchorHoldsPicture(switchOn: Bool, oneFamily: Bool, spaceMode: Int?, testRunning: Bool,
                                          hostRenderDrawn: Bool, headTurnDrawn: Bool, pcVr: Bool = false,
                                          onGlasses: Bool = true) -> Bool {
        switchOn && oneFamily && spaceMode == 0 && !testRunning && !hostRenderDrawn && headTurnDrawn && !pcVr && onGlasses
    }

    /// The line under the switch while [b] keeps host render off.
    public static func status(_ b: Block) -> Status {
        switch b {
        case .switchOff: return .none
        case .testRunning: return Status("Off while the host render test runs")
        case .fovCheck: return Status("Paused for the field of view check")
        case .background: return Status("Off while Pocket XR is in the background")
        case .notOne: return Status("Only with XREAL One family glasses")
        case .desktop: return Status("Off while Desktop mode is on")
        case .steady: return Status("Off while Steady mode is on")
        case .pcVr: return Status("Off while PC VR runs")
        case .smoothFollow: return Status("Off while Smooth Follow is on")
        case .headTrackingOff: return Status("Off while head tracking is off")
        case .noScreen: return Status("Waiting for the glasses' screen")
        case .noLink: return Status("Waiting for the glasses' control link")
        case .noSensor: return Status("Waiting for head tracking from the glasses")
        case .ultrawide: return Status("Off while the glasses are in Ultrawide")
        case .follow: return Status("Paused: turn Anchor on in the glasses' menu for host render")
        case let .not3D(_, _, picked):
            return picked ? Status("Waiting for 3D side by side: set Screen size to Automatic")
                : Status("Waiting for 3D side by side (3840x1080)")
        }
    }
}
