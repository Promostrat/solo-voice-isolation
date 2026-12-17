import Foundation

/// Other voices to reject (Caleb, 15 Dec 2026, 1.5.0): colleagues trained on his mic, so a
/// voice match that is closer to one of them than to him keeps the speaker gate shut (the
/// rules are in `GateRules`). Pure: no models, no audio, no app state, so the test bench
/// compiles it alone.
enum OtherVoices {
    /// Per mic, counting recordings that aren't in use (Settings says so). Each one in use is a
    /// few dot products per voice match window (see CHANGES.md 1.5.0).
    static let maxPerMic = 6
    static let maxLabelLength = 40

    /// "Colleague N", the first number not already used as a label on this mic.
    static func defaultLabel(existing: [String]) -> String {
        var n = 1
        while existing.contains("Colleague \(n)") { n += 1 }
        return "Colleague \(n)"
    }

    /// One line: control characters and line breaks become spaces, runs of spaces collapse,
    /// trimmed and capped; nil when blank.
    static func cleanLabel(_ raw: String) -> String? {
        var out = ""
        var lastSpace = true
        for u in raw.unicodeScalars {
            let space = CharacterSet.whitespacesAndNewlines.contains(u) || CharacterSet.controlCharacters.contains(u)
                || CharacterSet.illegalCharacters.contains(u)
            if space {
                if !lastSpace { out.append(" ") }
                lastSpace = true
            } else {
                out.unicodeScalars.append(u)
                lastSpace = false
            }
        }
        let t = out.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? nil : String(t.prefix(maxLabelLength)).trimmingCharacters(in: .whitespaces)
    }

    /// Fingerprint of a recording (FNV-1a 64 over its 32-bit words, plus its length): the key
    /// voice profiles are cached under. The one implementation; `VoiceProfile.key` calls it.
    static func sampleKey(_ sample: [Float]) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        sample.withUnsafeBytes { raw in
            for w in raw.bindMemory(to: UInt32.self) { hash = (hash ^ UInt64(w)) &* 0x100000001b3 }
        }
        return String(format: "%016llx-%d", hash, sample.count)
    }
}

/// One other voice as the gate sees it: an id (never the label, which may be a name) and the
/// unit-length reference embedding from its voice profile.
struct OtherVoiceRef: Equatable {
    var id: String
    var embedding: [Float]
}

/// One trained other voice. `micKey` is a hash of the mic's UID (as the voice sample file
/// names use), so no device UID is stored in clear. The label stays on this Mac. `sampleKey`
/// names its cached voice profile, so a delete removes it even if the recording can't be read.
struct OtherVoiceInfo: Codable, Equatable, Identifiable {
    var id: String
    var micKey: String
    var label: String
    var trainedAt: Date
    var sampleKey: String?
}

/// Other voices on disk, next to his own voice samples (the app's Application Support folder),
/// every file owner-only (0600) from its first byte:
///   - `other-voices.json`: the list (id, mic hash, label, date, recording fingerprint);
///   - `other-voice-48k-<id>.f32`: each recording, raw 48 kHz float, like his training;
///   - `profiles-titanet-small/other-voice-profile-<fingerprint>.json`: each voice profile (written
///     by `VoiceProfileStore` with the `.other` kind; never shares a name with his own profiles),
///     in the voice matcher's own folder since 1.7.0. The 1.6.x profile of the same name at the top
///     level is kept for a rollback and never read;
///   - `other-voices.lock`: held around every change of the list (the app and the command-line
///     import may both write); `app-running.lock`: held shared by the app while it runs.
/// A list that exists but can't be read refuses every change (never treated as empty, which
/// would orphan the recordings it lists). Nothing leaves the Mac.
struct OtherVoiceStore {
    let directory: URL
    /// A shorter recording can't be a training (his own samples need 3 s to load too).
    static let minSamples = 48000 * 3

    var indexURL: URL { directory.appendingPathComponent("other-voices.json") }
    private var lockURL: URL { directory.appendingPathComponent("other-voices.lock") }
    var appLockURL: URL { directory.appendingPathComponent("app-running.lock") }

    func sampleURL(_ v: OtherVoiceInfo) -> URL { sampleURL(id: v.id) }
    private func sampleURL(id: String) -> URL { directory.appendingPathComponent("other-voice-48k-\(id).f32") }
    static let samplePrefix = "other-voice-48k-"
    static let profilePrefix = "other-voice-profile-"

    /// The voice matcher's own profile folder (1.7.0), where `VoiceProfileStore` writes them.
    var profileDirectory: URL { SpeakerModelSpec.current.profileDirectory(in: directory) }

    /// Its voice profile for the current voice matcher (in `profileDirectory`, 1.7.0).
    func profileURL(sampleKey: String) -> URL {
        profileDirectory.appendingPathComponent("\(Self.profilePrefix)\(sampleKey).json")
    }

