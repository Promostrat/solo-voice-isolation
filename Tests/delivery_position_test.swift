// Test for the F18 tail-saver's "audio delivered" check against the real queue, timeline and
// reader (CAudioIO.c) and the real ChunkPump, with a fake stage; no audio devices, no keyboard
// (App/Sources/VoiceIsolator/DeliveryProbe.swift, DictationKey.swift):
//   clang -c -std=c11 -I App/Sources/CAudioIO/include App/Sources/CAudioIO/CAudioIO.c -o /tmp/caudioio.o
//   swiftc -parse-as-library -import-objc-header App/Sources/CAudioIO/include/CAudioIO.h \
//     App/Sources/VoiceIsolator/ChunkPump.swift App/Sources/VoiceIsolator/DictationKey.swift \
//     App/Sources/VoiceIsolator/DeliveryProbe.swift Tests/delivery_position_test.swift /tmp/caudioio.o \
//     -framework AudioToolbox -o /tmp/delivery_position_test && /tmp/delivery_position_test
//
// The mic signal is a ramp: mic sample i has the value i + 1 (0 is silence). The fake stage
// negates (and, as a gate, delays by its look-ahead), so a processed sample is negative and a
// raw stand-in positive. "Delivered" must become true exactly when the virtual mic's reader has
// played the last mic sample before the press (margin 0 here), never a block earlier.
import Foundation

@main
enum DeliveryPositionTest {
    static var failures = 0
    static let chunk = 3840
    static let block = 512
    static let lookAhead = 14400

    static func check(_ ok: Bool, _ what: String, line: Int = #line) {
        if !ok {
            failures += 1
            print("FAIL (line \(line)): \(what)")
        }
    }

    /// One simulated session: mic -> in_ring -> feeder -> queue -> pump -> timeline -> reader.
    final class Sim {
        let io = vi_io_create(65536, 65536, 8192)!
        let pump: ChunkPump
        let exact: Bool
        let stageDelay: Int
        var delayLine: [Float]
        var micCount: UInt64 = 0
        var maxPlayed: Float = 0     // largest |value| the reader has played
        var lastPlayedSign: Float = 0 // sign of the sample carrying that value
        var processing = true

        init(exact: Bool, stageDelay: Int) {
            self.exact = exact
            self.stageDelay = stageDelay
            delayLine = [Float](repeating: 0, count: stageDelay)
            vi_io_set_pacing(io, UInt32(chunk), exact)
            pump = ChunkPump(io: io, maxChunk: 48000)
            let lead = pump.setPlan(exact: exact, stageDelay: stageDelay)
            vi_io_set_raw_lead(io, UInt32(lead), 1)
        }

        deinit { vi_io_destroy(io) }

        /// The mic callback: one block into in_ring (not yet fed).
        func micBlock() {
            var x = [Float](repeating: 0, count: block)
            for i in 0..<block { x[i] = Float(micCount + UInt64(i) + 1) }
            micCount += UInt64(block)
            _ = x.withUnsafeBufferPointer { vi_ring_write(io.pointee.in_ring, $0.baseAddress, block) }
        }

        /// The feeder: everything in in_ring onto the timeline and the queue.
        func feeder() {
            feed(take())
        }

        /// The feeder's first half: takes what's in in_ring (then resamples, not yet fed).
        func take() -> [Float] {
            var buf = [Float](repeating: 0, count: 16384)
            let n = buf.withUnsafeMutableBufferPointer { vi_ring_read(io.pointee.in_ring, $0.baseAddress, 16384) }
            return Array(buf[0..<n])
        }

        func feed(_ x: [Float]) {
            if !x.isEmpty { x.withUnsafeBufferPointer { vi_io_feed(io, $0.baseAddress, x.count) } }
        }

        /// The processing thread: negate, delayed by the stage's look-ahead.
        func process() {
            guard processing else { return }
            pump.pump(chunk: chunk, keepGoing: { true }) { input in
                let all = delayLine + input
                delayLine = Array(all.suffix(stageDelay))
                return all.prefix(input.count).map { -$0 }
            }
        }

        /// The virtual mic's reader: one block.
        func pull() {
            var out = [Float](repeating: 0, count: block)
            out.withUnsafeMutableBufferPointer { vi_output_pull(io, $0.baseAddress, UInt32(block)) }
            for v in out where abs(v) > maxPlayed {
                maxPlayed = abs(v)
                lastPlayedSign = v < 0 ? -1 : 1
            }
        }

        func tick() {
            micBlock()
            feeder()
            process()
            pull()
        }
    }

