// Unit test for the F18 dictation tail-saver's rules: start vs stop vs pass-through, the hold
// and its 2 s cap, a press during a hold, autorepeat, our own synthetic events, the delivery
// arithmetic (App/Sources/VoiceIsolator/DictationKey.swift; pure, no keyboard, no audio):
//   swiftc -parse-as-library App/Sources/VoiceIsolator/DictationKey.swift Tests/dictation_key_test.swift \
//     -o /tmp/dictation_key_test && /tmp/dictation_key_test
import Foundation

@main
enum DictationKeyTest {
    static var failures = 0

    static func check(_ ok: Bool, _ what: String, line: Int = #line) {
        if !ok {
            failures += 1
            print("FAIL (line \(line)): \(what)")
        }
    }

    static let f18 = DictationKey.keyCode
    static func down(_ code: Int64 = DictationKey.keyCode, repeating: Bool = false, tag: Int64 = 0, modifiers: Bool = false) -> KeyPress {
        KeyPress(keyCode: code, phase: .down, isRepeat: repeating, userData: tag, modifiers: modifiers)
    }
    static func up(_ code: Int64 = DictationKey.keyCode, tag: Int64 = 0) -> KeyPress {
        KeyPress(keyCode: code, phase: .up, userData: tag)
    }
    static let target = DeliveryTarget(position: 100_000, session: 7)
    static let listening = PressContext(dictating: true, target: target)
    static let notListening = PressContext(dictating: false, target: target)

    static func main() {
        startPassesThrough()
        stopHolds()
        holdSteps()
        pressDuringHold()
        autorepeat()
        ownSyntheticEvents()
        otherKeysAndModifiers()
        failSafe()
        flushOnStop()
        staleReleaseFlag()
        hudDecisions()
        indicatorNeverSeen()
        capVersusStopped()
        passedReleaseDuringHold()
        escapeAndCancel()
        echoAndVerification()
        slowRaycastFinishing()
        pressesWhileRaycastIgnores()
        rearmAfterToggle()
        panelCaption()
        deliveryMath()
        logLines()
        if failures > 0 {
            print("dictation_key_test: \(failures) failure(s)")
            exit(1)
        }
        print("dictation_key_test: all passed")
    }

    /// Start: no app listens to the virtual mic, so F18 goes straight through (and the mic warms up).
    static func startPassesThrough() {
        var r = DictationKeyRules()
        check(r.decide(down(), featureOn: true) { notListening } == .pass(.notDictating), "start passes through")
        check(r.decide(up(), featureOn: true) { notListening } == .pass(.release), "its release passes too")
        check(r.hold == nil, "no hold on a start")
        check(KeyDecision.pass(.notDictating).prewarmsMic, "a start warms the mic")
        check(!KeyDecision.pass(.release).prewarmsMic && !KeyDecision.hold(target).prewarmsMic, "nothing else warms it")
    }

    /// Stop: an app listens, so the press and its release are swallowed and a hold starts.
    static func stopHolds() {
        var r = DictationKeyRules()
        check(r.decide(down(), featureOn: true, now: 10) { listening } == .hold(target), "stop holds")
        check(r.hold?.target == target && r.hold?.started == 10, "hold remembers target and time")
        check(r.decide(up(), featureOn: true, now: 10.1) { listening } == .swallow(.releaseOfHeldPress), "release swallowed")
        // Released only after the hold sent its own F18: still swallowed (it belongs to the held press).
        var late = DictationKeyRules()
        _ = late.decide(down(), featureOn: true, now: 0) { listening }
        check(late.step(played: target.position, now: 0.3).send == .delivered, "sent once delivered")
        check(late.decide(up(), featureOn: true, now: 0.9) { listening } == .swallow(.releaseOfHeldPress),
              "a late release of the held press is still swallowed")
        check(late.decide(up(), featureOn: true, now: 1.0) { listening } == .pass(.release), "a second release passes")
    }

