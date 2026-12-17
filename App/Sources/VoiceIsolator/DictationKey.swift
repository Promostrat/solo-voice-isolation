import Foundation

/// F18 dictation tail-saver (Promostrat fork, 1.4.0, Caleb 15 Dec 2026).
///
/// Raycast dictation starts and stops on plain F18. Audio reaches Raycast about 0.5 s behind his
/// voice (the gate's 300 ms look-ahead, the chunk and the cushion), so stopping right after the
/// last word lost the tail. While the app runs, an event tap (DictationKeyTap) sees F18 first.
/// "Dictating" means Raycast shows its dictation indicator (RaycastHUD; 1.4.2: Raycast reads the
/// virtual mic for minutes around a dictation, so "an app is reading" can't tell):
/// - **Start** (no indicator, or not known for sure): F18 passes straight through, and the real
///   mic is opened at once so the first words aren't clipped. Never held on doubt.
/// - **Stop** (the indicator is up): the press and its release are swallowed; once every mic
///   sample heard before the press has been played into the virtual mic, plus a margin for the
///   driver and the reading app, the tap posts its own F18 (tagged, so it passes through). Never
///   later than `holdCap`.
/// - After a held stop is sent, the indicator should go away by itself. Raycast can take 5-20 s
///   or more to finish transcribing (live 16-17 Dec, 1.6.3), so an indicator still up
///   `verifyAfter` later is watched, not judged: only if it stays up for the whole `watchWindow`
///   did the stop not work, and the feature switches to plain pass-through until the setting is
///   turned off and on (or the app restarts).
/// - If the indicator has never been seen after `RaycastHUD.startsBeforeGivingUp` starts, F18 is
///   not held (Settings and the panel say so), so a Raycast redesign degrades safely.
/// These rules are pure, so they are tested without a keyboard or audio
/// (Tests/dictation_key_test.swift).
enum DictationKey {
    /// kVK_F18.
    static let keyCode: Int64 = 79
    /// kVK_Escape.
    static let escapeKeyCode: Int64 = 53
    /// eventSourceUserData of the keys the tap posts itself ("VIF18TAG"), so the tap lets them
    /// through. Real key events carry 0.
    static let syntheticTag: Int64 = 0x5649_4631_3854_4147
    /// A held stop is sent after this long whatever the audio says.
    static let holdCap: TimeInterval = 2.0
    /// An untagged F18 this soon after our own is another tool re-posting ours: it passes, so
    /// the two of us can't loop.
    static let echoWindow: TimeInterval = 0.3
    /// After a held stop is sent, Raycast's dictation indicator is first checked this much later.
    static let verifyAfter: TimeInterval = 1.5
    /// Still up then, it is watched (`watchInterval`) for this long after the held stop: only an
    /// indicator up for the whole window means Raycast ignored the stop (1.6.3).
    static let watchWindow: TimeInterval = 60
    /// How often the indicator is checked while watched, after the first check.
    static let watchInterval: TimeInterval = 1
    /// The tap's callback must decide quickly: a decision this slow (macOS may already have
    /// passed the key on) cancels the hold and passes the key.
    static let slowDecision: TimeInterval = 0.3

    /// One diagnostics line per held F18 (no key content beyond F18).
    static func logLine(_ outcome: HoldOutcome, heldMs: Int) -> String {
        let why: String
        switch outcome {
        case .delivered: why = "audio delivered"
        case .capReached: why = "cap reached"
        case .audioStopped: why = "audio stopped"
        case .tapStopping: why = "sent early: key hold turned off or app quitting"
        case .escape: why = "sent early: Escape pressed"
        }
        return "F18 stop held \(heldMs) ms (\(why))"
    }
}

/// A key event as the tap sees it.
struct KeyPress: Equatable {
    enum Phase { case down, up }
    var keyCode: Int64
    var phase: Phase
    /// Autorepeat (kCGKeyboardEventAutorepeat).
    var isRepeat = false
    /// kCGEventSourceUserData: `DictationKey.syntheticTag` on the keys the tap posts.
    var userData: Int64 = 0
    /// Command, Option, Control or Shift held: another shortcut, not plain F18.
    var modifiers = false
}

/// Where the hold waits to: a position on the output timeline of one audio session.
struct DeliveryTarget: Equatable {
    /// Every mic sample heard before the press has been played into the virtual mic, plus the
    /// margin, once the reader's position reaches this.
    var position: UInt64
    /// The audio session the position belongs to (positions restart with each session).
    var session: UInt64
}

