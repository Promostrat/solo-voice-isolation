// Unit test for the processing thread's queue bookkeeping (App/Sources/VoiceIsolator/ChunkPump.swift)
// with the real queue and timeline (CAudioIO.c) and a fake, slow stage; no audio devices:
//   clang -c -std=c11 -I App/Sources/CAudioIO/include App/Sources/CAudioIO/CAudioIO.c -o /tmp/caudioio.o
//   swiftc -parse-as-library -import-objc-header App/Sources/CAudioIO/include/CAudioIO.h \
//     App/Sources/VoiceIsolator/ChunkPump.swift App/Sources/VoiceIsolator/FailOpen.swift \
//     Tests/chunk_pump_test.swift /tmp/caudioio.o \
//     -framework AudioToolbox -o /tmp/chunk_pump_test && /tmp/chunk_pump_test
// The mic signal is a ramp: sample i has the value i, so each chunk says where it came from.
import Foundation

@main
enum ChunkPumpTest {
    static var failures = 0
    static let chunk = 3840
    static let lead = 14400

    static func check(_ ok: Bool, _ what: String, line: Int = #line) {
        if !ok {
            failures += 1
            print("FAIL (line \(line)): \(what)")
        }
    }

    /// Feeds `n` ramp samples (continuing from the timeline head) as the feeder would.
    static func feed(_ io: UnsafeMutablePointer<vi_io>, _ n: Int) {
        let h = vi_io_head(io)
        var x = [Float](repeating: 0, count: n)
        for i in 0..<n { x[i] = Float(h + UInt64(i)) }
        x.withUnsafeBufferPointer { vi_io_feed(io, $0.baseAddress, n) }
    }

    static func make() -> (UnsafeMutablePointer<vi_io>, ChunkPump) {
        let io = vi_io_create(65536, 65536, 8192)!
        vi_io_set_pacing(io, UInt32(chunk), true)
        let pump = ChunkPump(io: io, maxChunk: 48000)
        return (io, pump)
    }

    /// A backlog under 1 s is worked off (keeping the gate's state), not skipped.
    static func shortBacklogKept() {
        let (io, pump) = make()
        defer { vi_io_destroy(io) }
        _ = pump.setPlan(exact: true, stageDelay: 0)
        feed(io, 48000 * 6 / 10)
        check(pump.skipBacklogIfNeeded(chunk: chunk) == nil, "a 0.6 s backlog was skipped")
    }

    static func main() {
        shortBacklogKept()
        boundedPass()
        stopsWhenAsked()
        backlogSkip()
        overflowPosition()
        gateWarmupDropped()
        gateToOffKeepsLead()
        switchOverCountedApart()
        slowSwitchCountedApart()
        lateAfterSwitchStillReported()
        lateWithoutSwitchStillReported()
        graceCoversSlowFirstChunk()
        separateStallsCountedApart()
        lateAgainAfterSwitchIsNewStretch()
        stuckRebuildCapped()
        repeatedTogglesCapped()
        noRebuildChangeWhileLate()
        if failures > 0 {
            print("chunk_pump_test: \(failures) failure(s)")
            exit(1)
        }
        print("chunk_pump_test: all passed")
    }

    /// C1: the stage is slower than real time (each chunk lets 1.5 chunks of new audio in).
    /// A pass takes only what was queued when it started, then returns to the caller.
    static func boundedPass() {
        let (io, pump) = make()
        defer { vi_io_destroy(io) }
        _ = pump.setPlan(exact: true, stageDelay: 0)
        feed(io, chunk * 3)
        var calls = 0
        let done = pump.pump(chunk: chunk, keepGoing: { true }) { block in
            calls += 1
            if calls < 200 { feed(io, chunk * 3 / 2) } // the feeder keeps going meanwhile
            return block
        }
        check(done == 3, "a pass took \(done) chunks; the 3 queued at its start expected")
        // The backlog grew past 1 s while it ran: the next pass's check skips it.
        feed(io, 48000)
        let skipped = pump.skipBacklogIfNeeded(chunk: chunk)
        check(skipped != nil, "backlog over 1 s not skipped")
        check(pump.readPos == vi_io_head(io), "after a skip the read position is the head: \(pump.readPos) vs \(vi_io_head(io))")
    }

