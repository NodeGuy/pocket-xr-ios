import XCTest
@testable import PocketXRCore

/// Build 34, "Glasses hold the Space" as a mode (HostRenderLivePlan): when it runs and why not, the link guard's
/// countdown, the Anchor note, and starting again after a settings change or a failed start.
final class HostRenderLiveTests: XCTestCase {
    typealias Plan = HostRenderLivePlan

    /// Everything holds: the switch on, a One with its link 40 s old, the sensor up, the screen 3840x1080, in front.
    func ready() -> Plan.Conditions {
        var c = Plan.Conditions()
        c.switchOn = true
        c.oneFamily = true
        c.linkUp = true
        c.linkOpenS = 40
        c.sensorStreaming = true
        c.screenConnected = true
        c.screenWidth = 3840
        c.screenHeight = 1080
        c.ultrawide = 0
        return c
    }

    func testItRunsWhenEverythingHolds() {
        XCTAssertNil(Plan.block(ready()))
    }

    func testEachConditionBlocksOnItsOwn() {
        func blocked(_ change: (inout Plan.Conditions) -> Void) -> Plan.Block? {
            var c = ready()
            change(&c)
            return Plan.block(c)
        }
        XCTAssertEqual(blocked { $0.switchOn = false }, .switchOff)
        XCTAssertEqual(blocked { $0.testRunning = true }, .testRunning)
        XCTAssertEqual(blocked { $0.foreground = false }, .background)
        XCTAssertEqual(blocked { $0.oneFamily = false }, .notOne)
        XCTAssertEqual(blocked { $0.desktop = true }, .desktop)
        XCTAssertEqual(blocked { $0.steady = true }, .steady)
        XCTAssertEqual(blocked { $0.pcVr = true }, .pcVr)
        XCTAssertEqual(blocked { $0.smoothFollow = true }, .smoothFollow)
        XCTAssertEqual(blocked { $0.headTracking = false }, .headTrackingOff)
        XCTAssertEqual(blocked { $0.screenConnected = false }, .noScreen)
        XCTAssertEqual(blocked { $0.linkUp = false }, .noLink)
        XCTAssertEqual(blocked { $0.sensorStreaming = false }, .noSensor)
        XCTAssertEqual(blocked { $0.ultrawide = 1 }, .ultrawide)
        XCTAssertEqual(blocked { $0.screenWidth = 1920; $0.screenHeight = 1080 }, .not3D(width: 1920, height: 1080, picked: false))
        XCTAssertEqual(blocked { $0.screenWidth = 1920; $0.screenHeight = 1200; $0.screenSizePicked = true },
                       .not3D(width: 1920, height: 1200, picked: true))
        // Ultrawide not read yet doesn't block: the start reads it again before anything is streamed.
        XCTAssertNil(blocked { $0.ultrawide = nil })
    }

    func testTheSwitchAndTheTestComeFirst() {
        var c = Plan.Conditions()
        XCTAssertEqual(Plan.block(c), .switchOff, "nothing else matters with the switch off")
        c.switchOn = true
        c.testRunning = true
        XCTAssertEqual(Plan.block(c), .testRunning, "the test's own line while it runs, whatever else")
    }

    func testTheLinkGuardCountsDown() {
        var c = ready()
        c.linkOpenS = 18
        XCTAssertEqual(Plan.block(c), .linkGuard(left: 12))
        XCTAssertEqual(Plan.status(.linkGuard(left: 12)).text, "Waiting for the link: 12 s")
        XCTAssertEqual(Plan.status(.linkGuard(left: 11.2)).text, "Waiting for the link: 12 s", "rounded up")
        XCTAssertEqual(Plan.status(.linkGuard(left: 0.1)).text, "Waiting for the link: 1 s", "never 0 while waiting")
        c.linkOpenS = 30
        XCTAssertNil(Plan.block(c), "30 s open is enough, as Android's guard")
        c.linkOpenS = nil
        XCTAssertEqual(Plan.block(c), .linkGuard(left: 30), "an unknown age waits the whole guard")
        XCTAssertEqual(Plan.linkGuardS, HostRenderTestPlan.minUpS)
    }

    func testTheMachineCountsDownThenStarts() {
        var m = Plan.Machine()
        var c = ready()
        c.linkOpenS = 25
        XCTAssertEqual(m.update(c, now: 100), .none)
        XCTAssertEqual(m.phase, .off)
        XCTAssertEqual(m.status.text, "Waiting for the link: 5 s")
        c.linkOpenS = 30
        XCTAssertEqual(m.update(c, now: 105), .start)
        XCTAssertEqual(m.phase, .starting)
        XCTAssertEqual(m.update(c, now: 105.25), .none, "one start, not one a tick")
    }