    /// Runs `warm` ticks, presses (with one mic block still waiting in in_ring if `pendingBlock`),
    /// then ticks until delivered. Returns (press position, ticks to delivery, sign of the last
    /// sample before the press when it came out).
    @discardableResult
    static func run(_ name: String, exact: Bool, stageDelay: Int, warm: Int = 40, pendingBlock: Bool = false,
                    heldByFeeder: Bool = false, stallAtPress: Bool = false, margin: Int = 0) -> (UInt64, Int, Float) {
        let sim = Sim(exact: exact, stageDelay: stageDelay)
        let session = DeliverySession()
        let id = session.begin(io: sim.io, micRate: 48000, marginSamples: margin)
        for _ in 0..<warm { sim.tick() }
        if pendingBlock { sim.micBlock() } // the mic delivered, the feeder hasn't run yet
        var held: [Float] = []
        if heldByFeeder { sim.micBlock(); held = sim.take() } // taken from in_ring, still resampling
        guard let target = session.pressTarget() else {
            check(false, "\(name): no target while audio runs")
            return (0, 0, 0)
        }
        check(target.session == id, "\(name): target from this session")
        let press = sim.micCount // mic samples 0..<press were heard before the press
        sim.feed(held)
        if stallAtPress { sim.processing = false }
        var ticks = 0
        while ticks < 400 {
            guard let played = session.played(session: id) else {
                check(false, "\(name): played position lost while running")
                break
            }
            let lastBeforePress = Float(press) // value of mic sample press-1
            if played >= target.position {
                check(sim.maxPlayed >= lastBeforePress,
                      "\(name): delivered at \(played) but the last sample before the press (\(Int(lastBeforePress))) hasn't played (max \(Int(sim.maxPlayed)))")
                break
            }
            if margin == 0 && exact {
                check(sim.maxPlayed < lastBeforePress,
                      "\(name): the last sample before the press played (max \(Int(sim.maxPlayed))) but not delivered yet (\(played) < \(target.position)): waits too long")
            }
            sim.tick()
            ticks += 1
        }
        check(ticks < 400, "\(name): never delivered")
        return (press, ticks, sim.lastPlayedSign)
    }

    static func main() {
        // Speaker or level gate (the default): processed audio, 300 ms look-ahead.
        let (_, gateTicks, gateSign) = run("gate", exact: true, stageDelay: lookAhead)
        check(gateSign < 0, "gate: the tail came out processed")
        // Waiting for the gate's delay + cushion: about (300 + 80 + 120) ms of 512-sample blocks.
        check(gateTicks >= 40 && gateTicks <= 52, "gate: delivered after \(gateTicks) blocks (~47 expected)")

        // Processing stalls at the press (busy Mac): the raw mic stands in and still counts.
        let (_, _, stallSign) = run("gate, processing stalled", exact: true, stageDelay: lookAhead, stallAtPress: true)
        check(stallSign > 0, "stalled: the tail came out as the raw stand-in")

        // Off (pass-through): no look-ahead, so a much shorter wait.
        let (_, offTicks, _) = run("off", exact: true, stageDelay: 0)
        check(offTicks < gateTicks - 20, "off: delivered after \(offTicks) blocks, gate \(gateTicks)")

        // A mic block heard but not yet fed counts as before the press.
        run("pending mic block", exact: true, stageDelay: lookAhead, pendingBlock: true)
        // A block the feeder has taken but not yet fed (resampling) also counts (review M1).
        run("block held by the feeder", exact: true, stageDelay: lookAhead, heldByFeeder: true)

        // Voice or noise filter (output length varies, no stand-in): never early.
        run("voice filter", exact: false, stageDelay: 0)

        // The margin adds exactly its samples to the wait.
        let (_, m0, _) = run("margin 0", exact: true, stageDelay: lookAhead)
        let (_, m1, _) = run("margin 10 blocks", exact: true, stageDelay: lookAhead, margin: block * 10)
        check(m1 - m0 == 10, "margin of 10 blocks waited \(m1 - m0) blocks more")

        sessionLifecycle()

        if failures > 0 {
            print("delivery_position_test: \(failures) failure(s)")
            exit(1)
        }
        print("delivery_position_test: all passed")
    }

    /// No session (audio stopped), no mic audio yet, or a newer session: no positions.
    static func sessionLifecycle() {
        let sim = Sim(exact: true, stageDelay: lookAhead)
        let session = DeliverySession()
        check(session.pressTarget() == nil, "no session: no target (F18 passes)")
        let id = session.begin(io: sim.io, micRate: 48000, marginSamples: 0)
        check(session.pressTarget() == nil, "no mic audio yet: no target (F18 passes)")
        for _ in 0..<10 { sim.tick() }
        let t = session.pressTarget()
        check(t != nil, "running: target")
        check(t.map { $0.position == sim.micCount + UInt64(lookAhead) } == true,
              "target is press + look-ahead: \(String(describing: t)) vs \(sim.micCount + UInt64(lookAhead))")
        check(session.played(session: id) == vi_io_read_pos(sim.io), "played is the reader's position")
        // Voice or noise filter chain: the stated model allowance is added.
        let vf = Sim(exact: false, stageDelay: 0)
        let vfSession = DeliverySession()
        vfSession.begin(io: vf.io, micRate: 48000, marginSamples: 0)
        for _ in 0..<10 { vf.tick() }
        check(vfSession.pressTarget()?.position == vf.micCount + UInt64(DeliveryMath.variableChainAllowance),
              "voice filter target adds \(DeliveryMath.variableChainAllowance): \(String(describing: vfSession.pressTarget())) vs \(vf.micCount)")
        session.end()
        check(session.played(session: id) == nil, "ended: played unknown (hold sends at once)")
        check(session.pressTarget() == nil, "ended: no target")
        let id2 = session.begin(io: sim.io, micRate: 48000, marginSamples: 0)
        check(id2 != id, "a new session gets a new id")
        check(session.played(session: id) == nil, "an old session's hold sees no position")
    }
}
