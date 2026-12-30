import Foundation

/// Build 40, review: the bookkeeping of SettingsControl's reads of the glasses' picture (docs/FIELD-OF-VIEW.md): which
/// reads may be asked now on this link, what an answer or a silence changes, the passes (a run of reads: the first on
/// each link, the field of view check's, keepPictureRead's) and their count (State.pictureReads), and the app's ask for
/// a pass soon (readPictureSoon). Pulled out of SettingsControl so it can be tested; SettingsControl does the reads and
/// the logging, holding this under its jobsLock (the app's readPictureSoon comes from another thread).
///
/// Pure: nothing here reads the glasses or sends anything.
public struct PictureReadBook: Equatable, Sendable {
    /// Who reads, for the rules.
    public enum Reader: Equatable, Sendable {
        /// The field of view check (SettingsControl.readForFovCheck): build 39's rules, a read given up for the link
        /// when twice unanswered (it runs for 60 s).
        case check
        /// keepPictureRead, for the Space's field of view, for as long as the link.
        case keep
    }

    /// What note found, for the log.
    public enum Event: Equatable, Sendable {
        /// keepPictureRead: unanswered, the first of a run of silences: asked again retryS later at the soonest.
        case unanswered
        /// Unanswered [times] in a row, and given up for the link.
        case gaveUp(times: Int)
        /// Answered after silence, for keepPictureRead's backoff.
        case answersAgain
        /// Refused: a result other than 0. Given up for the link.
        case refused(result: Int)
        /// A float (diagonal, size factor, distance) answered in another shape, which can never give a number. Given up
        /// for the link.
        case otherShape
    }

    /// keepPictureRead's wait after a silence before it asks that read again.
    public static let retryS = 30.0
    /// Build 40, fourth review: the first silence of a run of the reads that carry the angle (10397, 10277, 10273) is
    /// asked again this soon (the next pass), not retryS later: right after a screen change the glasses may be busy for
    /// a moment, and the app holds the angle until 10397 answers. A second silence in a row backs off retryS.
    public static let firstRetryS = 3.0
    /// The check gives a read up for the link the second time in a row it goes unanswered (build 39).
    public static let checkGiveUpSilences = 2
    /// Build 40, review: keepPictureRead gives the menu's diagonal (10425) and the distance (10400) up for the link the
    /// third time in a row each goes unanswered: they only feed the reference (the height limit of the field of view,
    /// GlassesOptics.monitorReference), and each silence holds the settings thread for its wait. The size factor
    /// (10397), Ultrawide (10277) and 3D (10273) carry the angle itself, and are only backed off (retryS).
    public static let keepGiveUpSilences = 3
    public static let keepGiveUpTypes: Set<Int> = [ControlWire.diagonalInchesGet, ControlWire.distanceGet]
    /// The floats read: an answer of another shape never gives a number (SettingsControl.plainFloat).
    public static let floats: Set<Int> = [ControlWire.diagonalInchesGet, ControlWire.sizeGet, ControlWire.distanceGet]

    /// Refused on this link, by any reader (refusal): not asked again on it by either.
    public private(set) var refused = Set<Int>()
    /// The check's: given up on this link after checkGiveUpSilences silences, and its silences in a row.
    public private(set) var checkGaveUp = Set<Int>()
    public private(set) var checkSilent = [Int: Int]()
    /// keepPictureRead's: given up on this link (keepGiveUpTypes after keepGiveUpSilences silences), its silences in a
    /// row, and when each read that went unanswered may be asked again.
    public private(set) var keepGaveUp = Set<Int>()
    public private(set) var keepSilent = [Int: Int]()
    public private(set) var retryAt = [Int: Date]()
    /// The app asked for a pass soon (readSoon): keepPictureRead is due at the next idle turn. Cleared as a pass begins.
    public private(set) var soon = false
    /// Passes that got the size factor (10397) answered so far (State.pictureReads): never counted back, not on a new
    /// link either (the app compares against a number readSoon gave it).
    public private(set) var reads = 0
    /// A pass is under way, and whether it is a keepPictureRead pass that has met a silence (halted: it asks nothing
    /// more, the rest waiting for the next pass), and whether it got the size factor answered.
    public private(set) var passOn = false
    public private(set) var passHalted = false
    private var passKeep = false
    private var passGotSize = false

    public init() {}

    /// A new control link: what was refused, given up or backed off on the last one is asked again. The count of passes
    /// and the app's ask carry on.
    public mutating func newLink() {
        refused = []
        checkGaveUp = []
        checkSilent = [:]
        keepGaveUp = []
        keepSilent = [:]
        retryAt = [:]
    }

    /// Whether [reader] may ask [type] at [now]: not refused on this link, and for the check not given up; for
    /// keepPictureRead not given up, not inside its backoff, and its pass not halted by a silence.
    public func mayAsk(_ type: Int, by reader: Reader, now: Date) -> Bool {
        guard !refused.contains(type) else { return false }
        switch reader {
        case .check:
            return !checkGaveUp.contains(type)
        case .keep:
            if passOn && passKeep && passHalted { return false }
            if keepGaveUp.contains(type) { return false }
            if let at = retryAt[type], now < at { return false }
            return true
        }
    }