    /// stop(): a pass ends after the chunk in hand once `keepGoing` says no.
    static func stopsWhenAsked() {
        let (io, pump) = make()
        defer { vi_io_destroy(io) }
        _ = pump.setPlan(exact: true, stageDelay: 0)
        feed(io, chunk * 10)
        var calls = 0
        let done = pump.pump(chunk: chunk, keepGoing: { calls < 2 }) { block in
            calls += 1
            return block
        }
        check(done == 2, "kept going after stop: \(done) chunks")
    }

    /// Each chunk is written at the timeline position of its first input sample, also after a skip.
    static func backlogSkip() {
        let (io, pump) = make()
        defer { vi_io_destroy(io) }
        _ = pump.setPlan(exact: true, stageDelay: 0)
        feed(io, chunk * 2)
        var wrong = 0
        let stage: ([Float]) -> [Float] = { block in
            if UInt64(block[0]) != pump.readPos - UInt64(block.count) { wrong += 1 }
            return block
        }
        pump.pump(chunk: chunk, keepGoing: { true }, process: stage)
        feed(io, 72000) // 1.5 s behind
        _ = pump.skipBacklogIfNeeded(chunk: chunk)
        feed(io, chunk * 2)
        pump.pump(chunk: chunk, keepGoing: { true }, process: stage)
        check(wrong == 0, "\(wrong) chunks labelled with the wrong position")
        check(pump.lastWritePos == vi_io_head(io) - UInt64(chunk), "last chunk written at \(String(describing: pump.lastWritePos))")
    }

    /// I2: the queue overflowed (the processing thread didn't run for > 5.4 s). The chunk read
    /// next must be labelled with its real position, not one shifted by the lost samples.
    static func overflowPosition() {
        let (io, pump) = make()
        defer { vi_io_destroy(io) }
        _ = pump.setPlan(exact: true, stageDelay: 0)
        for _ in 0..<(48000 * 7 / 512) { feed(io, 512) } // 7 s, the queue holds 5.4 s
        check(io.pointee.model_lost > 0, "the queue should have overflowed")
        _ = pump.skipBacklogIfNeeded(chunk: chunk)
        feed(io, chunk)
        var label: (Float, UInt64)?
        pump.pump(chunk: chunk, keepGoing: { true }) { block in
            label = (block[0], pump.readPos - UInt64(block.count))
            return block
        }
        check(label != nil && UInt64(label!.0) == label!.1,
              "after an overflow the chunk from mic sample \(label.map { Int($0.0) } ?? -1) was placed at \(label.map { Int($0.1) } ?? -1)")
        check(pump.lastWritePos == pump.readPos - UInt64(chunk), "written at its own position")
        // The overflow is handled once: later passes must not resync (and reset the gate) again.
        feed(io, chunk)
        check(pump.skipBacklogIfNeeded(chunk: chunk) == nil, "a handled overflow was skipped again")
        check(pump.skips == 1, "expected 1 skip, got \(pump.skips)")
    }

    /// After a skip, a gate starts empty: its first 300 ms of output (silence for audio it
    /// never saw) is not written, so the raw mic covers it.
    static func gateWarmupDropped() {
        let (io, pump) = make()
        defer { vi_io_destroy(io) }
        _ = pump.setPlan(exact: true, stageDelay: lead)
        feed(io, 72000)
        check(pump.skipBacklogIfNeeded(chunk: chunk) != nil, "1.5 s backlog not skipped")
        pump.stageReset()
        let start = pump.readPos
        feed(io, chunk * 4)
        var written = 0
        pump.pump(chunk: chunk, keepGoing: { true }) { block in
            written += 1
            return block
        }
        check(written == 4, "processed \(written) chunks")
        // 4 chunks = 15360 samples; the first 14400 are dropped: the first write is the 4th
        // chunk's tail, at start + 14400.
        check(pump.lastWritePos == start + UInt64(lead), "warm-up not dropped: last write at \(String(describing: pump.lastWritePos)), expected \(start + UInt64(lead))")
        check(pump.procPos == start + UInt64(chunk * 4), "end of output \(pump.procPos)")
    }

