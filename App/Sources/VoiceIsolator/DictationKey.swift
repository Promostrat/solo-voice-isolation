import Foundation

/// F18 dictation tail-saver (Promostrat fork, 1.4.0, Caleb 15 Dec 2026).
///
/// Raycast dictation starts and stops on plain F18. Audio reaches Raycast about 0.5 s behind his
/// voice (the gate's 300 ms look-ahead, the chunk and the cushion), so stopping right after the
/// last word lost the tail. While the app runs, an event tap (DictationKeyTap) sees F18 first:
/// - **Start** (the cached answer says no app reads the virtual mic, ListenerCache): F18 passes
///   straight through, and the real mic is opened at once so the first words aren't clipped.
/// - **Stop** (the cached answer says an app reads): the press and its release are swallowed. Off
///   the tap's callback, macOS is asked afresh; if nobody really reads, it was a start after all
///   and F18 is sent at once. Otherwise, once
///   every mic sample heard before the press has been played into the virtual mic, plus a margin
///   for the driver and the reading app, the tap posts its own F18 (tagged, so it passes
///   through). Never later than `holdCap`.
/// - After a held stop is sent, if the app is still reading the virtual mic `verifyAfter` later,
///   the stop didn't work: the feature switches to plain pass-through for the rest of the app's
///   session (Settings says so).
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
    /// After a held stop is sent, the app should have stopped reading the virtual mic by then.
    static let verifyAfter: TimeInterval = 1.5
    /// The tap's callback must decide quickly: a decision this slow (macOS may already have
    /// passed the key on) cancels the hold and passes the key.
    static let slowDecision: TimeInterval = 0.3

    /// One diagnostics line per held F18 (no key content beyond F18).
    static func logLine(_ outcome: HoldOutcome, heldMs: Int) -> String {
        let why: String
        switch outcome {
        case .notListening:
            return "F18 start sent after \(heldMs) ms (no app was really reading the virtual mic)"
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
    /// The cached answer says an app reads the virtual mic. May be stale: confirmed off the
    /// callback (`DictationKeyRules.confirm`).
    var maybeListening: Bool
    /// Nil when audio isn't running or positions aren't known yet: then F18 is never held.
    var target: DeliveryTarget?
}

enum PassReason: Equatable {
    case notF18, ownEvent, modifiers, featureOff, release, repeatOfPassedPress
    /// Start: no app reads the virtual mic (cached answer).
    case noAppListening
    /// An app may listen but audio positions aren't available: never swallow without a sure send.
    case audioNotRunning
    /// Another tool re-posted our F18 without our tag (`DictationKey.echoWindow`).
    case echoOfOwnSend
    /// A held stop didn't stop the app earlier this session: plain pass-through from then on.
    case notResponding
}

enum SwallowReason: Equatable {
    case releaseOfHeldPress, repeatOfHeldPress
    /// Pressed again while a stop is held: see `DictationKeyRules`.
    case pressedDuringHold
}

enum KeyDecision: Equatable {
    case pass(PassReason)
    case swallow(SwallowReason)
    /// Swallow this press and hold it until the target is delivered (after `confirm`).
    case hold(DeliveryTarget)

    /// A start: open the real mic now so the first words aren't clipped.
    var prewarmsMic: Bool { self == .pass(.noAppListening) }

    /// The diagnostics line for this decision, if it gets one.
    var logLine: String? {
        switch self {
        case .pass(.noAppListening): return "F18 passed through: no app listening"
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
    /// macOS says no app reads the virtual mic: the press was a start; send at once.
    case notListening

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
/// - After `notResponding`, every F18 passes.
struct DictationKeyRules {
    struct Hold: Equatable {
        var target: DeliveryTarget
        var started: TimeInterval
        var id: Int
        /// macOS confirmed an app reads the virtual mic.
        var confirmed = false
    }

    private(set) var hold: Hold?
    /// The current press of F18 was swallowed, so its release and repeats are too.
    private(set) var swallowingPress = false
    /// When our last F18 was posted.
    private(set) var lastSent: TimeInterval?
    /// When to check that the last held stop worked (nil: nothing to check).
    private(set) var verifyAt: TimeInterval?
    /// A held stop didn't stop the app: pass F18 through from now on.
    private(set) var notResponding = false
    private var nextID = 0
    /// Fresh F18 presses so far (not echoes): a check whose answer arrives after another press
    /// is moot.
    private(set) var realPresses = 0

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
            // A real press after our send: the app's state is his again, so the check is moot.
            verifyAt = nil
            realPresses += 1
            if hold != nil {
                swallowingPress = true
                return .swallow(.pressedDuringHold)
            }
            guard featureOn else { return .pass(.featureOff) }
            guard !notResponding else { return .pass(.notResponding) }
            let c = context()
            guard c.maybeListening else { return .pass(.noAppListening) }
            guard let target = c.target else { return .pass(.audioNotRunning) }
            nextID += 1
            hold = Hold(target: target, started: now, id: nextID)
            swallowingPress = true
            return .hold(target)
        }
    }

    /// macOS's answer for hold `id`: nobody reads the virtual mic, so the press was a start
    /// (send now); otherwise keep holding.
    mutating func confirm(id: Int, listening: Bool, now: TimeInterval) -> HoldStep {
        guard let h = hold, h.id == id else { return .idle }
        guard !listening else {
            hold?.confirmed = true
            return .wait
        }
        hold = nil
        return .send(.notListening, heldMs: Self.ms(now - h.started))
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

    /// Our F18 went out at `now`; for a stop, check later that it worked.
    mutating func noteSent(_ outcome: HoldOutcome, now: TimeInterval) {
        lastSent = now
        verifyAt = outcome.isStop ? now + DictationKey.verifyAfter : nil
    }

    /// Once, when the check of the last stop is due: the press count to hand back to `verified`.
    mutating func verifyDue(now: TimeInterval) -> Int? {
        guard let at = verifyAt, now >= at else { return nil }
        verifyAt = nil
        return realPresses
    }

    /// The check's answer: the app still reads the virtual mic after our stop, so it ignored it.
    /// Moot if F18 was pressed since the check started. Returns true when this switched the tap
    /// to pass-through.
    mutating func verified(stillListening: Bool, pressesAtCheck: Int) -> Bool {
        guard stillListening, !notResponding, pressesAtCheck == realPresses else { return false }
        notResponding = true
        return true
    }

    /// The tap needs its poll timer: a hold or a pending check.
    var needsPolling: Bool { hold != nil || verifyAt != nil }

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
    /// A held F18 didn't stop the dictating app: F18 passes straight through until the app
    /// restarts.
    case notResponding

    var logText: String {
        switch self {
        case .off: return "off"
        case .needsPermission: return "needs Accessibility permission (F18 passes straight through)"
        case .active: return "on"
        case .failed: return "couldn't watch the key (F18 passes straight through)"
        case .notResponding: return "Raycast didn't respond to the held F18; passing F18 straight through"
        }
    }
}

extension DictationKeyState {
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

/// Whether an app reads the virtual mic, as the F18 tap sees it inside its callback (1.4.1).
/// The main thread stores macOS's answer each time it evaluates who needs the mic (every listener
/// event, and every 2 s while the virtual mic runs). The driver's own count is not used: live on
/// 15 Dec it read 0 while Raycast was listening (and earlier stuck at 1). Right after a start is
/// passed the answer is "listening" for `optimisticSeconds` (Raycast is about to open the mic),
/// so the next press is treated as a stop even if the main thread hasn't seen Raycast yet; a
/// wrong "listening" costs only the background check's ~20 ms before F18 is sent.
struct ListenerCache {
    static let optimisticSeconds: TimeInterval = 4

    private var listening = false
    private var optimisticUntil: TimeInterval?

    /// The main thread's latest answer. A real "listening" ends the optimistic window, so a
    /// later "nobody" (Raycast stopped) counts at once.
    mutating func set(listening: Bool) {
        self.listening = listening
        if listening { optimisticUntil = nil }
    }

    /// A start was just passed through.
    mutating func markStarting(now: TimeInterval) {
        optimisticUntil = now + Self.optimisticSeconds
    }

    func value(now: TimeInterval) -> Bool {
        if listening { return true }
        if let until = optimisticUntil, now < until { return true }
        return false
    }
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
