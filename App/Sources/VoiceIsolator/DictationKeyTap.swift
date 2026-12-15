import ApplicationServices
import CoreGraphics
import Foundation

/// What the key tap asks the app. Called on the tap's thread, except `appListening`.
struct DictationKeyHooks {
    /// Instant (for the callback, no audio-system calls): the main thread's cached answer to
    /// "does an app read the virtual mic?" (ListenerSnapshot.cachedListening).
    var cachedListening: () -> Bool
    /// macOS's list of processes reading the virtual mic (tens of ms of audio-system calls).
    /// Never called inside the tap callback: on a background queue.
    var appListening: () -> Bool
    /// Where a press right now is delivered (DeliverySession.pressTarget), or nil.
    var pressTarget: () -> DeliveryTarget?
    /// The reader's position in that session, or nil when the session is over.
    var played: (_ session: UInt64) -> UInt64?
    /// F18 started dictation: open the real mic now, and treat the next press as a stop.
    var prewarm: () -> Void
    /// A held stop was sent (for the panel's "last stop held" caption).
    var stopSent: (_ outcome: HoldOutcome, _ heldMs: Int) -> Void
    /// A held stop didn't stop the app: the tap passes F18 through from now on.
    var notResponding: () -> Void
    var log: (String) -> Void
}

/// The parts of the tap that touch the system, replaced only by the headless test
/// (Tests/dictation_key_tap_test.swift), which must never install a real tap or post keys.
struct DictationKeyTapSystem {
    var makeTap: (CGEventMask, CGEventTapCallBack, UnsafeMutableRawPointer) -> CFMachPort?
    var enable: (CFMachPort, Bool) -> Void
    var post: (CGEvent) -> Void
    /// macOS allows this app to post key events (Accessibility).
    var canPost: () -> Bool

    static let live = DictationKeyTapSystem(
        makeTap: { mask, callback, info in
            // At the HID level, so F18 is seen before any app's global shortcut handling
            // (Raycast's hotkey), wherever that happens.
            CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
                              eventsOfInterest: mask, callback: callback, userInfo: info)
        },
        enable: { CGEvent.tapEnable(tap: $0, enable: $1) },
        post: { $0.post(tap: .cghidEventTap) },
        canPost: { CGPreflightPostEventAccess() })
}

/// The F18 event tap (Promostrat fork, 1.4.0). Runs on its own thread with its own run loop, so
/// a busy main thread never delays the key. The rules are in DictationKeyRules; this class only
/// moves events in and out.
///
/// - Only keyDown and keyUp are tapped; anything but keycode 79 (F18), and Escape during a hold,
///   is returned unchanged before any other field is read.
/// - The callback makes no audio-system calls: start vs stop comes from a cached answer.
///   macOS's real listener check runs on `checkQueue` and its answer comes back to the tap
///   thread. A decision slower than `DictationKey.slowDecision` cancels the hold and passes the
///   key; a tap timeout (macOS passed the key on itself) cancels the hold, never sending a
///   second F18.
/// - A held stop is checked every `pollInterval` and sent as F18 down + up, tagged with
///   `DictationKey.syntheticTag` so this tap passes it. `DictationKey.verifyAfter` later, if the
///   app still reads the virtual mic, the tap passes F18 through for good (`hooks.notResponding`).
/// - Escape during a hold sends the held F18 first, then the Escape.
/// - Removing the tap (feature off, app quitting) sends a held stop first. If the app crashes
///   the tap dies with it and F18 reaches Raycast directly again.
final class DictationKeyTap: @unchecked Sendable {
    static let pollInterval: TimeInterval = 0.005
    /// "Turned off by macOS" is logged at most this often.
    static let disableLogInterval: TimeInterval = 60

    private let hooks: DictationKeyHooks
    private let system: DictationKeyTapSystem
    private let checkQueue = DispatchQueue(label: "VoiceIsolator.F18Check", qos: .userInteractive)
    // Tap thread only (after start() returns).
    private var rules = DictationKeyRules()
    private var port: CFMachPort?
    private var pollTimer: CFRunLoopTimer?
    /// Flags of the press being held, reused on the F18 sent for it (e.g. the fn flag).
    private var heldFlags: CGEventFlags = []
    private var lastDisableLog: TimeInterval?
    private var disablesNotLogged = 0
    // Set once in start(), read by stop() and the check queue.
    private var runLoop: CFRunLoop?
    private var thread: Thread?
    private let finished = DispatchSemaphore(value: 0)

