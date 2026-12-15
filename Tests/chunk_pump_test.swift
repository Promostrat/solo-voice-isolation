// Unit test for the processing thread's queue bookkeeping (App/Sources/VoiceIsolator/ChunkPump.swift)
// with the real queue and timeline (CAudioIO.c) and a fake, slow stage; no audio devices:
//   clang -c -std=c11 -I App/Sources/CAudioIO/include App/Sources/CAudioIO/CAudioIO.c -o /tmp/caudioio.o
//   swiftc -parse-as-library -import-objc-header App/Sources/CAudioIO/include/CAudioIO.h \
//     App/Sources/VoiceIsolator/ChunkPump.swift Tests/chunk_pump_test.swift /tmp/caudioio.o \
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
}
