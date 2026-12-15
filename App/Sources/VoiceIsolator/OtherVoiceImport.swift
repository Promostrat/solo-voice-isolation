import AppKit
import AVFoundation
import Foundation

/// Command-line import of an other voice to reject (1.5.0), so colleague recordings already made
/// on his mic don't have to be recorded again. Runs instead of the app (checked first thing at
/// launch): no audio, no window, no menu bar item, then exits.
///
///   "Solo.app/Contents/MacOS/VoiceIsolator" --import-other-voice <file.wav>
///       (--mic-name <name> | --mic-uid <uid>) [--label <text>] [--data-dir <folder>]
///   ... --list-mics
///
/// Trains exactly what the training window would, from a 48 kHz mono WAV of the colleague
/// talking (him silent): the same level check, the same voice profile build and quality check
/// (a recording that fails it is not kept), the same guard against a profile that would veto
/// him, the same storage (owner-only files next to his training) and the same per-mic limit.
/// Differences: it uses the whole file (up to 60 s) where the window records 30 s, and it never
/// applies noise removal (the window's recording is noise-reduced when "Remove background
/// noise" is on). The label is printed back to the terminal only, never logged.
///
/// Refuses while the app runs on the same folder: the app holds `app-running.lock` there for
/// its whole life and the import needs it exclusively (an app started during an import waits
/// for it). With the app's folder, a running copy of the app (by bundle id) is also refused.
/// `--data-dir` writes (and logs) to another folder instead (tests).
enum OtherVoiceImport {
    static let maxSeconds = 60.0

    /// nil when the app was launched normally; otherwise the exit code. The log is flushed
    /// before returning.
    @MainActor
    static func runIfAsked(_ args: [String]) -> Int32? {
        // The installers' "is Raycast dictating?" check (Solo rebrand) shares this early exit:
        // the app's entry point calls only this function before the driver ping.
        if let code = RaycastDictatingCheck.runIfAsked(args) { return code }
        if args.contains("--list-mics") {
            for d in AudioDevices.inputs() { print(d.name) }
            return 0
        }
        guard let parsed = OtherVoiceImportArguments.parse(args) else { return nil }
        defer { Diag.flush() }
        let a: OtherVoiceImportArguments
        switch parsed {
        case let .success(x): a = x
        case let .failure(e): return fail(e.message, 64)
        }

        // Where to write. The app's own folder unless --data-dir (then logs go there too).
        if let dir = a.dataDir {
            let url = URL(fileURLWithPath: dir, isDirectory: true)
            guard (try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)) != nil else {
                return fail("couldn't create the --data-dir folder", 73)
            }
            Diag.directoryOverride = url
        }
        let store = OtherVoiceStore(directory: Diag.directory)
        if sameFolder(Diag.directory, Diag.defaultDirectory) && appIsRunning() {
            return fail("Solo is running. Quit it first (it writes the same files), then run this again.", 75)
        }
        guard let importLock = store.tryHoldImportLock() else {
            return fail("Solo (or another import) is using that folder. Quit it first, then run this again.", 75)
        }
        defer { close(importLock) }
        guard store.indexReadable else {
            return fail("the list of other voices in that folder can't be read, so nothing was changed.", 74)
        }
        VoiceProfileStore.directory = Diag.directory

        // Which mic.
        let micUID: String, micName: String
        if let uid = a.micUID {
            micUID = uid
            micName = AudioDevices.inputs().first { $0.uid == uid }?.name ?? "the given mic"
        } else {
            let matches = AudioDevices.inputs().filter { $0.name == a.micName }
            guard matches.count == 1 else {
                return fail(matches.isEmpty ? "no connected input has that name (see --list-mics)" : "more than one input has that name; use --mic-uid", 64)
            }
            micUID = matches[0].uid
            micName = matches[0].name
        }