    init(hooks: DictationKeyHooks, system: DictationKeyTapSystem = .live) {
        self.hooks = hooks
        self.system = system
    }

    /// Starts the thread and installs the tap. Returns false (and leaves nothing running) when
    /// macOS refuses the tap, which it does without Accessibility permission.
    func start() -> Bool {
        guard thread == nil else { return true }
        let ready = DispatchSemaphore(value: 0)
        var installed = false
        let t = Thread { [self] in
            let mask = CGEventMask(1 << CGEventType.keyDown.rawValue) | CGEventMask(1 << CGEventType.keyUp.rawValue)
            guard let port = system.makeTap(mask, dictationKeyTapCallback, Unmanaged.passUnretained(self).toOpaque())
            else {
                ready.signal()
                finished.signal()
                return
            }
            self.port = port
            let source = CFMachPortCreateRunLoopSource(nil, port, 0)
            let loop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(loop, source, .commonModes)
            system.enable(port, true)
            runLoop = loop
            installed = true
            ready.signal()
            CFRunLoopRun() // until stop()
            stopPolling()
            system.enable(port, false)
            CFRunLoopRemoveSource(loop, source, .commonModes)
            CFMachPortInvalidate(port)
            self.port = nil
            finished.signal()
        }
        t.name = "VoiceIsolator.F18Tap"
        t.qualityOfService = .userInteractive
        t.start()
        ready.wait()
        guard installed else {
            _ = finished.wait(timeout: .now() + 1)
            return false
        }
        thread = t
        return true
    }

    /// Sends a held stop now, removes the tap and ends the thread (waits at most 1 s). The
    /// owner must call this: the running thread keeps the tap object alive.
    func stop() {
        guard thread != nil, let loop = runLoop else { return }
        perform(on: loop) { [self] in
            if let step = rules.flush(now: Self.now()) { _ = finish(step) }
            CFRunLoopStop(CFRunLoopGetCurrent())
        }
        _ = finished.wait(timeout: .now() + 1)
        thread = nil
        runLoop = nil
    }

    /// Runs `body` on the tap thread and waits for it (tests; never from the tap thread).
    func onTapThread<T>(_ body: @escaping () -> T) -> T? {
        guard let loop = runLoop else { return nil }
        let done = DispatchSemaphore(value: 0)
        var result: T?
        perform(on: loop) {
            result = body()
            done.signal()
        }
        done.wait()
        return result
    }

