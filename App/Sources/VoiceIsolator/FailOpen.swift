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

    /// ", unfiltered while models loaded 0.8 s, unfiltered during switch-overs 0.4 s, backlog
    /// skips 2" (only the parts that happened), after `summary` in the session summary.
    static func extras(startupFrames: UInt64, switchFrames: UInt64 = 0, skips: Int) -> String {
        var s = ""
        if startupFrames > 0 { s += String(format: ", unfiltered while models loaded %.1f s", Double(startupFrames) / rate) }
        if switchFrames > 0 { s += String(format: ", unfiltered during switch-overs %.1f s", Double(switchFrames) / rate) }
        if skips > 0 { s += ", backlog skips \(skips)" }
        return s
    }

    /// "unfiltered under load 1.2 s" for the session summary.
    static func summary(frames: UInt64) -> String {
        String(format: "unfiltered under load %.1f s", Double(frames) / rate)
    }
}

/// What runs, as far as a switch-over's reason goes (1.6.1).
struct SwitchSetup: Equatable {
    var enabled: Bool
    var noiseFilter: Bool
    /// "Only my voice": the setting (SwitchOver.opensWindow), or its stage running (reason).
    var isolating: Bool
    /// The "Only my voice" mode's title ("Speaker gate").
    var modeTitle: String
}

/// A planned reconfiguration (Solo, Only my voice, its mode, the noise filter or the training
/// changed): the processing thread rebuilds its stage and the raw mic stands in meanwhile
/// (CAudioIO's switch-over window). That is the switch, not a busy Mac, so it is logged as
/// such and never raises the "Mac busy" caption or the too-busy warning (owner's log, 16 Dec).
enum SwitchOver {
    /// How far past the newest mic sample at "ready" the window may run at most (1 s), so a
    /// Mac that is really behind after a switch is still reported.
    static let graceSamples = 48000

    /// Whether a settings change opens a switch-over window (review m1): only when something
    /// the raw mic stands in for actually changes: Solo on or off, the noise filter or Only my
    /// voice while Solo is on, or the stage (`stageChanges`: rebuilt or dropped; the fail-open
    /// plan and the raw lead follow from these). A change that rebuilds nothing (the gain, the
    /// latency, the other-voices list) opens none, so lateness going on then stays reported.
    /// `isolating` here is the Only my voice setting; the mode counts through `stageChanges`.
    /// (The window itself is capped at CAudioIO's VI_SWITCH_MAX_SAMPLES, 3 s.)
    static func opensWindow(from old: SwitchSetup, to new: SwitchSetup, stageChanges: Bool) -> Bool {
        if old.enabled != new.enabled || stageChanges { return true }
        guard new.enabled else { return false }
        return old.noiseFilter != new.noiseFilter || old.isolating != new.isolating
    }

    /// "while Solo switched off", "while the Speaker gate started", ...
    /// `isolating`: an Only my voice stage actually runs (a gate started, not just the setting
    /// on), so a switch with no voice trained never says a gate started (review m6).
    static func reason(from old: SwitchSetup, to new: SwitchSetup, trainingChanged: Bool) -> String {
        if old.enabled, !new.enabled { return "while Solo switched off" }
        if new.enabled, new.isolating, !old.enabled || !old.isolating || old.modeTitle != new.modeTitle {
            return "while the \(new.modeTitle) started"
        }
        if !old.enabled, new.enabled { return "while Solo switched on" }
        if new.enabled, old.isolating, !new.isolating { return "while Only my voice switched off" }
        if new.enabled, old.noiseFilter != new.noiseFilter {
            return "while the noise filter switched \(new.noiseFilter ? "on" : "off")"
        }
        if trainingChanged { return "while your voice training loaded" }
        return "while settings changed"
    }
}

/// The switch-over log line: one per switch, once the reader has played past it, only if the
/// raw mic stood in (processing thread).
struct SwitchOverNotes {
    private var pending: (reason: String, frames: UInt64)?

    /// A switch starts; returns the previous switch's line if it hadn't been logged yet.
    mutating func begin(reason: String, frames: UInt64) -> String? {
        let previous = settled(frames: frames)
        pending = (reason, frames)
        return previous
    }

    /// The switch-over window has been played: its line, or nil if nothing stood in.
    mutating func settled(frames: UInt64) -> String? {
        guard let p = pending else { return nil }
        pending = nil
        guard frames > p.frames else { return nil }
        return String(format: "switch-over: %.1f s passed unfiltered (raw mic) %@",
                      Double(frames - p.frames) / UnfilteredNotes.rate, p.reason)
    }
}