    /// The hold sends when every sample up to the press is out, else at the 2 s cap; never early.
    static func holdSteps() {
        var r = DictationKeyRules()
        check(r.step(played: 0, now: 0) == .idle, "no hold: idle")
        _ = r.decide(down(), featureOn: true, now: 5) { listening }
        check(r.step(played: target.position - 1, now: 5.4) == .wait, "one sample short: wait")
        check(r.step(played: target.position, now: 5.512) == .send(.delivered, heldMs: 512), "delivered at the target")
        check(r.hold == nil, "hold cleared after sending")
        check(r.step(played: target.position + 10, now: 5.6) == .idle, "sends once only")

        var cap = DictationKeyRules()
        _ = cap.decide(down(), featureOn: true, now: 1) { listening }
        check(cap.step(played: 0, now: 2.999) == .wait, "under the cap: wait")
        check(cap.step(played: 0, now: 3.0) == .send(.capReached, heldMs: 2000), "cap reached at 2.0 s")
        check(DictationKey.holdCap == 2.0, "cap is 2.0 s")

        // The audio stopped or restarted (positions belong to another session): send now.
        var gone = DictationKeyRules()
        _ = gone.decide(down(), featureOn: true, now: 1) { listening }
        check(gone.step(played: nil, now: 1.05) == .send(.audioStopped, heldMs: 50), "audio stopped: send at once")
    }

    /// A second press during a hold is swallowed with its release: the held stop is still to be
    /// sent, so passing it would reach Raycast first and start a new dictation (or a second stop
    /// would be queued). One press, one stop.
    static func pressDuringHold() {
        var r = DictationKeyRules()
        _ = r.decide(down(), featureOn: true, now: 0) { listening }
        _ = r.decide(up(), featureOn: true, now: 0.05) { listening }
        var asked = false
        check(r.decide(down(), featureOn: true, now: 0.2) { asked = true; return listening } == .swallow(.pressedDuringHold),
              "second press swallowed")
        check(!asked, "no context read for a press during a hold")
        check(r.hold?.started == 0, "the original hold continues (no duplicate, no restart)")
        check(r.decide(up(), featureOn: true, now: 0.25) { listening } == .swallow(.releaseOfHeldPress), "its release swallowed")
        check(r.step(played: target.position, now: 0.5) == .send(.delivered, heldMs: 500), "one send for both presses")
        // After the hold: a new press is judged afresh (here: a start).
        check(r.decide(down(), featureOn: true, now: 0.7) { notListening } == .pass(.notDictating), "next press judged afresh")
    }

    /// Autorepeat follows its press: swallowed when the press was, passed when it passed.
    static func autorepeat() {
        var r = DictationKeyRules()
        _ = r.decide(down(), featureOn: true, now: 0) { listening }
        var asked = false
        check(r.decide(down(repeating: true), featureOn: true, now: 0.5) { asked = true; return listening } == .swallow(.repeatOfHeldPress),
              "repeat of a held press swallowed")
        check(!asked, "a repeat never reads context or starts a hold")
        var p = DictationKeyRules()
        _ = p.decide(down(), featureOn: true) { notListening }
        check(p.decide(down(repeating: true), featureOn: true) { listening } == .pass(.repeatOfPassedPress),
              "repeat of a passed press passes (never starts a hold)")
        check(p.hold == nil, "no hold from a repeat")
    }

    /// Our own synthetic F18 (tagged) passes untouched, whatever the state.
    static func ownSyntheticEvents() {
        var r = DictationKeyRules()
        _ = r.decide(down(), featureOn: true, now: 0) { listening }
        check(r.decide(down(tag: DictationKey.syntheticTag), featureOn: true) { listening } == .pass(.ownEvent), "own down passes")
        check(r.decide(up(tag: DictationKey.syntheticTag), featureOn: true) { listening } == .pass(.ownEvent), "own up passes")
        check(r.hold != nil, "own events don't end the hold")
        check(r.decide(up(), featureOn: true) { listening } == .swallow(.releaseOfHeldPress),
              "own up didn't consume the physical release")
        // A different tag (another app's synthetic F18) is treated as a real press.
        var o = DictationKeyRules()
        check(o.decide(down(tag: 12345), featureOn: true, now: 0) { listening } == .hold(target), "foreign tag judged normally")
        check(DictationKey.syntheticTag != 0, "tag is non-zero (0 is every real event's value)")
    }

    static func otherKeysAndModifiers() {
        var r = DictationKeyRules()
        check(r.decide(down(80), featureOn: true) { listening } == .pass(.notF18), "F19 passes")
        check(r.decide(down(0), featureOn: true) { listening } == .pass(.notF18), "A passes")
        check(r.decide(down(modifiers: true), featureOn: true) { listening } == .pass(.modifiers),
              "Cmd/Opt/Ctrl/Shift+F18 is another shortcut: passes")
        check(r.hold == nil, "no hold from other keys")
    }

