// Headless test of the F18 tap (App/Sources/VoiceIsolator/DictationKeyTap.swift): the tap's own
// thread and run loop run for real, with a fake tap (a plain mach port that never receives
// anything) instead of a system event tap, and a recorder instead of posting. Real CGEvent objects
// are built and handed to the tap's handler on its thread. No tap is installed and nothing is
// posted, so the owner's keyboard is never touched.
//   swiftc -parse-as-library App/Sources/VoiceIsolator/DictationKey.swift \
//     App/Sources/VoiceIsolator/DictationKeyTap.swift Tests/dictation_key_tap_test.swift \
//     -o /tmp/dictation_key_tap_test && /tmp/dictation_key_tap_test
// Takes about 25 s (it waits out the 2 s cap, the 1.5 s check and short watch windows).
import CoreGraphics
import Foundation

@main
enum DictationKeyTapTest {
    static var failures = 0

    static func check(_ ok: Bool, _ what: String, line: Int = #line) {
        if !ok {
            failures += 1
            print("FAIL (line \(line)): \(what)")
        }
    }

    /// Fake app and system. Called from the tap thread and the check queue: everything locked.
    final class Fake: @unchecked Sendable {
        private let lock = NSLock()
        private var _cached = true
        private var _indicator: Bool? = true
        private var _missing = false
        private var _target: DeliveryTarget? = DeliveryTarget(position: 1000, session: 3)
        private var _played: UInt64 = 0
        private var _canPost = true
        private var _targetDelay: TimeInterval = 0
        private(set) var prewarms = 0
        private(set) var notResponding = 0
        private(set) var logs: [String] = []
        private(set) var posted: [CGEvent] = []
        private(set) var order: [String] = []
        private(set) var enables: [Bool] = []
        private(set) var missingReports = 0
        private(set) var stops: [(HoldOutcome, Int)] = []

        func set(_ body: (Fake) -> Void) { lock.lock(); body(self); lock.unlock() }
        var cached: Bool { get { locked { _cached } } set { set { $0._cached = newValue } } }
        var indicator: Bool? { get { locked { _indicator } } set { set { $0._indicator = newValue } } }
        var missing: Bool { get { locked { _missing } } set { set { $0._missing = newValue } } }
        var target: DeliveryTarget? { get { locked { _target } } set { set { $0._target = newValue } } }
        var played: UInt64 { get { locked { _played } } set { set { $0._played = newValue } } }
        var canPost: Bool { get { locked { _canPost } } set { set { $0._canPost = newValue } } }
        var targetDelay: TimeInterval { get { locked { _targetDelay } } set { set { $0._targetDelay = newValue } } }
        func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }
        func snapshot() -> (posted: [CGEvent], logs: [String], prewarms: Int, notResponding: Int) {
            locked { (posted, logs, prewarms, notResponding) }
        }

        func hooks() -> DictationKeyHooks {
            DictationKeyHooks(
                dictation: { [self] in locked { order.append("cached"); return (_cached, _missing) } },
                indicatorVisible: { [self] in locked { _indicator } },
                pressTarget: { [self] in
                    let delay = locked { _targetDelay }
                    if delay > 0 { usleep(useconds_t(delay * 1_000_000)) }
                    return locked { order.append("target"); return _target }
                },
                played: { [self] session in locked { session == _target?.session ? _played : nil } },
                // As AppController's hook: warm the mic; the next press is a stop for a moment.
                startPassed: { [self] in locked { prewarms += 1; _cached = true } },
                stopSent: { [self] outcome, ms in locked { stops.append((outcome, ms)) } },
                notResponding: { [self] in locked { notResponding += 1 } },
                indicatorMissing: { [self] in locked { missingReports += 1 } },
                log: { [self] line in locked { logs.append(line) } })
        }