/// What the tap knows at an F18 press: cheap reads only (the callback must be fast).
struct PressContext: Equatable {
    /// Raycast's dictation indicator is up (fresh), or a start was passed under a second ago
    /// (RaycastHUD.dictating). Unknown or stale counts as false: never hold on doubt.
    var dictating: Bool
    /// The indicator was never seen after several starts this session (RaycastHUD.indicatorMissing).
    var indicatorMissing = false
    /// Nil when audio isn't running or positions aren't known yet: then F18 is never held.
    var target: DeliveryTarget?
}

enum PassReason: Equatable {
    case notF18, ownEvent, modifiers, featureOff, release, repeatOfPassedPress
    /// Start: Raycast isn't dictating (or it isn't known for sure).
    case notDictating
    /// Raycast's dictation indicator has never been seen: F18 isn't held.
    case indicatorNotFound
    /// An app may listen but audio positions aren't available: never swallow without a sure send.
    case audioNotRunning
    /// Another tool re-posted our F18 without our tag (`DictationKey.echoWindow`).
    case echoOfOwnSend
    /// A held stop didn't stop the app earlier this session: plain pass-through from then on.
    case notResponding
    /// Pressed while Raycast's indicator is still up after our held stop (it is still finishing,
    /// or ignored the stop): the indicator can't tell a stop from a start then, so never held
    /// (1.6.3 review I1).
    case raycastFinishing
}

enum SwallowReason: Equatable {
    case releaseOfHeldPress, repeatOfHeldPress
    /// Pressed again while a stop is held: see `DictationKeyRules`.
    case pressedDuringHold
}

enum KeyDecision: Equatable {
    case pass(PassReason)
    case swallow(SwallowReason)
    /// Swallow this press and hold it until the target is delivered.
    case hold(DeliveryTarget)

    /// A start: open the real mic now so the first words aren't clipped.
    var prewarmsMic: Bool { self == .pass(.notDictating) || self == .pass(.indicatorNotFound) }

    /// The diagnostics line for this decision, if it gets one.
    var logLine: String? {
        switch self {
        case .pass(.notDictating): return "F18 passed through: Raycast not dictating"
        case .pass(.audioNotRunning): return "F18 passed through: audio not running"
        case .pass(.echoOfOwnSend): return "F18 passed through: arrived right after our own (another tool re-sent it)"
        case .swallow(.pressedDuringHold): return "F18 pressed again during a hold: ignored"
        default: return nil
        }
    }
}

enum HoldOutcome: Equatable {
    case delivered, capReached
    /// The audio stopped or restarted mid-hold: nothing more will be delivered.
    case audioStopped
    /// The tap is being removed (feature turned off, app quitting): send now.
    case tapStopping
    /// Escape was pressed during the hold: the stop goes first, then the Escape.
    case escape

    /// A stop that should make the app stop reading (so it is checked afterwards).
    var isStop: Bool { self == .delivered || self == .capReached || self == .escape }
}

enum HoldStep: Equatable {
    /// No hold.
    case idle
    case wait
    /// Post F18 now: down and up, or only down when the physical key is still down and its
    /// own release will follow untouched (the tap is going away).
    case send(HoldOutcome, heldMs: Int, downOnly: Bool = false)

    var send: HoldOutcome? {
        if case let .send(outcome, _, _) = self { return outcome }
        return nil
    }
}

/// One check of a held stop's watch (`DictationKeyRules.checkStop`).
enum StopCheck: Equatable {
    /// Gone at the first check: the usual case.
    case gone
    /// Still up at the first check: Raycast is still finishing; watching.
    case stillFinishing
    /// Still up at a later check, within the window.
    case watching
    /// Gone at a later check: Raycast finished this long after the held stop.
    case finishedLate(seconds: Double)
    /// Not known (no fresh poll) this long after the held stop: the watch ends, and never trips.
    case unknown(seconds: Double)
    /// Up for the whole window: Raycast ignored the stop. Pass F18 through from now on.
    case notResponding

    var logLine: String? {
        switch self {
        case .stillFinishing:
            return "F18 stop: Raycast still finishing after \(Self.seconds(DictationKey.verifyAfter)) s; watching"
        case let .finishedLate(seconds):
            return "Raycast finished \(Self.seconds(seconds)) s after the held stop"
        case .notResponding:
            return "F18 stop: Raycast's dictation indicator still up \(Int(DictationKey.watchWindow)) s after the held stop: "
                + "passing F18 straight through (turn the F18 setting off and on to retry)"
        case let .unknown(seconds):
            return "Raycast's indicator no longer known \(Self.seconds(seconds)) s after the held stop; stopped watching"
        case .gone, .watching:
            return nil
        }
    }