    /// Never swallow without a guaranteed send: no positions, or the feature off, passes.
    static func failSafe() {
        var r = DictationKeyRules()
        check(r.decide(down(), featureOn: true) { PressContext(dictating: true, target: nil) } == .pass(.audioNotRunning),
              "listening but no audio positions: passes")
        check(r.hold == nil, "no hold without a target")
        check(r.decide(up(), featureOn: true) { listening } == .pass(.release), "its release passes")
        var off = DictationKeyRules()
        check(off.decide(down(), featureOn: false) { listening } == .pass(.featureOff), "feature off: passes")
    }

    /// The tap stopping (feature off, app quitting) sends a held stop at once.
    static func flushOnStop() {
        var r = DictationKeyRules()
        check(r.flush(now: 0) == nil, "nothing held: nothing to send")
        _ = r.decide(down(), featureOn: true, now: 0) { listening }
        check(r.flush(now: 0.1) == .send(.tapStopping, heldMs: 100, downOnly: true), "key still down: only F18 down sent (its own release follows)")
        check(r.hold == nil && r.flush(now: 0.2) == nil, "flushed once")
    }

    /// A release the tap never saw (tap disabled for a moment) must not swallow the next press's release.
    static func staleReleaseFlag() {
        var r = DictationKeyRules()
        _ = r.decide(down(), featureOn: true, now: 0) { listening }
        _ = r.step(played: target.position, now: 0.4)
        // Release missed; next press is a start.
        check(r.decide(down(), featureOn: true, now: 3) { notListening } == .pass(.notDictating), "start passes")
        check(r.decide(up(), featureOn: true, now: 3.1) { notListening } == .pass(.release), "its release passes")
    }

    /// Audio gone at the cap: the reason is that the audio stopped, not the cap.
    static func capVersusStopped() {
        var r = DictationKeyRules()
        _ = r.decide(down(), featureOn: true, now: 0) { listening }
        check(r.step(played: nil, now: 2.5) == .send(.audioStopped, heldMs: 2500), "audio stopped wins over the cap")
    }

    /// While a hold runs, the release of a press that was passed (Cmd+F18) passes.
    static func passedReleaseDuringHold() {
        var r = DictationKeyRules()
        _ = r.decide(down(), featureOn: true, now: 0) { listening }
        _ = r.decide(up(), featureOn: true, now: 0.05) { listening }
        check(r.decide(down(modifiers: true), featureOn: true, now: 0.1) { listening } == .pass(.modifiers), "Cmd+F18 during a hold passes")
        check(r.decide(up(), featureOn: true, now: 0.15) { listening } == .pass(.release), "its release passes too")
        check(r.hold != nil, "the hold goes on")
    }

    static func escapeAndCancel() {
        var r = DictationKeyRules()
        check(r.escape(now: 0) == nil, "Escape without a hold: nothing")
        _ = r.decide(down(), featureOn: true, now: 0) { listening }
        check(r.escape(now: 0.2) == .send(.escape, heldMs: 200), "Escape sends the held F18 now")
        check(r.hold == nil, "hold done")
        var c = DictationKeyRules()
        check(!c.cancelHold(), "nothing to cancel")
        _ = c.decide(down(), featureOn: true, now: 0) { listening }
        check(c.cancelHold(), "cancelled")
        check(c.hold == nil && c.step(played: target.position, now: 0.5) == .idle, "a cancelled hold never sends")
        check(c.decide(up(), featureOn: true, now: 0.6) { listening } == .pass(.release), "its release passes (macOS passed the press)")
    }