    private func perform(on loop: CFRunLoop, _ block: @escaping () -> Void) {
        CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue, block)
        CFRunLoopWakeUp(loop)
    }

    // MARK: - Tap thread

    /// One tapped event: returned to pass it on, nil to swallow it.
    func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let port { system.enable(port, true) }
            let timeout = type == .tapDisabledByTimeout
            // On a timeout macOS has already passed the key on: a hold for it must not send a
            // second F18 later (that would start a new dictation).
            let cancelled = timeout && rules.cancelHold()
            if cancelled { hooks.log("F18 hold cancelled: macOS passed the key on after a tap timeout") }
            noteDisabled(timeout ? "timeout" : "user input")
            updatePolling()
            return pass
        case .keyDown, .keyUp:
            break
        default:
            return pass
        }
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        if code == DictationKey.escapeKeyCode {
            return handleEscape(type: type, event: event)
        }
        guard code == DictationKey.keyCode else { return pass }
        let entered = Self.now()
        let flags = event.flags
        let press = KeyPress(
            keyCode: code, phase: type == .keyDown ? .down : .up,
            isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
            userData: event.getIntegerValueField(.eventSourceUserData),
            modifiers: !flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift]).isEmpty)
        let decision = rules.decide(press, featureOn: true, now: entered) { [hooks] in
            // The press position first: it is "now".
            let target = hooks.pressTarget()
            return PressContext(maybeListening: hooks.cachedListening(), target: target)
        }
        if case .hold = decision {
            let took = Self.now() - entered
            if took > DictationKey.slowDecision {
                rules.cancelHold()
                hooks.log("F18 passed through: deciding took \(Int(took * 1000)) ms")
                return pass
            }
        }
        if let line = decision.logLine { hooks.log(line) }
        if decision.prewarmsMic { hooks.prewarm() }
        switch decision {
        case .pass:
            return pass
        case .swallow:
            return nil
        case .hold:
            heldFlags = flags
            if let id = rules.hold?.id { confirmListening(holdID: id) }
            updatePolling()
            return nil
        }
    }

    /// Escape during a hold: the held F18 goes first, then this Escape (re-posted, tagged).
    private func handleEscape(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        guard type == .keyDown, rules.hold != nil,
              event.getIntegerValueField(.eventSourceUserData) != DictationKey.syntheticTag,
              let step = rules.escape(now: Self.now())
        else { return pass }
        guard finish(step), let copy = event.copy() else { return pass }
        copy.setIntegerValueField(.eventSourceUserData, value: DictationKey.syntheticTag)
        system.post(copy)
        updatePolling()
        return nil
    }

    /// macOS's real listener check, off the callback; the answer comes back to the tap thread.
    private func confirmListening(holdID: Int) {
        guard let loop = runLoop else { return }
        let hooks = hooks
        checkQueue.async { [self] in
            let listening = hooks.appListening()
            perform(on: loop) { [self] in
                let step = rules.confirm(id: holdID, listening: listening, now: Self.now())
                if step.send != nil {
                    _ = finish(step)
                    hooks.prewarm() // it was a start
                }
                updatePolling()
            }
        }
    }

    private func updatePolling() {
        if rules.needsPolling {
            guard pollTimer == nil else { return }
            let timer = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent() + Self.pollInterval,
                                                        Self.pollInterval, 0, 0) { [weak self] _ in
                self?.poll()
            }
            pollTimer = timer
            CFRunLoopAddTimer(CFRunLoopGetCurrent(), timer, .commonModes)
        } else {
            stopPolling()
        }
    }

    private func stopPolling() {
        if let pollTimer { CFRunLoopTimerInvalidate(pollTimer) }
        pollTimer = nil
    }

    private func poll() {
        let now = Self.now()
        if let session = rules.hold?.target.session {
            let step = rules.step(played: hooks.played(session), now: now)
            if step.send != nil { _ = finish(step) }
        }
        if let presses = rules.verifyDue(now: now), let loop = runLoop {
            let hooks = hooks
            checkQueue.async { [self] in
                let listening = hooks.appListening()
                perform(on: loop) { [self] in
                    if rules.verified(stillListening: listening, pressesAtCheck: presses) {
                        hooks.log("F18 sent but the app kept listening: passing F18 straight through from now on")
                        hooks.notResponding()
                    }
                }
            }
        }
        updatePolling()
    }

    /// Posts the held F18 (down, and up unless the physical key is still down; tagged) and logs
    /// the hold. Returns whether it was posted.
    @discardableResult
    private func finish(_ step: HoldStep) -> Bool {
        guard case let .send(outcome, heldMs, downOnly) = step else { return false }
        let line = DictationKey.logLine(outcome, heldMs: heldMs)
        // CGEventPost reports nothing: check the permission it needs first, so the log is honest.
        guard system.canPost() else {
            hooks.log(line + "; F18 could NOT be sent (no permission to post keys)")
            return false
        }
        var events: [CGEvent] = []
        for down in downOnly ? [true] : [true, false] {
            guard let e = Self.makeF18(down: down, flags: heldFlags) else { break }
            events.append(e)
        }
        guard events.count == (downOnly ? 1 : 2) else {
            hooks.log(line + "; F18 could NOT be sent (couldn't create the key event)")
            return false
        }
        events.forEach(system.post)
        rules.noteSent(outcome, now: Self.now())
        hooks.log(line)
        if outcome.isStop { hooks.stopSent(outcome, heldMs) }
        return true
    }

    /// Logs "turned off by macOS" at most once per `disableLogInterval`, with how many weren't.
    private func noteDisabled(_ why: String) {
        let now = Self.now()
        if let last = lastDisableLog, now - last < Self.disableLogInterval {
            disablesNotLogged += 1
            return
        }
        let more = disablesNotLogged > 0 ? " (\(disablesNotLogged) more since the last note)" : ""
        hooks.log("F18 key tap was turned off by macOS (\(why)); turned back on\(more)")
        lastDisableLog = now
        disablesNotLogged = 0
    }

    /// The F18 the tap sends for a held stop: plain F18 with the held press's flags, tagged so
    /// this tap lets it through.
    static func makeF18(down: Bool, flags: CGEventFlags) -> CGEvent? {
        let source = CGEventSource(stateID: .privateState)
        guard let e = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(DictationKey.keyCode), keyDown: down)
        else { return nil }
        e.flags = flags
        e.setIntegerValueField(.eventSourceUserData, value: DictationKey.syntheticTag)
        return e
    }

    private static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }
}

private func dictationKeyTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                                     refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    return Unmanaged<DictationKeyTap>.fromOpaque(refcon).takeUnretainedValue().handle(type: type, event: event)
}
