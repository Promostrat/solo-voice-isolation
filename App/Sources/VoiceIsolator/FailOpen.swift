import Foundation

/// How the processing path copes with a busy Mac (Promostrat fork, 1.3.2, Caleb 15 Dec 2026).
/// Pure, so the rules are tested without audio (Tests/fail_open_test.swift).
///
/// Raycast reads the virtual mic live, so audio that isn't ready in time is lost words. When
/// the processing can't deliver a stretch in time, the virtual mic plays the raw mic for it
/// instead of silence ("fail open"; the timeline in CAudioIO does the switching). A colleague
/// may leak in those moments; Caleb accepted that trade (his words are never lost).
struct FailOpenPlan: Equatable {
    /// The raw mic may stand in for late processed audio.
    var failOpen: Bool
    /// How far ahead of its input position a raw sample goes on the output timeline: the
    /// processing's own delay, so raw and processed line up (the gate's look-ahead).
    var rawLeadSamples: Int
    /// Run the processing thread with real-time (time-constraint) scheduling.
    var realtime: Bool

    /// - Parameters:
    ///   - enabled: processing on (off is plain pass-through).
    ///   - noiseFilter: DPDFNet is running (its output length varies per chunk).
    ///   - isolating: "Only my voice" is on and its stage is running.
    ///   - gateOnly: that stage is the level or speaker gate alone (no VoxLock).
    ///   - lookAheadSamples: the gate's delay.
    ///
    /// Fail-open needs the processed audio at an exact, known delay from the raw mic, so raw
    /// can stand in sample for sample: plain pass-through and the gates alone have that. The
    /// voice filter (VoxLock) and the noise filter return chunks of varying length, so those
    /// keep the 1.3.1 behaviour (no stand-in; a late chunk is a dropout, as before).
    ///
    /// Real-time scheduling only where each chunk's work is small and bounded: the gates (two
    /// small one-thread models) and pass-through. VoxLock needs ~60% of a core in four ONNX
    /// worker threads the policy can't reach, and DPDFNet is a large model: real-time on those
    /// could hog a core and be demoted by the kernel, so they keep user-interactive priority.
    static func make(enabled: Bool, noiseFilter: Bool, isolating: Bool, gateOnly: Bool,
                     lookAheadSamples: Int) -> FailOpenPlan {
        guard enabled else { return FailOpenPlan(failOpen: true, rawLeadSamples: 0, realtime: true) }
        let exact = !noiseFilter && (!isolating || gateOnly)
        return FailOpenPlan(failOpen: exact,
                            rawLeadSamples: exact && isolating ? lookAheadSamples : 0,
                            realtime: exact)
    }
}

/// Rate-limited log line for audio that passed unfiltered because processing was late.
struct UnfilteredNotes {
    static let minInterval: TimeInterval = 30
    static let rate = 48000.0

    private var loggedFrames: UInt64 = 0
    private var loggedEvents: UInt32 = 0
    private var lastLine: TimeInterval?

    init(frames: UInt64 = 0, events: UInt32 = 0) {
        loggedFrames = frames
        loggedEvents = events
    }

    /// A line to log when more audio went unfiltered since the last line, at most once per
    /// `minInterval` (what happens in between is added to the next line); nil otherwise.
    mutating func line(frames: UInt64, events: UInt32, now: TimeInterval) -> String? {
        guard frames > loggedFrames else { return nil }
        if let last = lastLine, now - last < Self.minInterval { return nil }
        let seconds = Double(frames - loggedFrames) / Self.rate
        let stretches = events &- loggedEvents
        loggedFrames = frames
        loggedEvents = events
        lastLine = now
        return String(format: "processing fell behind: %.1f s passed unfiltered (raw mic) in %u stretch%@",
                      seconds, stretches, stretches == 1 ? "" : "es")
    }

    /// ", unfiltered while models loaded 0.8 s, backlog skips 2" (only the parts that happened),
    /// after `summary` in the session summary.
    static func extras(startupFrames: UInt64, skips: Int) -> String {
        var s = ""
        if startupFrames > 0 { s += String(format: ", unfiltered while models loaded %.1f s", Double(startupFrames) / rate) }
        if skips > 0 { s += ", backlog skips \(skips)" }
        return s
    }

    /// "unfiltered under load 1.2 s" for the session summary.
    static func summary(frames: UInt64) -> String {
        String(format: "unfiltered under load %.1f s", Double(frames) / rate)
    }
}