    /// After a stop is sent: an untagged F18 right away is a re-poster's copy and passes; the
    /// check 1.5 s later ends the watch when the indicator is gone or not known, and a press of his
    /// before it cancels it (a still-up indicator: `slowRaycastFinishing`).
    static func echoAndVerification() {
        var r = DictationKeyRules()
        _ = r.decide(down(), featureOn: true, now: 0) { listening }
        _ = r.decide(up(), featureOn: true, now: 0.05) { listening }
        _ = r.step(played: target.position, now: 0.5)
        r.noteSent(.delivered, now: 0.5)
        check(r.decide(down(), featureOn: true, now: 0.6) { listening } == .pass(.echoOfOwnSend), "echo within 300 ms passes")
        check(r.decide(up(), featureOn: true, now: 0.61) { listening } == .pass(.release), "echo release passes")
        check(r.hold == nil, "no hold from an echo")
        check(r.checkStop(now: 1.9) { true } == nil, "check not due before 1.5 s")
        check(r.checkStop(now: 2.0) { false } == .gone, "check due at 1.5 s (an echo doesn't cancel it); indicator gone: fine")
        check(r.checkStop(now: 2.1) { true } == nil, "checked once: the watch is over")
        check(!r.notResponding, "still active")

        var bad = DictationKeyRules()
        _ = bad.decide(down(), featureOn: true, now: 0) { listening }
        _ = bad.step(played: target.position, now: 0.5)
        bad.noteSent(.delivered, now: 0.5)
        check(bad.checkStop(now: 2.0) { nil } == .unknown(seconds: 1.5), "indicator not known: never trips")
        check(!bad.notResponding, "not switched on doubt")
        check(!bad.needsPolling, "nothing more to watch")

        // A press before the check is due cancels it.
        var early = DictationKeyRules()
        early.noteSent(.delivered, now: 0)
        _ = early.decide(down(), featureOn: true, now: 1.0) { notListening }
        check(early.checkStop(now: 2.0) { true } == nil, "a real press cancels the pending check")
        check(!early.needsPolling, "nothing to poll after that press")
        // Flushes and stopped audio aren't checked.
        var flush = DictationKeyRules()
        flush.noteSent(.tapStopping, now: 0)
        check(flush.checkStop(now: 5) { true } == nil, "flushes aren't checked")
        check(!flush.needsPolling, "nothing to poll")
        check(HoldOutcome.delivered.isStop && HoldOutcome.capReached.isStop && HoldOutcome.escape.isStop
              && !HoldOutcome.tapStopping.isStop && !HoldOutcome.audioStopped.isStop, "which sends are checked")
    }