    /// m9: gate to Off mid-session. The raw lead stays, and pass-through output goes 300 ms
    /// later, so the 300 ms that was in the gate's delay line is played from the raw mic.
    static func gateToOffKeepsLead() {
        let (io, pump) = make()
        defer { vi_io_destroy(io) }
        let gateLead = pump.setPlan(exact: true, stageDelay: lead)
        check(gateLead == lead, "gate lead \(gateLead)")
        feed(io, chunk)
        pump.pump(chunk: chunk, keepGoing: { true }) { $0 }
        check(pump.lastWritePos == 0, "gate chunk at its own position")
        let offLead = pump.setPlan(exact: true, stageDelay: 0)
        check(offLead == lead, "Off after a gate keeps the raw lead: \(offLead)")
        feed(io, chunk)
        pump.pump(chunk: chunk, keepGoing: { true }) { $0 }
        check(pump.lastWritePos == UInt64(chunk + lead), "pass-through after the gate at \(String(describing: pump.lastWritePos)), expected \(chunk + lead)")
        // Back to a gate: its output (already 300 ms late) goes at its own position again.
        _ = pump.setPlan(exact: true, stageDelay: lead)
        feed(io, chunk)
        pump.pump(chunk: chunk, keepGoing: { true }) { $0 }
        check(pump.lastWritePos == UInt64(chunk * 2), "gate again at \(String(describing: pump.lastWritePos))")
    }

    // MARK: - Switch-overs (1.6.1)
    //
    // Owner's log, 16 Dec 10:39: switching Solo off while the Speaker gate ran logged
    // "processing fell behind: 0.1 s passed unfiltered" and lit the "Mac busy" caption. The raw
    // mic standing in there is the planned hand-over of the gate's 300 ms delay line (gate to Off
    // keeps the lead), not a busy Mac. These run the real pump, queue, timeline and reader in
    // simulated time: a mic block of 512 samples, then the processing thread's turn, then a
    // reader pull of 512.

    /// A 300 ms delay line, as the gates' look-ahead (output keeps the input's length).
    final class DelayStage {
        var line = [Float](repeating: 0, count: lead)
        func process(_ x: [Float]) -> [Float] {
            line.append(contentsOf: x)
            let out = Array(line[0..<x.count])
            line.removeFirst(x.count)
            return out
        }
    }

    final class Sim {
        let io: UnsafeMutablePointer<vi_io>
        let pump: ChunkPump
        var stage: DelayStage? = DelayStage()
        var out = [Float](repeating: 0, count: 512)
        init() {
            (io, pump) = ChunkPumpTest.make()
            vi_io_set_raw_lead(io, UInt32(pump.setPlan(exact: true, stageDelay: lead)), 1)
        }
        deinit { vi_io_destroy(io) }

        /// `blocks` mic blocks; the processing thread runs only if `processing`.
        func run(_ blocks: Int, processing: Bool = true) {
            for _ in 0..<blocks {
                feed(io, 512)
                if processing {
                    pump.pump(chunk: chunk, keepGoing: { true }) { [self] in stage?.process($0) ?? $0 }
                }
                out.withUnsafeMutableBufferPointer { vi_output_pull(io, $0.baseAddress, 512) }
            }
        }

        /// A planned reconfiguration as Processor.run does it; `stallBlocks`: how long the rebuild
        /// keeps the processing thread away (mic and reader carry on).
        func reconfigure(gate: Bool, stallBlocks: Int = 0) {
            vi_io_switch_begin(io)
            run(stallBlocks, processing: false)
            stage = gate ? DelayStage() : nil
            vi_io_set_raw_lead(io, UInt32(pump.setPlan(exact: true, stageDelay: gate ? lead : 0)), 1)
            vi_io_switch_ready(io, UInt32(ChunkPump.rate))
        }
    }

    static let second = 48000 / 512

    /// Gate to Off and back, as the owner did twice: the hand-over is counted apart, nothing as
    /// the Mac falling behind.
    static func switchOverCountedApart() {
        let sim = Sim()
        sim.run(2 * second)
        check(sim.io.pointee.fallback_frames == 0 && sim.io.pointee.switch_frames == 0, "steady gate: nothing unfiltered")
        sim.reconfigure(gate: false)
        sim.run(2 * second)
        // The gate's 300 ms delay line, plus the processed audio not yet played when Off's first
        // chunk opens a gap in the processed layer (the layer holds one range): up to the
        // cushion (one chunk plus 120 ms). 20032 frames here, 0.42 s; the owner's log had
        // 0.9 s for two switches off.
        let off = sim.io.pointee.switch_frames
        check(off >= UInt64(lead) && off <= UInt64(lead + chunk + 5760),
              "gate to Off: the gate's 300 ms delay line plays raw as a switch-over (\(off) frames)")
        check(vi_io_switch_settled(sim.io), "gate to Off: settled once the reader passed it")
        sim.reconfigure(gate: true)
        sim.run(2 * second)
        check(sim.io.pointee.fallback_frames == 0, "a switch-over counted as the Mac falling behind: \(sim.io.pointee.fallback_frames) frames")
        check(sim.io.pointee.fallback_events == 0, "a switch-over counted as a busy stretch: \(sim.io.pointee.fallback_events)")
    }

