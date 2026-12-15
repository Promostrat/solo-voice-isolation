#if canImport(CAudioIO)
import CAudioIO
#endif
import Foundation

/// The processing thread's side of the queue between the feeder and the output timeline
/// (Promostrat fork, 1.3.2): which chunk to take, where its output goes on the timeline, and
/// when to give up on a backlog. Kept apart from the models so it is tested with the real
/// queue and timeline but a fake, slow stage (Tests/chunk_pump_test.swift).
///
/// - One pass takes at most the chunks that were queued when it started (after the backlog
///   check), and stops early once `keepGoing` says so. The feeder keeps adding audio while a
///   pass runs, so "until the queue is empty" never ends on a Mac that's behind: settings,
///   the backlog skip, the stats and stop() would all wait.
/// - Positions: a chunk's output goes at the timeline position of its first input sample
///   (exact chains), which `vi_io_model_resync` re-reads from the feeder after an overflow
///   or skip; samples lost to a full queue come after everything still in it, so counting
///   can't place them.
/// - After a gate stops mid-session (gate to Off or plain pass-through), the 300 ms still in
///   its delay line would be lost; the timeline keeps the gate's lead for the rest of the
///   session (`shift`), so the raw mic, which already holds those samples, plays them.
final class ChunkPump {
    static let rate = 48000
    /// A backlog beyond this is skipped. 1 s: a 400 ms stall (plus the chunk in hand) is
    /// worked off in a few hundred ms at the gates' ~25% load, keeping the gate's state;
    /// at 0.5 s such stalls were skipped, resetting the gate and adding its 300 ms warm-up
    /// to the unfiltered time (bench: 2.2 s vs 1.5 s unfiltered for three 400 ms stalls).
    static let maxBacklog = rate

    private let io: UnsafeMutablePointer<vi_io>
    private var buffer: [Float]
    /// Timeline position of the next sample in the queue.
    private(set) var readPos: UInt64 = 0
    /// Where the next output goes for chains whose output length varies (VoxLock, DPDFNet).
    private(set) var procPos: UInt64 = 0
    /// Processed samples still to drop: a reset gate's first output is silence standing for
    /// audio it never saw, so the raw mic covers it instead.
    private(set) var dropOut = 0
    private var seenLost: UInt64 = 0
    /// Where the last chunk's output was written (diagnostics and tests).
    private(set) var lastWritePos: UInt64?
    /// Backlog skips this session.
    private(set) var skips = 0
    /// Lead the timeline keeps for this session: the largest stage delay used so far.
    private(set) var shift = 0
    private var exact = true
    private var stageDelay = 0

    init(io: UnsafeMutablePointer<vi_io>, maxChunk: Int) {
        self.io = io
        buffer = [Float](repeating: 0, count: maxChunk)
    }

    /// The running chain changed. `exact`: output keeps the input's length and timing
    /// (FailOpenPlan.failOpen); `stageDelay`: its own delay (the gate's look-ahead, else 0).
    /// Returns the raw lead to publish (vi_io_set_raw_lead).
    func setPlan(exact: Bool, stageDelay: Int) -> Int {
        self.exact = exact
        self.stageDelay = exact ? stageDelay : 0
        if exact { shift = max(shift, stageDelay) }
        // Continue the processed stream from where the input now is.
        procPos = max(procPos, readPos)
        return exact ? shift : 0
    }

    /// The stage was reset (a gate starts empty): drop its warm-up output.
    func stageReset() {
        dropOut = stageDelay
    }

    /// If the queue overflowed or holds more than `maxBacklog` samples, empties it and
    /// re-reads where the next sample sits. Returns the seconds skipped, or nil. The caller
    /// then resets its stage (and calls `stageReset`).
    func skipBacklogIfNeeded(chunk: Int) -> Double? {
        let lost = io.pointee.model_lost
        let backlog = vi_ring_available(io.pointee.model_ring)
        let maxBacklog = max(Self.maxBacklog, chunk * 4)
        guard lost != seenLost || backlog > maxBacklog else { return nil }
        let before = readPos
        readPos = vi_io_model_resync(io)
        seenLost = io.pointee.model_lost
        procPos = max(procPos, readPos)
        skips += 1
        return Double(readPos &- before) / Double(Self.rate)
    }

    /// One pass: processes at most the whole chunks queued now. Returns how many it did.
    @discardableResult
    func pump(chunk: Int, keepGoing: () -> Bool, process: ([Float]) -> [Float]) -> Int {
        let budget = vi_ring_available(io.pointee.model_ring) / chunk
        var done = 0
        while done < budget, keepGoing() {
            let got = buffer.withUnsafeMutableBufferPointer { vi_ring_read(io.pointee.model_ring, $0.baseAddress, chunk) }
            guard got > 0 else { break }
            let chunkPos = readPos
            readPos += UInt64(got)
            var out = process(Array(buffer[0..<got]))
            var pos = exact ? chunkPos + UInt64(shift - stageDelay) : procPos
            if dropOut > 0 {
                let d = min(dropOut, out.count)
                out.removeFirst(d)
                pos += UInt64(d)
                dropOut -= d
            }
            procPos = pos + UInt64(out.count)
            if !out.isEmpty {
                _ = out.withUnsafeBufferPointer { vi_io_write_processed(io, pos, $0.baseAddress, $0.count) }
                lastWritePos = pos
            }
            done += 1
        }
        return done
    }
}