    func testTheAnchorNote() {
        var m = Plan.Machine()
        XCTAssertEqual(m.update(ready(), now: 0), .start)
        m.began(anchor: 1)
        XCTAssertEqual(m.phase, .running)
        XCTAssertEqual(m.status.text, "Host render on, 120 Hz")
        var off = Plan.Machine()
        _ = off.update(ready(), now: 0)
        off.read(anchor: 0)
        XCTAssertEqual(off.status.text, "Starting, at 60 Hz: turn Anchor on in the glasses' menu for 120 Hz")
        off.began(anchor: 0)
        XCTAssertEqual(off.status.text, "Host render on at 60 Hz: turn Anchor on in the glasses' menu for 120 Hz")
        var unknown = Plan.Machine()
        _ = unknown.update(ready(), now: 0)
        unknown.began(anchor: nil)
        XCTAssertEqual(unknown.status.text, "Host render on")
        XCTAssertEqual(Plan.expectedHz(anchor: 1), 120)
        XCTAssertEqual(Plan.expectedHz(anchor: 0), 60)
        XCTAssertNil(Plan.expectedHz(anchor: nil))
    }

    /// Review, build 34: Anchor changed in the glasses' menu while it runs (re-read every few seconds) shows at once.
    func testAnchorChangedWhileItRuns() {
        var m = Plan.Machine()
        var c = ready()
        c.anchor = 1
        XCTAssertEqual(m.update(c, now: 0), .start)
        m.began(anchor: 1)
        c.anchor = 0
        XCTAssertEqual(m.update(c, now: 5), .none, "Anchor alone doesn't stop it")
        XCTAssertEqual(m.status.text, "Host render on at 60 Hz: turn Anchor on in the glasses' menu for 120 Hz")
        c.anchor = 1
        _ = m.update(c, now: 8)
        XCTAssertEqual(m.status.text, "Host render on, 120 Hz")
        c.anchor = nil
        _ = m.update(c, now: 9)
        XCTAssertEqual(m.status.text, "Host render on, 120 Hz", "no answer keeps what was read")
        // Ultrawide turned on in their menu (also 3840x1080, so only its read shows it) stops the run.
        c.ultrawide = 1
        XCTAssertEqual(m.update(c, now: 10), .stop("the glasses are in Ultrawide"))
    }

    func testAConditionGoingStopsItAndItsReturnStartsItAgain() {
        var m = Plan.Machine()
        var c = ready()
        XCTAssertEqual(m.update(c, now: 0), .start)
        m.began(anchor: 1)
        c.smoothFollow = true
        XCTAssertEqual(m.update(c, now: 10), .stop("Smooth Follow is on"))
        XCTAssertEqual(m.phase, .stopping)
        XCTAssertEqual(m.status.text, "Stopping…")
        XCTAssertEqual(m.update(c, now: 10.25), .none, "one stop")
        m.stopped(now: 11)
        XCTAssertEqual(m.phase, .off)
        XCTAssertEqual(m.update(c, now: 11), .none)
        XCTAssertEqual(m.status.text, "Off while Smooth Follow is on")
        c.smoothFollow = false
        XCTAssertEqual(m.update(c, now: 12), .start, "no pause after a stop the conditions made")
        XCTAssertNil(m.anchor, "a new run reads Anchor afresh")
    }

    func testItStartsAgainAfterASettingsChange() {
        var m = Plan.Machine()
        let c = ready()
        XCTAssertEqual(m.update(c, now: 0), .start)
        m.began(anchor: 1)
        XCTAssertEqual(m.settingsJobWaiting("Steady mode on"), .stop("a settings change waits (Steady mode on)"))
        XCTAssertEqual(m.phase, .stopping)
        XCTAssertEqual(m.settingsJobWaiting("again"), .none, "already stopping")
        XCTAssertEqual(m.update(c, now: 1), .none, "still stopping")
        m.stopped(now: 2)
        XCTAssertEqual(m.update(c, now: 2.5), .none, "the job runs first")
        XCTAssertEqual(m.status.text, "Paused for a settings change")
        XCTAssertEqual(m.update(c, now: 2 + Plan.settingsPauseS), .start, "then it starts again by itself")
    }

    func testASettingsJobWhileOffDoesNothing() {
        var m = Plan.Machine()
        XCTAssertEqual(m.settingsJobWaiting("x"), .none)
        XCTAssertEqual(m.phase, .off)
    }