    /// 1.6.3 (live 16-17 Dec): Raycast's indicator can stay up 5-20 s after a stop while its
    /// transcription finishes. Still up at 1.5 s is not "ignored": the stop is watched (once a
    /// second) for `DictationKey.watchWindow`, and only an indicator up for the whole window trips.
    static func slowRaycastFinishing() {
        check(DictationKey.watchWindow == 60, "the watch lasts 60 s")
        check(DictationKey.watchInterval == 1, "checked once a second after the first 1.5 s")

        // Up at 1.5 s, gone at 8 s: Raycast responded, slowly. No trip; the next stop is held.
        var slow = DictationKeyRules()
        _ = slow.decide(down(), featureOn: true, now: 0) { listening }
        _ = slow.decide(up(), featureOn: true, now: 0.05) { listening }
        _ = slow.step(played: target.position, now: 0.5)
        slow.noteSent(.delivered, now: 0.5)
        check(slow.checkStop(now: 2.0) { true } == .stillFinishing, "up at 1.5 s: still finishing, watching")
        check(!slow.notResponding, "not tripped at 1.5 s")
        check(slow.needsPolling, "still watching")
        check(slow.watchCheckAt == 3.0, "next check a second later")
        check(slow.checkStop(now: 2.5) { true } == nil, "not due between checks")
        var t = 3.0
        while t < 8.5 {
            check(slow.checkStop(now: t) { true } == .watching, "still up at \(t - 0.5) s: watching")
            t += 1
        }
        check(slow.checkStop(now: 9.0) { false } == .finishedLate(seconds: 8.5), "gone at 8 s: seen at the next check, finished")
        check(!slow.notResponding && !slow.needsPolling, "no trip, watch over")
        check(slow.decide(down(), featureOn: true, now: 10) { listening } == .hold(target), "the tail-saver still holds the next stop")
        check(StopCheck.stillFinishing.logLine == "F18 stop: Raycast still finishing after 1.5 s; watching", "still-finishing log")
        check(StopCheck.finishedLate(seconds: 8.0).logLine == "Raycast finished 8.0 s after the held stop", "finished log")
        check(StopCheck.unknown(seconds: 12).logLine == "Raycast's indicator no longer known 12.0 s after the held stop; stopped watching",
              "not known: logged (review M2)")
        check(StopCheck.gone.logLine == nil && StopCheck.watching.logLine == nil,
              "the usual case and each poll aren't logged")

        // Up for the whole window: Raycast really ignored it. Trips once, at the window's end.
        var stuck = DictationKeyRules()
        _ = stuck.decide(down(), featureOn: true, now: 0) { listening }
        _ = stuck.step(played: target.position, now: 0.5)
        stuck.noteSent(.delivered, now: 0.5)
        var results: [StopCheck] = []
        var now = 0.5
        while now < 70, stuck.needsPolling {
            now = stuck.watchCheckAt ?? now
            if let r = stuck.checkStop(now: now, indicatorVisible: { true }) { results.append(r) }
        }
        check(results.first == .stillFinishing, "first check: still finishing")
        check(results.last == .notResponding, "up for the whole window: trips")
        check(results.filter { $0 == .notResponding }.count == 1, "trips once")
        check(now == 60.5, "tripped exactly at the window's end, \(now)")
        check(results.count == 60, "about one check a second (\(results.count))")
        check(stuck.notResponding, "switched")
        check(stuck.decide(down(), featureOn: true, now: 71) { listening } == .pass(.notResponding), "F18 passes from now on")
        check(stuck.hold == nil, "never held again")
        check(StopCheck.notResponding.logLine?.hasPrefix("F18 stop: Raycast's dictation indicator still up 60 s after the held stop") == true,
              "trip logged with the window")

        // Up most of the window, then not known (polling stopped): never trips.
        var doubt = DictationKeyRules()
        doubt.noteSent(.delivered, now: 0)
        check(doubt.checkStop(now: 1.5) { true } == .stillFinishing, "still finishing")
        check(doubt.checkStop(now: 59.9) { nil } == .unknown(seconds: 59.9), "not known: stop watching")
        check(doubt.checkStop(now: 60) { true } == nil && !doubt.notResponding, "nil never trips")

        // Review I1: his own F18 while the indicator is still up passes straight through (never
        // held: it may be a new start), with its release and repeats; the watch can't trip any
        // more and follows the indicator until it goes away.
        var again = DictationKeyRules()
        again.noteSent(.delivered, now: 0)
        check(again.checkStop(now: 1.5) { true } == .stillFinishing, "watching")
        check(again.decide(down(), featureOn: true, now: 5) { listening } == .pass(.raycastFinishing), "his press passes")
        check(again.hold == nil, "not held")
        check(again.decide(down(repeating: true), featureOn: true, now: 5.3) { listening } == .pass(.repeatOfPassedPress), "its repeat passes")
        check(again.decide(up(), featureOn: true, now: 5.4) { listening } == .pass(.release), "its release passes")
        check(again.watch?.passedPresses == 1, "counted (the tap logs the first)")
        var u = 6.5
        while u < 120 {
            check(again.checkStop(now: u) { true } == .watching, "followed past the window, never trips (\(u))")
            u += 1
        }
        check(!again.notResponding, "no trip")
        check(again.checkStop(now: u) { false } == .finishedLate(seconds: u), "gone: finished, watch over")
        check(again.watch == nil, "watch over")
        check(again.decide(down(), featureOn: true, now: 130) { listening } == .hold(target), "the next stop is held again")

        // His press during the watch with the indicator already gone: Raycast finished; the usual
        // rules decide (a start: passes and warms the mic).
        var done = DictationKeyRules()
        done.noteSent(.delivered, now: 0)
        check(done.checkStop(now: 1.5) { true } == .stillFinishing, "watching")
        check(done.decide(down(), featureOn: true, now: 3) { notListening } == .pass(.notDictating), "a start, as usual")
        check(done.watch == nil, "watch over")

        // A short window (the headless tap test's) works the same.
        var short = DictationKeyRules(watchWindow: 3)
        short.noteSent(.delivered, now: 0)
        check(short.checkStop(now: 1.5) { true } == .stillFinishing, "short: finishing")
        check(short.checkStop(now: 2.5) { true } == .watching, "short: watching")
        check(short.watchCheckAt == 3.0, "short: last check at the window's end")
        check(short.checkStop(now: 3.0) { true } == .notResponding && short.notResponding, "short: trips at 3 s")
    }

