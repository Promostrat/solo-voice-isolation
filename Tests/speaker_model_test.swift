// Unit test for 1.7.0's voice matcher switch (TitaNet-small): which model file the app and the
// replay report load, and voice profiles kept per model so 1.6.3's files are never read, written
// or deleted (rollback stays clean). No models are loaded and no audio is made; everything runs in
// a fresh temporary folder, never the app's own. Run it with Tests/speaker_model_test.sh (it links
// the sherpa-onnx libraries because VoiceProfile.swift and SherpaModels.swift need them to build).
import Foundation

/// Stand-in for the app's diagnostics (nothing is written to the app's folder).
enum Diag {
    static var directory = FileManager.default.temporaryDirectory
    static func note(_ m: String) {}
    static func error(_ m: String) {}
}

@main
enum SpeakerModelTest {
    static var failures = 0

    static func check(_ ok: Bool, _ what: String, line: Int = #line) {
        if !ok {
            failures += 1
            print("FAIL (line \(line)): \(what)")
        }
    }

    static let fm = FileManager.default

    static func main() {
        let root = fm.temporaryDirectory.appendingPathComponent("speaker-model-test-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        profileStore(root.appendingPathComponent("data", isDirectory: true))
        bundleModels(root.appendingPathComponent("bundle", isDirectory: true))
        replayModels(root.appendingPathComponent("replay", isDirectory: true))
        if failures > 0 {
            print("speaker_model_test: \(failures) failure(s)")
            exit(1)
        }
        print("speaker_model_test: all passed")
    }

    // MARK: Profiles per model

    static func sample(_ k: Double) -> [Float] { (0..<(48000 * 4)).map { Float(sin(Double($0) * k)) * 0.1 } }

    static func profile(for s: [Float], version: Int = VoiceProfile.currentVersion, model: String = SpeakerModelSpec.current.id,
                        dim: Int = SpeakerModelSpec.current.dim) -> VoiceProfile {
        var e = [Float](repeating: 0, count: dim)
        e[0] = 1
        return VoiceProfile(version: version, model: model, sampleKey: VoiceProfile.key(for: s), embedding: e,
                            referenceWindows: 20, checkWindows: 10, matchMedian: 0.61, matchLow: 0.47,
                            checkEmbeddings: [e], checkSimilarities: [0.6], speechSeconds: 12, speechPeakDB: -12, maxPeakDB: -6)
    }

    /// A profile file as JSON, optionally without the `model` key (1.6.3's files have none).
    static func json(_ p: VoiceProfile, dropModel: Bool = false) -> Data {
        let data = try! JSONEncoder().encode(p)
        guard dropModel else { return data }
        var obj = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
        obj["model"] = nil
        return try! JSONSerialization.data(withJSONObject: obj)
    }

    static func write(_ d: Data, _ u: URL) { try? fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true); try! d.write(to: u) }
    static func bytes(_ u: URL) -> Data? { try? Data(contentsOf: u) }
    static func perms(_ u: URL) -> Int { ((try? fm.attributesOfItem(atPath: u.path))?[.posixPermissions] as? Int) ?? -1 }

