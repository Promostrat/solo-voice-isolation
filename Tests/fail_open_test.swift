// Unit test for which processing paths fail open, run real-time, and how unfiltered audio is
// logged (App/Sources/VoiceIsolator/FailOpen.swift; pure, no audio):
//   swiftc -parse-as-library App/Sources/VoiceIsolator/FailOpen.swift Tests/fail_open_test.swift \
//     -o /tmp/fail_open_test && /tmp/fail_open_test
import Foundation

@main
enum FailOpenTest {
    static var failures = 0

    static func check(_ ok: Bool, _ what: String, line: Int = #line) {
        if !ok {
            failures += 1
            print("FAIL (line \(line)): \(what)")
        }
    }

    static func main() {
        plans()
        notes()
        switchOvers()
        switchWindowOpensOnlyOnRealChanges()
        if failures > 0 {
            print("fail_open_test: \(failures) failure(s)")
            exit(1)
        }
        print("fail_open_test: all passed")
    }

    static func plans() {
        let ahead = 14400
        // The default: Speaker gate (or Level gate), noise filter off.
        let gate = FailOpenPlan.make(enabled: true, noiseFilter: false, isolating: true, gateOnly: true, lookAheadSamples: ahead)
        check(gate == FailOpenPlan(failOpen: true, rawLeadSamples: ahead, realtime: true),
              "gate alone fails open, raw lined up with the look-ahead, real-time: \(gate)")
        // Off: pass-through, nothing to line up.
        let off = FailOpenPlan.make(enabled: false, noiseFilter: true, isolating: true, gateOnly: false, lookAheadSamples: ahead)
        check(off == FailOpenPlan(failOpen: true, rawLeadSamples: 0, realtime: true), "off: \(off)")
        // On, nothing isolating (no voice trained yet, or "Only my voice" off): pass-through.
        let plain = FailOpenPlan.make(enabled: true, noiseFilter: false, isolating: false, gateOnly: false, lookAheadSamples: ahead)
        check(plain == FailOpenPlan(failOpen: true, rawLeadSamples: 0, realtime: true), "plain: \(plain)")
        // VoxLock in the chain: no stand-in, no real-time (as 1.3.1).
        let vox = FailOpenPlan.make(enabled: true, noiseFilter: false, isolating: true, gateOnly: false, lookAheadSamples: ahead)
        check(!vox.failOpen && !vox.realtime && vox.rawLeadSamples == 0, "voice filter: \(vox)")
        // Noise filter on: chunk lengths vary, so no stand-in, no real-time, even with a gate.
        let noisy = FailOpenPlan.make(enabled: true, noiseFilter: true, isolating: true, gateOnly: true, lookAheadSamples: ahead)
        check(!noisy.failOpen && !noisy.realtime, "noise filter + gate: \(noisy)")
        let noiseOnly = FailOpenPlan.make(enabled: true, noiseFilter: true, isolating: false, gateOnly: false, lookAheadSamples: ahead)
        check(!noiseOnly.failOpen && !noiseOnly.realtime, "noise filter only: \(noiseOnly)")
    }

    static func notes() {
        var n = UnfilteredNotes()
        check(n.line(frames: 0, events: 0, now: 0) == nil, "nothing unfiltered: no line")
        let first = n.line(frames: 48000 * 3 / 2, events: 2, now: 10)
        check(first == "processing fell behind: 1.5 s passed unfiltered (raw mic) in 2 stretches", "first line: \(first ?? "nil")")
        // Within 30 s: held back, then added to the next line.
        check(n.line(frames: 48000 * 2, events: 3, now: 20) == nil, "rate-limited within 30 s")
        let later = n.line(frames: 48000 * 2 + 4800, events: 4, now: 41)
        check(later == "processing fell behind: 0.6 s passed unfiltered (raw mic) in 2 stretches", "later line: \(later ?? "nil")")
        check(n.line(frames: 48000 * 2 + 4800, events: 4, now: 100) == nil, "no new audio: no line")
        let one = n.line(frames: 48000 * 3, events: 5, now: 200)
        check(one?.hasSuffix("in 1 stretch") == true, "singular: \(one ?? "nil")")
        check(UnfilteredNotes.summary(frames: 0) == "unfiltered under load 0.0 s", "summary zero")
        check(UnfilteredNotes.summary(frames: 48000 * 12 / 10) == "unfiltered under load 1.2 s", "summary 1.2 s")
        check(UnfilteredNotes.extras(startupFrames: 0, skips: 0) == "", "extras: nothing")
        check(UnfilteredNotes.extras(startupFrames: 48000 * 8 / 10, skips: 2) == ", unfiltered while models loaded 0.8 s, backlog skips 2",
              "extras: \(UnfilteredNotes.extras(startupFrames: 48000 * 8 / 10, skips: 2))")
    }

