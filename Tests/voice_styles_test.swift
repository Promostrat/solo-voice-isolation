// Unit test for his speaking styles (1.7.0): the six kinds and their words, the per-mic store
// (round trip, owner-only files, one recording per kind per mic replaced, delete removes the
// recording and its profile in the voice matcher's folder only, an unreadable list refuses
// changes), the rollback probe (1.6.3's own clean-up sweep, built from git, removes none of
// 1.7.0's files), the import's arguments, the session-ended voice match summary and the
// plain-words reasons Settings and the log give. Pure: no models, no audio, no app state; the
// store runs in a fresh temporary folder, never the app's own. Run it with
// Tests/voice_styles_test.sh (it builds 1.6.3's OtherVoices.swift from git, renamed).
import Foundation

@main
enum VoiceStylesTest {
    static var failures = 0

    static func check(_ ok: Bool, _ what: String, line: Int = #line) {
        if !ok {
            failures += 1
            print("FAIL (line \(line)): \(what)")
        }
    }

    static let fm = FileManager.default

    static func main() {
        kinds()
        store()
        storeRobustness()
        rollbackProbe()
        importArguments()
        summary()
        winTally()
        reasons()
        ownerCheckLog()
        if failures > 0 {
            print("voice_styles_test: \(failures) failure(s)")
            exit(1)
        }
        print("voice_styles_test: all passed")
    }

