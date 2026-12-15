// Unit test for "other voices to reject" (1.5.0) and the speaker gate's onset level rule:
// the decision rule the live gate and the replay report use, the stretch rules (a colleague
// can't close a stretch confirmed as him; a stretch opened only by the lowered first-match bar
// closes at once), the panel readout, the guard against colleague profiles that would veto
// him, labels, the import's arguments, the per-mic store (round trip, delete, owner-only files,
// mics kept apart, an unreadable list refuses changes, the lock, the sweep of unlisted files)
// (App/Sources/VoiceIsolator/GateRules.swift, OtherVoices.swift; pure, no audio, no models).
// The store runs in a fresh temporary folder, never the app's own:
//   swiftc -parse-as-library App/Sources/VoiceIsolator/GateRules.swift App/Sources/VoiceIsolator/OtherVoices.swift \
//     Tests/other_voices_test.swift -o /tmp/other_voices_test && /tmp/other_voices_test
import Foundation

@main
enum OtherVoicesTest {
    static var failures = 0

    static func check(_ ok: Bool, _ what: String, line: Int = #line) {
        if !ok {
            failures += 1
            print("FAIL (line \(line)): \(what)")
        }
    }

    static func main() {
        decisionRule()
        firstMatchRule()
        stretchRules()
        readout()
        onsetRule()
        likenessGuard()
        ownerVetoGuard()
        labels()
        importArguments()
        store()
        storeRobustness()
        locks()
        if failures > 0 {
            print("other_voices_test: \(failures) failure(s)")
            exit(1)
        }
        print("other_voices_test: all passed")
    }

    // MARK: First match of a fresh stretch

    static func firstMatchRule() {
        let thr: Float = 0.433
        // With other voices trained, the first match needs only 0.30 (his real doubted starts
        // scored 0.31 and 0.32); later matches keep his threshold.
        check(GateRules.matchThreshold(personal: thr, firstMatch: true, otherVoicesTrained: true) == 0.30,
              "first match with other voices: bar 0.30")
        check(GateRules.voiceMatch(ownerSimilarity: 0.31, threshold: GateRules.matchThreshold(
            personal: thr, firstMatch: true, otherVoicesTrained: true), otherSimilarities: [0.05]).isHim,
              "a real doubted start (0.31) passes the first match when he is closest")
        check(!GateRules.voiceMatch(ownerSimilarity: 0.31, threshold: GateRules.matchThreshold(
            personal: thr, firstMatch: true, otherVoicesTrained: true), otherSimilarities: [0.40]).isHim,
              "the veto still applies to the first match")
        check(GateRules.matchThreshold(personal: thr, firstMatch: false, otherVoicesTrained: true) == thr,
              "later matches keep his threshold")
        check(GateRules.matchThreshold(personal: thr, firstMatch: true, otherVoicesTrained: false) == thr,
              "no other voices: first match unchanged (1.4.2)")
        check(GateRules.matchThreshold(personal: 0.25, firstMatch: true, otherVoicesTrained: true) == 0.25,
              "never raises a personal threshold that is already lower")
    }

    // MARK: The decision rule