        func system() -> DictationKeyTapSystem {
            DictationKeyTapSystem(
                makeTap: { _, _, _ in CFMachPortCreate(nil, { _, _, _, _ in }, nil, nil) },
                enable: { [self] _, on in locked { enables.append(on) } },
                post: { [self] e in locked { posted.append(e) } },
                canPost: { [self] in locked { _canPost } })
        }
    }

    static func key(_ code: Int64, down: Bool, flags: CGEventFlags = [], repeating: Bool = false, tag: Int64 = 0) -> CGEvent {
        let e = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: down)!
        e.flags = flags
        if repeating { e.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
        if tag != 0 { e.setIntegerValueField(.eventSourceUserData, value: tag) }
        return e
    }

    static let f18 = DictationKey.keyCode
    static let esc = DictationKey.escapeKeyCode

    /// Hands `e` to the tap on its own thread; true if it was passed on.
    static func passes(_ tap: DictationKeyTap, _ e: CGEvent) -> Bool {
        tap.onTapThread { tap.handle(type: e.type, event: e) != nil } ?? false
    }

    static func notice(_ tap: DictationKeyTap, _ type: CGEventType) -> Bool {
        let e = CGEvent(source: nil)!
        return tap.onTapThread { tap.handle(type: type, event: e) != nil } ?? false
    }

    static func waitUntil(_ seconds: Double, _ done: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while !done() && Date() < end { usleep(2000) }
    }

    static func started(_ f: Fake, watchWindow: TimeInterval = DictationKey.watchWindow) -> DictationKeyTap {
        let tap = DictationKeyTap(hooks: f.hooks(), system: f.system(), watchWindow: watchWindow)
        check(tap.start(), "fake tap starts")
        return tap
    }

    static func main() {
        otherKeysAndStarts()
        modifiers()
        heldStop()
        notDictatingOrUnknown()
        indicatorMissing()
        slowDecision()
        tapTimeouts()
        capAndAudioStopped()
        verificationAndEcho()
        slowRaycast()
        pressDuringWatch()
        unknownDuringWatch()
        rearm()
        escape()
        cannotPost()
        stopFlushes()
        refusedTap()
        let built = DictationKeyTap.makeF18(down: true, flags: .maskSecondaryFn)
        check(built?.getIntegerValueField(.eventSourceUserData) == DictationKey.syntheticTag, "built F18 tagged")
        if failures > 0 {
            print("dictation_key_tap_test: \(failures) failure(s)")
            exit(1)
        }
        print("dictation_key_tap_test: all passed")
    }

    static func otherKeysAndStarts() {
        let f = Fake()
        let tap = started(f)
        defer { tap.stop() }
        check(passes(tap, key(0, down: true)) && passes(tap, key(80, down: true)), "other keys pass")
        check(f.locked { f.order.isEmpty }, "other keys read nothing")
        // Start: Raycast's indicator isn't up: passes at once and warms the mic.
        f.cached = false
        check(passes(tap, key(f18, down: true, flags: .maskSecondaryFn)), "start passes")
        check(f.snapshot().prewarms == 1, "start warmed the mic")
        check(f.snapshot().logs.last == "F18 passed through: Raycast not dictating", "start logged")
        // The press position is read before the cached answer (the press is "now").
        check(f.locked { f.order } == ["target", "cached"], "target read first: \(f.locked { f.order })")
        // The fake's warm-up hook marks the app as about to listen (as AppController's does;
        // ListenerCache is tested in dictation_key_test): its autorepeat still passes.
        check(passes(tap, key(f18, down: true, repeating: true)), "repeat of a passed start passes")
        check(passes(tap, key(f18, down: false)), "start release passes")
        usleep(50_000)
        check(f.snapshot().posted.isEmpty, "nothing posted on a start")
        // Optimistic after the start (1.4.1): the next press is a stop, held.
        check(!passes(tap, key(f18, down: true)), "the press after a start is held as a stop")
    }

    static func modifiers() {
        let f = Fake()
        let tap = started(f)
        defer { tap.stop() }
        for (name, flag) in [("Cmd", CGEventFlags.maskCommand), ("Option", .maskAlternate),
                             ("Control", .maskControl), ("Shift", .maskShift)] {
            check(passes(tap, key(f18, down: true, flags: flag)), "\(name)+F18 passes")
            check(passes(tap, key(f18, down: false)), "\(name)+F18 release passes")
        }
        check(f.locked { f.order.isEmpty }, "no checks for other shortcuts")
    }

    /// Stop: press, repeat, release and a second press swallowed; sent once delivered; tagged.
    static func heldStop() {
        let f = Fake()
        let tap = started(f)
        defer { tap.stop() }
        check(!passes(tap, key(f18, down: true, flags: [.maskAlphaShift, .maskSecondaryFn])), "stop swallowed")
        check(!passes(tap, key(f18, down: true, repeating: true)), "repeat swallowed")
        check(!passes(tap, key(f18, down: false)), "release swallowed")
        check(!passes(tap, key(f18, down: true)), "second press during the hold swallowed")
        check(!passes(tap, key(f18, down: false)), "its release swallowed")
        waitUntil(0.15) { !f.snapshot().posted.isEmpty }
        check(f.snapshot().posted.isEmpty, "nothing sent before the audio is delivered")
        check(f.snapshot().prewarms == 0, "a stop never warms the mic")
        f.played = 1000
        waitUntil(1) { f.snapshot().posted.count >= 2 }
        let posted = f.snapshot().posted
        check(posted.count == 2, "one F18 down + up sent: \(posted.count)")
        if posted.count == 2 {
            let (d, u) = (posted[0], posted[1])
            check(d.type == .keyDown && u.type == .keyUp, "down then up")
            check(d.getIntegerValueField(.keyboardEventKeycode) == f18 && u.getIntegerValueField(.keyboardEventKeycode) == f18, "both F18")
            check(d.getIntegerValueField(.eventSourceUserData) == DictationKey.syntheticTag
                  && u.getIntegerValueField(.eventSourceUserData) == DictationKey.syntheticTag, "both tagged")
            check(d.flags.contains(.maskAlphaShift) && u.flags.contains(.maskAlphaShift) && !d.flags.contains(.maskCommand),
                  "held press's flags reused (caps lock on here): \(d.flags)")
            check(passes(tap, d) && passes(tap, u), "own events pass through the tap")
        }
        let logs = f.snapshot().logs
        check(logs.contains { $0.hasPrefix("F18 stop held ") && $0.hasSuffix(" ms (audio delivered)") }, "hold logged: \(logs)")
        check(logs.contains("F18 pressed again during a hold: ignored"), "second press logged")
        let stops = f.locked { f.stops }
        check(stops.count == 1 && stops.first?.0 == .delivered && (stops.first?.1 ?? -1) >= 0, "panel told of the held stop: \(stops)")
    }

    /// Indicator not up, or not known (stale or never polled): F18 passes at once, never held.
    static func notDictatingOrUnknown() {
        let f = Fake()
        f.cached = false // RaycastHUD.dictating is false for "absent" and for "unknown"
        f.played = 1000
        let tap = started(f)
        defer { tap.stop() }
        check(passes(tap, key(f18, down: true)), "passes at once")
        check(passes(tap, key(f18, down: false)), "its release passes")
        usleep(100_000)
        check(f.snapshot().posted.isEmpty, "nothing held or sent")
        check(f.snapshot().prewarms == 1, "a start warms the mic")
    }

    /// Raycast's indicator never seen after several starts: F18 passes, said once.
    static func indicatorMissing() {
        let f = Fake()
        f.missing = true
        f.played = 1000
        let tap = started(f)
        defer { tap.stop() }
        check(passes(tap, key(f18, down: true)), "indicator missing: passes even if 'dictating'")
        check(passes(tap, key(f18, down: false)), "release passes")
        usleep(350_000)
        check(passes(tap, key(f18, down: true)), "again")
        _ = passes(tap, key(f18, down: false))
        usleep(100_000)
        check(f.snapshot().posted.isEmpty, "nothing held")
        check(f.locked { f.missingReports } == 1, "reported to the app once")
        check(f.snapshot().logs.filter { $0 == "Raycast's dictation indicator not found; F18 not held" }.count == 1, "logged once")
        check(f.snapshot().prewarms == 2, "still warms the mic")
    }

    /// I1: a decision slower than 300 ms (macOS may have passed the key already) never holds.
    static func slowDecision() {
        let f = Fake()
        f.targetDelay = 0.35
        let tap = started(f)
        defer { tap.stop() }
        check(passes(tap, key(f18, down: true)), "slow decision: the key passes")
        f.targetDelay = 0
        f.played = 1000
        check(passes(tap, key(f18, down: false)), "its release passes")
        usleep(200_000)
        check(f.snapshot().posted.isEmpty, "no hold, nothing sent")
        check(f.snapshot().logs.contains { $0.hasPrefix("F18 passed through: deciding took ") }, "logged: \(f.snapshot().logs)")
    }

    /// A tap timeout during a hold cancels it (macOS delivered the original); the tap is turned
    /// back on; "turned off" is logged at most once a minute.
    static func tapTimeouts() {
        let f = Fake()
        let tap = started(f)
        defer { tap.stop() }
        check(f.locked { f.enables } == [true], "enabled at start")
        check(!passes(tap, key(f18, down: true)), "stop swallowed")
        check(notice(tap, .tapDisabledByTimeout), "timeout notice passes")
        check(f.locked { f.enables } == [true, true], "turned back on after the timeout")
        f.played = 1000
        usleep(200_000)
        check(f.snapshot().posted.isEmpty, "no second F18 for a press macOS already delivered")
        check(f.snapshot().logs.contains("F18 hold cancelled: macOS passed the key on after a tap timeout"), "cancel logged")
        check(passes(tap, key(f18, down: false)), "its release passes")
        // User input: turned back on; a hold isn't cancelled.
        f.played = 0
        check(!passes(tap, key(f18, down: true)), "stop swallowed")
        check(notice(tap, .tapDisabledByUserInput), "user-input notice passes")
        check(f.locked { f.enables.count } == 3, "turned back on after user input")
        f.played = 1000
        waitUntil(1) { f.snapshot().posted.count >= 2 }
        check(f.snapshot().posted.count == 2, "hold survives a user-input disable")
        let offLines = f.snapshot().logs.filter { $0.contains("turned off by macOS") }
        check(offLines.count == 1, "turned-off logged once per minute: \(offLines)")
    }

    static func capAndAudioStopped() {
        let f = Fake()
        let tap = started(f)
        defer { tap.stop() }
        let t0 = Date()
        check(!passes(tap, key(f18, down: true)), "stop swallowed")
        waitUntil(3) { f.snapshot().posted.count >= 2 }
        let waited = Date().timeIntervalSince(t0)
        check(f.snapshot().posted.count == 2 && waited >= 1.95 && waited < 2.3, "sent at the 2 s cap: \(waited) s")
        check(f.snapshot().logs.contains { $0.hasSuffix("(cap reached)") }, "cap logged")
        _ = passes(tap, key(f18, down: false))
        // Raycast finishes (its indicator goes) and the capped stop's watch ends: a press while it
        // is still up would pass straight through (review I1), not start the hold below.
        f.indicator = false
        waitUntil(2) { tap.onTapThread { tap.pollingInterval } == .some(nil) }
        f.indicator = true
        let before = f.snapshot().posted.count
        check(!passes(tap, key(f18, down: true)), "stop swallowed")
        f.target = DeliveryTarget(position: 1000, session: 4) // the hold's session is gone
        waitUntil(0.5) { f.snapshot().posted.count >= before + 2 }
        check(f.snapshot().posted.count == before + 2, "sent when the audio stopped")
        check(f.snapshot().logs.contains { $0.hasSuffix("(audio stopped)") }, "logged")
        check(f.locked { f.stops.map(\.0) } == [.capReached], "the panel hears of the capped stop only, not the audio-stopped send")
        _ = passes(tap, key(f18, down: false))
        // No positions: passes (never swallowed without a sure send).
        f.target = nil
        usleep(400_000) // out of the echo window
        check(passes(tap, key(f18, down: true)), "no audio: passes")
        check(f.snapshot().logs.last == "F18 passed through: audio not running", "logged")
    }

    /// 1.6.3: Raycast's indicator still up 1.5 s after our stop is watched, not tripped: only up
    /// for the whole watch window trips (a 3 s window here; 60 s in the app). Gone, or not known:
    /// nothing changes. An untagged F18 right after our own passes (no loop).
    static func verificationAndEcho() {
        let f = Fake()
        f.played = 1000
        let tap = started(f, watchWindow: 3)
        defer { tap.stop() }
        let sent = Date()
        check(!passes(tap, key(f18, down: true)), "stop swallowed")
        waitUntil(1) { f.snapshot().posted.count >= 2 }
        check(passes(tap, key(f18, down: true)), "an untagged F18 right after ours passes (echo)")
        check(passes(tap, key(f18, down: false)), "its release passes")
        waitUntil(2.5) { f.snapshot().logs.contains(StopCheck.stillFinishing.logLine!) }
        check(f.snapshot().logs.contains("F18 stop: Raycast still finishing after 1.5 s; watching"), "still up at 1.5 s: logged, watching")
        check(f.snapshot().notResponding == 0, "not tripped at 1.5 s")
        check(tap.onTapThread { tap.pollingInterval } == DictationKeyTap.watchPollInterval, "watching polls coarsely")
        waitUntil(3) { f.snapshot().notResponding > 0 }
        let tripAfter = Date().timeIntervalSince(sent)
        check(tripAfter >= 2.9, "trips only at the window's end (\(tripAfter) s)")
        check(f.snapshot().notResponding == 1, "indicator up for the whole window: reported")
        check(f.snapshot().logs.contains(StopCheck.notResponding.logLine!), "logged")
        check(f.snapshot().logs.filter { $0 == StopCheck.stillFinishing.logLine! }.count == 1, "still-finishing logged once")
        let posted = f.snapshot().posted.count
        check(passes(tap, key(f18, down: true)), "F18 passes from now on")
        check(passes(tap, key(f18, down: false)), "and its release")
        usleep(100_000)
        check(f.snapshot().posted.count == posted, "nothing held or sent any more")

        // The indicator went away (Raycast stopped, while still reading the mic): all good.
        // And when it isn't known (polling stopped): never trips.
        for (name, after): (String, Bool?) in [("gone", false), ("unknown", nil)] {
            let g = Fake()
            g.played = 1000
            let tap2 = started(g, watchWindow: 1.6)
            check(!passes(tap2, key(f18, down: true)), "\(name): stop swallowed")
            waitUntil(1) { g.snapshot().posted.count >= 2 }
            g.indicator = after
            usleep(1_800_000)
            check(g.snapshot().notResponding == 0, "\(name): no switch")
            check(tap2.onTapThread { tap2.pollingInterval } == .some(nil), "\(name): watch over, not polling")
            g.cached = true
            check(!passes(tap2, key(f18, down: true)), "\(name): still holding stops")
            tap2.stop()
        }
    }

    /// 1.6.3 (live 16-17 Dec): Raycast still finishing 1.5 s after the stop, gone a little later,
    /// with the app's own 60 s window: no trip, logged, and the next stop is held again.
    static func slowRaycast() {
        let f = Fake()
        f.played = 1000
        let tap = started(f)
        defer { tap.stop() }
        let sent = Date()
        check(!passes(tap, key(f18, down: true)), "stop swallowed")
        check(!passes(tap, key(f18, down: false)), "its release swallowed")
        waitUntil(1) { f.snapshot().posted.count >= 2 }
        waitUntil(2.5) { f.snapshot().logs.contains(StopCheck.stillFinishing.logLine!) }
        check(f.snapshot().logs.contains(StopCheck.stillFinishing.logLine!), "still finishing: logged")
        usleep(UInt32(max(0, 2.6 - Date().timeIntervalSince(sent)) * 1_000_000))
        check(f.snapshot().notResponding == 0, "up at 2.6 s: no trip")
        f.indicator = false
        waitUntil(1.5) { f.snapshot().logs.contains { $0.hasPrefix("Raycast finished ") } }
        let line = f.snapshot().logs.first { $0.hasPrefix("Raycast finished ") }
        check(line?.hasSuffix(" s after the held stop") == true, "finished: logged (\(line ?? "none"))")
        check(f.snapshot().notResponding == 0, "no trip")
        check(tap.onTapThread { tap.pollingInterval } == .some(nil), "watch over, not polling")
        f.indicator = true
        f.played = 0
        check(!passes(tap, key(f18, down: true)), "the next stop is held")
    }

    /// 1.6.3 review I1: his own F18 while Raycast is still finishing passes straight through (with
    /// its repeat and release; logged once), never held; the watch then never trips and ends when
    /// the indicator goes away.
    static func pressDuringWatch() {
        let f = Fake()
        f.played = 1000
        let tap = started(f, watchWindow: 3)
        defer { tap.stop() }
        check(!passes(tap, key(f18, down: true)), "stop swallowed")
        check(!passes(tap, key(f18, down: false)), "its release swallowed")
        waitUntil(1) { f.snapshot().posted.count >= 2 }
        waitUntil(2.5) { f.snapshot().logs.contains(StopCheck.stillFinishing.logLine!) }
        f.played = 0
        let posted = f.snapshot().posted.count
        check(passes(tap, key(f18, down: true)), "his press while Raycast finishes: passed straight through")
        check(passes(tap, key(f18, down: true, repeating: true)), "its repeat passes")
        check(passes(tap, key(f18, down: false)), "its release passes")
        let line = "F18 pressed while Raycast was still finishing: passed straight through"
        check(f.snapshot().logs.contains(line), "logged")
        usleep(400_000)
        check(passes(tap, key(f18, down: true)), "a second press passes too")
        check(passes(tap, key(f18, down: false)), "and its release")
        check(f.snapshot().logs.filter { $0 == line }.count == 1, "logged once per watch")
        usleep(1_200_000) // past the 3 s window
        check(f.snapshot().notResponding == 0, "his presses keep the watch from tripping")
        check(f.snapshot().posted.count == posted, "nothing held or sent for his presses")
        f.indicator = false
        waitUntil(1.5) { f.snapshot().logs.contains { $0.hasPrefix("Raycast finished ") } }
        check(tap.onTapThread { tap.pollingInterval } == .some(nil), "gone: watch over, not polling")
        f.indicator = true
        check(!passes(tap, key(f18, down: true)), "the next stop is held again")
    }

    /// Review M2: the indicator no longer known during a watch ends it, logged once.
    static func unknownDuringWatch() {
        let f = Fake()
        f.played = 1000
        let tap = started(f, watchWindow: 3)
        defer { tap.stop() }
        check(!passes(tap, key(f18, down: true)), "stop swallowed")
        waitUntil(1) { f.snapshot().posted.count >= 2 }
        waitUntil(2.5) { f.snapshot().logs.contains(StopCheck.stillFinishing.logLine!) }
        f.indicator = nil
        waitUntil(1.5) { f.snapshot().logs.contains { $0.hasPrefix("Raycast's indicator no longer known ") } }
        let lines = f.snapshot().logs.filter { $0.hasPrefix("Raycast's indicator no longer known ") }
        check(lines.count == 1 && lines[0].hasSuffix(" s after the held stop; stopped watching"), "logged once: \(lines)")
        usleep(1_200_000)
        check(f.snapshot().notResponding == 0, "never trips")
        check(tap.onTapThread { tap.pollingInterval } == .some(nil), "not polling")
    }

    /// 1.6.3: a trip lasts only until the tap is replaced (the setting off and on).
    static func rearm() {
        let f = Fake()
        f.played = 1000
        let tap = started(f, watchWindow: 1.6)
        check(!passes(tap, key(f18, down: true)), "stop swallowed")
        waitUntil(1) { f.snapshot().posted.count >= 2 }
        waitUntil(2.5) { f.snapshot().notResponding > 0 }
        check(f.snapshot().notResponding == 1, "tripped")
        tap.stop()
        let fresh = started(f)
        defer { fresh.stop() }
        f.cached = true
        f.played = 0
        check(!passes(fresh, key(f18, down: true)), "a new tap holds again")
    }

    /// M4: Escape during a hold: the held F18 first, then the Escape.
    static func escape() {
        let f = Fake()
        let tap = started(f)
        defer { tap.stop() }
        check(passes(tap, key(esc, down: true)), "Escape without a hold passes")
        check(!passes(tap, key(f18, down: true)), "stop swallowed")
        check(!passes(tap, key(esc, down: true)), "Escape during the hold is re-sent after F18")
        let posted = f.snapshot().posted
        check(posted.count == 3, "F18 down, F18 up, Escape: \(posted.count)")
        if posted.count == 3 {
            check(posted.map { $0.getIntegerValueField(.keyboardEventKeycode) } == [f18, f18, esc], "order F18, F18, Escape")
            check(posted[2].type == .keyDown && posted[2].getIntegerValueField(.eventSourceUserData) == DictationKey.syntheticTag,
                  "Escape re-sent tagged")
            check(passes(tap, posted[2]), "our Escape passes the tap")
        }
        check(passes(tap, key(esc, down: false)), "Escape's release passes")
        check(f.snapshot().logs.contains { $0.hasSuffix("(sent early: Escape pressed)") }, "logged")
    }

    /// M2: without permission to post, the log says so (never "sent").
    static func cannotPost() {
        let f = Fake()
        f.canPost = false
        f.played = 1000
        let tap = started(f)
        defer { tap.stop() }
        check(!passes(tap, key(f18, down: true)), "stop swallowed")
        waitUntil(1) { f.snapshot().logs.contains { $0.contains("could NOT be sent") } }
        check(f.snapshot().posted.isEmpty, "nothing posted")
        check(f.snapshot().logs.contains { $0.contains("(audio delivered); F18 could NOT be sent (no permission to post keys)") },
              "logged honestly: \(f.snapshot().logs)")
    }

    /// Removing the tap during a hold sends it exactly once; key still down: F18 down only (M7).
    static func stopFlushes() {
        let f = Fake()
        let tap = started(f)
        check(!passes(tap, key(f18, down: true)), "stop swallowed (key still down)")
        tap.stop()
        var posted = f.snapshot().posted
        check(posted.count == 1 && posted.first?.type == .keyDown
              && posted.first?.getIntegerValueField(.eventSourceUserData) == DictationKey.syntheticTag,
              "key still down: one tagged F18 down (its own release follows): \(posted.count)")
        check(f.snapshot().logs.contains { $0.hasSuffix("(sent early: key hold turned off or app quitting)") }, "logged")
        check(f.locked { f.enables.last } == false, "tap turned off")
        usleep(100_000)
        check(f.snapshot().posted.count == 1, "sent once")

        let g = Fake()
        let tap2 = started(g)
        check(!passes(tap2, key(f18, down: true)), "stop swallowed")
        check(!passes(tap2, key(f18, down: false)), "released")
        tap2.stop()
        posted = g.snapshot().posted
        check(posted.map(\.type) == [.keyDown, .keyUp], "key released: down and up: \(posted.map(\.type.rawValue))")
        tap2.stop() // a second stop does nothing
        check(g.snapshot().posted.count == 2, "a second stop sends nothing")
    }

    /// No permission: the tap is refused and nothing runs.
    static func refusedTap() {
        let f = Fake()
        var system = f.system()
        system.makeTap = { _, _, _ in nil }
        let tap = DictationKeyTap(hooks: f.hooks(), system: system)
        check(!tap.start(), "refused tap: start fails")
        check(tap.onTapThread { 1 } == nil, "no tap thread")
        tap.stop()
    }
}