    /// Review I1 probe: Raycast ignores our stop (indicator always up) and he keeps pressing F18
    /// every 5 s for 180 s. Each press after the first held stop passes straight through (none
    /// held and lost), and the watch never trips on his presses.
    static func pressesWhileRaycastIgnores() {
        var r = DictationKeyRules()
        var held = 0, passed = 0, trips = 0
        var now = 0.0
        var nextPress = 0.0
        while now <= 180 {
            if now >= nextPress {
                switch r.decide(down(), featureOn: true, now: now, context: { listening }) {
                case .hold: held += 1
                case .pass(.raycastFinishing): passed += 1
                default: break
                }
                _ = r.decide(up(), featureOn: true, now: now + 0.05) { listening }
                nextPress += 5
            }
            if case .send(let outcome, _, _) = r.step(played: target.position, now: now + 0.5) {
                r.noteSent(outcome, now: now + 0.5)
            }
            if r.checkStop(now: now, indicatorVisible: { true }) == .notResponding { trips += 1 }
            now += 0.25
        }
        check(held == 1, "only the first stop held (\(held))")
        check(passed == 36, "every later press passes (\(passed))")
        check(trips == 0, "his presses keep it from tripping (\(trips))")
    }

    /// 1.6.3: a trip lasts until the F18 setting is turned off and on (no app restart needed).
    static func rearmAfterToggle() {
        check(DictationKeyState.notRespondingAfterSetting(on: false, was: true) == false, "turning the setting off clears the trip")
        check(DictationKeyState.notRespondingAfterSetting(on: true, was: true) == true, "the setting left on keeps it")
        check(DictationKeyState.notRespondingAfterSetting(on: true, was: false) == false, "nothing to clear")
        // Off then on: cleared, so the next tap holds again.
        var tripped = true
        tripped = DictationKeyState.notRespondingAfterSetting(on: false, was: tripped)
        tripped = DictationKeyState.notRespondingAfterSetting(on: true, was: tripped)
        check(!tripped, "off and on re-arms")
    }

    /// 1.4.2: "dictating" is Raycast's indicator (window layer 101, under 80 pt tall).
    static func hudDecisions() {
        let pids: Set<Int32> = [500]
        // The live sample: 10 x 10 then 120 x 36 at layer 101, owned by Raycast.
        check(RaycastHUD.isIndicator(ownerPID: 500, ownerName: "Raycast", layer: 101, height: 36, raycastPIDs: pids), "120x36 HUD")
        check(RaycastHUD.isIndicator(ownerPID: 500, ownerName: "Raycast", layer: 101, height: 10, raycastPIDs: pids), "10x10 first frame")
        check(!RaycastHUD.isIndicator(ownerPID: 500, ownerName: "Raycast", layer: 101, height: 400, raycastPIDs: pids), "a tall window isn't it")
        check(!RaycastHUD.isIndicator(ownerPID: 500, ownerName: "Raycast", layer: 8, height: 36, raycastPIDs: pids), "other layer isn't it")
        check(!RaycastHUD.isIndicator(ownerPID: 501, ownerName: "Raycast", layer: 101, height: 36, raycastPIDs: pids),
              "matched by Raycast's process id when known (a look-alike name doesn't count)")
        check(RaycastHUD.isIndicator(ownerPID: 501, ownerName: "Raycast", layer: 101, height: 36, raycastPIDs: []), "falls back to the owner name")
        check(!RaycastHUD.isIndicator(ownerPID: 501, ownerName: "Other", layer: 101, height: 36, raycastPIDs: []), "other apps' windows")
        check(!RaycastHUD.isIndicator(ownerPID: 500, ownerName: "Raycast", layer: 101, height: 0, raycastPIDs: pids), "zero height")

        var h = RaycastHUD()
        check(h.indicatorVisible(now: 0) == nil && !h.dictating(now: 0), "nothing polled: unknown, not dictating (pass)")
        // Visible (fresh): a press is a stop, held.
        h.observe(visible: true, now: 10)
        check(h.indicatorVisible(now: 10.1) == true && h.dictating(now: 10.1), "indicator up: dictating")
        var r = DictationKeyRules()
        check(r.decide(down(), featureOn: true, now: 10.1) { PressContext(dictating: h.dictating(now: 10.1), target: target) } == .hold(target),
              "indicator up: stop held")
        // Absent (fresh), even though an app reads the mic (the 13:56 case): a start, passed.
        h.observe(visible: false, now: 20)
        check(!h.dictating(now: 20.05), "indicator gone: not dictating")
        var s2 = DictationKeyRules()
        check(s2.decide(down(), featureOn: true, now: 20.05) { PressContext(dictating: h.dictating(now: 20.05), target: target) } == .pass(.notDictating),
              "indicator absent: start passed")
        // Stale: the last poll says up, but it's old (polling stopped or fell behind): pass.
        h.observe(visible: true, now: 30)
        check(h.indicatorVisible(now: 30 + RaycastHUD.staleAfter + 0.01) == nil, "stale: unknown")
        check(!h.dictating(now: 30 + RaycastHUD.staleAfter + 0.01), "stale: not dictating (never hold on doubt)")
        check(RaycastHUD.staleAfter == 0.5, "stale after 0.5 s (5 polls)")
        // Optimistic: after a passed start, the next press within 1 s is a stop, until the HUD shows.
        h.observe(visible: false, now: 40)
        h.startPassed(now: 40)
        h.observe(visible: false, now: 40.3)
        check(h.dictating(now: 40.5), "within 1 s of a start: dictating")
        check(!h.dictating(now: 41.01), "optimism lapses after 1 s without the indicator")
        h.startPassed(now: 50)
        h.observe(visible: true, now: 50.3)
        h.observe(visible: false, now: 50.4)
        check(!h.dictating(now: 50.45), "the indicator appearing ends the optimism (a gone indicator counts at once)")
        check(RaycastHUD.optimisticSeconds == 1, "optimistic for 1 s")
    }

