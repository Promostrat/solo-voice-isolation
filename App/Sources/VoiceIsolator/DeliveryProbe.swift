#if canImport(CAudioIO)
import CAudioIO
#endif
import Foundation

/// The F18 tail-saver's view of the running audio session (Promostrat fork, 1.4.0), safe to use
/// from the key tap's thread. AudioPipeline begins a session once its audio units run and ends
/// it before they stop, so a press while audio is stopped (or between sessions) gets no target
/// and F18 passes; a hold whose session ended sees no position and sends at once.
/// Tested against the real timeline and reader (Tests/delivery_position_test.swift).
final class DeliverySession: @unchecked Sendable {
    private struct Active {
        let io: UnsafeMutablePointer<vi_io>
        let micRate: Double
        let marginSamples: Int
        let id: UInt64
    }

    private let lock = NSLock()
    private var active: Active?
    private var lastID: UInt64 = 0

    /// A new session on `io` (already reset for it). Returns its id.
    @discardableResult
    func begin(io: UnsafeMutablePointer<vi_io>, micRate: Double, marginSamples: Int) -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        lastID += 1
        active = Active(io: io, micRate: micRate, marginSamples: marginSamples, id: lastID)
        return lastID
    }

    /// The session's audio is stopping: positions are no longer meaningful.
    func end() {
        lock.lock()
        active = nil
        lock.unlock()
    }

    /// The margin of the running session, in samples (for the log), or nil.
    var marginSamples: Int? {
        lock.lock()
        defer { lock.unlock() }
        return active?.marginSamples
    }

    /// Where a press right now is delivered, or nil: no session, or no mic audio fed yet.
    func pressTarget() -> DeliveryTarget? {
        lock.lock()
        defer { lock.unlock() }
        guard let a = active else { return nil }
        let head = vi_io_head(a.io)
        guard head > 0 else { return nil }
        // Counted where the mic callback writes, so a block the feeder has taken but not yet
        // fed (it is resampling) still counts as before the press (1.4.0 review M1).
        let press = DeliveryMath.pressPosition(head: head, capturedMicFrames: vi_io_mic_captured(a.io),
                                               micRate: a.micRate)
        let position = DeliveryMath.target(press: press, rawLead: vi_io_raw_lead(a.io),
                                           exact: vi_io_fails_open(a.io), marginSamples: a.marginSamples)
        return DeliveryTarget(position: position, session: a.id)
    }

    /// The reader's position in session `session`, or nil when that session is over.
    func played(session: UInt64) -> UInt64? {
        lock.lock()
        defer { lock.unlock() }
        guard let a = active, a.id == session else { return nil }
        return vi_io_read_pos(a.io)
    }
}
