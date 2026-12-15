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
}