    static func decisionRule() {
        let thr: Float = 0.433
        // No other voices: exactly 1.4.2 (similarity at or above his threshold), on a sweep
        // that includes the threshold itself and values either side of it.
        var sweep: [Float] = [-1, -0.2, 0, 0.2, 0.43, thr, 0.434, 0.5, 0.9, 1]
        for k in 0..<200 { sweep.append(Float(k) / 100 - 1) }
        for s in sweep {
            let d = GateRules.voiceMatch(ownerSimilarity: s, threshold: thr, otherSimilarities: [])
            check(d.isHim == (s >= thr), "no other voices: \(s) is him exactly when >= threshold (1.4.2)")
            check(d.closerTo == nil && !d.vetoed, "no other voices: never a colleague")
        }

        // Him, clearly ahead of the colleagues: open.
        var d = GateRules.voiceMatch(ownerSimilarity: 0.62, threshold: thr, otherSimilarities: [0.10, 0.25])
        check(d.isHim && !d.vetoed && d.closerTo == nil, "him ahead of colleagues counts as him")

        // The 15 Dec leak: just over his threshold (0.45) but closer to colleague B (0.60).
        d = GateRules.voiceMatch(ownerSimilarity: 0.45, threshold: thr, otherSimilarities: [0.12, 0.60])
        check(!d.isHim, "a colleague who wins closes the gate")
        check(d.vetoed, "counted as a colleague veto (over his threshold, colleague closer)")
        check(d.closerTo == 1, "names the colleague that won (index 1)")

        // Under his threshold and a colleague closer: not him, said as the colleague, not a veto
        // (1.4.2 would have closed too).
        d = GateRules.voiceMatch(ownerSimilarity: 0.20, threshold: thr, otherSimilarities: [0.55])
        check(!d.isHim && !d.vetoed && d.closerTo == 0, "under threshold, colleague closer: closed, named, no veto")

        // Under his threshold and nobody closer: plain "not you".
        d = GateRules.voiceMatch(ownerSimilarity: 0.20, threshold: thr, otherSimilarities: [0.05])
        check(!d.isHim && !d.vetoed && d.closerTo == nil, "under threshold, no colleague closer: not you")

        // Margin: the default is 0, so a tie goes to him (>= margin) and a hair more to them.
        check(GateRules.otherVoiceMargin == -0.05, "margin is -0.05 (controller ruling from his real overlap recordings)")
        d = GateRules.voiceMatch(ownerSimilarity: 0.5, threshold: thr, otherSimilarities: [0.5], margin: 0)
        check(d.isHim, "tie with a colleague at margin 0 counts as him")
        d = GateRules.voiceMatch(ownerSimilarity: 0.5, threshold: thr, otherSimilarities: [0.5001], margin: 0)
        check(!d.isHim && d.vetoed, "margin 0: colleague a hair closer vetoes")
        d = GateRules.voiceMatch(ownerSimilarity: 0.5, threshold: thr, otherSimilarities: [0.54])
        check(d.isHim, "default -0.05: a colleague 0.04 closer doesn't win")
        d = GateRules.voiceMatch(ownerSimilarity: 0.5, threshold: thr, otherSimilarities: [0.56])
        check(!d.isHim && d.vetoed && d.closerTo == 0, "default -0.05: a colleague 0.06 closer wins")
        // A positive margin asks for room; a negative one gives colleagues room.
        d = GateRules.voiceMatch(ownerSimilarity: 0.5, threshold: thr, otherSimilarities: [0.45], margin: 0.1)
        check(!d.isHim && d.vetoed && d.closerTo == 0, "margin 0.1: 0.05 ahead is not enough")
        d = GateRules.voiceMatch(ownerSimilarity: 0.5, threshold: thr, otherSimilarities: [0.38], margin: 0.1)
        check(d.isHim, "margin 0.1: 0.12 ahead is enough")
        d = GateRules.voiceMatch(ownerSimilarity: 0.5, threshold: thr, otherSimilarities: [0.55], margin: -0.1)
        check(d.isHim, "margin -0.1: a colleague 0.05 closer is tolerated")

        // The colleague named is the best one, whatever the order.
        d = GateRules.voiceMatch(ownerSimilarity: 0.44, threshold: thr, otherSimilarities: [0.50, 0.70, 0.60])
        check(d.closerTo == 1, "the best colleague is named")
        // Never opens below his threshold, however far ahead of colleagues.
        d = GateRules.voiceMatch(ownerSimilarity: 0.40, threshold: thr, otherSimilarities: [-0.5])
        check(!d.isHim, "below his threshold stays closed even far ahead of colleagues")
    }

    // MARK: Onset level rule

    static func onsetRule() {
        // Controller ruling 15 Dec 2026: 9 dB (was 12).
        check(GateRules.onsetWindowDB == 9, "onset window is 9 dB")
        let his: Float = -25
        check(!GateRules.onsetPasses(levelDB: his - 10.5, speechLevelDB: his),
              "an onset 10.5 dB below his level is not passed on level alone")
        check(GateRules.onsetPasses(levelDB: his - 8.9, speechLevelDB: his), "8.9 dB below is passed")
        check(GateRules.onsetPasses(levelDB: his - 9, speechLevelDB: his), "exactly 9 dB below is passed")
        check(GateRules.onsetPasses(levelDB: his - 2.8, speechLevelDB: his), "his quietest real start (-2.8 dB) is passed")
        check(GateRules.onsetPasses(levelDB: his + 9.6, speechLevelDB: his), "his loudest real start (+9.6 dB) is passed")
    }

    // MARK: "Sounds like you" guard