    static func profileStore(_ data: URL) {
        try? fm.createDirectory(at: data, withIntermediateDirectories: true)
        VoiceProfileStore.directory = data
        let folder = data.appendingPathComponent("profiles-titanet-small", isDirectory: true)
        check(VoiceProfileStore.profileDirectory.standardizedFileURL == folder.standardizedFileURL,
              "profiles live in <data>/profiles-titanet-small")
        check(VoiceProfile.currentVersion == 3, "profile version 3 (records its model)")
        check(VoiceProfileStore.Kind.style.rawValue == "voice-style-profile-", "style profiles have their own prefix")
        for k in [VoiceProfileStore.Kind.owner, .other, .style] {
            check(VoiceProfileStore.url(key: "k", kind: k).deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL,
                  "\(k) profiles are in the per-model folder")
        }
        check(!VoiceProfileStore.Kind.style.rawValue.hasPrefix("other-voice-"), "style profiles can't be swept by 1.6.3")

        // A top-level 1.6.3 profile (version 2, no model) for this very training is never used.
        let s1 = sample(0.01), k1 = VoiceProfile.key(for: s1)
        let legacyOwner = data.appendingPathComponent("voice-profile-\(k1).json")
        let legacyOther = data.appendingPathComponent("other-voice-profile-\(k1).json")
        let legacyBytes = json(profile(for: s1, version: 2, dim: 256), dropModel: true)
        write(legacyBytes, legacyOwner)
        write(legacyBytes, legacyOther)
        check(VoiceProfileStore.known(for: s1) == nil, "a top-level 1.6.3 profile of his training isn't used")
        check(VoiceProfileStore.known(for: s1, kind: .other) == nil, "a top-level 1.6.3 colleague profile isn't used")
        // ...nor does loadOrBuild use it: without models it fails loudly, and the file is untouched.
        check(VoiceProfileStore.loadOrBuild(sample: s1, embedder: nil, vadModel: nil) == .failure(.modelsMissing),
              "no models and no 1.7.0 profile: fails loudly (never the 1.6.3 profile)")
        check(bytes(legacyOwner) == legacyBytes && bytes(legacyOther) == legacyBytes, "loadOrBuild leaves the 1.6.3 files byte for byte")

        // Profiles in the folder that aren't this model's current version: not used.
        let s2 = sample(0.02), k2 = VoiceProfile.key(for: s2)
        let u2 = VoiceProfileStore.url(key: k2, kind: .owner)
        write(json(profile(for: s2, version: 2), dropModel: true), u2)
        check(VoiceProfileStore.known(for: s2) == nil, "a version 2 profile in the folder isn't used")
        write(json(profile(for: s2, version: 3, model: "resnet34")), u2)
        check(VoiceProfileStore.known(for: s2) == nil, "a version 3 profile of another model isn't used")
        write(json(profile(for: s2, version: 4)), u2)
        check(VoiceProfileStore.known(for: s2) == nil, "a newer version isn't used")
        var wrongKey = profile(for: s2)
        wrongKey.sampleKey = "0000-1"
        write(json(wrongKey), u2)
        check(VoiceProfileStore.known(for: s2) == nil, "another training's profile isn't used")
        write(json(profile(for: s2)), u2)
        check(VoiceProfileStore.known(for: s2) == .success(profile(for: s2)), "a version 3 TitaNet profile of this training is used")
        try? fm.removeItem(at: folder)

        // save: into the per-model folder, created owner-only; the 1.6.3 files untouched.
        let p1 = profile(for: s1)
        check(p1.model == "titanet-small", "profiles record their model")
        check(VoiceProfileStore.save(p1), "save succeeds")
        let u1 = VoiceProfileStore.url(key: k1, kind: .owner)
        check(fm.fileExists(atPath: u1.path), "saved in the per-model folder")
        check(perms(folder) == 0o700, "the folder is owner-only (got \(String(perms(folder), radix: 8)))")
        check(perms(u1) == 0o600, "the profile is owner-only (got \(String(perms(u1), radix: 8)))")
        check(bytes(legacyOwner) == legacyBytes && bytes(legacyOther) == legacyBytes, "save leaves the 1.6.3 files byte for byte")
        check(VoiceProfileStore.known(for: s1) == .success(p1), "the saved profile is used")
        check(VoiceProfileStore.save(profile(for: s1), kind: .style), "a style profile saves")
        check(fm.fileExists(atPath: VoiceProfileStore.url(key: k1, kind: .style).path), "style profile in the per-model folder")
        check(VoiceProfileStore.known(for: s1, kind: .other) == nil, "kinds stay apart")

        // forget: only the per-model file goes.
        VoiceProfileStore.forget(s1)
        check(!fm.fileExists(atPath: u1.path), "forget removes the 1.7.0 profile")
        check(bytes(legacyOwner) == legacyBytes && bytes(legacyOther) == legacyBytes, "forget leaves the 1.6.3 files byte for byte")
        check(fm.fileExists(atPath: VoiceProfileStore.url(key: k1, kind: .style).path), "forgetting his training keeps his style profile")
        VoiceProfileStore.forget(s1, kind: .other)
        check(bytes(legacyOther) == legacyBytes, "forgetting a colleague leaves the 1.6.3 colleague file (OtherVoiceStore.delete removes it)")
        check(!VoiceProfileStore.save(p1), "a forgotten training's profile isn't written by a late build")
        check(bytes(legacyOwner) == legacyBytes, "and the 1.6.3 file is still untouched")

        // A folder name that exists as a file can't be written into: save fails, nothing else changes.
        let blockedData = data.appendingPathComponent("blocked", isDirectory: true)
        try? fm.createDirectory(at: blockedData, withIntermediateDirectories: true)
        fm.createFile(atPath: blockedData.appendingPathComponent("profiles-titanet-small").path, contents: Data("x".utf8))
        VoiceProfileStore.directory = blockedData
        let s3 = sample(0.03)
        VoiceProfileStore.allow(s3)
        check(!VoiceProfileStore.save(profile(for: s3)), "save into an unusable folder fails (logged, rebuilt next time)")
        VoiceProfileStore.directory = data
    }