    /// [reader] asked [type] at [now] and got [answer] (nil: unanswered); what it changed, for the log. An answer, to
    /// either reader, ends both readers' runs of silence and keepPictureRead's backoff of it; a refusal (refusal) gives
    /// it up for the link for both. Unanswered: the check gives it up the second time in a row; keepPictureRead's pass
    /// stops there (the rest wait for the next pass, so one pass holds the settings thread for one silence at most),
    /// the read is asked again retryS later at the soonest, and keepGiveUpTypes are given up the third time in a row.
    public mutating func note(_ type: Int, _ answer: ControlWire.Answer?, by reader: Reader, now: Date) -> [Event] {
        guard let a = answer else {
            switch reader {
            case .check:
                let n = (checkSilent[type] ?? 0) + 1
                checkSilent[type] = n
                if n >= Self.checkGiveUpSilences {
                    checkGaveUp.insert(type)
                    return [.gaveUp(times: n)]
                }
                return []
            case .keep:
                if passOn && passKeep { passHalted = true }
                let n = (keepSilent[type] ?? 0) + 1
                keepSilent[type] = n
                if Self.keepGiveUpTypes.contains(type) && n >= Self.keepGiveUpSilences {
                    keepGaveUp.insert(type)
                    retryAt[type] = nil
                    return [.gaveUp(times: n)]
                }
                let first = retryAt[type] == nil
                let wait = n == 1 && !Self.keepGiveUpTypes.contains(type) ? Self.firstRetryS : Self.retryS
                retryAt[type] = now.addingTimeInterval(wait)
                return first ? [.unanswered] : []
            }
        }
        var events = [Event]()
        checkSilent[type] = nil
        keepSilent[type] = nil
        if retryAt.removeValue(forKey: type) != nil { events.append(.answersAgain) }
        if type == ControlWire.sizeGet && passOn { passGotSize = true }
        if Self.refusal(type, a) {
            refused.insert(type)
            events.append(a.result != 0 ? .refused(result: a.result) : .otherShape)
        }
        return events
    }

    /// A refusal seen by a read outside note (SettingsControl.readPicture): not asked again on this link.
    public mutating func refuse(_ type: Int) { refused.insert(type) }

    /// The size factor was answered in this pass by a read outside note (SettingsControl.readPicture).
    public mutating func sizeAnswered() {
        if passOn { passGotSize = true }
    }

    /// An answer that gives [type] up for the link: a refusal (a result other than 0), or for the floats an answer of
    /// another shape, which can never give a number. Not for the flags (10277, 10273, 10421), whose 0 needs no value.
    public static func refusal(_ type: Int, _ a: ControlWire.Answer) -> Bool {
        if a.result != 0 { return true }
        return !a.shaped && floats.contains(type)
    }

    /// A pass begins ([keep]: keepPictureRead's, which stops at its first silence): an ask for one soon before this is
    /// served by it.
    /// Build 40, fourth review: a keep pass gave way to a job before it counted: the app's ask for a pass soon (cleared
    /// as it began) stands again, so the next idle turn reads at once rather than readEveryS later. No spin: the pass
    /// isn't due while a job waits (SettingsControl.pictureKeepWanted).
    public mutating func passGaveWay() { soon = true }

    public mutating func passBegins(keep: Bool) {
        soon = false
        passOn = true
        passKeep = keep
        passHalted = false
        passGotSize = false
    }

    /// The pass has ended; whether it got the size factor answered, and so counted (reads one more). The state then
    /// goes to the app (build 40, review: at each count, at most every few seconds, so an app waiting for one never
    /// misses it).
    public mutating func passEnds() -> Bool {
        // Build 40, review: a size factor refused on this link counts too: nothing later will answer it, and the app's
        // wait for a reading after a screen change (SpaceFov fresh) would otherwise hold its last angle for the whole link.
        let counted = passOn && (passGotSize || refused.contains(ControlWire.sizeGet))
        passOn = false
        passKeep = false
        passHalted = false
        passGotSize = false
        if counted { reads += 1 }
        return counted
    }

    /// The app asks for a pass soon (after the glasses' screen changed). The number reads has to pass for a pass begun
    /// after this: one more when a pass is under way now, as its size factor may be from before the change.
    public mutating func readSoon() -> Int {
        soon = true
        return reads + (passOn ? 1 : 0)
    }

    /// Whether keepPictureRead is due at [now]: at once when the app asked (soon), else [every] seconds after both its
    /// last pass ([lastKeepAt]) and the check's ([lastCheckAt]) ended. What it may ask in that pass still follows
    /// mayAsk (refused, given up, backed off).
    public func keepDue(now: Date, lastKeepAt: Date, lastCheckAt: Date, every: Double) -> Bool {
        soon || (now.timeIntervalSince(lastKeepAt) >= every && now.timeIntervalSince(lastCheckAt) >= every)
    }
}