    static func tempDir(_ name: String) -> URL {
        let dir = fm.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func perms(_ path: String) -> Int {
        ((try? fm.attributesOfItem(atPath: path))?[.posixPermissions] as? Int) ?? -1
    }

    static func touch(_ url: URL, _ text: String = "{}") -> Bool {
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return fm.createFile(atPath: url.path, contents: Data(text.utf8))
    }

    static func sine(_ seconds: Int, _ step: Double) -> [Float] {
        (0..<(48000 * seconds)).map { Float(sin(Double($0) * step)) * 0.1 }
    }

    // MARK: The six kinds (Caleb, 17 Dec 2026)

    static func kinds() {
        check(VoiceStyleKind.allCases.map(\.rawValue) == ["dictating", "mumbling", "chewing", "tired", "drinking", "bursts"],
              "six kinds, in the menu's order")
        check(VoiceStyleKind.allCases.map(\.title) == ["Dictating", "Mumbling", "Chewing", "Tired", "Drinking", "Dictation bursts"],
              "the names he sees")
        check(VoiceStyleKind.allCases.map(\.summaryName) == ["dictating", "mumbling", "chewing", "tired", "drinking", "dictation bursts"],
              "the names in the session-ended line")
        check(VoiceStyleKind.allCases.allSatisfy { !$0.instruction.isEmpty && $0.instruction.hasSuffix(".") },
              "every kind has a one-line instruction")
        check(VoiceStyleKind.chewing.instruction.contains("chewing"), "the chewing instruction says chewing")
        check(VoiceStyleKind.allCases.count == VoiceGate_maxOwnerStyles, "one gate slot per kind (VoiceGate.maxOwnerStyles 6)")
        check(SoloText.myVoice == "My voice" && SoloText.whatToRecord == "What to record", "menu words")
        check(SoloText.stylesRecorded(4) == "4 of 6 recorded" && SoloText.stylesRecorded(0) == "0 of 6 recorded",
              "Settings' count line")
        check(SoloText.whatToRecordItem(title: "Mumbling", recorded: true) == "Mumbling, recorded"
              && SoloText.whatToRecordItem(title: "Chewing", recorded: false) == "Chewing",
              "the menu's spoken label says which styles are recorded (the tick is the visible sign)")
    }

    // MARK: Store

    static func store() {
        let dir = tempDir("voice-styles-test")
        defer { try? fm.removeItem(at: dir) }
        let store = VoiceStyleStore(directory: dir)
        let micA = "SyntheticMicA-UID", micB = "SyntheticMicB-UID"
        let s1 = sine(4, 0.01), s2 = sine(5, 0.02), s3 = sine(4, 0.03)
        check(store.all(micUID: micA).isEmpty, "empty store")

        guard let a1 = try? store.save(s1, micUID: micA, kind: .mumbling),
              let a2 = try? store.save(s2, micUID: micA, kind: .chewing),
              let b1 = try? store.save(s3, micUID: micB, kind: .mumbling)
        else { check(false, "saves succeed"); return }
        check(a1.replaced == nil && a2.replaced == nil && b1.replaced == nil, "first saves replace nothing")

        // Round trip, per mic, in the kinds' order.
        check(store.all(micUID: micA).map(\.kind) == [.mumbling, .chewing], "mic A lists its two styles in kind order")
        check(store.all(micUID: micB).map(\.kind) == [.mumbling], "mic B lists only its own")
        check(store.all(micUID: "OtherMic").isEmpty, "an untrained mic lists none")
        check(store.load(a1.saved) == s1 && store.load(a2.saved) == s2 && store.load(b1.saved) == s3, "recordings read back byte-exact")
        check(a1.saved.sampleKey == OtherVoices.sampleKey(s1), "the list keeps each recording's fingerprint")
        check(a1.saved.id != b1.saved.id, "the same kind on two mics are two styles")

        // File names: at the top level, never the 1.6.3 sweep's prefixes; owner-only; no mic UID in clear.
        let names = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        check(names.contains("voice-styles.json"), "the list is voice-styles.json")
        check(names.contains("voice-style-48k-\(OtherVoiceStore.micKey(micA))-mumbling.f32"),
              "a recording is voice-style-48k-<mic hash>-<kind>.f32")
        for f in names {
            check(!f.hasPrefix("other-voice-"), "\(f) never starts with other-voice- (1.6.3's sweep)")
            let path = dir.appendingPathComponent(f).path
            check(perms(path) == 0o600, "\(f) is owner-only (got \(String(perms(path), radix: 8)))")
            let bytes = (try? Data(contentsOf: URL(fileURLWithPath: path))) ?? Data()
            check(bytes.range(of: Data(micA.utf8)) == nil && !f.contains(micA), "\(f) doesn't hold the mic UID")
        }
        check(VoiceStyleStore(directory: dir).all(micUID: micA).map(\.id) == [a1.saved.id, a2.saved.id], "survives a restart")

        // Profiles: in the voice matcher's folder, named like VoiceProfileStore's .style kind.
        let p1 = store.profileURL(sampleKey: a1.saved.sampleKey)
        check(p1.deletingLastPathComponent().lastPathComponent == SpeakerModelSpec.current.profileFolder
              && p1.lastPathComponent == "voice-style-profile-\(a1.saved.sampleKey).json", "a style's profile is in the per-model folder")
        check(VoiceStyleStore.profilePrefix == "voice-style-profile-", "same prefix as VoiceProfileStore.Kind.style")

        // Re-recording a kind replaces it: one per kind per mic, the old profile goes.
        check(touch(p1), "a cached profile for the first mumbling")
        let topLevelSameName = dir.appendingPathComponent(p1.lastPathComponent)
        check(touch(topLevelSameName, "keep"), "a top-level file of the same name (never 1.7.0's)")
        let s4 = sine(6, 0.04)
        guard let again = try? store.save(s4, micUID: micA, kind: .mumbling) else { check(false, "re-record saves"); return }
        check(again.replaced?.sampleKey == a1.saved.sampleKey, "the replaced style comes back (its profile is forgotten)")
        check(store.all(micUID: micA).filter { $0.kind == .mumbling }.count == 1, "still one mumbling on mic A")
        check(store.all(micUID: micA).first { $0.kind == .mumbling }?.sampleKey == OtherVoices.sampleKey(s4), "the new recording's key")
        check(store.load(store.all(micUID: micA).first { $0.kind == .mumbling }!) == s4, "the new recording replaced the old")
        check(!fm.fileExists(atPath: p1.path), "the old recording's profile is removed from the model folder")
        check(fm.fileExists(atPath: topLevelSameName.path), "a top-level file is never touched")
        check(store.all(micUID: micB).map(\.sampleKey) == [b1.saved.sampleKey], "the other mic's mumbling is untouched")

        // Delete: list entry, recording, new-folder profile; nothing at the top level besides.
        let p2 = store.profileURL(sampleKey: a2.saved.sampleKey)
        check(touch(p2), "a cached profile for chewing")
        let removed = store.delete(micUID: micA, kind: .chewing)
        check(removed?.sampleKey == a2.saved.sampleKey, "delete returns the entry with its key")
        check(!fm.fileExists(atPath: store.sampleURL(micKey: a2.saved.micKey, kind: .chewing).path), "delete removes the recording")
        check(!fm.fileExists(atPath: p2.path), "delete removes its profile in the model folder")
        check(store.all(micUID: micA).map(\.kind) == [.mumbling], "deleted style gone from the list")
        check(store.delete(micUID: micA, kind: .chewing) == nil, "deleting it twice does nothing")
        check(fm.fileExists(atPath: topLevelSameName.path), "delete never touches the top level's other files")

        // Every kind fits.
        for k in VoiceStyleKind.allCases { _ = try? store.save(sine(4, 0.05), micUID: micB, kind: k) }
        check(store.all(micUID: micB).map(\.kind) == VoiceStyleKind.allCases, "all six on one mic")

        // Too short to be a recording.
        do {
            _ = try store.save([Float](repeating: 0.1, count: 48000), micUID: micA, kind: .tired)
            check(false, "a 1 s recording is refused")
        } catch { check((error as? VoiceStyleStore.Failure) == .tooShort, "refused as too short") }
    }

    static func storeRobustness() {
        let dir = tempDir("voice-styles-robust")
        defer { try? fm.removeItem(at: dir) }
        let store = VoiceStyleStore(directory: dir)
        guard let a = try? store.save(sine(4, 0.01), micUID: "M", kind: .tired) else { check(false, "save"); return }
        // An unreadable list refuses every change and lists nothing (never treated as empty).
        check(fm.createFile(atPath: store.indexURL.path, contents: Data("not json".utf8)), "corrupt the list")
        check(!store.indexReadable, "the list is unreadable")
        check(store.all(micUID: "M").isEmpty, "nothing is listed")
        do {
            _ = try store.save(sine(4, 0.02), micUID: "M", kind: .drinking)
            check(false, "save refused")
        } catch { check((error as? VoiceStyleStore.Failure) == .indexUnreadable, "save refused: the list can't be read") }
        check(store.delete(micUID: "M", kind: .tired) == nil, "delete refused")
        check(fm.fileExists(atPath: store.sampleURL(micKey: a.saved.micKey, kind: .tired).path), "the recording is kept")
        check((try? String(contentsOf: store.indexURL, encoding: .utf8)) == "not json", "the list itself is left as it was")
        forwardCompatibleList()
        heldLock()
    }

    /// An entry this version doesn't know (a later version's kind, or extra fields) is kept as it
    /// is, never makes the whole list unreadable (chunk 2 review, item 6).
    static func forwardCompatibleList() {
        let dir = tempDir("voice-styles-forward")
        defer { try? fm.removeItem(at: dir) }
        let store = VoiceStyleStore(directory: dir)
        guard (try? store.save(sine(4, 0.01), micUID: "M", kind: .tired)) != nil else { check(false, "save"); return }
        let unknown: [String: Any] = ["micKey": "0123456789abcdef", "kind": "shouting", "recordedAt": 0, "sampleKey": "abc-1", "future": "field"]
        guard var list = (try? JSONSerialization.jsonObject(with: Data(contentsOf: store.indexURL))) as? [Any] else {
            check(false, "the list is a JSON array"); return
        }
        list.append(unknown)
        list.append("not an object")
        check(fm.createFile(atPath: store.indexURL.path, contents: try! JSONSerialization.data(withJSONObject: list)), "write a list with unknown entries")
        check(store.indexReadable, "a list with unknown entries is still readable")
        check(store.all(micUID: "M").map(\.kind) == [.tired], "the known entry is listed")
        check((try? store.save(sine(4, 0.02), micUID: "M", kind: .drinking)) != nil, "saving still works")
        check(store.delete(micUID: "M", kind: .tired)?.kind == .tired, "deleting still works")
        let after = ((try? JSONSerialization.jsonObject(with: Data(contentsOf: store.indexURL))) as? [Any]) ?? []
        let kept = after.compactMap { $0 as? [String: Any] }.first { $0["kind"] as? String == "shouting" }
        check(kept?["future"] as? String == "field" && kept?["sampleKey"] as? String == "abc-1", "the unknown entry is kept untouched")
        check(after.contains { $0 as? String == "not an object" }, "even an entry that isn't an object is kept")
        check(store.all(micUID: "M").map(\.kind) == [.drinking], "the list reads back")
    }

    /// Another writer holding the list's lock: a save waits, then refuses as busy (nothing written).
    static func heldLock() {
        let dir = tempDir("voice-styles-lock")
        defer { try? fm.removeItem(at: dir) }
        let store = VoiceStyleStore(directory: dir)
        let fd = open(store.lockURL.path, O_RDWR | O_CREAT, 0o600)
        guard fd >= 0, flock(fd, LOCK_EX) == 0 else { check(false, "hold the lock"); return }
        defer { flock(fd, LOCK_UN); close(fd) }
        do {
            _ = try store.save(sine(4, 0.01), micUID: "M", kind: .tired)
            check(false, "a save while the lock is held is refused")
        } catch { check((error as? VoiceStyleStore.Failure) == .busy, "refused as busy") }
        check(!fm.fileExists(atPath: store.indexURL.path), "nothing written while busy")
    }

    // MARK: Rollback probe: 1.6.3's own sweep removes none of 1.7.0's files

    static func rollbackProbe() {
        let dir = tempDir("voice-styles-rollback")
        defer { try? fm.removeItem(at: dir) }
        // A 1.6.3 colleague, listed in its own list (so its files are kept by any version).
        let old = OtherVoiceStore163(directory: dir)
        guard let colleague = try? old.save(sine(4, 0.07), micUID: "M", label: "Colleague 1") else { check(false, "1.6.3 save"); return }
        // Every file 1.7.0 writes, made by 1.7.0's own code where it has one.
        let styles = VoiceStyleStore(directory: dir)
        var made: [String] = []
        for k in VoiceStyleKind.allCases {
            guard let s = try? styles.save(sine(4, 0.01 + Double(k.hashValue % 7) * 0.001), micUID: "M", kind: k) else {
                check(false, "1.7.0 style save"); return
            }
            made.append(styles.sampleURL(micKey: s.saved.micKey, kind: k).path)
            let p = styles.profileURL(sampleKey: s.saved.sampleKey)
            check(touch(p), "a style profile")
            made.append(p.path)
        }
        made.append(styles.indexURL.path)
        made.append(styles.lockURL.path)
        let current = OtherVoiceStore(directory: dir)
        for url in [current.profileURL(sampleKey: colleague.sampleKey!),
                    SpeakerModelSpec.current.profileDirectory(in: dir).appendingPathComponent("voice-profile-0123456789abcdef-1440000.json")] {
            check(touch(url), "a 1.7.0 profile")
            made.append(url.path)
        }
        let before = made.filter { fm.fileExists(atPath: $0) }
        check(before.count == made.count, "every 1.7.0 file exists before the sweep")
        _ = old.sweepUnlisted()
        let gone = made.filter { !fm.fileExists(atPath: $0) }
        check(gone.isEmpty, "1.6.3's sweep removed none of 1.7.0's files (removed: \(gone.map { URL(fileURLWithPath: $0).lastPathComponent }))")
        check(old.all(micUID: "M").count == 1, "1.6.3 still lists its colleague")
    }

    // MARK: The import's arguments (--import-voice-style)

    static func importArguments() {
        func parse(_ a: [String]) -> Result<VoiceStyleImportArguments, VoiceStyleImportArguments.ParseError>? {
            VoiceStyleImportArguments.parse(a)
        }
        check(parse(["app"]) == nil, "not asked: nil (the app launches normally)")
        check(parse(["app", "--import-other-voice", "x.wav", "--mic-name", "M"]) == nil, "the other-voice import isn't this one")
        check(OtherVoiceImportArguments.parse(["app", "--import-voice-style", "x.wav", "--style", "tired", "--mic-name", "M"]) == nil,
              "and the other-voice parser doesn't take a style import")
        check(parse(["app", "--import-voice-style", "x.wav", "--style", "mumbling", "--mic-name", "Wireless microphone"])
              == .success(VoiceStyleImportArguments(wav: "x.wav", kind: .mumbling, micUID: nil, micName: "Wireless microphone", dataDir: nil)),
              "a full style import")
        check(parse(["app", "--import-voice-style", "x.wav", "--style", "bursts", "--mic-uid", "U", "--data-dir", "/tmp/d"])
              == .success(VoiceStyleImportArguments(wav: "x.wav", kind: .bursts, micUID: "U", micName: nil, dataDir: "/tmp/d")),
              "mic by UID, other folder")
        func failure(_ a: [String]) -> String? {
            if case let .failure(e)? = parse(a) { return e.message }
            return nil
        }
        check(failure(["app", "--import-voice-style", "x.wav", "--mic-name", "M"])?.contains("--style") == true, "missing --style refused")
        let unknown = failure(["app", "--import-voice-style", "x.wav", "--style", "shouting", "--mic-name", "M"])
        check(unknown?.contains("dictating, mumbling, chewing, tired, drinking, bursts") == true, "an unknown kind is refused, naming the kinds")
        check(unknown?.contains("shouting") == false, "the error never echoes what was typed")
        check(failure(["app", "--import-voice-style", "x.wav", "--style", "tired", "--mic-name", "M", "--mic-uid", "U"])?
              .contains("not both") == true, "both mic flags refused")
        check(failure(["app", "--import-voice-style", "x.wav", "--style", "tired"])?.contains("--mic-name") == true, "no mic refused")
        check(failure(["app", "--import-voice-style", "--style", "tired", "--mic-name", "M"]) != nil, "no file refused")
        check(failure(["app", "--import-voice-style", "x.wav", "--style", "--mic-name", "M"]) != nil, "a flag without a value refused")
        check(failure(["app", "--import-voice-style", "x.wav", "--style", "tired", "--style", "chewing", "--mic-name", "M"]) != nil,
              "a flag given twice refused")
        check(failure(["app", "--import-voice-style", "x.wav", "--style", "tired", "--mic-name", "M", "--import-other-voice", "y.wav"])?
              .contains("one at a time") == true, "both imports at once refused")
        check(failure(["app", "--import-voice-style", "x.wav", "--style", "tired", "--mic-name", "M", "--label", "Pat"]) != nil,
              "a style has no label (a colleague's flag is refused, never stored)")
    }

    // MARK: Session-ended line

    static func summary() {
        var h = [Int](repeating: 0, count: 100)
        check(VoiceMatchSummary.line(histogram: [], wins: MatchWins()) == "", "no speaker gate ran: nothing appended")
        check(VoiceMatchSummary.line(histogram: h, wins: MatchWins()) == "", "an all-zero histogram: nothing appended")
        // 5 windows: 0.30, 0.41, 0.48, 0.52, 0.60: median 0.48.
        for b in [30, 41, 48, 52, 60] { h[b] += 1 }
        var w = MatchWins()
        w.training = 2
        w.styles[.mumbling] = 1
        check(VoiceMatchSummary.line(histogram: h, wins: w)
              == ", voice match median 0.48 over 5 windows (3 as you), matched as: training 67%, mumbling 33%",
              "median, windows, as-you count and shares: \(VoiceMatchSummary.line(histogram: h, wins: w))")
        // Even count: the lower middle window's bin.
        h[70] += 1
        check(VoiceMatchSummary.line(histogram: h, wins: w).hasPrefix(", voice match median 0.48 over 6 windows"), "even count: lower middle")
        // Only styles that won show, in the kinds' order; training always shows.
        var w2 = MatchWins()
        w2.styles[.tired] = 15
        w2.styles[.mumbling] = 21
        w2.training = 64
        w2.styles[.chewing] = 0
        let line2 = VoiceMatchSummary.line(histogram: h, wins: w2)
        check(line2.hasSuffix("(100 as you), matched as: training 64%, mumbling 21%, tired 15%"), "the plan's example: \(line2)")
        var w3 = MatchWins()
        w3.styles[.bursts] = 4
        check(VoiceMatchSummary.line(histogram: h, wins: w3).hasSuffix("matched as: training 0%, dictation bursts 100%"),
              "training shows even at 0%")
        check(VoiceMatchSummary.line(histogram: h, wins: MatchWins()).hasSuffix("over 6 windows (0 as you)"),
              "none as him: no shares")
        // Never label text: only the fixed words and the kinds' names.
        var allWords = Set(["voice", "match", "median", "over", "windows", "as", "you", "matched", "training"])
        for k in VoiceStyleKind.allCases { for word in k.summaryName.split(separator: " ") { allWords.insert(String(word)) } }
        var all = MatchWins()
        all.training = 1
        for k in VoiceStyleKind.allCases { all.styles[k] = 1 }
        let words = VoiceMatchSummary.line(histogram: h, wins: all)
            .components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty }
        check(words.allSatisfy { allWords.contains($0) }, "only fixed words and kind names: \(words.filter { !allWords.contains($0) })")
        // Clamped bins: a histogram longer or odd never traps.
        check(VoiceMatchSummary.line(histogram: [0, 0, 3], wins: MatchWins()).hasPrefix(", voice match median 0.02 over 3 windows"),
              "a short histogram still reads")
    }

