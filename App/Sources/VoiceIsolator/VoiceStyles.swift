import Foundation

// His speaking styles (Caleb, 17 Dec 2026, 1.7.0; plan docs/superpowers/plans/2026-12-17-voice-match-1.7.0.md
// sections 4 to 6): 30 s recordings of him mumbling, chewing, tired and so on, per mic. Each gets a
// voice profile (`VoiceProfileStore`, kind `.style`, in the voice matcher's folder); the ones that
// pass `GateRules.styleUse` reach the speaker gate, which scores him as the best of his main training
// and these. Pure: no models, no audio, no app state, so the test bench compiles it alone
// (Tests/voice_styles_test.sh).

/// One recorded style. `micKey` is a hash of the mic's UID (as his samples' file names use), so no
/// device UID is stored in clear. `sampleKey` names its cached voice profile.
struct VoiceStyleInfo: Codable, Equatable, Identifiable {
    var micKey: String
    var kind: VoiceStyleKind
    var recordedAt: Date
    var sampleKey: String

    var id: String { Self.id(micKey: micKey, kind: kind) }
    static func id(micKey: String, kind: VoiceStyleKind) -> String { "\(micKey)-\(kind.rawValue)" }
}

/// Speaking styles on disk, at the top level of the app's folder beside his own samples, every
/// file owner-only (0600) from its first byte:
///   - `voice-styles.json`: the list (mic hash, kind, date, recording fingerprint);
///   - `voice-style-48k-<mic hash>-<kind>.f32`: each recording, raw 48 kHz float, like his training;
///   - `voice-styles.lock`: held around every change of the list (the app and the command-line
///     import may both write).
/// Their profiles live in the voice matcher's folder (`profiles-titanet-small/voice-style-profile-
/// <fingerprint>.json`). No name starts with `other-voice-`, so 1.6.3's clean-up sweep (which runs
/// again after a rollback) can't remove any of them; 1.6.3 ignores them all. One recording per kind
/// per mic: recording a kind again replaces it. A list that exists but can't be read refuses every
/// change (never treated as empty, which would orphan the recordings it lists).
struct VoiceStyleStore {
    let directory: URL
    /// A shorter recording can't be a training (his own samples need 3 s to load too).
    static let minSamples = 48000 * 3
    static let samplePrefix = "voice-style-48k-"
    /// Same as `VoiceProfileStore.Kind.style` (the profile's file name in the model folder).
    static let profilePrefix = "voice-style-profile-"

    var indexURL: URL { directory.appendingPathComponent("voice-styles.json") }
    var lockURL: URL { directory.appendingPathComponent("voice-styles.lock") }
    var profileDirectory: URL { SpeakerModelSpec.current.profileDirectory(in: directory) }

    func sampleURL(micKey: String, kind: VoiceStyleKind) -> URL {
        directory.appendingPathComponent("\(Self.samplePrefix)\(micKey)-\(kind.rawValue).f32")
    }

    func sampleURL(_ s: VoiceStyleInfo) -> URL { sampleURL(micKey: s.micKey, kind: s.kind) }

    /// Its voice profile for the current voice matcher.
    func profileURL(sampleKey: String) -> URL {
        profileDirectory.appendingPathComponent("\(Self.profilePrefix)\(sampleKey).json")
    }

    enum Failure: Error, Equatable {
        case tooShort, writeFailed
        /// The list exists but can't be read: nothing is changed.
        case indexUnreadable
        /// Another writer holds the list (shouldn't last; try again).
        case busy
    }

    /// The list as stored: empty when there is none yet; throws when it exists but isn't a list.
    func readIndex() throws -> [VoiceStyleInfo] { try readEntries().known }

    /// The list's entries, one by one: those this version reads, and the others (a later version's
    /// kind, a damaged entry) kept exactly as they are so a rewrite never drops them. Only a file
    /// that isn't a list at all is unreadable.
    private func readEntries() throws -> (known: [VoiceStyleInfo], unknown: [Any]) {
        guard FileManager.default.fileExists(atPath: indexURL.path) else { return ([], []) }
        guard let data = try? Data(contentsOf: indexURL),
              let items = (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) as? [Any]
        else { throw Failure.indexUnreadable }
        var known: [VoiceStyleInfo] = [], unknown: [Any] = []
        for item in items {
            if let one = try? JSONSerialization.data(withJSONObject: item, options: [.fragmentsAllowed]),
               let info = try? JSONDecoder().decode(VoiceStyleInfo.self, from: one) {
                known.append(info)
            } else {
                unknown.append(item)
            }
        }
        return (known, unknown)
    }