    /// 3 starts with no indicator ever seen: F18 isn't held (logged once, shown); seeing it later recovers.
    static func indicatorNeverSeen() {
        var h = RaycastHUD()
        for i in 0..<3 {
            check(!h.indicatorMissing, "not yet after \(i) starts")
            h.startPassed(now: Double(i * 10))
            h.observe(visible: false, now: Double(i * 10) + 1)
        }
        check(h.indicatorMissing, "missing after 3 starts")
        h.observe(visible: true, now: 100) // e.g. while dictating with F18 passed through
        var r = DictationKeyRules()
        check(r.decide(down(), featureOn: true, now: 100) { PressContext(dictating: true, indicatorMissing: true, target: target) }
              == .pass(.indicatorNotFound), "indicator missing: F18 passes, never held")
        check(KeyDecision.pass(.indicatorNotFound).prewarmsMic, "and still warms the mic")
        check(!h.indicatorMissing, "seen once: holding resumes")
        var seen = RaycastHUD()
        seen.observe(visible: true, now: 0)
        for i in 1...5 { seen.startPassed(now: Double(i * 10)) }
        check(!seen.indicatorMissing, "seen this session: never gives up")
        check(DictationKeyState.indicatorNotFound.panelCaption(lastHold: nil)
              == "F18: goes straight to Raycast (can't see Raycast's dictation indicator)", "panel caption")
        check(DictationKeyState.indicatorNotFound.logText == "Raycast's dictation indicator not found; F18 not held", "log text")
    }

    static func panelCaption() {
        check(DictationKeyState.active.panelCaption(lastHold: nil) == "F18: holds the stop until your last words arrive", "on")
        check(DictationKeyState.active.panelCaption(lastHold: LastHold(ms: 620, outcome: .delivered))
              == "F18: last stop held 0.62 s for your last words", "after a hold (replaces the description: one line)")
        check(DictationKeyState.active.panelCaption(lastHold: LastHold(ms: 2000, outcome: .capReached))
              == "F18: last stop sent at the 2 s cap", "after the cap")
        check(DictationKeyState.off.panelCaption(lastHold: nil) == "F18: goes straight to Raycast (off)", "off")
        check(DictationKeyState.needsPermission.panelCaption(lastHold: nil) == "F18: goes straight to Raycast (needs Accessibility)", "no permission")
        check(DictationKeyState.notResponding.panelCaption(lastHold: LastHold(ms: 620, outcome: .delivered))
              == "F18: goes straight to Raycast (Raycast didn't respond)", "not responding (no hold time)")
        check(DictationKeyState.failed.panelCaption(lastHold: nil) == "F18: goes straight to Raycast (couldn't watch the key)", "failed")
        check(LastHold.from(.delivered, heldMs: 5) != nil && LastHold.from(.escape, heldMs: 5) != nil
              && LastHold.from(.capReached, heldMs: 2000) != nil, "stops are shown")
        check(LastHold.from(.tapStopping, heldMs: 5) == nil
              && LastHold.from(.audioStopped, heldMs: 5) == nil, "flushes and stopped audio aren't")
        // Mac busy caption: shown for 10 s after the raw mic last stood in.
        check(BusyCaption.show(lastUnfiltered: nil, now: 5) == false, "never stood in: no caption")
        check(BusyCaption.show(lastUnfiltered: 100, now: 109.9), "within 10 s: caption")
        check(!BusyCaption.show(lastUnfiltered: 100, now: 110.1), "after 10 s: gone")
        check(BusyCaption.text == "Mac busy: passing your mic unfiltered", "busy text")
    }