        let samples: [Float]
        switch readWAV(URL(fileURLWithPath: a.wav)) {
        case let .success(s): samples = s
        case let .failure(e): return fail(e.message, 65)
        }
        guard let models = ModelFiles.inBundle(), let speaker = models.speaker, let vad = models.vad,
              let embedder = SpeakerEmbedder(model: speaker, threads: 1) else {
            return fail("the app's speech models are missing or failed to load. Reinstall the app.", 69)
        }
        let number = store.all(micUID: micUID).count + 1
        let seconds = Double(samples.count) / 48000
        switch train(samples: samples, micUID: micUID, label: a.label, store: store, embedder: embedder, vadModel: vad) {
        case let .rejected(message):
            Diag.note("other voice \(number) import on \(micName) rejected: \(message)")
            return fail(message, 65)
        case let .saved(info, profile, use):
            // The log never gets the label.
            Diag.note(String(format: "other voice %d imported on %@ from a %.1f s file: quality %@ (median %.2f, low tenth %.2f, %.1f s of speech); %@",
                             number, micName, seconds, profile.quality.rawValue, profile.matchMedian, profile.matchLow,
                             profile.speechSeconds, AppController.otherVoiceUseLog(use)))
            print("Saved \"\(info.label)\" for \(micName) (other voice \(number) on this mic, \(String(format: "%.1f", seconds)) s).")
            print(String(format: "Quality %@ (median %.2f, low tenth %.2f, %.1f s of speech).", profile.quality.rawValue,
                         profile.matchMedian, profile.matchLow, profile.speechSeconds))
            print(AppController.otherVoiceUseMessage(use, label: info.label, micName: micName))
            return use == .usable ? 0 : 3 // 3: saved, but the gate won't use it (said above)
        }
    }

    enum Outcome {
        case rejected(String)
        case saved(OtherVoiceInfo, VoiceProfile, GateRules.OtherVoiceUse?)
    }

    /// The training itself: level check, profile (nothing kept if it fails), store, guard.
    static func train(samples: [Float], micUID: String, label: String?, store: OtherVoiceStore,
                      embedder: SpeakerEmbedder, vadModel: URL) -> Outcome {
        let rms = sqrt(samples.reduce(0) { $0 + $1 * $1 } / Float(max(1, samples.count)))
        guard rms > AppController.otherVoiceMinRMS else {
            return .rejected("almost nothing reached the mic in that recording, so nothing was saved.")
        }
        let existing = store.all(micUID: micUID)
        guard existing.count < OtherVoices.maxPerMic else {
            return .rejected("this mic already has \(OtherVoices.maxPerMic) other voices. Delete one in Settings first.")
        }
        VoiceProfileStore.allow(samples, kind: .other)
        let profile: VoiceProfile
        switch VoiceProfileStore.loadOrBuild(sample: samples, embedder: embedder, vadModel: vadModel, kind: .other) {
        case let .success(p): profile = p
        case let .failure(f):
            VoiceProfileStore.forget(samples, kind: .other)
            return .rejected("nothing was saved: " + AppController.otherVoiceFailureText(f))
        }
        let clean = label.flatMap(OtherVoices.cleanLabel) ?? OtherVoices.defaultLabel(existing: existing.map(\.label))
        let info: OtherVoiceInfo
        do {
            info = try store.save(samples, micUID: micUID, label: clean)
        } catch {
            VoiceProfileStore.forget(samples, kind: .other)
            return .rejected(AppController.otherVoiceSaveFailureText(error))
        }
        var owner: GateRules.OwnerVoice?
        if let ownerSample = VoiceSampleStore.load(micUID: micUID),
           case let .success(op) = VoiceProfileStore.loadOrBuild(sample: ownerSample, embedder: embedder, vadModel: vadModel) {
            owner = AppController.ownerVoice(op)
        }
        let use = GateRules.use(of: GateRules.OtherVoiceCandidate(id: info.id, embedding: profile.embedding,
                                                                  poorQuality: profile.quality == .poor), owner: owner)
        return .saved(info, profile, use)
    }

    /// 48 kHz mono only (any PCM format AVAudioFile reads), up to `maxSeconds`.
    static func readWAV(_ url: URL) -> Result<[Float], ImportError> {
        guard let file = try? AVAudioFile(forReading: url) else { return .failure(ImportError("couldn't read that file as audio")) }
        let format = file.processingFormat
        guard format.sampleRate == 48000, format.channelCount == 1 else {
            return .failure(ImportError("the file must be 48 kHz mono (it isn't), like the app's own recordings"))
        }
        let frames = AVAudioFrameCount(min(Double(file.length), maxSeconds * 48000))
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              (try? file.read(into: buffer, frameCount: frames)) != nil,
              let data = buffer.floatChannelData else { return .failure(ImportError("couldn't read the audio in that file")) }
        let samples = Array(UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength)))
        guard samples.count >= OtherVoiceStore.minSamples else {
            return .failure(ImportError("the recording is shorter than 3 s"))
        }
        return .success(samples)
    }

    struct ImportError: Error {
        let message: String
        init(_ m: String) { message = m }
    }

    /// Same folder on disk (by file identity, not path text: case and symlinks don't matter).
    static func sameFolder(_ a: URL, _ b: URL) -> Bool {
        let ka = try? a.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
        let kb = try? b.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
        if let ka, let kb { return ka.isEqual(kb) }
        return a.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
            == b.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
    }

    private static func appIsRunning() -> Bool {
        let me = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: "agency.prompt-digital.VoiceIsolator")
            .contains { $0.processIdentifier != me && !$0.isTerminated }
    }

    private static func fail(_ message: String, _ code: Int32) -> Int32 {
        FileHandle.standardError.write(Data("Import refused: \(message)\n".utf8))
        return code
    }
}