    /// The rebuild itself takes 0.8 s (models loading on the processing thread): the raw mic
    /// covers it, counted as a switch-over, and the backlog after it too.
    static func slowSwitchCountedApart() {
        let sim = Sim()
        sim.run(2 * second)
        sim.reconfigure(gate: false, stallBlocks: second * 8 / 10)
        sim.run(2 * second)
        sim.reconfigure(gate: true, stallBlocks: second * 8 / 10)
        sim.run(2 * second)
        check(sim.io.pointee.switch_frames > UInt64(lead), "slow switch: raw while rebuilding counted as a switch-over (\(sim.io.pointee.switch_frames))")
        check(sim.io.pointee.fallback_frames == 0, "slow switch counted as the Mac falling behind: \(sim.io.pointee.fallback_frames) frames")
        check(sim.io.pointee.underruns == 0, "slow switch: dropouts \(sim.io.pointee.underruns)")
    }

    /// Fail-safe: a switch never hides real lateness. The processing stops for 3 s right after a
    /// switch: past the grace (1 s beyond the newest mic sample at "ready") it is the Mac.
    static func lateAfterSwitchStillReported() {
        let sim = Sim()
        sim.run(2 * second)
        sim.reconfigure(gate: false)
        sim.run(3 * second, processing: false)
        check(sim.io.pointee.fallback_frames > UInt64(48000), "lateness after a switch hidden: fallback \(sim.io.pointee.fallback_frames)")
        check(sim.io.pointee.fallback_events == 1, "one busy stretch expected, got \(sim.io.pointee.fallback_events)")
        check(sim.io.pointee.switch_frames < UInt64(lead + 48000 + 9600), "switch-over window ran past its grace: \(sim.io.pointee.switch_frames)")

        // The window ends where the new stage's output is back, not at the grace: a stall half a
        // second after a finished switch is the Mac.
        let again = Sim()
        again.run(2 * second)
        again.reconfigure(gate: false)
        again.run(second * 6 / 10)
        let switched = again.io.pointee.switch_frames
        again.run(second / 2, processing: false)
        again.run(second)
        check(again.io.pointee.fallback_frames > 0, "a stall 0.6 s after a switch hidden as a switch-over")
        check(again.io.pointee.switch_frames == switched, "switch-over grew after the switch ended: \(switched) to \(again.io.pointee.switch_frames)")
    }

    /// Genuine lateness with no switch keeps raising the alarm exactly as before.
    static func lateWithoutSwitchStillReported() {
        let sim = Sim()
        sim.run(2 * second)
        sim.run(second / 2, processing: false)
        sim.run(2 * second)
        check(sim.io.pointee.fallback_frames > 0, "a 0.5 s stall not reported")
        check(sim.io.pointee.fallback_events == 1, "busy stretches \(sim.io.pointee.fallback_events)")
        check(sim.io.pointee.switch_frames == 0, "a stall with no switch counted as a switch-over")
    }

    // MARK: - Switch-over fix round (1.6.1 review)

    /// m3: the grace past "ready" covers the new stage's slow first chunk (a model's first run):
    /// the processing thread is away 0.7 s right after the rebuild, longer than the gate's lead
    /// plus the cushion, so without the grace the reader would count it as the Mac.
    static func graceCoversSlowFirstChunk() {
        let sim = Sim()
        sim.run(2 * second)
        sim.reconfigure(gate: true)
        sim.run(second * 7 / 10, processing: false)
        sim.run(2 * second)
        check(sim.io.pointee.switch_frames > UInt64(lead), "slow first chunk: raw not counted as the switch-over (\(sim.io.pointee.switch_frames))")
        check(sim.io.pointee.fallback_frames == 0, "the new stage's slow first chunk counted as the Mac falling behind: \(sim.io.pointee.fallback_frames) frames")
    }