    static func likenessGuard() {
        // Second check: profile likeness, pinned at its boundary (review mutants: 0.30, "<=").
        check(GateRules.tooLikeOwner == 0.75, "likeness guard is 0.75")
        let owner = GateRules.OwnerVoice(embedding: unit([1, 0, 0, 0]), windows: [unit([1, 0, 0, 0])], windowSimilarities: [0.9])
        func cand(_ cos: Float, _ id: String = "c") -> GateRules.OtherVoiceCandidate {
            // A unit vector at exactly this cosine to the owner.
            GateRules.OtherVoiceCandidate(id: id, embedding: [cos, (1 - cos * cos).squareRoot(), 0, 0], poorQuality: false)
        }
        check(GateRules.use(of: cand(0.75), owner: owner) == .tooLikeYou(GateRules.likeness(cand(0.75).embedding, owner.embedding)),
              "likeness exactly 0.75 is refused")
        check(GateRules.use(of: cand(0.7499), owner: owner) == .usable, "likeness 0.7499 passes this check")
        check(GateRules.use(of: cand(0.95), owner: owner) != .usable, "a recording of him (0.95) is never used")
        check(GateRules.use(of: cand(0.31), owner: owner) == .usable, "0.31 (between the old mutant 0.30 and 0.75) passes")
        check(GateRules.usableOtherVoices([cand(0.21, "a"), cand(0.95, "b")], owner: owner).map(\.id) == ["a"],
              "only the usable ones reach the gate")
        check(GateRules.usableOtherVoices([cand(0.21, "a")], owner: nil).isEmpty,
              "without his voice on that mic nothing is used")
        check(GateRules.use(of: cand(0.21), owner: nil) == .noOwnerVoice, "said as 'no voice of yours'")
        let small = GateRules.OtherVoiceCandidate(id: "s", embedding: [1, 0, 0], poorQuality: false)
        check(GateRules.use(of: small, owner: owner) == .wrongSize, "a profile of another size is never used")
        var poor = cand(0.21); poor.poorQuality = true
        check(GateRules.use(of: poor, owner: owner) == .poorQuality, "a poor recording is never used")
        // Cosine normalises (review mutant: without normalisation non-unit vectors scale it).
        check(abs(GateRules.likeness([2, 0], [3, 0]) - 1) < 1e-6, "likeness normalises")
        check(abs(GateRules.likeness([1, 1], [2, 0]) - 0.70710677) < 1e-5, "likeness is the cosine")
    }

    // MARK: Main guard: would the colleague veto his own training windows? (review I1)

    static func ownerVetoGuard() {
        check(GateRules.maxOwnerVetoShare == 0.02, "at most 2% of his windows may be vetoed")
        // His 50 training windows, each at 0.6 leave-one-out similarity to him.
        let me = unit([1, 0, 0, 0])
        var windows: [[Float]] = [], sims: [Float] = []
        for k in 0..<50 { windows.append(unit([1, Float(k % 5) * 0.01, 0, 0])); sims.append(0.6) }
        // Candidate b sits on the 4th axis: every window scores ~0 against it.
        let clean = GateRules.OtherVoiceCandidate(id: "c", embedding: unit([0.3, 0, 0, 1]), poorQuality: false)
        var owner = GateRules.OwnerVoice(embedding: me, windows: windows, windowSimilarities: sims)
        check(GateRules.ownerVetoShare(owner: owner, candidate: clean.embedding) < 0.01, "a clean colleague vetoes none of his windows")
        check(GateRules.use(of: clean, owner: owner) == .usable, "a clean colleague is used")
        // One window (2%) whose own score is low enough that the candidate wins: still allowed.
        owner.windowSimilarities[0] = 0.0
        check(GateRules.ownerVetoShare(owner: owner, candidate: clean.embedding) == 0.02, "one window in 50 vetoed = 2%")
        check(GateRules.use(of: clean, owner: owner) == .usable, "exactly 2% is allowed")
        owner.windowSimilarities[1] = 0.0
        check(GateRules.use(of: clean, owner: owner) == .vetoesYou(0.04), "4% is refused")
        // The 30%-him recording (likeness under 0.75) that the review found passing: a profile
        // that scores his windows above his own reference is refused by this check.
        let partlyHim = GateRules.OtherVoiceCandidate(id: "p", embedding: unit([0.74, 0.67, 0, 0]), poorQuality: false)
        let real = GateRules.OwnerVoice(embedding: me, windows: (0..<25).map { _ in unit([0.8, 0.6, 0, 0]) },
                                        windowSimilarities: [Float](repeating: 0.8, count: 25))
        check(GateRules.likeness(partlyHim.embedding, me) < GateRules.tooLikeOwner, "under the likeness line")
        if case .vetoesYou = GateRules.use(of: partlyHim, owner: real) {} else { check(false, "but refused: it would veto him") }
        // No windows to check against: refused, never assumed safe.
        check(GateRules.ownerVetoShare(owner: GateRules.OwnerVoice(embedding: me, windows: [], windowSimilarities: []), candidate: clean.embedding) == 1,
              "no windows: treated as vetoing him")
    }

    // MARK: Labels