    // MARK: Model files in the bundle

    static func bundleModels(_ base: URL) {
        for f in ["dpdfnet2_48khz_hr.onnx", "voxlock/enroll.onnx", "voxlock/chunk_int8.onnx", "silero_vad.onnx", "speaker.onnx"] {
            write(Data("x".utf8), base.appendingPathComponent(f))
        }
        guard let old = ModelFiles.inBundle(base: base) else { check(false, "bundle with the noise and voice models loads"); return }
        check(old.speaker == nil, "only the ResNet speaker.onnx present: no voice matcher (never loaded as the new model)")
        check(!old.hasGateModels, "so the gate modes report the models missing")
        check(old.vad?.lastPathComponent == "silero_vad.onnx", "the speech detector is still found")
        write(Data("x".utf8), base.appendingPathComponent("speaker-titanet-small.onnx"))
        let both = ModelFiles.inBundle(base: base)
        check(both?.speaker?.lastPathComponent == "speaker-titanet-small.onnx", "with both present: TitaNet, the old file ignored")
        check(both?.hasGateModels == true, "gate models present")
        try? fm.removeItem(at: base.appendingPathComponent("voxlock/chunk_int8.onnx"))
        check(ModelFiles.inBundle(base: base) == nil, "a missing VoxLock model still fails as before")
    }

    // MARK: Replay report models

    static func replayModels(_ base: URL) {
        let download = base.appendingPathComponent("ReplayModels", isDirectory: true)
        let bundle = base.appendingPathComponent("Models", isDirectory: true)
        for f in ["speaker.onnx", "speaker-titanet-small.onnx", "silero_vad.onnx"] { write(Data("x".utf8), download.appendingPathComponent(f)) }
        try? fm.createDirectory(at: bundle, withIntermediateDirectories: true)
        ReplayModels.directory = download
        ReplayModels.bundledDirectory = nil
        check(!ReplayModels.hasSpeaker, "no bundle: no voice matcher, even with both names in the download folder")
        check(!ReplayModels.speaker.path.hasPrefix(download.path), "never resolves to the download folder (no bundle)")
        ReplayModels.bundledDirectory = bundle
        check(!ReplayModels.hasSpeaker, "bundle without TitaNet: no voice matcher")
        check(!ReplayModels.speaker.path.hasPrefix(download.path), "never resolves to the download folder (bundle without it)")
        write(Data("x".utf8), bundle.appendingPathComponent("speaker.onnx"))
        check(!ReplayModels.hasSpeaker, "a bundled old speaker.onnx isn't the voice matcher")
        write(Data("x".utf8), bundle.appendingPathComponent("speaker-titanet-small.onnx"))
        check(ReplayModels.hasSpeaker && ReplayModels.speaker.standardizedFileURL
              == bundle.appendingPathComponent("speaker-titanet-small.onnx").standardizedFileURL, "the bundled TitaNet is used")
        // The speech detector keeps its download-folder fallback (unchanged).
        check(ReplayModels.vad.path.hasPrefix(download.path), "the speech detector still falls back to the download folder")
    }
}