    static func winTally() {
        // Session starts with mumbling and tired in the gate (slots 1 and 2).
        var t = StyleWinTally(slots: [.mumbling, .tired])
        // Cumulative wins from the processor: training 10, slot 1 4, slot 2 2.
        var w = t.totals(cumulative: [10, 4, 2, 0, 0, 0, 0])
        check(w.training == 10 && w.styles[.mumbling] == 4 && w.styles[.tired] == 2, "slots map to the kinds in the gate")
        // Mid-session the gate's styles change to dictating, mumbling, tired (slots shift).
        t.reslot([.dictating, .mumbling, .tired], cumulative: [10, 4, 2, 0, 0, 0, 0])
        w = t.totals(cumulative: [15, 7, 6, 1, 0, 0, 0])
        check(w.training == 15, "training keeps counting")
        check(w.styles[.dictating] == 3, "new slot 1 (dictating): 3 since the change")
        check(w.styles[.mumbling] == 4 + 4, "mumbling: 4 before (slot 1) and 4 after (slot 2)")
        check(w.styles[.tired] == 2 + 1, "tired: 2 before (slot 2) and 1 after (slot 3)")
        // No change: re-slotting with the same kinds changes nothing.
        var u = StyleWinTally(slots: [.chewing])
        u.reslot([.chewing], cumulative: [1, 1])
        check(u.totals(cumulative: [2, 3]).styles[.chewing] == 3, "same slots: nothing moves")
        // Nothing yet (no speaker gate): empty.
        check(StyleWinTally(slots: []).totals(cumulative: []) == MatchWins(), "no wins: nothing")
        // A count that went backwards (a new processor) never goes negative.
        var v = StyleWinTally(slots: [.tired])
        v.reslot([.tired], cumulative: [5, 5])
        check(v.totals(cumulative: [1, 1]).styles[.tired, default: 0] >= 0 && v.totals(cumulative: [1, 1]).training >= 0, "never negative")
    }

