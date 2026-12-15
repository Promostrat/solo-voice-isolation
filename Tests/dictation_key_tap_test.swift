// Headless test of the F18 tap (App/Sources/VoiceIsolator/DictationKeyTap.swift): the tap's own
// thread and run loop run for real, with a fake tap (a plain mach port that never receives
// anything) instead of a system event tap, and a recorder instead of posting. Real CGEvent objects
// are built and handed to the tap's handler on its thread. No tap is installed and nothing is
// posted, so the owner's keyboard is never touched.
//   swiftc -parse-as-library App/Sources/VoiceIsolator/DictationKey.swift \
//     App/Sources/VoiceIsolator/DictationKeyTap.swift Tests/dictation_key_tap_test.swift \
//     -o /tmp/dictation_key_tap_test && /tmp/dictation_key_tap_test
// Takes about 8 s (it waits out the 2 s cap and the 1.5 s check).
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
        private var _listening = true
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
        private(set) var listenCheckThreads: [String] = []
        private(set) var stops: [(HoldOutcome, Int)] = []

        func set(_ body: (Fake) -> Void) { lock.lock(); body(self); lock.unlock() }
        var cached: Bool { get { locked { _cached } } set { set { $0._cached = newValue } } }
        var listening: Bool { get { locked { _listening } } set { set { $0._listening = newValue } } }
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
                cachedListening: { [self] in locked { order.append("cached"); return _cached } },
                appListening: { [self] in
                    locked { listenCheckThreads.append(Thread.current.name ?? "") }
                    usleep(20_000) // macOS's check takes tens of ms
                    return locked { _listening }
                },
                pressTarget: { [self] in
                    let delay = locked { _targetDelay }
                    if delay > 0 { usleep(useconds_t(delay * 1_000_000)) }
                    return locked { order.append("target"); return _target }
                },
                played: { [self] session in locked { session == _target?.session ? _played : nil } },
                // As AppController's hook: warm the mic and treat the next press as a stop.
                prewarm: { [self] in locked { prewarms += 1; _cached = true } },
                stopSent: { [self] outcome, ms in locked { stops.append((outcome, ms)) } },
                notResponding: { [self] in locked { notResponding += 1 } },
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

    static func started(_ f: Fake) -> DictationKeyTap {
        let tap = DictationKeyTap(hooks: f.hooks(), system: f.system())
        check(tap.start(), "fake tap starts")
        return tap
    }

    static func main() {
        otherKeysAndStarts()
        modifiers()
        heldStop()
        phantomListener()
        slowDecision()
        tapTimeouts()
        capAndAudioStopped()
        verificationAndEcho()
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
        // Start: the cached answer says nobody listens: passes at once, warms the mic, no macOS check.
        f.cached = false
        check(passes(tap, key(f18, down: true, flags: .maskSecondaryFn)), "start passes")
        check(f.snapshot().prewarms == 1, "start warmed the mic")
        check(f.snapshot().logs.last == "F18 passed through: no app listening", "start logged")
        // The press position is read before the cached answer (the press is "now").
        check(f.locked { f.order } == ["target", "cached"], "target read first: \(f.locked { f.order })")
        // The fake's warm-up hook marks the app as about to listen (as AppController's does;
        // ListenerCache is tested in dictation_key_test): its autorepeat still passes.
        check(passes(tap, key(f18, down: true, repeating: true)), "repeat of a passed start passes")
        check(passes(tap, key(f18, down: false)), "start release passes")
        usleep(50_000)
        check(f.locked { f.listenCheckThreads.isEmpty }, "no macOS check on a start")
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
        check(f.locked { !f.listenCheckThreads.isEmpty && !f.listenCheckThreads.contains("VoiceIsolator.F18Tap") },
              "macOS's check ran, off the tap thread: \(f.locked { f.listenCheckThreads })")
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

    /// Stale "listening" (Raycast already stopped, or a phantom): macOS says nobody reads, so it
    /// was a start: swallowed, then sent within tens of ms.
    static func phantomListener() {
        let f = Fake()
        f.listening = false
        let tap = started(f)
        defer { tap.stop() }
        let t0 = Date()
        check(!passes(tap, key(f18, down: true)), "swallowed until macOS answers")
        waitUntil(1) { f.snapshot().posted.count >= 2 }
        let waited = Date().timeIntervalSince(t0)
        check(f.snapshot().posted.count == 2, "start sent: \(f.snapshot().posted.count)")
        check(waited < 0.1, "sent right after the check (~20 ms here): \(waited) s")
        check(f.locked { f.stops.isEmpty }, "a start isn't shown as a held stop")
        check(f.snapshot().prewarms == 1, "a start warms the mic")
        check(f.snapshot().logs.last?.hasPrefix("F18 start sent after") == true, "logged: \(f.snapshot().logs)")
        check(!passes(tap, key(f18, down: false)), "its release swallowed (its pair was sent)")
        usleep(1_700_000)
        check(f.snapshot().notResponding == 0, "a start isn't checked afterwards")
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
        usleep(400_000) // out of the echo window
        let before = f.snapshot().posted.count
        check(!passes(tap, key(f18, down: true)), "stop swallowed")
        f.target = DeliveryTarget(position: 1000, session: 4) // the hold's session is gone
        waitUntil(0.5) { f.snapshot().posted.count >= before + 2 }
        check(f.snapshot().posted.count == before + 2, "sent when the audio stopped")
        check(f.snapshot().logs.contains { $0.hasSuffix("(audio stopped)") }, "logged")
        _ = passes(tap, key(f18, down: false))
        // No positions: passes (never swallowed without a sure send).
        f.target = nil
        usleep(400_000) // out of the echo window
        check(passes(tap, key(f18, down: true)), "no audio: passes")
        check(f.snapshot().logs.last == "F18 passed through: audio not running", "logged")
    }

    /// I2: the app still listens 1.5 s after our stop: pass-through from then on. An untagged F18
    /// right after our own passes (a re-poster can't make us loop).
    static func verificationAndEcho() {
        let f = Fake()
        f.played = 1000
        let tap = started(f)
        defer { tap.stop() }
        check(!passes(tap, key(f18, down: true)), "stop swallowed")
        waitUntil(1) { f.snapshot().posted.count >= 2 }
        check(passes(tap, key(f18, down: true)), "an untagged F18 right after ours passes (echo)")
        check(passes(tap, key(f18, down: false)), "its release passes")
        waitUntil(2.5) { f.snapshot().notResponding > 0 }
        check(f.snapshot().notResponding == 1, "still listening after our stop: reported")
        check(f.snapshot().logs.contains("F18 sent but the app kept listening: passing F18 straight through from now on"), "logged")
        let posted = f.snapshot().posted.count
        check(passes(tap, key(f18, down: true)), "F18 passes from now on")
        check(passes(tap, key(f18, down: false)), "and its release")
        usleep(100_000)
        check(f.snapshot().posted.count == posted, "nothing held or sent any more")

        // The app stopped listening after our stop: all good.
        let g = Fake()
        g.played = 1000
        let tap2 = started(g)
        defer { tap2.stop() }
        check(!passes(tap2, key(f18, down: true)), "stop swallowed")
        waitUntil(1) { g.snapshot().posted.count >= 2 }
        g.listening = false
        usleep(1_800_000)
        check(g.snapshot().notResponding == 0, "stopped listening: no switch")
        g.listening = true
        g.cached = true
        usleep(100_000)
        check(!passes(tap2, key(f18, down: true)), "still holding stops")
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