    func testASettingsChangeThatBlocksWaitsForTheConditions() {
        var m = Plan.Machine()
        var c = ready()
        _ = m.update(c, now: 0)
        m.began(anchor: 1)
        _ = m.settingsJobWaiting("Steady mode on")
        m.stopped(now: 1)
        c.steady = true
        XCTAssertEqual(m.update(c, now: 10), .none)
        XCTAssertEqual(m.status.text, "Off while Steady mode is on")
        c.steady = false
        XCTAssertEqual(m.update(c, now: 20), .start, "the pause is long over")
    }

    func testAFailedStartTriesAgainLater() {
        var m = Plan.Machine()
        let c = ready()
        _ = m.update(c, now: 0)
        m.end(.retry)
        XCTAssertEqual(m.phase, .stopping)
        m.stopped(now: 5)
        XCTAssertEqual(m.update(c, now: 6), .none)
        XCTAssertEqual(m.status.text, "Trying again in 9 s")
        XCTAssertEqual(m.update(c, now: 5 + Plan.retryS), .start)
    }

    /// Review, build 34: three starts in a row that don't come up, and it stops trying until the switch is turned off
    /// and on, a new control link or the screen comes back.
    func testItStopsTryingAfterThreeFailedStarts() {
        var m = Plan.Machine()
        var c = ready()
        c.links = 4
        var now = 0.0
        for i in 1...Plan.maxFailedStarts {
            XCTAssertEqual(m.update(c, now: now), .start, "try \(i)")
            m.end(.retry)
            m.stopped(now: now + 1)
            now += 1 + Plan.retryS
        }
        XCTAssertTrue(m.gaveUp)
        XCTAssertEqual(m.update(c, now: now), .none)
        XCTAssertEqual(m.update(c, now: now + 100), .none, "however long")
        XCTAssertEqual(m.status.text, "Host render couldn't start; switch it off and on to try again")
        // Another reason it can't run says so first; the guard of a link it gave up on doesn't.
        c.smoothFollow = true
        _ = m.update(c, now: now + 101)
        XCTAssertEqual(m.status.text, "Off while Smooth Follow is on")
        c.smoothFollow = false
        c.switchOn = false
        XCTAssertEqual(m.update(c, now: now + 102), .none)
        XCTAssertFalse(m.gaveUp, "the switch off starts the count again")
        c.switchOn = true
        XCTAssertEqual(m.update(c, now: now + 103), .start)
    }

    func testANewLinkOrScreenStartsTheCountAgain() {
        func gaveUp(_ c: Plan.Conditions) -> Plan.Machine {
            var m = Plan.Machine()
            var now = 0.0
            for _ in 1...Plan.maxFailedStarts {
                _ = m.update(c, now: now)
                m.end(.retry)
                m.stopped(now: now)
                now += Plan.retryS
            }
            return m
        }
        var c = ready()
        c.links = 2
        var m = gaveUp(c)
        XCTAssertTrue(m.gaveUp)
        c.links = 3
        c.linkOpenS = 40
        XCTAssertEqual(m.update(c, now: 1000), .start, "a new control link")
        c.links = 2
        m = gaveUp(c)
        c.screenConnected = false
        _ = m.update(c, now: 1000)
        c.screenConnected = true
        XCTAssertEqual(m.update(c, now: 1001), .start, "the screen came back")
    }

    func testOnlyStartsThatFailCount() {
        var m = Plan.Machine()
        let c = ready()
        var now = 0.0
        for _ in 1..<Plan.maxFailedStarts {
            _ = m.update(c, now: now)
            m.end(.retry)
            m.stopped(now: now)
            now += Plan.retryS
        }
        XCTAssertEqual(m.failedStarts, Plan.maxFailedStarts - 1)
        XCTAssertEqual(m.update(c, now: now), .start)
        m.began(anchor: 1)
        XCTAssertEqual(m.failedStarts, 0, "one that came up clears the count")
        // A run that came up and then lost its poses retries, and isn't counted as a failed start.
        for _ in 1...5 {
            m.end(.retry)
            m.stopped(now: now)
            now += Plan.retryS
            XCTAssertEqual(m.update(c, now: now), .start)
            m.began(anchor: 1)
        }
        XCTAssertFalse(m.gaveUp)
        // Settings changes and stops for the conditions don't count either.
        _ = m.settingsJobWaiting("Steady mode on")
        m.stopped(now: now)
        XCTAssertEqual(m.failedStarts, 0)
    }