    // MARK: Reasons in plain words (Settings) and in the log (no labels)

    static func reasons() {
        let names = ["v2": "Colleague 2"]
        let label: (String) -> String? = { names[$0] }
        check(VoiceStyleText.settingsLine(.inUse, colleagueLabel: label) == "In use", "in use")
        check(VoiceStyleText.settingsLine(.checking, colleagueLabel: label) == "Checking…", "checking")
        check(VoiceStyleText.settingsLine(.notRecorded, colleagueLabel: label) == "Not recorded", "not recorded")
        check(VoiceStyleText.settingsLine(.refused(.givesCredit("v2", 0.05)), colleagueLabel: label)
              == "Not used: too close to Colleague 2", "a style that would credit a colleague")
        check(VoiceStyleText.settingsLine(.refused(.mutedBy("v2", 0.04)), colleagueLabel: label)
              == "Not used: too close to Colleague 2", "a colleague who'd mute the style")
        check(VoiceStyleText.settingsLine(.refused(.givesCredit("gone", 0.05)), colleagueLabel: label)
              == "Not used: too close to a colleague", "a colleague no longer listed")
        check(VoiceStyleText.settingsLine(.refused(.notYou(0.3)), colleagueLabel: label)
              == "Not used: doesn't sound like your training", "not him")
        check(VoiceStyleText.settingsLine(.refused(.wrongSize), colleagueLabel: label).hasPrefix("Not used: "), "size mismatch")
        check(VoiceStyleText.settingsLine(.waitingForTraining, colleagueLabel: label)
              == "Not used until your own voice is trained and checked on this mic", "no training yet")
        check(VoiceStyleText.settingsLine(.failed("the recording couldn't be read. Record it again."), colleagueLabel: label)
              == "Not used: the recording couldn't be read. Record it again.", "a failed check")
        // Logs: by number, never the label.
        let number: (String) -> Int? = { $0 == "v2" ? 2 : nil }
        check(VoiceStyleText.logLine(.inUse, colleagueNumber: number) == "in use", "log: in use")
        let credit = VoiceStyleText.logLine(.refused(.givesCredit("v2", 0.05)), colleagueNumber: number)
        check(credit == "NOT used: would let other voice 2 through on 5% of its windows", "log: credit by number: \(credit)")
        check(!credit.contains("Colleague"), "log never has the label")
        check(VoiceStyleText.logLine(.refused(.mutedBy("v2", 0.04)), colleagueNumber: number)
              == "NOT used: other voice 2 would mute 4% of its windows", "log: muted by number")
        check(VoiceStyleText.logLine(.refused(.notYou(0.30)), colleagueNumber: number)
              == "NOT used: doesn't sound like your training (likeness 0.30)", "log: not him")
        check(VoiceStyleText.logLine(.refused(.givesCredit("x", 0.05)), colleagueNumber: number).contains("an other voice"),
              "log: unknown colleague")
        // The state from the pieces.
        check(VoiceStyleText.state(recorded: false, check: nil, ownerReady: true, use: nil) == .notRecorded, "state: not recorded")
        check(VoiceStyleText.state(recorded: true, check: .checking, ownerReady: true, use: nil) == .checking, "state: checking")
        check(VoiceStyleText.state(recorded: true, check: nil, ownerReady: false, use: nil) == .waitingForTraining, "state: no training")
        check(VoiceStyleText.state(recorded: true, check: .ready, ownerReady: true, use: .usable) == .inUse, "state: in use")
        check(VoiceStyleText.state(recorded: true, check: .ready, ownerReady: true, use: .notYou(0.2)) == .refused(.notYou(0.2)),
              "state: refused")
        check(VoiceStyleText.state(recorded: true, check: .failed("x."), ownerReady: true, use: nil) == .failed("x."), "state: failed")
    }

    static func ownerCheckLog() {
        check(VoiceMatchLog.ownerCheckSuffix(legacyProfileKept: true) == " (TitaNet-small; the 1.6.x profile is kept for rollback)",
              "first launch: the 1.6.x profile is kept")
        check(VoiceMatchLog.ownerCheckSuffix(legacyProfileKept: false) == " (TitaNet-small)", "a new training: matcher only")
    }
}

/// VoiceGate.maxOwnerStyles, without compiling VoiceGate (it needs the models).
let VoiceGate_maxOwnerStyles = 6