    var indexReadable: Bool { (try? readIndex()) != nil }

    /// Every stored style whose recording exists, by mic and then in the kinds' order (none if the
    /// list can't be read).
    func everything() -> [VoiceStyleInfo] {
        let order = VoiceStyleKind.allCases
        return ((try? readIndex()) ?? [])
            .filter { FileManager.default.fileExists(atPath: sampleURL($0).path) }
            .sorted { ($0.micKey, order.firstIndex(of: $0.kind)!) < ($1.micKey, order.firstIndex(of: $1.kind)!) }
    }

    /// The styles recorded on one mic, in the kinds' order.
    func all(micUID: String) -> [VoiceStyleInfo] {
        let key = OtherVoiceStore.micKey(micUID)
        return everything().filter { $0.micKey == key }
    }

    func load(_ s: VoiceStyleInfo) -> [Float]? {
        guard let data = try? Data(contentsOf: sampleURL(s)), data.count >= 4 * Self.minSamples else { return nil }
        return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }

    struct Saved: Equatable {
        var saved: VoiceStyleInfo
        /// The recording this one replaced (same kind, same mic): its profile is forgotten.
        var replaced: VoiceStyleInfo?
    }

    /// Stores a style for this mic (the recording, then the list), replacing the same kind's, under
    /// the lock. The replaced recording's profile in the model folder is removed (the caller also
    /// tells `VoiceProfileStore` to forget it). If the list can't be written after the recording
    /// was, the new recording stands under the old list entry; the app fingerprints a recording
    /// when it loads it, so its profile still matches.
    func save(_ samples: [Float], micUID: String, kind: VoiceStyleKind) throws -> Saved {
        guard samples.count >= Self.minSamples else { throw Failure.tooShort }
        return try locked {
            var (list, unknown) = try readEntries()
            let micKey = OtherVoiceStore.micKey(micUID)
            let old = list.first { $0.micKey == micKey && $0.kind == kind }
            let info = VoiceStyleInfo(micKey: micKey, kind: kind, recordedAt: Date(), sampleKey: OtherVoices.sampleKey(samples))
            let data = samples.withUnsafeBufferPointer { Data(buffer: $0) }
            guard OtherVoiceStore.writeOwnerOnly(data, to: sampleURL(info)) else { throw Failure.writeFailed }
            list.removeAll { $0.micKey == micKey && $0.kind == kind }
            list.append(info)
            guard writeIndex(list, keeping: unknown) else { throw Failure.writeFailed }
            if let old, old.sampleKey != info.sampleKey {
                try? FileManager.default.removeItem(at: profileURL(sampleKey: old.sampleKey))
            }
            return Saved(saved: info, replaced: old)
        }
    }

    /// Removes one style: list entry, recording and its profile in the model folder (never a file
    /// at the top level besides its recording). Returns the entry removed (nil if there is none, or
    /// if the list can't be read: then nothing is touched).
    @discardableResult
    func delete(micUID: String, kind: VoiceStyleKind) -> VoiceStyleInfo? {
        let micKey = OtherVoiceStore.micKey(micUID)
        return try? locked { () -> VoiceStyleInfo? in
            let (list, unknown) = try readEntries()
            guard let s = list.first(where: { $0.micKey == micKey && $0.kind == kind }) else { return nil }
            guard writeIndex(list.filter { $0.id != s.id }, keeping: unknown) else { return nil }
            try? FileManager.default.removeItem(at: sampleURL(s))
            try? FileManager.default.removeItem(at: profileURL(sampleKey: s.sampleKey))
            return s
        }
    }

    /// Writes the known entries and, after them, the unknown ones exactly as they were read.
    private func writeIndex(_ list: [VoiceStyleInfo], keeping unknown: [Any]) -> Bool {
        guard let encoded = try? JSONEncoder().encode(list),
              let objects = (try? JSONSerialization.jsonObject(with: encoded)) as? [Any],
              let data = try? JSONSerialization.data(withJSONObject: objects + unknown, options: [.fragmentsAllowed])
        else { return false }
        return OtherVoiceStore.writeOwnerOnly(data, to: indexURL)
    }

    /// Runs `body` holding an exclusive lock on the list (waits up to ~5 s for another writer).
    private func locked<T>(_ body: () throws -> T) throws -> T {
        let fd = open(lockURL.path, O_RDWR | O_CREAT, 0o600)
        guard fd >= 0 else { throw Failure.writeFailed }
        defer { close(fd) }
        var tries = 0
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            tries += 1
            if tries > 500 { throw Failure.busy }
            usleep(10_000)
        }
        defer { flock(fd, LOCK_UN) }
        return try body()
    }
}