    static func labels() {
        check(OtherVoices.defaultLabel(existing: []) == "Colleague 1", "first default label")
        check(OtherVoices.defaultLabel(existing: ["Colleague 1"]) == "Colleague 2", "second default label")
        check(OtherVoices.defaultLabel(existing: ["Colleague 2", "Sam"]) == "Colleague 1", "first unused number")
        check(OtherVoices.cleanLabel("  ") == nil, "blank label rejected")
        check(OtherVoices.cleanLabel("  Pat \n") == "Pat", "label trimmed")
        check(OtherVoices.cleanLabel(String(repeating: "x", count: 100))?.count == OtherVoices.maxLabelLength, "label capped")
        check(OtherVoices.maxPerMic == 6, "up to 6 per mic")
        // One line, no control characters (review M4).
        check(OtherVoices.cleanLabel("Pat\nSmith\t\u{07}x") == "Pat Smith x", "line breaks and control characters become spaces")
        check(OtherVoices.cleanLabel("A  \r\n  B") == "A B", "runs collapse")
        check(OtherVoices.cleanLabel("\u{1B}[31m") == "[31m", "escape removed")
        check(OtherVoices.cleanLabel("\n\t") == nil, "only control characters: blank")
    }

    // MARK: Import arguments (review M1)

    static func importArguments() {
        check(OtherVoiceImportArguments.parse(["app"]) == nil, "a normal launch isn't an import")
        let ok = OtherVoiceImportArguments.parse(["app", "--import-other-voice", "a.wav", "--mic-name", "Mic", "--label", "Pat"])
        check(ok == .success(OtherVoiceImportArguments(wav: "a.wav", micUID: nil, micName: "Mic", label: "Pat", dataDir: nil)), "parsed")
        func fails(_ a: [String], _ what: String) {
            if case .failure? = OtherVoiceImportArguments.parse(["app"] + a) {} else { check(false, what) }
        }
        fails(["--import-other-voice", "a.wav", "--mic-name", "Mic", "--data-dir"], "--data-dir without a value is an error (never the real folder)")
        fails(["--import-other-voice", "a.wav", "--mic-name", "Mic", "--data-dir", "--label", "x"], "a flag can't be a value")
        fails(["--import-other-voice", "a.wav"], "a mic is required")
        fails(["--import-other-voice", "a.wav", "--mic-name", "A", "--mic-uid", "B"], "not both mic flags")
        fails(["--import-other-voice"], "the file is required")
        fails(["--import-other-voice", "a.wav", "--mic-name", "A", "--mic-name", "B"], "a flag twice")
    }

    // MARK: Store

    static func store() {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("other-voices-test-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = OtherVoiceStore(directory: dir)

        let micA = "SyntheticMicA-UID", micB = "SyntheticMicB-UID"
        let s1 = (0..<(48000 * 4)).map { Float(sin(Double($0) * 0.01)) * 0.1 }
        let s2 = (0..<(48000 * 5)).map { Float(cos(Double($0) * 0.02)) * 0.1 }
        let s3 = (0..<(48000 * 4)).map { Float($0 % 100) / 1000 }
        check(store.all(micUID: micA).isEmpty, "empty store")

        guard let v1 = try? store.save(s1, micUID: micA, label: "Colleague 1"),
              let v2 = try? store.save(s2, micUID: micA, label: "Colleague 2"),
              let v3 = try? store.save(s3, micUID: micB, label: "Colleague 1")
        else { check(false, "saves succeed"); return }

        // Round trip, in training order, per mic.
        check(store.all(micUID: micA).map(\.id) == [v1.id, v2.id], "mic A lists its two, in order")
        check(store.all(micUID: micB).map(\.id) == [v3.id], "mic B lists only its own")
        check(store.all(micUID: "OtherMic").isEmpty, "an untrained mic lists none")
        check(store.load(v1) == s1 && store.load(v2) == s2 && store.load(v3) == s3, "samples read back byte-exact")
        check(store.all(micUID: micA).map(\.label) == ["Colleague 1", "Colleague 2"], "labels read back")

        // Files: owner-only, and the mic UID is not stored in clear anywhere.
        for f in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] {
            let path = dir.appendingPathComponent(f).path
            let perms = (try? FileManager.default.attributesOfItem(atPath: path))?[.posixPermissions] as? Int
            check(perms == 0o600, "\(f) is owner-only (got \(String(perms ?? -1, radix: 8)))")
            let bytes = (try? Data(contentsOf: URL(fileURLWithPath: path))) ?? Data()
            check(bytes.range(of: Data(micA.utf8)) == nil && !f.contains(micA), "\(f) doesn't hold the mic UID")
        }

        // A fresh store on the same folder sees the same (survives a restart).
        let again = OtherVoiceStore(directory: dir)
        check(again.all(micUID: micA).map(\.id) == [v1.id, v2.id], "index survives a restart")

        // Rename.
        check(store.rename(id: v2.id, to: "Pat"), "rename succeeds")
        check(store.all(micUID: micA).map(\.label) == ["Colleague 1", "Pat"], "renamed label kept")
        check(!store.rename(id: v2.id, to: "   "), "blank rename refused")
        check(store.all(micUID: micA)[1].label == "Pat", "blank rename changes nothing")

        // Delete: the sample comes back (for its cached profile to be forgotten), the file goes,
        // the other mic is untouched.
        let profile1 = store.profileURL(sampleKey: OtherVoices.sampleKey(s1))
        check(StoreHelp.touch(profile1), "a cached profile for voice 1 exists")
        let removed = store.delete(id: v1.id)
        check(removed?.id == v1.id && removed?.sampleKey == OtherVoices.sampleKey(s1), "delete returns the entry with its key")
        check(!FileManager.default.fileExists(atPath: profile1.path), "delete removes its cached profile")
        check(store.all(micUID: micA).map(\.id) == [v2.id], "deleted voice gone from the list")
        check(!FileManager.default.fileExists(atPath: store.sampleURL(v1).path), "deleted sample file gone")
        check(store.all(micUID: micB).map(\.id) == [v3.id], "mic B untouched by a delete on mic A")
        check(store.delete(id: "no-such-id") == nil, "deleting an unknown id is a no-op")

        // A missing sample file drops the entry from the list (never a voice without a recording).
        try? FileManager.default.removeItem(at: store.sampleURL(v2))
        check(store.all(micUID: micA).isEmpty, "entry without its file isn't listed")

        // Too short to be a training: refused, nothing written.
        check((try? store.save([Float](repeating: 0.1, count: 48000), micUID: micA, label: "X")) == nil,
              "a 1 s sample is refused")
        check(store.all(micUID: micA).isEmpty, "refused save leaves nothing")

        // At most maxPerMic per mic.
        for k in 0..<OtherVoices.maxPerMic { _ = try? store.save(s1.map { $0 + Float(k) * 1e-4 }, micUID: micB, label: "C\(k)") }
        check(store.all(micUID: micB).count == OtherVoices.maxPerMic, "filled to the cap (one was there already)")
        check((try? store.save(s1, micUID: micB, label: "One too many")) == nil, "save over the cap refused")
    }