    /// m3: two stalls with processed audio between them are two busy stretches.
    static func separateStallsCountedApart() {
        let sim = Sim()
        sim.run(2 * second)
        sim.run(second / 2, processing: false)
        sim.run(2 * second)
        sim.run(second / 2, processing: false)
        sim.run(2 * second)
        check(sim.io.pointee.fallback_events == 2, "two stalls apart: busy stretches \(sim.io.pointee.fallback_events), 2 expected")
    }

    /// m3: a busy stretch, then a switch while still late, then lateness past the window: the
    /// lateness after the switch is a new stretch (the switch ended the first).
    static func lateAgainAfterSwitchIsNewStretch() {
        let sim = Sim()
        sim.run(2 * second)
        sim.run(second, processing: false)
        check(sim.io.pointee.fallback_events == 1, "first stall: busy stretches \(sim.io.pointee.fallback_events)")
        sim.reconfigure(gate: false)
        sim.run(3 * second, processing: false)
        check(sim.io.pointee.switch_frames > 0, "the switch while late stood in as a switch-over")
        check(sim.io.pointee.fallback_events == 2, "lateness after a switch: busy stretches \(sim.io.pointee.fallback_events), 2 expected")
    }

    /// m2: a rebuild that never finishes (no "ready", no output) can't hide lateness for longer
    /// than the cap: 3 s from the mic position at the start of the switch.
    static func stuckRebuildCapped() {
        let sim = Sim()
        sim.run(2 * second)
        vi_io_switch_begin(sim.io)
        sim.run(6 * second, processing: false)
        let cap = UInt64(VI_SWITCH_MAX_SAMPLES)
        check(sim.io.pointee.switch_frames <= cap + UInt64(lead) + 9600, "stuck rebuild: switch-over ran past the cap: \(sim.io.pointee.switch_frames)")
        check(sim.io.pointee.fallback_frames > UInt64(48000), "stuck rebuild: lateness past the cap hidden (\(sim.io.pointee.fallback_frames))")
        check(vi_io_switch_settled(sim.io), "stuck rebuild: settled once the reader passed the cap")
    }

    /// m2: switching back and forth every 0.4 s while the processing never catches up doesn't
    /// keep the window open: each switch before the last one's output is back keeps its cap.
    static func repeatedTogglesCapped() {
        let sim = Sim()
        sim.run(2 * second)
        for i in 0..<15 {
            sim.reconfigure(gate: i % 2 == 1)
            sim.run(second * 4 / 10, processing: false)
        }
        let cap = UInt64(VI_SWITCH_MAX_SAMPLES)
        check(sim.io.pointee.switch_frames <= cap + UInt64(lead) + 9600, "repeated toggles: switch-over ran past the cap: \(sim.io.pointee.switch_frames)")
        check(sim.io.pointee.fallback_frames > UInt64(48000), "repeated toggles hid lateness (\(sim.io.pointee.fallback_frames))")
        // Toggles with the processing keeping up are each their own switch, never counted as the Mac.
        let ok = Sim()
        ok.run(2 * second)
        for i in 0..<15 {
            ok.reconfigure(gate: i % 2 == 1)
            ok.run(second * 4 / 10)
        }
        check(ok.io.pointee.fallback_frames == 0, "toggles that keep up counted as the Mac: \(ok.io.pointee.fallback_frames)")
    }

    /// m1: a change that rebuilds nothing (gain, latency, the other-voices list) opens no
    /// switch-over, so lateness already going on stays reported as the Mac.
    static func noRebuildChangeWhileLate() {
        let gate = SwitchSetup(enabled: true, noiseFilter: false, isolating: true, modeTitle: "Speaker gate")
        let sim = Sim()
        sim.run(2 * second)
        sim.run(second, processing: false)
        let before = sim.io.pointee.fallback_frames
        // The gain changed: same setup, nothing rebuilt. Processor.run asks SwitchOver.opensWindow.
        if SwitchOver.opensWindow(from: gate, to: gate, stageChanges: false) {
            vi_io_switch_begin(sim.io)
            vi_io_switch_ready(sim.io, UInt32(SwitchOver.graceSamples))
        }
        sim.run(2 * second, processing: false)
        check(sim.io.pointee.switch_frames == 0, "a gain change while late counted as a switch-over: \(sim.io.pointee.switch_frames)")
        check(sim.io.pointee.fallback_frames >= before + UInt64(2 * 48000) - 1024, "a gain change hid lateness: \(before) to \(sim.io.pointee.fallback_frames)")
    }
}