    private static func seconds(_ s: Double) -> String { String(format: "%.1f", s) }
}

/// The tap's state machine. Lives on the tap thread only.
///
/// Rules:
/// - Our own tagged F18 always passes, and changes nothing.
/// - Other keys, and F18 with Command/Option/Control/Shift, pass.
/// - A fresh F18 press while a stop is held is **swallowed**, with its release: the held stop
///   will still be sent, so passing the press would reach Raycast first and toggle dictation
///   the wrong way, and holding it too would queue a second stop. One stop is sent per hold.
///   (Press F18 again after the hold if a new dictation is wanted.)
/// - Autorepeat follows its press: swallowed if the press was, passed if it was passed. A
///   repeat never starts a hold.
/// - A release is swallowed when its press was (also when the hold has already sent).
/// - An untagged F18 within `echoWindow` of our own send passes (a re-poster's copy).
/// - A held stop is watched afterwards (`checkStop`). A real F18 press during the watch:
///   - the indicator gone (Raycast finished): the watch ends and the rules above decide;
///   - the indicator still up: the press **passes** (with its release and repeats), never
///     held: while Raycast is still finishing, "indicator up" can't tell a stop from a new start.
///     The watch then can't trip (his presses changed Raycast's state) and only follows the
///     indicator until it goes away; every press until then passes too.
/// - After `notResponding`, every F18 passes.
struct DictationKeyRules {
    struct Hold: Equatable {
        var target: DeliveryTarget
        var started: TimeInterval
        var id: Int
    }

    /// A sent stop being checked: Raycast's indicator should go away by itself.
    struct Watch: Equatable {
        var sentAt: TimeInterval
        var nextCheck: TimeInterval
        /// Still up at the first check (logged once).
        var saidStillFinishing = false
        /// His presses passed during this watch (`PassReason.raycastFinishing`). After one, the
        /// watch never trips: it only follows the indicator until it goes away.
        var passedPresses = 0
    }

    private(set) var hold: Hold?
    /// The current press of F18 was swallowed, so its release and repeats are too.
    private(set) var swallowingPress = false
    /// When our last F18 was posted.
    private(set) var lastSent: TimeInterval?
    /// The last held stop being checked (nil: nothing to check).
    private(set) var watch: Watch?
    /// A held stop didn't stop the app: pass F18 through from now on.
    private(set) var notResponding = false
    /// How long a still-up indicator is watched (`DictationKey.watchWindow`; shorter in tests).
    let watchWindow: TimeInterval
    private var nextID = 0

    init(watchWindow: TimeInterval = DictationKey.watchWindow) {
        self.watchWindow = watchWindow
    }

    /// When the watch's next check is due (nil: nothing to check).
    var watchCheckAt: TimeInterval? { watch?.nextCheck }

    mutating func decide(_ e: KeyPress, featureOn: Bool, now: TimeInterval = 0,
                         context: () -> PressContext) -> KeyDecision {
        guard e.keyCode == DictationKey.keyCode else { return .pass(.notF18) }
        guard e.userData != DictationKey.syntheticTag else { return .pass(.ownEvent) }
        switch e.phase {
        case .up:
            guard swallowingPress else { return .pass(.release) }
            swallowingPress = false
            return .swallow(.releaseOfHeldPress)
        case .down:
            if e.isRepeat {
                return swallowingPress ? .swallow(.repeatOfHeldPress) : .pass(.repeatOfPassedPress)
            }
            // A fresh press: whatever happened to the last one's release, this press decides.
            swallowingPress = false
            guard !e.modifiers else { return .pass(.modifiers) }
            if let t = lastSent, now - t < DictationKey.echoWindow { return .pass(.echoOfOwnSend) }
            if hold != nil {
                watch = nil
                swallowingPress = true
                return .swallow(.pressedDuringHold)
            }
            guard featureOn else { watch = nil; return .pass(.featureOff) }
            guard !notResponding else { watch = nil; return .pass(.notResponding) }
            let c = context()
            if var w = watch {
                // A real press while a sent stop is watched. Still up: Raycast is still finishing
                // (or ignored the stop), so this press is never held. Gone: the usual rules.
                if c.dictating && !c.indicatorMissing {
                    w.passedPresses += 1
                    watch = w
                    return .pass(.raycastFinishing)
                }
                watch = nil
            }
            guard !c.indicatorMissing else { return .pass(.indicatorNotFound) }
            guard c.dictating else { return .pass(.notDictating) }
            guard let target = c.target else { return .pass(.audioNotRunning) }
            nextID += 1
            hold = Hold(target: target, started: now, id: nextID)
            swallowingPress = true
            return .hold(target)
        }
    }