/// The command-line import's arguments (`--import-voice-style`, see `OtherVoiceImport`).
struct VoiceStyleImportArguments: Equatable {
    var wav: String
    var kind: VoiceStyleKind
    var micUID: String?
    var micName: String?
    var dataDir: String?

    /// nil when the import wasn't asked for; otherwise the arguments or a plain error. Every flag
    /// that takes a value must have one (a value can't start with "--"). Errors never echo what
    /// was typed.
    static func parse(_ args: [String]) -> Result<VoiceStyleImportArguments, ParseError>? {
        guard args.contains("--import-voice-style") else { return nil }
        if args.contains("--import-other-voice") {
            return .failure(ParseError("import a speaking style or an other voice, one at a time"))
        }
        let flags = ["--import-voice-style", "--style", "--mic-uid", "--mic-name", "--data-dir"]
        var values: [String: String] = [:]
        var i = 0
        while i < args.count {
            let a = args[i]
            if flags.contains(a) {
                guard i + 1 < args.count, !args[i + 1].hasPrefix("--") else {
                    return .failure(ParseError("\(a) needs a value"))
                }
                guard values[a] == nil else { return .failure(ParseError("\(a) given twice")) }
                values[a] = args[i + 1]
                i += 2
            } else if a.hasPrefix("--") {
                return .failure(ParseError("unknown option for a speaking style import (known: \(flags.joined(separator: ", ")))"))
            } else {
                i += 1
            }
        }
        guard let wav = values["--import-voice-style"] else { return .failure(ParseError("give the WAV file after --import-voice-style")) }
        let kinds = VoiceStyleKind.allCases.map(\.rawValue).joined(separator: ", ")
        guard let raw = values["--style"] else { return .failure(ParseError("say which style it is: --style <\(kinds)>")) }
        guard let kind = VoiceStyleKind(rawValue: raw) else { return .failure(ParseError("--style must be one of: \(kinds)")) }
        if values["--mic-uid"] != nil && values["--mic-name"] != nil {
            return .failure(ParseError("give --mic-name or --mic-uid, not both"))
        }
        if values["--mic-uid"] == nil && values["--mic-name"] == nil {
            return .failure(ParseError("say which mic it was recorded on: --mic-name <name> (see --list-mics) or --mic-uid <uid>"))
        }
        return .success(VoiceStyleImportArguments(wav: wav, kind: kind, micUID: values["--mic-uid"],
                                                  micName: values["--mic-name"], dataDir: values["--data-dir"]))
    }

    struct ParseError: Error, Equatable {
        let message: String
        init(_ m: String) { message = m }
    }
}

// MARK: - What a style is doing, in plain words

/// A style's own check (its voice profile), as far as the state needs it.
enum StyleCheckState: Equatable {
    case checking, ready
    case failed(String)
}

/// One style on one mic, as Settings and the log describe it.
enum VoiceStyleState: Equatable {
    case notRecorded
    case checking
    /// His own training on that mic isn't trained or checked yet: nothing to compare with.
    case waitingForTraining
    case inUse
    /// Refused by its guards (`GateRules.styleUse`).
    case refused(GateRules.StyleUse)
    /// Its own check failed (the reason in plain words).
    case failed(String)
}

enum VoiceStyleText {
    /// The state from its pieces: recorded or not, its own check, his training's check on that mic,
    /// and the guards' verdict (nil until known).
    static func state(recorded: Bool, check: StyleCheckState?, ownerReady: Bool, use: GateRules.StyleUse?) -> VoiceStyleState {
        guard recorded else { return .notRecorded }
        if case let .failed(reason)? = check { return .failed(reason) }
        guard ownerReady else { return .waitingForTraining }
        guard check == .ready, let use else { return .checking }
        return use == .usable ? .inUse : .refused(use)
    }

    /// Settings' line. Colleague labels appear only here (Caleb, 17 Dec 2026), never in the log.
    static func settingsLine(_ s: VoiceStyleState, colleagueLabel: (String) -> String?) -> String {
        switch s {
        case .notRecorded: return "Not recorded"
        case .checking: return "Checking…"
        case .inUse: return "In use"
        case .waitingForTraining: return "Not used until your own voice is trained and checked on this mic"
        case let .failed(reason): return "Not used: \(reason)"
        case let .refused(use):
            switch use {
            case .usable: return "In use"
            case .notYou: return "Not used: doesn't sound like your training"
            case let .givesCredit(id, _), let .mutedBy(id, _):
                return "Not used: too close to \(colleagueLabel(id) ?? "a colleague")"
            case .wrongSize: return "Not used: it can't be compared with your training. Record it again."
            }
        }
    }