    // MARK: Stretch rules (review C1 and the first-match hole)

    static func stretchRules() {
        let thr: Float = 0.433
        // No other voices: 1.4.2's transitions exactly.
        var s = GateRules.Stretch()
        var st = GateRules.step(&s, ownerSimilarity: 0.6, personalThreshold: thr, otherSimilarities: [])
        check(st.action == .openLookAhead && s.verdict == .him, "1.4.2: first match him opens")
        st = GateRules.step(&s, ownerSimilarity: 0.3, personalThreshold: thr, otherSimilarities: [])
        check(st.action == .none && s.verdict == .notHim, "1.4.2: a later not-him only stops new frames")
        st = GateRules.step(&s, ownerSimilarity: 0.5, personalThreshold: thr, otherSimilarities: [])
        check(st.action == .openLookAhead, "1.4.2: him again opens")
        s = GateRules.Stretch()
        st = GateRules.step(&s, ownerSimilarity: 0.3, personalThreshold: thr, otherSimilarities: [])
        check(st.action == .closeStretch, "1.4.2: first match not him closes the stretch")
        // Sweep: with no other voices the verdict is exactly "sim >= threshold", any history.
        s = GateRules.Stretch()
        for k in 0..<300 {
            let sim = Float((k * 37) % 100) / 100
            _ = GateRules.step(&s, ownerSimilarity: sim, personalThreshold: thr, otherSimilarities: [])
            check(s.verdict == (sim >= thr ? .him : .notHim), "no other voices: verdict is sim >= threshold (\(sim))")
            check(!s.provisional, "no other voices: never provisional")
        }

        // C1: confirmed as him, then a colleague talks over him (closer to the colleague, his
        // own score still over his threshold): stays him, not a veto, nothing closes.
        s = GateRules.Stretch()
        _ = GateRules.step(&s, ownerSimilarity: 0.62, personalThreshold: thr, otherSimilarities: [0.1])
        check(s.confirmed, "a window at his threshold confirms the stretch")
        st = GateRules.step(&s, ownerSimilarity: 0.48, personalThreshold: thr, otherSimilarities: [0.55])
        check(st.decision.isHim && !st.decision.vetoed && st.action == .none && s.verdict == .him,
              "confirmed: one colleague-closer window can't close or veto his stretch")
        // His own below-threshold windows still stop it as in 1.4.2 (and break a veto run).
        st = GateRules.step(&s, ownerSimilarity: 0.30, personalThreshold: thr, otherSimilarities: [0.55])
        check(!st.decision.isHim && st.action == .none && s.verdict == .notHim, "confirmed: his own low score stops new frames (1.4.2)")
        st = GateRules.step(&s, ownerSimilarity: 0.50, personalThreshold: thr, otherSimilarities: [0.20])
        check(st.decision.isHim && st.action == .openLookAhead && s.confirmed, "confirmed: back over his threshold reopens")

        // Lapse (review round 2, N1): K vetoed windows in a row end the confirmation.
        check(GateRules.confirmationLapseWindows == 2, "lapse after 2 vetoed windows (controller ruling)")
        s = GateRules.Stretch()
        _ = GateRules.step(&s, ownerSimilarity: 0.62, personalThreshold: thr, otherSimilarities: [0.1])
        st = GateRules.step(&s, ownerSimilarity: 0.46, personalThreshold: thr, otherSimilarities: [0.60])
        check(st.decision.isHim && s.confirmed && s.vetoRun == 1, "1st colleague-closer window: still his (one mixed window can't cut him)")
        st = GateRules.step(&s, ownerSimilarity: 0.46, personalThreshold: thr, otherSimilarities: [0.60])
        check(!st.decision.isHim && st.decision.vetoed && !s.confirmed && st.action == .none && s.verdict == .notHim,
              "2nd in a row: confirmation lapses, the colleague is kept out (his tail and hold untouched)")
        st = GateRules.step(&s, ownerSimilarity: 0.46, personalThreshold: thr, otherSimilarities: [0.60])
        check(!st.decision.isHim && st.decision.vetoed, "after the lapse the veto applies as before confirmation")
        st = GateRules.step(&s, ownerSimilarity: 0.60, personalThreshold: thr, otherSimilarities: [0.20])
        check(st.decision.isHim && s.confirmed && s.vetoRun == 0 && st.action == .openLookAhead, "him again: confirmed afresh")
        // A run is broken by a window that isn't vetoed.
        s = GateRules.Stretch()
        _ = GateRules.step(&s, ownerSimilarity: 0.62, personalThreshold: thr, otherSimilarities: [0.1])
        _ = GateRules.step(&s, ownerSimilarity: 0.46, personalThreshold: thr, otherSimilarities: [0.60])
        _ = GateRules.step(&s, ownerSimilarity: 0.60, personalThreshold: thr, otherSimilarities: [0.20])
        st = GateRules.step(&s, ownerSimilarity: 0.46, personalThreshold: thr, otherSimilarities: [0.60])
        check(st.decision.isHim && s.confirmed && s.vetoRun == 1, "vetoed, him, vetoed: no lapse (not in a row)")
        // Only vetoed windows (over his threshold, a colleague closer) count, in a row: a colleague
        // win under his threshold, or his own low window, breaks the run (the measured rule).
        s = GateRules.Stretch()
        _ = GateRules.step(&s, ownerSimilarity: 0.62, personalThreshold: thr, otherSimilarities: [0.1])
        _ = GateRules.step(&s, ownerSimilarity: 0.46, personalThreshold: thr, otherSimilarities: [0.60])
        _ = GateRules.step(&s, ownerSimilarity: 0.30, personalThreshold: thr, otherSimilarities: [0.60])
        check(s.vetoRun == 0 && s.confirmed, "a colleague win under his threshold breaks the run")
        // K = 0: confirmation never lapses (the round-1 structural rule).
        s = GateRules.Stretch()
        _ = GateRules.step(&s, ownerSimilarity: 0.62, personalThreshold: thr, otherSimilarities: [0.1], lapseAfter: 0)
        for _ in 0..<10 {
            st = GateRules.step(&s, ownerSimilarity: 0.46, personalThreshold: thr, otherSimilarities: [0.60], lapseAfter: 0)
            check(st.decision.isHim && s.confirmed, "lapse off: a confirmed stretch stays his")
        }
        // K = 3.
        s = GateRules.Stretch()
        _ = GateRules.step(&s, ownerSimilarity: 0.62, personalThreshold: thr, otherSimilarities: [0.1], lapseAfter: 3)
        _ = GateRules.step(&s, ownerSimilarity: 0.46, personalThreshold: thr, otherSimilarities: [0.60], lapseAfter: 3)
        st = GateRules.step(&s, ownerSimilarity: 0.46, personalThreshold: thr, otherSimilarities: [0.60], lapseAfter: 3)
        check(st.decision.isHim && s.confirmed, "K=3: two vetoed windows aren't enough")
        st = GateRules.step(&s, ownerSimilarity: 0.46, personalThreshold: thr, otherSimilarities: [0.60], lapseAfter: 3)
        check(!st.decision.isHim && !s.confirmed, "K=3: the third lapses")

        // Not yet confirmed: the colleague veto applies (the leak this feature removes).
        s = GateRules.Stretch()
        st = GateRules.step(&s, ownerSimilarity: 0.45, personalThreshold: thr, otherSimilarities: [0.60])
        check(!st.decision.isHim && st.decision.vetoed && st.action == .closeStretch && !s.confirmed,
              "unconfirmed: a colleague who wins closes the stretch")
        st = GateRules.step(&s, ownerSimilarity: 0.47, personalThreshold: thr, otherSimilarities: [0.60])
        check(!st.decision.isHim && st.decision.vetoed, "unconfirmed: later windows still vetoed")

        // First-match hole: opened only by the lowered bar (0.31 < his 0.433).
        s = GateRules.Stretch()
        st = GateRules.step(&s, ownerSimilarity: 0.31, personalThreshold: thr, otherSimilarities: [0.05])
        check(st.decision.isHim && st.action == .openLookAhead && s.provisional && !s.confirmed,
              "lowered first match opens, provisionally")
        st = GateRules.step(&s, ownerSimilarity: 0.35, personalThreshold: thr, otherSimilarities: [0.05])
        check(!st.decision.isHim && st.action == .closeStretch && !s.provisional,
              "provisional, next window not him: closes at once, look-ahead included (no hold)")
        // ...and confirmed when the next window is him.
        s = GateRules.Stretch()
        _ = GateRules.step(&s, ownerSimilarity: 0.31, personalThreshold: thr, otherSimilarities: [0.05])
        st = GateRules.step(&s, ownerSimilarity: 0.55, personalThreshold: thr, otherSimilarities: [0.05])
        check(st.decision.isHim && st.action == .none && s.confirmed && !s.provisional, "provisional then him: confirmed")
        // A provisional stretch is not confirmed: a colleague can still close it.
        s = GateRules.Stretch()
        _ = GateRules.step(&s, ownerSimilarity: 0.31, personalThreshold: thr, otherSimilarities: [0.05])
        st = GateRules.step(&s, ownerSimilarity: 0.50, personalThreshold: thr, otherSimilarities: [0.60])
        check(st.decision.vetoed && st.action == .closeStretch, "provisional then a colleague wins: closes")
    }