    static func deliveryMath() {
        // Press position: every mic frame captured (counted where the mic callback writes),
        // converted to 48 kHz and rounded up; never below what has been fed.
        check(DeliveryMath.pressPosition(head: 1000, capturedMicFrames: 1000, micRate: 48000) == 1000, "48 kHz")
        check(DeliveryMath.pressPosition(head: 1000, capturedMicFrames: 1512, micRate: 48000) == 1512, "captured beyond fed counts")
        check(DeliveryMath.pressPosition(head: 0, capturedMicFrames: 441, micRate: 44100) == 480, "44.1 kHz converted")
        check(DeliveryMath.pressPosition(head: 0, capturedMicFrames: 1, micRate: 44100) == 2, "rounded up (1.09 -> 2)")
        check(DeliveryMath.pressPosition(head: 2000, capturedMicFrames: 441, micRate: 44100) == 2000, "never below fed")
        check(DeliveryMath.pressPosition(head: 0, capturedMicFrames: 100, micRate: 0) == 100, "unknown rate: counted at 48 kHz")
        // Target: press + lead (exact chains) + margin; variable-length chains add their allowance.
        check(DeliveryMath.target(press: 48000, rawLead: 14400, exact: true, marginSamples: 5000) == 67400, "gate target")
        check(DeliveryMath.target(press: 48000, rawLead: 0, exact: true, marginSamples: 5000) == 53000, "off target")
        check(DeliveryMath.target(press: 48000, rawLead: 0, exact: false, marginSamples: 5000)
              == 53000 + UInt64(DeliveryMath.variableChainAllowance), "voice/noise filter target")
        // Margin: mic in flight (converted) + virtual mic out + virtual mic in + one consumer tap buffer.
        let m = DeliveryMath.marginSamples(micInFlightFrames: 441, micRate: 44100, virtualOutFrames: 512, virtualInFrames: 512)
        check(m == 480 + 512 + 512 + DeliveryMath.consumerTapFrames, "margin sum: \(m)")
        check(DeliveryMath.consumerTapFrames == 4800, "consumer allowance 4800 frames (AVAudioEngine's 100 ms)")
        check(DeliveryMath.marginSamples(micInFlightFrames: -5, micRate: 48000, virtualOutFrames: -1, virtualInFrames: 0)
              == DeliveryMath.consumerTapFrames, "negative readings count as 0")
    }

    static func logLines() {
        check(DictationKey.logLine(.delivered, heldMs: 512) == "F18 stop held 512 ms (audio delivered)", "delivered line")
        check(DictationKey.logLine(.capReached, heldMs: 2000) == "F18 stop held 2000 ms (cap reached)", "cap line")
        check(DictationKey.logLine(.audioStopped, heldMs: 3) == "F18 stop held 3 ms (audio stopped)", "stopped line")
        check(DictationKey.logLine(.tapStopping, heldMs: 3) == "F18 stop held 3 ms (sent early: key hold turned off or app quitting)", "flush line")
        check(DictationKey.logLine(.escape, heldMs: 7) == "F18 stop held 7 ms (sent early: Escape pressed)", "escape line")
        check(KeyDecision.pass(.notDictating).logLine == "F18 passed through: Raycast not dictating", "pass line")
        check(KeyDecision.pass(.audioNotRunning).logLine == "F18 passed through: audio not running", "no-audio line")
        check(KeyDecision.swallow(.pressedDuringHold).logLine == "F18 pressed again during a hold: ignored", "repeat line")
        check(KeyDecision.pass(.notF18).logLine == nil && KeyDecision.pass(.release).logLine == nil
              && KeyDecision.hold(target).logLine == nil && KeyDecision.swallow(.releaseOfHeldPress).logLine == nil,
              "quiet decisions log nothing")
    }
}
