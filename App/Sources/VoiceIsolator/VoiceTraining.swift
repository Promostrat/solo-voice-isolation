import Foundation

// His main voice training's files, and which mics Settings > Voice training lists (1.7.1, Caleb
// 17 Dec 2026: retraining and deleting it live in Settings, not in the panel's menu). Pure: no
// models, no UserDefaults, no app state, so Tests/voice_training_test.sh runs it on a temp folder.

/// One mic's main training on disk: `voice-sample-48k-<mic hash>.f32` at the top level (as since
/// 1.1.2), its profile in the voice matcher's folder (`VoiceProfileStore`, 1.7.0), and the 1.6.x
/// profile of that same recording at the top level, kept for a rollback while the recording exists.
struct VoiceSampleFiles {
    let directory: URL
    /// A recording's profile for the current voice matcher, by its key: the app passes
    /// `VoiceProfileStore.url(key:kind:)` (one place names it), a test its own folder's.
    let profileURL: (String) -> URL
    static let samplePrefix = "voice-sample-48k-"
    /// Same as `VoiceProfileStore.Kind.owner` (the test checks the two agree): the 1.6.x profile's name.
    static let profilePrefix = "voice-profile-"
    /// A shorter file can't be a training.
    static let minSamples = 48000 * 3

    /// Per mic UID, by its hash, so the UID itself isn't a path.
    func sampleURL(micUID: String) -> URL {
        directory.appendingPathComponent("\(Self.samplePrefix)\(OtherVoiceStore.micKey(micUID)).f32")
    }

    /// Its profile for the current voice matcher.
    func profileURL(sampleKey: String) -> URL { profileURL(sampleKey) }

    /// Its 1.6.x profile at the top level. Never read; removed only with its recording (then an orphan).
    func legacyProfileURL(sampleKey: String) -> URL {
        directory.appendingPathComponent("\(Self.profilePrefix)\(sampleKey).json")
    }

    func load(micUID: String) -> [Float]? {
        guard let data = try? Data(contentsOf: sampleURL(micUID: micUID)), data.count >= 4 * Self.minSamples else { return nil }
        return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }

    /// The key of the mic's recording (read and hashed once), nil if there's none readable.
    func sampleKey(micUID: String) -> String? { load(micUID: micUID).map(OtherVoices.sampleKey) }

    /// Removes one mic's main training: its recording, that recording's profile in the voice
    /// matcher's folder and its orphaned 1.6.x profile at the top level. Nothing else: other mics,
    /// other recordings' 1.6.x profiles, speaking styles and colleagues stay. Returns the removed
    /// recording's key, or nil if there was no readable recording (an unreadable file is still
    /// removed).
    @discardableResult
    func delete(micUID: String) -> String? { delete(micUID: micUID, key: sampleKey(micUID: micUID)) }

    /// The same, with the key the caller already read (`sampleKey`), so the ~6 MB recording isn't
    /// read and hashed twice.
    @discardableResult
    func delete(micUID: String, key: String?) -> String? {
        if let key {
            try? FileManager.default.removeItem(at: profileURL(sampleKey: key))
            try? FileManager.default.removeItem(at: legacyProfileURL(sampleKey: key))
        }
        try? FileManager.default.removeItem(at: sampleURL(micUID: micUID))
        return key
    }
}

/// What deleting one mic's main training does to the app (`AppController.deleteVoiceSample`):
/// the mic in use loses its sample only if it's the one deleted; Only my voice turns off only when
/// no mic is trained any more (as the training window's delete always did).
enum VoiceTrainingDelete {
    static func effects(deleted: String, active: String, remainingTrained: Int) -> (clearActive: Bool, turnOff: Bool) {
        (clearActive: deleted == active, turnOff: remainingTrained == 0)
    }

    /// Deleting this mic's training leaves none (the confirmation then also says Only my voice turns off).
    static func isLast(_ uid: String, trained: Set<String>) -> Bool { trained == [uid] }
}

/// The mics Settings > Voice training shows, each with its main training item: every trained mic,
/// the mic in use (trained or not, so he can train it there), and any connected mic that still has
/// speaking styles after its training was deleted (they're kept, unused, until it's trained again).
/// Sorted by name.
enum VoiceTrainingMics {
    struct Mic: Equatable {
        var uid: String
        var name: String
        var trained: Bool
    }

    static func list(trained: [String: String], active: (uid: String, name: String),
                     connected: [(uid: String, name: String)], hasStyles: (String) -> Bool) -> [Mic] {
        var mics: [String: Mic] = [:]
        for (uid, name) in trained { mics[uid] = Mic(uid: uid, name: name, trained: true) }
        if !active.uid.isEmpty, mics[active.uid] == nil {
            mics[active.uid] = Mic(uid: active.uid, name: active.name, trained: false)
        }
        for c in connected where mics[c.uid] == nil && hasStyles(c.uid) {
            mics[c.uid] = Mic(uid: c.uid, name: c.name, trained: false)
        }
        return mics.values.sorted { ($0.name, $0.uid) < ($1.name, $1.uid) }
    }
}