    /// 1.6.1: raw mic during a planned switch is logged as a switch-over with its reason, never
    /// as "processing fell behind" (owner's log, 16 Dec 10:39).
    /// Review m1: only a change that re-routes or rebuilds something opens a switch-over window;
    /// the gain, the latency and the other-voices list don't. m6: the reason names a gate only
    /// when one actually started.
    static func switchWindowOpensOnlyOnRealChanges() {
        let on = SwitchSetup(enabled: true, noiseFilter: true, isolating: true, modeTitle: "Speaker gate")
        check(!SwitchOver.opensWindow(from: on, to: on, stageChanges: false), "gain, latency or other voices: no window")
        var off = on
        off.enabled = false
        check(SwitchOver.opensWindow(from: on, to: off, stageChanges: false), "Solo off opens one")
        check(SwitchOver.opensWindow(from: off, to: on, stageChanges: false), "Solo on opens one")
        var quiet = on
        quiet.noiseFilter = false
        check(SwitchOver.opensWindow(from: on, to: quiet, stageChanges: false), "noise filter off opens one")
        var plain = on
        plain.isolating = false
        check(SwitchOver.opensWindow(from: on, to: plain, stageChanges: false), "Only my voice off opens one")
        check(SwitchOver.opensWindow(from: plain, to: on, stageChanges: false), "Only my voice on opens one")
        check(SwitchOver.opensWindow(from: on, to: on, stageChanges: true), "a rebuilt stage (mode or training) opens one")
        // While Solo is off nothing runs, so its other settings re-route nothing.
        var offQuiet = off
        offQuiet.noiseFilter = false
        offQuiet.isolating = false
        check(!SwitchOver.opensWindow(from: off, to: offQuiet, stageChanges: false), "settings changed while Solo is off: no window")

        // Only my voice switched on with no voice trained: no gate started, so it isn't named.
        let noGate = SwitchSetup(enabled: true, noiseFilter: true, isolating: false, modeTitle: "Speaker gate")
        let reason = SwitchOver.reason(from: noGate, to: noGate, trainingChanged: false)
        check(!reason.contains("started"), "no gate started but the reason says one did: \(reason)")
    }

    static func switchOvers() {
        let gate = SwitchSetup(enabled: true, noiseFilter: false, isolating: true, modeTitle: "Speaker gate")
        var off = gate
        off.enabled = false
        check(SwitchOver.reason(from: gate, to: off, trainingChanged: false) == "while Solo switched off", "Solo off")
        check(SwitchOver.reason(from: off, to: gate, trainingChanged: false) == "while the Speaker gate started", "Solo on with the gate")
        var plainOn = off
        plainOn.enabled = true
        plainOn.isolating = false
        check(SwitchOver.reason(from: off, to: plainOn, trainingChanged: false) == "while Solo switched on", "Solo on, nothing isolating")
        check(SwitchOver.reason(from: gate, to: plainOn, trainingChanged: false) == "while Only my voice switched off", "Only my voice off")
        check(SwitchOver.reason(from: plainOn, to: gate, trainingChanged: false) == "while the Speaker gate started", "Only my voice on")
        var level = gate
        level.modeTitle = "Level gate"
        check(SwitchOver.reason(from: gate, to: level, trainingChanged: false) == "while the Level gate started", "mode change")
        var noisy = gate
        noisy.noiseFilter = true
        check(SwitchOver.reason(from: gate, to: noisy, trainingChanged: false) == "while the noise filter switched on", "noise on")
        check(SwitchOver.reason(from: noisy, to: gate, trainingChanged: false) == "while the noise filter switched off", "noise off")
        check(SwitchOver.reason(from: gate, to: gate, trainingChanged: true) == "while your voice training loaded", "training")
        check(SwitchOver.reason(from: gate, to: gate, trainingChanged: false) == "while settings changed", "other")

        var n = SwitchOverNotes()
        check(n.settled(frames: 0) == nil, "nothing pending: no line")
        _ = n.begin(reason: "while Solo switched off", frames: 100)
        check(n.settled(frames: 100) == nil, "a switch with no raw stand-in: no line")
        check(n.settled(frames: 100 + 48000) == nil, "already settled: nothing more")
        _ = n.begin(reason: "while the Speaker gate started", frames: 1000)
        let line = n.settled(frames: 1000 + 48000 * 8 / 10)
        check(line == "switch-over: 0.8 s passed unfiltered (raw mic) while the Speaker gate started", "line: \(line ?? "nil")")
        // A second switch before the first settled: the first is logged with what it had.
        _ = n.begin(reason: "while Solo switched off", frames: 0)
        let flushed = n.begin(reason: "while the Speaker gate started", frames: 48000 * 3 / 10)
        check(flushed == "switch-over: 0.3 s passed unfiltered (raw mic) while Solo switched off", "flushed: \(flushed ?? "nil")")
        check(n.settled(frames: 48000 * 3 / 10) == nil, "second switch had none")
        check(UnfilteredNotes.extras(startupFrames: 0, switchFrames: 48000 * 4 / 10, skips: 0) == ", unfiltered during switch-overs 0.4 s",
              "extras with switch-overs: \(UnfilteredNotes.extras(startupFrames: 0, switchFrames: 48000 * 4 / 10, skips: 0))")
    }
}