    /// Its 1.6.x profile at the top level (ResNet). Kept for a rollback to 1.6.3 and never read;
    /// removed only with the recording (an orphan then).
    func legacyProfileURL(sampleKey: String) -> URL {
        directory.appendingPathComponent("\(Self.profilePrefix)\(sampleKey).json")
    }

    /// FNV-1a 64 of the mic UID, as `VoiceSampleStore.url(micUID:)` names his samples.
    static func micKey(_ micUID: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in micUID.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        return String(format: "%016llx", hash)
    }

    enum Failure: Error, Equatable {
        case tooShort, full, writeFailed
        /// The list exists but can't be read: nothing is changed.
        case indexUnreadable
        /// Another writer holds the list (shouldn't last; try again).
        case busy
    }

    /// The list as stored: empty when there is none yet; throws when it exists but can't be read.
    func readIndex() throws -> [OtherVoiceInfo] {
        guard FileManager.default.fileExists(atPath: indexURL.path) else { return [] }
        guard let data = try? Data(contentsOf: indexURL),
              let list = try? JSONDecoder().decode([OtherVoiceInfo].self, from: data) else { throw Failure.indexUnreadable }
        return list
    }

    /// False when the list exists but can't be read (Settings says so; nothing is changed).
    var indexReadable: Bool { (try? readIndex()) != nil }

    /// Every stored voice whose recording exists, in training order (none if the list can't be read).
    func everything() -> [OtherVoiceInfo] {
        ((try? readIndex()) ?? []).filter { FileManager.default.fileExists(atPath: sampleURL($0).path) }
    }

    /// The voices trained on one mic, in training order.
    func all(micUID: String) -> [OtherVoiceInfo] {
        let key = Self.micKey(micUID)
        return everything().filter { $0.micKey == key }
    }

    func load(_ v: OtherVoiceInfo) -> [Float]? {
        guard let data = try? Data(contentsOf: sampleURL(v)), data.count >= 4 * Self.minSamples else { return nil }
        return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }

    /// Stores a new voice for this mic (the recording first, then the list), under the lock.
    func save(_ samples: [Float], micUID: String, label: String) throws -> OtherVoiceInfo {
        guard samples.count >= Self.minSamples else { throw Failure.tooShort }
        return try locked {
            var list = try readIndex()
            let key = Self.micKey(micUID)
            let present = list.filter { $0.micKey == key && FileManager.default.fileExists(atPath: sampleURL($0).path) }
            guard present.count < OtherVoices.maxPerMic else { throw Failure.full }
            let info = OtherVoiceInfo(id: UUID().uuidString.lowercased(), micKey: key,
                                      label: OtherVoices.cleanLabel(label) ?? OtherVoices.defaultLabel(existing: present.map(\.label)),
                                      trainedAt: Date(), sampleKey: OtherVoices.sampleKey(samples))
            let data = samples.withUnsafeBufferPointer { Data(buffer: $0) }
            guard Self.writeOwnerOnly(data, to: sampleURL(info)) else { throw Failure.writeFailed }
            list.append(info)
            guard writeIndex(list) else {
                try? FileManager.default.removeItem(at: sampleURL(info))
                throw Failure.writeFailed
            }
            return info
        }
    }

    /// Renames one voice; false for a blank label, an unknown id or a list that can't be read.
    @discardableResult
    func rename(id: String, to label: String) -> Bool {
        guard let clean = OtherVoices.cleanLabel(label) else { return false }
        return (try? locked { () -> Bool in
            var list = try readIndex()
            guard let i = list.firstIndex(where: { $0.id == id }) else { return false }
            list[i].label = clean
            return writeIndex(list)
        }) ?? false
    }

    /// Removes one voice: list entry, recording and cached voice profiles (the current model's and
    /// the 1.6.x one, orphaned once the recording is gone). Returns the entry removed (nil if
    /// unknown, or if the list can't be read: then nothing is touched).
    @discardableResult
    func delete(id: String) -> OtherVoiceInfo? {
        try? locked { () -> OtherVoiceInfo? in
            let list = try readIndex()
            guard let v = list.first(where: { $0.id == id }) else { return nil }
            let key = v.sampleKey ?? load(v).map(OtherVoices.sampleKey)
            guard writeIndex(list.filter { $0.id != id }) else { return nil }
            try? FileManager.default.removeItem(at: sampleURL(v))
            if let key {
                try? FileManager.default.removeItem(at: profileURL(sampleKey: key))
                try? FileManager.default.removeItem(at: legacyProfileURL(sampleKey: key))
            }
            return v
        }
    }