    // MARK: Panel readout

    static func readout() {
        func line(_ sim: Float, _ him: Bool, _ prov: Bool, _ closer: String?, _ open: Bool) -> String {
            GateRules.readoutLine(similarity: sim, countsAsHim: him, provisional: prov, closerTo: closer, open: open)
        }
        check(line(0.62, true, false, nil, true) == "Voice match 0.62 · you · gate open", "him, open")
        check(line(0.49, false, false, "Colleague 1", false) == "Voice match 0.49 · closer to Colleague 1 · gate closed", "colleague")
        check(line(0.33, true, true, nil, true) == "Voice match 0.33 · you (first check) · gate open", "provisional")
        check(line(0.30, false, false, nil, true) == "Voice match 0.30 · not you · gate closing", "his tail playing out")
        // Never "not you · gate open", whatever the inputs.
        for him in [false, true] { for prov in [false, true] { for open in [false, true] { for c in [nil, "X"] as [String?] {
            let l = line(0.4, him, prov, c, open)
            check(!(l.contains("not you") && l.contains("gate open")), "never 'not you · gate open': \(l)")
            check(!(c != nil && l.contains("gate open")), "never 'closer to … · gate open': \(l)")
        } } } }
    }

    // MARK: Store robustness (review I3, M7)

    static func storeRobustness() {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("other-voices-test-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = OtherVoiceStore(directory: dir)
        let mic = "SyntheticMicA-UID"
        let s1 = (0..<(48000 * 4)).map { Float(sin(Double($0) * 0.01)) * 0.1 }
        let s2 = (0..<(48000 * 4)).map { Float(cos(Double($0) * 0.03)) * 0.1 }
        guard let v1 = try? store.save(s1, micUID: mic, label: "A") else { check(false, "save"); return }

        // An unreadable list refuses every change (it would orphan the recordings it names).
        let good = (try? Data(contentsOf: store.indexURL)) ?? Data()
        try? Data("{not json".utf8).write(to: store.indexURL)
        check(!store.indexReadable, "corrupt list reported unreadable")
        do { _ = try store.save(s2, micUID: mic, label: "B"); check(false, "save over a corrupt list must fail") }
        catch { check((error as? OtherVoiceStore.Failure) == .indexUnreadable, "save refused: list unreadable") }
        check(!store.rename(id: v1.id, to: "C"), "rename refused on a corrupt list")
        check(store.delete(id: v1.id) == nil, "delete refused on a corrupt list")
        check(FileManager.default.fileExists(atPath: store.sampleURL(v1).path), "the recording is untouched")
        check(store.sweepUnlisted() == 0 && FileManager.default.fileExists(atPath: store.sampleURL(v1).path),
              "no sweep while the list is unreadable")
        check(StoreHelp.count(dir, prefix: OtherVoiceStore.samplePrefix) == 1, "no second recording written")
        try? good.write(to: store.indexURL)
        check(store.all(micUID: mic).map(\.id) == [v1.id], "list readable again: as before")

        // Sweep: recordings and profiles the list doesn't name go; listed ones stay.
        let orphanSample = dir.appendingPathComponent("\(OtherVoiceStore.samplePrefix)orphan.f32")
        let orphanProfile = store.profileURL(sampleKey: "0000-1")
        let keptProfile = store.profileURL(sampleKey: v1.sampleKey ?? "")
        let ownProfile = dir.appendingPathComponent("voice-profile-0000-1.json") // his: never touched
        for u in [orphanSample, orphanProfile, keptProfile, ownProfile] { _ = StoreHelp.touch(u) }
        check(store.sweepUnlisted() == 2, "two unlisted files swept")
        check(!FileManager.default.fileExists(atPath: orphanSample.path) && !FileManager.default.fileExists(atPath: orphanProfile.path),
              "unlisted recording and profile gone")
        check(FileManager.default.fileExists(atPath: keptProfile.path) && FileManager.default.fileExists(atPath: store.sampleURL(v1).path),
              "listed recording and its profile kept")
        check(FileManager.default.fileExists(atPath: ownProfile.path), "his own profiles are never swept")

        // The list can't be written: the recording just written is removed again (review M7).
        let tmpDir = URL(fileURLWithPath: store.indexURL.path + ".tmp")
        try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        do { _ = try store.save(s2, micUID: mic, label: "B"); check(false, "save must fail when the list can't be written") }
        catch { check((error as? OtherVoiceStore.Failure) == .writeFailed, "write failure reported") }
        check(StoreHelp.count(dir, prefix: OtherVoiceStore.samplePrefix) == 1, "no recording left behind by a failed save")
        try? FileManager.default.removeItem(at: tmpDir)

        // Concurrent writers (two imports at once): every recording ends up listed.
        let group = DispatchGroup()
        for k in 0..<4 {
            DispatchQueue.global().async(group: group) {
                let other = OtherVoiceStore(directory: dir)
                _ = try? other.save(s2.map { $0 + Float(k + 1) * 1e-3 }, micUID: "SyntheticMicB-\(k)", label: "R\(k)")
            }
        }
        group.wait()
        check(store.everything().count == 5, "four parallel saves all listed (got \(store.everything().count))")
        check(StoreHelp.count(dir, prefix: OtherVoiceStore.samplePrefix) == 5, "no orphan recordings after parallel saves")
    }

    // MARK: App-running lock (review M1)

    static func locks() {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("other-voices-test-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = OtherVoiceStore(directory: dir)
        guard case let .held(app) = store.tryHoldAppLock() else { check(false, "app takes its lock"); return }
        check(store.tryHoldImportLock() == nil, "an import is refused while the app runs")
        close(app)
        guard let imp = store.tryHoldImportLock() else { check(false, "import takes the lock with the app quit"); return }
        check(store.tryHoldAppLock() == .busy, "the app can't take it during an import")
        // Bounded wait (review round 2, m2): gives up after the timeout while the import holds on.
        let t0 = Date()
        check(store.waitForAppLock(timeout: 0.5) == .busy, "a held import lock: the wait gives up")
        let waited = Date().timeIntervalSince(t0)
        check(waited >= 0.45 && waited < 2, "gave up after about the timeout (\(waited) s)")
        // ...and succeeds as soon as the import finishes.
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { close(imp) }
        if case let .held(fd) = store.waitForAppLock(timeout: 5) { close(fd) } else { check(false, "the app gets the lock once the import ends") }
        // A lock file that can't be opened is reported as such, not as "an import is running".
        let bad = OtherVoiceStore(directory: dir.appendingPathComponent("no-such-folder"))
        if case .unavailable = bad.tryHoldAppLock() {} else { check(false, "unopenable lock file reported as unavailable") }
    }

    static func unit(_ v: [Float]) -> [Float] {
        let n = v.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return v.map { $0 / n }
    }
}

enum StoreHelp {
    static func touch(_ u: URL) -> Bool { FileManager.default.createFile(atPath: u.path, contents: Data("x".utf8)) }
    static func count(_ dir: URL, prefix: String) -> Int {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasPrefix(prefix) && !$0.hasSuffix(".tmp") }.count
    }
}