    /// Checks a running hold against the reader's position (`played`, nil when the hold's audio
    /// session is gone). Sends when delivered, when the audio stopped, or at the cap.
    mutating func step(played: UInt64?, now: TimeInterval) -> HoldStep {
        guard let h = hold else { return .idle }
        let outcome: HoldOutcome
        if let played, played >= h.target.position {
            outcome = .delivered
        } else if played == nil {
            outcome = .audioStopped
        } else if now - h.started >= DictationKey.holdCap {
            outcome = .capReached
        } else {
            return .wait
        }
        hold = nil
        return .send(outcome, heldMs: Self.ms(now - h.started))
    }

    /// Escape during a hold: send the held F18 now (before the Escape).
    mutating func escape(now: TimeInterval) -> HoldStep? {
        guard let h = hold else { return nil }
        hold = nil
        return .send(.escape, heldMs: Self.ms(now - h.started))
    }

    /// The tap is going away: a held stop is sent now (never swallowed without a send). If the
    /// held press's key is still down, only F18 down is sent: its physical release then reaches
    /// the app untouched (no orphan release after a full down + up).
    mutating func flush(now: TimeInterval) -> HoldStep? {
        guard let h = hold else { return nil }
        hold = nil
        let downOnly = swallowingPress
        swallowingPress = false
        return .send(.tapStopping, heldMs: Self.ms(now - h.started), downOnly: downOnly)
    }

    /// Drops a hold without sending: macOS already passed the press on (tap timeout, or a
    /// decision too slow). Returns whether there was one.
    @discardableResult
    mutating func cancelHold() -> Bool {
        swallowingPress = false
        guard hold != nil else { return false }
        hold = nil
        return true
    }

    /// Our F18 went out at `now`; for a stop, watch that it worked.
    mutating func noteSent(_ outcome: HoldOutcome, now: TimeInterval) {
        lastSent = now
        watch = outcome.isStop ? Watch(sentAt: now, nextCheck: now + DictationKey.verifyAfter) : nil
    }

    /// Checks the last held stop when a check is due (nil otherwise; `indicatorVisible` is then
    /// not read). The indicator up (`true`), gone (`false`) or not known (`nil`: ends the watch,
    /// never trips). Up at a check at or past `watchWindow` after the stop switches the tap to
    /// pass-through (`.notResponding`, once).
    mutating func checkStop(now: TimeInterval, indicatorVisible: () -> Bool?) -> StopCheck? {
        guard var w = watch, now >= w.nextCheck else { return nil }
        let first = !w.saidStillFinishing
        switch indicatorVisible() {
        case nil:
            watch = nil
            return .unknown(seconds: now - w.sentAt)
        case false?:
            watch = nil
            return first ? .gone : .finishedLate(seconds: now - w.sentAt)
        case true?:
            if w.passedPresses > 0 {
                // His presses passed during the watch: follow the indicator, never trip.
                w.saidStillFinishing = true
                w.nextCheck = now + DictationKey.watchInterval
                watch = w
                return first ? .stillFinishing : .watching
            }
            let end = w.sentAt + watchWindow
            if now >= end {
                watch = nil
                guard !notResponding else { return nil }
                notResponding = true
                return .notResponding
            }
            w.saidStillFinishing = true
            w.nextCheck = min(now + DictationKey.watchInterval, end)
            watch = w
            return first ? .stillFinishing : .watching
        }
    }

    /// The tap needs its poll timer: a hold or a stop being watched.
    var needsPolling: Bool { hold != nil || watch != nil }

    private static func ms(_ seconds: TimeInterval) -> Int { Int((max(0, seconds) * 1000).rounded()) }
}