    /// Removes recordings and profiles the list doesn't name (left by a crash or an old bug),
    /// and stray temporary files, at the top level and in the voice matcher's profile folder
    /// (1.7.0). Only when the list is readable. Returns how many files went.
    @discardableResult
    func sweepUnlisted() -> Int {
        (try? locked { () -> Int in
            let list = try readIndex()
            let ids = Set(list.map(\.id))
            let keys = Set(list.compactMap(\.sampleKey))
            func unlistedProfile(_ name: String) -> Bool {
                let key = String(name.dropFirst(Self.profilePrefix.count)).replacingOccurrences(of: ".json.tmp", with: "")
                    .replacingOccurrences(of: ".json", with: "")
                return name.hasSuffix(".tmp") || !keys.contains(key)
            }
            var removed = 0
            for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] {
                var gone = false
                if name.hasPrefix(Self.samplePrefix) {
                    let id = String(name.dropFirst(Self.samplePrefix.count)).replacingOccurrences(of: ".f32.tmp", with: "")
                        .replacingOccurrences(of: ".f32", with: "")
                    gone = name.hasSuffix(".tmp") || !ids.contains(id)
                } else if name.hasPrefix(Self.profilePrefix) {
                    gone = unlistedProfile(name)
                } else if name == "other-voices.json.tmp" {
                    gone = true
                }
                if gone, (try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))) != nil { removed += 1 }
            }
            // Colleague profiles only: his own profiles and styles there never start with this prefix.
            for name in (try? FileManager.default.contentsOfDirectory(atPath: profileDirectory.path)) ?? []
            where name.hasPrefix(Self.profilePrefix) && unlistedProfile(name) {
                if (try? FileManager.default.removeItem(at: profileDirectory.appendingPathComponent(name))) != nil { removed += 1 }
            }
            return removed
        }) ?? 0
    }

    private func writeIndex(_ list: [OtherVoiceInfo]) -> Bool {
        guard let data = try? JSONEncoder().encode(list) else { return false }
        return Self.writeOwnerOnly(data, to: indexURL)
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

    // MARK: App running

    enum AppLock: Equatable {
        /// Held: keep the descriptor open for the app's life.
        case held(Int32)
        /// An import holds it.
        case busy
        /// The lock file couldn't be opened (the errno).
        case unavailable(Int32)
    }

    /// The app holds this (shared) while it runs, so an import refuses.
    func tryHoldAppLock() -> AppLock {
        let fd = open(appLockURL.path, O_RDWR | O_CREAT, 0o600)
        guard fd >= 0 else { return .unavailable(errno) }
        if flock(fd, LOCK_SH | LOCK_NB) == 0 { return .held(fd) }
        close(fd)
        return .busy
    }

    /// Tries every 0.1 s for up to `timeout` seconds while an import holds the lock. Blocking:
    /// never on the main thread.
    func waitForAppLock(timeout: TimeInterval) -> AppLock {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let r = tryHoldAppLock()
            if r != .busy || Date() >= deadline { return r }
            usleep(100_000)
        }
    }

    /// The command-line import: the lock exclusively, or nil while the app holds it (running).
    func tryHoldImportLock() -> Int32? {
        let fd = open(appLockURL.path, O_RDWR | O_CREAT, 0o600)
        guard fd >= 0 else { return nil }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 { return fd }
        close(fd)
        return nil
    }

    /// Created owner-only from the first byte (never readable by others, even for a moment),
    /// then moved into place.
    static func writeOwnerOnly(_ data: Data, to file: URL) -> Bool {
        let tmp = file.path + ".tmp"
        unlink(tmp)
        let fd = open(tmp, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { return false }
        var ok = data.isEmpty || data.withUnsafeBytes { write(fd, $0.baseAddress, data.count) == data.count }
        close(fd)
        ok = ok && Darwin.rename(tmp, file.path) == 0
        if !ok { unlink(tmp) }
        return ok
    }
}

/// The command-line import's arguments (see `OtherVoiceImport`).
struct OtherVoiceImportArguments: Equatable {
    var wav: String
    var micUID: String?
    var micName: String?
    var label: String?
    var dataDir: String?

    /// nil when the import wasn't asked for; otherwise the arguments or a plain error. Every
    /// flag that takes a value must have one (a value can't start with "--").
    static func parse(_ args: [String]) -> Result<OtherVoiceImportArguments, ParseError>? {
        guard args.contains("--import-other-voice") else { return nil }
        let flags = ["--import-other-voice", "--mic-uid", "--mic-name", "--label", "--data-dir"]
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
            } else {
                i += 1
            }
        }
        guard let wav = values["--import-other-voice"] else { return .failure(ParseError("give the WAV file after --import-other-voice")) }
        if values["--mic-uid"] != nil && values["--mic-name"] != nil {
            return .failure(ParseError("give --mic-name or --mic-uid, not both"))
        }
        if values["--mic-uid"] == nil && values["--mic-name"] == nil {
            return .failure(ParseError("say which mic it was recorded on: --mic-name <name> (see --list-mics) or --mic-uid <uid>"))
        }
        return .success(OtherVoiceImportArguments(wav: wav, micUID: values["--mic-uid"], micName: values["--mic-name"],
                                                  label: values["--label"], dataDir: values["--data-dir"]))
    }

    struct ParseError: Error, Equatable {
        let message: String
        init(_ m: String) { message = m }
    }
}