    /// Review, build 34: with the switch on and Anchor on, the glasses hold the picture whenever host render doesn't:
    /// the Space is then drawn head fixed. Never with the switch off (normal mode as it was) or during the test.
    func testAnchorHoldsThePictureWhileHostRenderIsOff() {
        func holds(switchOn: Bool = true, one: Bool = true, anchor: Int? = 1, test: Bool = false, drawn: Bool = false,
                   turn: Bool = true, pcVr: Bool = false, glasses: Bool = true) -> Bool {
            Plan.anchorHoldsPicture(switchOn: switchOn, oneFamily: one, anchor: anchor, testRunning: test,
                                    hostRenderDrawn: drawn, headTurnDrawn: turn, pcVr: pcVr, onGlasses: glasses)
        }
        XCTAssertTrue(holds())
        XCTAssertFalse(holds(switchOn: false), "normal mode with the switch off is left as it is")
        XCTAssertFalse(holds(one: false))
        XCTAssertFalse(holds(anchor: 0), "Follow: the app draws the head's turn")
        XCTAssertFalse(holds(anchor: nil), "not read: as normal mode")
        XCTAssertFalse(holds(test: true), "the test is left as it is")
        XCTAssertFalse(holds(drawn: true), "host render's record drawn: its own drawing")
        XCTAssertFalse(holds(turn: false), "nothing to leave out (head tracking off, Steady, Desktop unpinned)")
        XCTAssertFalse(holds(pcVr: true), "PC VR: SteamVR takes the app's head pose, which must keep moving")
        XCTAssertFalse(holds(glasses: false), "the phone's own screen: the glasses' Anchor doesn't hold it")
    }

    func testAStopOfTheAppsOwnWithNoPause() {
        var m = Plan.Machine()
        let c = ready()
        _ = m.update(c, now: 0)
        m.began(anchor: 0)
        m.end(nil)
        m.stopped(now: 1)
        XCTAssertEqual(m.update(c, now: 1), .start, "the screen came back at once: no wait")
        m.end(nil)
        m.end(.retry)
        m.stopped(now: 2)
        XCTAssertEqual(m.update(c, now: 2), .start, "the first end decides; a second while stopping changes nothing")
    }

    func testTheLinesUnderTheSwitch() {
        XCTAssertEqual(Plan.status(.switchOff).text, "", "no line with the switch off")
        XCTAssertEqual(Plan.status(.smoothFollow).text, "Off while Smooth Follow is on")
        XCTAssertEqual(Plan.status(.testRunning).text, "Off while the host render test runs")
        XCTAssertEqual(Plan.status(.not3D(width: 1920, height: 1080, picked: false)).text, "Waiting for 3D side by side (3840x1080)")
        XCTAssertEqual(Plan.status(.not3D(width: 1920, height: 1080, picked: true)).text,
                       "Waiting for 3D side by side: set Screen size to Automatic")
        let all: [Plan.Block] = [.switchOff, .testRunning, .background, .notOne, .desktop, .steady, .pcVr, .smoothFollow,
                                 .headTrackingOff, .noScreen, .noLink, .noSensor, .ultrawide,
                                 .not3D(width: 0, height: 0, picked: false), .linkGuard(left: 3)]
        for b in all where b != .switchOff {
            XCTAssertFalse(Plan.status(b).text.isEmpty, "\(b) has a line")
            XCTAssertFalse(b.reason.isEmpty, "\(b) has a reason for the log")
        }
    }

    /// The live mode runs what the test proved by default (build 33): any change there is a change to the live mode.
    func testTheProvenRecipe() {
        let o = PoseTiming.Options.proven
        XCTAssertTrue(o.perFrame && o.frameInfo && o.noSceneMode && o.holdTilt && o.rollByWarp && o.gentleTilt)
        XCTAssertFalse(o.smallRecordBothEyes || o.noRoll || o.steady || o.bias || o.factoryGyro || o.fadeTinyTurns)
        XCTAssertEqual(o.leadMs, 0)
        XCTAssertEqual(o.velocity, .off)
        XCTAssertEqual(o.framePose, .newest)
        XCTAssertEqual(o.rateWindowMs, 0)
        // The poses' bytes are the baseline's: only how the app draws and tracks differs.
        let s = HeadSample(orientation: Quat(0.8125, 0.25, -0.5, 0.125), rate: SIMD3(0.5, -0.25, 1), hostTime: 1, recentres: 0,
                           deviceNs: 987_654_321_012, bias: SIMD3(0.0625, -0.125, 0.03125))
        var a = PoseTiming.Stamper(), b = PoseTiming.Stamper()
        XCTAssertEqual(PoseTiming.pose(s, leadNs: 0, options: o, stamper: &a), PoseTiming.pose(s, leadNs: 0, options: .baseline, stamper: &b))
    }
}