/// What the F18 setting is doing (1.4.0).
enum DictationKeyState: Equatable {
    /// The setting is off: F18 goes straight to the dictating app.
    case off
    /// On, but Accessibility isn't allowed, so no tap: F18 works as before.
    case needsPermission
    /// On and the tap is installed.
    case active
    /// Allowed, but macOS refused the tap: F18 works as before.
    case failed
    /// A held F18 didn't stop the dictating app (its indicator stayed up for the whole
    /// `DictationKey.watchWindow`): F18 passes straight through until the setting is turned off
    /// and on, or the app restarts.
    case notResponding
    /// Raycast's dictation indicator was never seen: F18 passes straight through (1.4.2).
    case indicatorNotFound

    var logText: String {
        switch self {
        case .off: return "off"
        case .needsPermission: return "needs Accessibility permission (F18 passes straight through)"
        case .active: return "on"
        case .failed: return "couldn't watch the key (F18 passes straight through)"
        case .notResponding: return "Raycast didn't respond to the held F18; passing F18 straight through"
        case .indicatorNotFound: return "Raycast's dictation indicator not found; F18 not held"
        }
    }
}

extension DictationKeyState {
    /// Whether a "Raycast didn't respond" trip still stands once the F18 setting is set to `on`:
    /// turning the setting off clears it, so turning it back on retries with a fresh tap (1.6.3;
    /// before, only an app restart did).
    static func notRespondingAfterSetting(on: Bool, was: Bool) -> Bool { on && was }

    /// The menu bar panel's one-line F18 caption (Caleb, 15 Dec 2026, 1.4.1).
    func panelCaption(lastHold: LastHold?) -> String {
        switch self {
        case .active:
            // One line in the 320 pt panel: after a hold its time replaces the description.
            guard let lastHold else { return "F18: holds the stop until your last words arrive" }
            return "F18: " + lastHold.text
        case .off: return "F18: goes straight to Raycast (off)"
        case .needsPermission: return "F18: goes straight to Raycast (needs Accessibility)"
        case .notResponding: return "F18: goes straight to Raycast (Raycast didn't respond)"
        case .failed: return "F18: goes straight to Raycast (couldn't watch the key)"
        case .indicatorNotFound: return "F18: goes straight to Raycast (can't see Raycast's dictation indicator)"
        }
    }
}

/// The last held stop, for the panel caption.
struct LastHold: Equatable {
    var ms: Int
    var outcome: HoldOutcome

    /// Only stops are shown (not starts sent at once, flushes or stopped audio).
    static func from(_ outcome: HoldOutcome, heldMs: Int) -> LastHold? {
        outcome.isStop ? LastHold(ms: heldMs, outcome: outcome) : nil
    }

    var text: String {
        outcome == .capReached
            ? "last stop sent at the \(Int(DictationKey.holdCap)) s cap"
            : String(format: "last stop held %.2f s for your last words", Double(ms) / 1000)
    }
}

/// The panel's orange "Mac busy" caption: the raw mic stood in for late processing within the
/// last `seconds` (1.4.1).
enum BusyCaption {
    static let seconds: TimeInterval = 10
    static let text = "Mac busy: passing your mic unfiltered"

    static func show(lastUnfiltered: TimeInterval?, now: TimeInterval) -> Bool {
        guard let lastUnfiltered else { return false }
        return now - lastUnfiltered <= seconds
    }
}

/// Raycast's dictation indicator, the ground truth for "dictating" (1.4.2, Caleb 15 Dec 2026).
/// Raycast reads the virtual mic for a minute or more around a dictation, so "an app reads the
/// mic" can't tell dictating from not (1.4.1's check tripped wrongly live). While Raycast dictates
/// it shows one small on-screen window at window layer 101: 120 x 36 pt, briefly 10 x 10 as it
/// appears (sampled live 15 Dec: up 13:58:34.237, gone 13:58:40.532 after F18).
/// RaycastHUDWatcher polls the on-screen window list (owner, layer, size only; no titles or
/// content) 10 times a second, only while an app reads the virtual mic, and feeds `observe`.
struct RaycastHUD {
    static let bundleID = "com.raycast.macos"
    static let ownerName = "Raycast"
    static let layer = 101
    static let maxHeight = 80.0
    /// A sighting older than this (polls stopped or fell behind) is "not known".
    static let staleAfter: TimeInterval = 0.5
    /// After a passed start, "dictating" until the indicator appears, at most this long.
    static let optimisticSeconds: TimeInterval = 1.0
    /// Starts passed with no indicator ever seen before F18 stops being held.
    static let startsBeforeGivingUp = 3