    /// The log's words: a colleague by number on that mic, never the label.
    static func logLine(_ s: VoiceStyleState, colleagueNumber: (String) -> Int?) -> String {
        func who(_ id: String) -> String { colleagueNumber(id).map { "other voice \($0)" } ?? "an other voice" }
        switch s {
        case .notRecorded: return "not recorded"
        case .checking: return "checking"
        case .inUse: return "in use"
        case .waitingForTraining: return "waiting for your voice training on this mic"
        case let .failed(reason): return "check FAILED: \(reason)"
        case let .refused(use):
            switch use {
            case .usable: return "in use"
            case let .notYou(like): return String(format: "NOT used: doesn't sound like your training (likeness %.2f)", like)
            case let .givesCredit(id, share):
                return String(format: "NOT used: would let %@ through on %.0f%% of its windows", who(id), share * 100)
            case let .mutedBy(id, share):
                return String(format: "NOT used: %@ would mute %.0f%% of its windows", who(id), share * 100)
            case .wrongSize: return "NOT used: size mismatch"
            }
        }
    }
}

// MARK: - Session-ended line: how he was matched

/// Windows that counted as him, by the profile that won: his main training or a style.
struct MatchWins: Equatable {
    var training = 0
    var styles: [VoiceStyleKind: Int] = [:]
}

/// Turns the processor's win counts per gate slot (`Processor.Stats.styleWins`: slot 0 his main
/// training, slot i the gate's i-th style) into wins per kind. The gate's styles can change
/// mid-session (a style finishes its check, a colleague is added): `reslot` books the wins so far
/// to the old slots first. The processor applies a change on its next block, so at most the one
/// window in flight can be booked to the old slots.
struct StyleWinTally {
    private(set) var slots: [VoiceStyleKind]
    private var base: [Int] = []
    private var settled = MatchWins()

    init(slots: [VoiceStyleKind]) { self.slots = slots }

    mutating func reslot(_ newSlots: [VoiceStyleKind], cumulative: [Int]) {
        guard newSlots != slots else { return }
        settled = totals(cumulative: cumulative)
        base = cumulative
        slots = newSlots
    }

    func totals(cumulative: [Int]) -> MatchWins {
        var w = settled
        for i in cumulative.indices {
            let d = cumulative[i] - (i < base.count ? base[i] : 0)
            guard d > 0 else { continue }
            if i == 0 {
                w.training += d
            } else if i - 1 < slots.count {
                w.styles[slots[i - 1], default: 0] += d
            }
        }
        return w
    }
}

enum VoiceMatchSummary {
    /// ", voice match median 0.48 over 212 windows (186 as you), matched as: training 64%, mumbling
    /// 21%, tired 15%": appended to the session-ended line only when the speaker gate ran (a
    /// non-empty histogram). The median is the lower middle window's 0.01 bin. Only fixed words and
    /// the kinds' names: never a label, never audio.
    static func line(histogram: [Int], wins: MatchWins) -> String {
        let n = histogram.reduce(0, +)
        guard n > 0 else { return "" }
        let target = (n + 1) / 2
        var seen = 0, bin = 0
        for (i, c) in histogram.enumerated() {
            seen += c
            if seen >= target { bin = i; break }
        }
        let asYou = wins.training + wins.styles.values.reduce(0, +)
        var out = String(format: ", voice match median %.2f over %d windows (%d as you)", Float(bin) / 100, n, asYou)
        guard asYou > 0 else { return out }
        func pct(_ c: Int) -> Int { Int((Double(c) / Double(asYou) * 100).rounded()) }
        var parts = ["training \(pct(wins.training))%"]
        for k in VoiceStyleKind.allCases {
            if let c = wins.styles[k], c > 0 { parts.append("\(k.summaryName) \(pct(c))%") }
        }
        out += ", matched as: " + parts.joined(separator: ", ")
        return out
    }
}

enum VoiceMatchLog {
    /// After "voice training check on <mic> (… ms): …": which matcher, and on 1.7.0's first check
    /// of a training whose 1.6.x profile is still beside it, that it is kept for a rollback.
    static func ownerCheckSuffix(legacyProfileKept: Bool) -> String {
        " (\(SpeakerModelSpec.current.displayName)\(legacyProfileKept ? "; the 1.6.x profile is kept for rollback" : ""))"
    }
}
