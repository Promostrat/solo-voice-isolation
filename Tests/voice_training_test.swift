// Unit test for Settings > Voice training's main training item (1.7.1, Caleb 17 Dec 2026):
// deleting one mic's main training removes exactly that mic's recording, its profile in the voice
// matcher's folder and its own orphaned 1.6.x top-level profile, and nothing else (other mics'
// samples and profiles, 1.6.3 top-level files of other samples, speaking styles, colleagues); and
// which mics Settings lists. Pure, temp folders only (Tests/voice_training_test.sh).
import Foundation

@main
enum VoiceTrainingTest {
    static var failures = 0

    static func check(_ ok: Bool, _ what: String, line: Int = #line) {
        if !ok {
            failures += 1
            print("FAIL (line \(line)): \(what)")
        }
    }

    static func sample(_ seed: Float) -> [Float] { (0..<(48000 * 4)).map { Float($0 % 97) * 0.001 + seed } }

    static func write(_ data: Data, _ url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! data.write(to: url)
    }

    static func floats(_ s: [Float]) -> Data { s.withUnsafeBufferPointer { Data(buffer: $0) } }

    static func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    /// Every file under `dir` (relative paths), sorted.
    static func listing(_ dir: URL) -> [String] {
        let e = FileManager.default.enumerator(atPath: dir.path)
        var out: [String] = []
        while let p = e?.nextObject() as? String {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: dir.appendingPathComponent(p).path, isDirectory: &isDir), !isDir.boolValue {
                out.append(p)
            }
        }
        return out.sorted()
    }

    static func main() {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("voice_training_test-\(getpid())")
        try? FileManager.default.removeItem(at: dir)
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // The app passes VoiceProfileStore.url(key:kind:); the same path here.
        let files = VoiceSampleFiles(directory: dir, profileURL: {
            SpeakerModelSpec.current.profileDirectory(in: dir).appendingPathComponent("voice-profile-\($0).json")
        })
        let micA = "render-wireless", micB = "render-builtin"
        let a = sample(0.1), b = sample(0.2), oldA = sample(0.3)
        let keyA = OtherVoices.sampleKey(a), keyB = OtherVoices.sampleKey(b), keyOld = OtherVoices.sampleKey(oldA)

        // Same names as before: the sample per mic hash, profiles named "voice-profile-<key>.json".
        check(files.sampleURL(micUID: micA).lastPathComponent == "voice-sample-48k-\(OtherVoiceStore.micKey(micA)).f32",
              "sample file name unchanged")
        check(files.profileURL(sampleKey: keyA) == SpeakerModelSpec.current.profileDirectory(in: dir)
                .appendingPathComponent("voice-profile-\(keyA).json"), "profile in the voice matcher's folder")
        check(files.legacyProfileURL(sampleKey: keyA) == dir.appendingPathComponent("voice-profile-\(keyA).json"),
              "1.6.x profile at the top level")

        // Mic A: sample, new profile, its own 1.6.x profile. Mic B: the same. A 1.6.3 top-level
        // profile of an older sample (retrained since), styles on A, a colleague on A, the lists.
        write(floats(a), files.sampleURL(micUID: micA))
        write(floats(b), files.sampleURL(micUID: micB))
        for k in [keyA, keyB] {
            write(Data("{}".utf8), files.profileURL(sampleKey: k))
            write(Data("{}".utf8), files.legacyProfileURL(sampleKey: k))
        }
        write(Data("{}".utf8), files.legacyProfileURL(sampleKey: keyOld))
        let styleStore = VoiceStyleStore(directory: dir)
        let saved = try! styleStore.save(sample(0.4), micUID: micA, kind: .mumbling)
        write(Data("{}".utf8), styleStore.profileURL(sampleKey: saved.saved.sampleKey))
        let others = OtherVoiceStore(directory: dir)
        let colleague = try! others.save(sample(0.5), micUID: micA, label: "Colleague 1")
        write(Data("{}".utf8), others.profileURL(sampleKey: colleague.sampleKey!))
        write(Data("{}".utf8), others.legacyProfileURL(sampleKey: colleague.sampleKey!))
        write(Data("x".utf8), dir.appendingPathComponent("diagnostics.log"))

        check(files.load(micUID: micA) == a, "loads mic A's sample")
        check(files.sampleKey(micUID: micA) == keyA && files.sampleKey(micUID: "never-trained") == nil,
              "the recording's key, read once")
        let before = listing(dir)

        // Delete mic A's main training (the app passes the key it already read).
        let removed = files.delete(micUID: micA, key: keyA)
        check(removed == keyA, "returns the removed training's key: \(String(describing: removed))")
        let after = listing(dir)
        let gone = Set(before).subtracting(after)
        let expected: Set<String> = [
            "voice-sample-48k-\(OtherVoiceStore.micKey(micA)).f32",
            "\(SpeakerModelSpec.current.profileFolder)/voice-profile-\(keyA).json",
            "voice-profile-\(keyA).json",
        ]
        check(gone == expected, "only mic A's sample and its two profiles go: \(gone.sorted())")
        check(Set(after).isSubset(of: Set(before)), "nothing new written")
        check(exists(files.sampleURL(micUID: micB)) && exists(files.profileURL(sampleKey: keyB))
              && exists(files.legacyProfileURL(sampleKey: keyB)), "mic B's training untouched")
        check(exists(files.legacyProfileURL(sampleKey: keyOld)), "1.6.3 top-level profile of another sample untouched")
        check(styleStore.all(micUID: micA).map(\.kind) == [.mumbling] && exists(styleStore.sampleURL(saved.saved))
              && exists(styleStore.profileURL(sampleKey: saved.saved.sampleKey)), "mic A's speaking styles kept")
        check((try? others.readIndex())?.count == 1 && exists(others.sampleURL(colleague))
              && exists(others.profileURL(sampleKey: colleague.sampleKey!)), "mic A's colleague kept")
        check(files.load(micUID: micA) == nil, "mic A has no sample now")

        // Again, and a mic never trained: nothing to remove, nothing touched.
        let snapshot = listing(dir)
        check(files.delete(micUID: micA) == nil, "deleting again removes nothing")
        check(files.delete(micUID: "never-trained") == nil, "a mic never trained removes nothing")
        check(listing(dir) == snapshot, "no file touched by the no-op deletes")

        // A sample file too short to be a training (unreadable) still goes, and no profile is guessed.
        write(Data(count: 16), files.sampleURL(micUID: "short"))
        let s2 = listing(dir)
        check(files.delete(micUID: "short") == nil, "unreadable sample: no key")
        check(Set(s2).subtracting(listing(dir)) == ["voice-sample-48k-\(OtherVoiceStore.micKey("short")).f32"],
              "unreadable sample: only its file goes")

        // Which mics Settings lists: trained ones, the mic in use, and connected mics with styles.
        let mics = VoiceTrainingMics.list(
            trained: ["t1": "Zeta mic", "t2": "Alpha mic"],
            active: (uid: "a1", name: "Built-in mic"),
            connected: [(uid: "a1", name: "Built-in mic"), (uid: "c1", name: "USB mic"), (uid: "c2", name: "Desk mic"),
                        (uid: "t1", name: "Zeta mic")],
            hasStyles: { $0 == "c1" || $0 == "gone" })
        check(mics.map(\.uid) == ["t2", "a1", "c1", "t1"], "sorted by name, deduplicated: \(mics.map(\.uid))")
        check(mics.map(\.trained) == [true, false, false, true], "trained flags")
        let trainedActive = VoiceTrainingMics.list(trained: ["a1": "Built-in mic"], active: (uid: "a1", name: "Built-in mic"),
                                                   connected: [], hasStyles: { _ in false })
        check(trainedActive.map(\.uid) == ["a1"] && trainedActive[0].trained, "trained mic in use listed once")
        let noMic = VoiceTrainingMics.list(trained: [:], active: (uid: "", name: ""), connected: [], hasStyles: { _ in true })
        check(noMic.isEmpty, "no mic in use and none trained: empty")

        // What deleting a mic's training does to the app (AppController.deleteVoiceSample).
        let other = VoiceTrainingDelete.effects(deleted: "t1", active: "a1", remainingTrained: 1)
        check(!other.clearActive && !other.turnOff, "deleting another mic leaves the mic in use and Only my voice alone: \(other)")
        let inUse = VoiceTrainingDelete.effects(deleted: "a1", active: "a1", remainingTrained: 1)
        check(inUse.clearActive && !inUse.turnOff, "deleting the mic in use clears its sample; another stays trained: \(inUse)")
        let last = VoiceTrainingDelete.effects(deleted: "a1", active: "a1", remainingTrained: 0)
        check(last.clearActive && last.turnOff, "deleting the last training turns Only my voice off: \(last)")
        let lastElsewhere = VoiceTrainingDelete.effects(deleted: "t1", active: "a1", remainingTrained: 0)
        check(!lastElsewhere.clearActive && lastElsewhere.turnOff, "last training on another mic: off, mic in use untouched")
        check(VoiceTrainingDelete.isLast("a1", trained: ["a1"]) && !VoiceTrainingDelete.isLast("a1", trained: ["a1", "t1"])
              && !VoiceTrainingDelete.isLast("a1", trained: ["t1"]), "the last trained mic")

        if failures == 0 { print("voice_training_test: all passed") } else { print("voice_training_test: \(failures) failed"); exit(1) }
    }
}