    /// One on-screen window: is it Raycast's dictation indicator? By owner process id when
    /// Raycast's ids are known (`raycastPIDs` non-empty), else by owner name.
    static func isIndicator(ownerPID: Int32, ownerName: String?, layer: Int, height: Double,
                            raycastPIDs: Set<Int32>) -> Bool {
        guard layer == Self.layer, height > 0, height < maxHeight else { return false }
        return raycastPIDs.isEmpty ? ownerName == Self.ownerName : raycastPIDs.contains(ownerPID)
    }

    private var visible = false
    private var seenAt: TimeInterval?
    private var optimisticUntil: TimeInterval?
    private(set) var everSeen = false
    private(set) var startsWithoutSighting = 0

    /// One poll's answer.
    mutating func observe(visible: Bool, now: TimeInterval) {
        self.visible = visible
        seenAt = now
        if visible {
            everSeen = true
            optimisticUntil = nil
        }
    }

    /// A start was just passed through: Raycast is about to show its indicator.
    mutating func startPassed(now: TimeInterval) {
        optimisticUntil = now + Self.optimisticSeconds
        if !everSeen { startsWithoutSighting += 1 }
    }

    /// The indicator is up, by a fresh poll; nil when not known (no poll, or a stale one).
    func indicatorVisible(now: TimeInterval) -> Bool? {
        guard let seenAt, now - seenAt <= Self.staleAfter else { return nil }
        return visible
    }

    /// The tap's "is this press a stop?": a fresh sighting, or a start passed under a second ago.
    func dictating(now: TimeInterval) -> Bool {
        if let until = optimisticUntil, now < until { return true }
        return indicatorVisible(now: now) == true
    }

    /// Never seen after several starts: Raycast changed, or doesn't use the virtual mic.
    var indicatorMissing: Bool { !everSeen && startsWithoutSighting >= Self.startsBeforeGivingUp }
}

/// Where "delivered" is, in samples at 48 kHz (the output timeline's rate).
enum DeliveryMath {
    static let rate = 48000.0
    /// One buffer of the reading app's own tap (4800 frames, 100 ms): AVAudioEngine input taps on
    /// macOS commonly deliver 100 ms buffers whatever size is asked for, and a stop may drop a
    /// part-filled one. The reading app's buffer sizes can't be read from outside it, so this is
    /// a stated allowance, not a measurement.
    static let consumerTapFrames = 4800
    /// Voice filter and noise filter chains return chunks of varying length, with a model
    /// delay the app doesn't know: 100 ms extra (not measured; these modes aren't the default).
    static let variableChainAllowance = 4800

    /// The timeline position of the first mic sample after the press: every mic frame captured
    /// before it (`capturedMicFrames`, at the mic's rate, counted where the input callback
    /// writes, so a block the feeder holds is included), converted to 48 kHz and rounded up;
    /// never below what has been fed (`head`).
    static func pressPosition(head: UInt64, capturedMicFrames: UInt64, micRate: Double) -> UInt64 {
        let converted = micRate > 0 ? UInt64((Double(capturedMicFrames) * rate / micRate).rounded(.up)) : capturedMicFrames
        return max(head, converted)
    }

    /// The reader position at which the hold may send. Exact chains (Off, the gates) place mic
    /// sample x at timeline position x + rawLead (the gate's look-ahead), processed or raw.
    static func target(press: UInt64, rawLead: UInt32, exact: Bool, marginSamples: Int) -> UInt64 {
        press + UInt64(rawLead) + UInt64(exact ? 0 : variableChainAllowance) + UInt64(max(0, marginSamples))
    }

    /// After the reader plays a sample, it still has to reach the reading app:
    /// - `micInFlightFrames`: sound already at the mic at the press but not yet in our input
    ///   callback (the mic's latency, safety offset and I/O buffer), at the mic's rate;
    /// - `virtualOutFrames`: our output's I/O buffer plus the virtual mic's output latency and
    ///   safety offset (the driver stores it for the sample time it's due);
    /// - `virtualInFrames`: the virtual mic's input latency and safety offset plus one I/O buffer
    ///   for the reading app's read;
    /// - one consumer tap buffer (`consumerTapFrames`).
    /// Unreadable or negative values count as 0.
    static func marginSamples(micInFlightFrames: Int, micRate: Double, virtualOutFrames: Int, virtualInFrames: Int) -> Int {
        let mic = micRate > 0 ? Int((Double(max(0, micInFlightFrames)) * rate / micRate).rounded()) : max(0, micInFlightFrames)
        return mic + max(0, virtualOutFrames) + max(0, virtualInFrames) + consumerTapFrames
    }
}
