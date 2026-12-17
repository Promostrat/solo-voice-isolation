// Unit test for "other voices to reject" (1.5.0) and the speaker gate's onset level rule:
// the decision rule the live gate and the replay report use, the stretch rules (a colleague
// can't close a stretch confirmed as him; a stretch opened only by the lowered first-match bar
// closes at once), the panel readout, the guard against colleague profiles that would veto
// him, labels, the import's arguments, the per-mic store (round trip, delete, owner-only files,
// mics kept apart, an unreadable list refuses changes, the lock, the sweep of unlisted files)
// (App/Sources/VoiceIsolator/GateRules.swift, OtherVoices.swift; pure, no audio, no models).
// 1.7.0: the voice matcher's constants (SpeakerModel.swift), his score as the best of his main
// training and his speaking styles, the style guards, and colleague profiles in the per-model folder.
// The store runs in a fresh temporary folder, never the app's own:
//   swiftc -parse-as-library App/Sources/VoiceIsolator/SpeakerModel.swift App/Sources/VoiceIsolator/GateRules.swift \
//     App/Sources/VoiceIsolator/OtherVoices.swift Tests/other_voices_test.swift -o "$TMPDIR/other_voices_test" \
//     && "$TMPDIR/other_voices_test"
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
        speakerModelSpec()
        firstMatchRule()
        ownerScoreRule()
        styleGuards()
        colleaguesUnchangedByStyles()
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
        // With other voices trained, the first match needs only the lowered bar (0.30 with ResNet,
        // 0.22 with TitaNet-small since 1.7.0); later matches keep his threshold.
        check(GateRules.matchThreshold(personal: thr, firstMatch: true, otherVoicesTrained: true) == 0.22,
              "first match with other voices: bar 0.22 (TitaNet-small)")
        check(GateRules.matchThreshold(personal: thr, firstMatch: true, otherVoicesTrained: true, bar: 0.30) == 0.30,
              "the bar is a parameter (ResNet's 0.30 still expressible)")
        // 1.7.0 (TitaNet, his rule threshold 0.369): a first window at 0.25 with colleagues trained
        // opens provisionally on the 0.22 bar; 0.20 doesn't.
        var s = GateRules.Stretch()
        var st = GateRules.step(&s, ownerSimilarity: 0.25, personalThreshold: 0.369, otherSimilarities: [0.05])
        check(st.decision.isHim && st.action == .openLookAhead && s.provisional && !s.confirmed,
              "first match 0.25 with colleagues: provisionally him at bar 0.22")
        s = GateRules.Stretch()
        st = GateRules.step(&s, ownerSimilarity: 0.20, personalThreshold: 0.369, otherSimilarities: [0.05])
        check(!st.decision.isHim && st.action == .closeStretch, "first match 0.20 with colleagues: not him")
        s = GateRules.Stretch()
        st = GateRules.step(&s, ownerSimilarity: 0.25, personalThreshold: 0.369, otherSimilarities: [0.05], firstMatchBar: 0.30)
        check(!st.decision.isHim, "the step takes the bar as a parameter (0.25 fails ResNet's 0.30)")
        s = GateRules.Stretch()
        st = GateRules.step(&s, ownerSimilarity: 0.25, personalThreshold: 0.369, otherSimilarities: [])
        check(!st.decision.isHim && st.action == .closeStretch, "no colleagues: the bar never applies (1.4.2)")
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
        check(GateRules.matchThreshold(personal: 0.20, firstMatch: true, otherVoicesTrained: true) == 0.20,
              "never raises a personal threshold that is already lower (0.20 under the 0.22 bar)")
    }

    // MARK: 1.7.0: the voice matcher's constants (SpeakerModelSpec)

    static func speakerModelSpec() {
        let t = SpeakerModelSpec.titanetSmall, r = SpeakerModelSpec.resnet34
        check(SpeakerModelSpec.current == t, "1.7.0 matches voices with TitaNet-small")
        check(t.id == "titanet-small" && t.displayName == "TitaNet-small", "TitaNet-small's id and name")
        check(t.fileName == "speaker-titanet-small.onnx", "TitaNet's file name")
        check(t.fileName != "speaker.onnx" && r.fileName == "speaker.onnx",
              "a new file name: no copy of the ResNet speaker.onnx can ever load as the new model")
        check(t.profileFolder == "profiles-titanet-small", "profiles live in their own per-model folder")
        check(!t.profileFolder.hasPrefix(OtherVoiceStore.samplePrefix) && !t.profileFolder.hasPrefix(OtherVoiceStore.profilePrefix)
              && !t.profileFolder.hasPrefix("other-voice-"), "the folder's name can't be removed by the 1.6.3 sweep")
        check(t.dim == 192 && r.dim == 256, "TitaNet-small gives 192 numbers per voice, ResNet 256")
        // The plan's TitaNet values (section 3.1).
        check(t.thresholdMargin == 0.10 && t.thresholdFloor == 0.35 && t.thresholdCeiling == 0.40,
              "threshold rule: low tenth minus 0.10, between 0.35 and 0.40")
        check(t.firstMatchBarWithOthers == 0.22, "first-match bar with colleagues 0.22 (tested 0.217)")
        check(t.vetoMargin == -0.05 && t.confirmationLapseWindows == 2, "veto margin -0.05 and lapse 2, as tested")
        check(t.tooLikeOwner == 0.75 && t.maxOwnerVetoShare == 0.02, "colleague guards 0.75 / 2% (ruling R11)")
        check(t.styleMinLikeness == 0.45 && t.maxStyleShare == 0.02, "style guards: likeness 0.45 (ruling R9), shares 2%")
        check(t.styleMinLikeness >= 0.322 + 0.10, "a style must be at least 0.10 more like him than his most similar colleague (0.322)")
        // GateRules reads them from the spec (one place to change them).
        check(GateRules.otherVoiceMargin == t.vetoMargin && GateRules.confirmationLapseWindows == t.confirmationLapseWindows
              && GateRules.firstMatchThresholdWithOthers == t.firstMatchBarWithOthers && GateRules.tooLikeOwner == t.tooLikeOwner
              && GateRules.maxOwnerVetoShare == t.maxOwnerVetoShare && GateRules.styleMinLikeness == t.styleMinLikeness,
              "GateRules' constants come from SpeakerModelSpec.current")
        // The threshold rule with TitaNet: his training (low tenth 0.469) gives 0.369.
        check(abs(t.personalThreshold(low: 0.469) - 0.369) < 1e-6, "TitaNet low 0.469 gives 0.369")
        check(t.personalThreshold(low: 0.30) == 0.35, "TitaNet low 0.30 gives the floor 0.35")
        check(t.personalThreshold(low: 0.60) == 0.40, "TitaNet low 0.60 gives the ceiling 0.40")
        check(r.personalThreshold(low: 0.60) == 0.45 && r.firstMatchBarWithOthers == 0.30, "ResNet's 1.6.3 rule kept as data")
        check(r.styleMinLikeness >= 1, "ResNet has no styles: every style would be refused if it were ever current")
        check(SpeakerModelSpec.titanetSmall.profileDirectory(in: URL(fileURLWithPath: "/x", isDirectory: true)).path
              == "/x/profiles-titanet-small", "the profile folder sits inside the data folder")
    }

    // MARK: 1.7.0: his score is the best of his main training and his styles

    static func ownerScoreRule() {
        let thr: Float = 0.369
        // Controller ruling (17 Dec, from the measurements): a style counts toward his score only at
        // or above its own bar, 0.42 with TitaNet (without it, styles let untrained voices through
        // 4.6 to 12.9% of the time). His main training always counts.
        check(SpeakerModelSpec.titanetSmall.styleBar == 0.42 && GateRules.styleBar == 0.42, "style bar 0.42 (TitaNet)")
        check(SpeakerModelSpec.resnet34.styleBar >= 1, "ResNet had no styles: its bar lets none count")
        var r = GateRules.ownerScore([0.30, 0.45])
        check(r.value == 0.45 && r.index == 1, "his score is the best of main and styles, and says which won")
        r = GateRules.ownerScore([0.50, 0.44, 0.45])
        check(r.value == 0.50 && r.index == 0, "main wins when it is best")
        r = GateRules.ownerScore([0.45, 0.45])
        check(r.index == 0, "a tie goes to the main training")
        r = GateRules.ownerScore([0.31, 0.2, 0.6, 0.59])
        check(r.value == 0.6 && r.index == 2, "the best style is named by its slot")
        r = GateRules.ownerScore([0.30, 0.41])
        check(r.value == 0.30 && r.index == 0, "a style under its bar (0.41) doesn't count: main's 0.30 stands")
        r = GateRules.ownerScore([0.10, 0.42])
        check(r.value == 0.42 && r.index == 1, "a style exactly at its bar counts")
        r = GateRules.ownerScore([0.30, 0.41], styleBar: 0.40)
        check(r.value == 0.41 && r.index == 1, "the bar is a parameter")
        r = GateRules.ownerScore([0.05, 0.41, 0.30])
        check(r.value == 0.05 && r.index == 0, "styles under the bar never replace a lower main score")
        r = GateRules.ownerScore([])
        check(r.index == -1 && r.value < 0, "nothing to compare: never him")

        // Main 0.30 (under his 0.369): a style at 0.41 doesn't make it him; a style at 0.43 does.
        var s = GateRules.Stretch()
        var st = GateRules.step(&s, ownerSimilarity: GateRules.ownerScore([0.30, 0.41]).value, personalThreshold: thr, otherSimilarities: [])
        check(!st.decision.isHim, "main 0.30 and a style 0.41 (under the 0.42 bar) at T 0.369: not him")
        s = GateRules.Stretch()
        st = GateRules.step(&s, ownerSimilarity: GateRules.ownerScore([0.30, 0.43]).value, personalThreshold: thr, otherSimilarities: [])
        check(st.decision.isHim && s.confirmed, "main 0.30 and a style 0.43 at T 0.369: him")
        // Style scores under the bar don't count toward the first match either (bar 0.22).
        s = GateRules.Stretch()
        st = GateRules.step(&s, ownerSimilarity: GateRules.ownerScore([0.20, 0.41]).value, personalThreshold: thr, otherSimilarities: [0.05])
        check(!st.decision.isHim && st.action == .closeStretch, "first match: main 0.20 and a style 0.41 under its bar: not him")
        // A colleague at 0.50 vetoes the style's credit, and is named.
        s = GateRules.Stretch()
        st = GateRules.step(&s, ownerSimilarity: GateRules.ownerScore([0.30, 0.43]).value, personalThreshold: thr,
                            otherSimilarities: [0.10, 0.50])
        check(!st.decision.isHim && st.decision.vetoed && st.decision.closerTo == 1 && st.action == .closeStretch,
              "a colleague at 0.50 vetoes the style's credit (0.43), and 'closer to' names the colleague")
        check(GateRules.readoutLine(similarity: 0.43, countsAsHim: false, provisional: false, closerTo: "Colleague 2", open: false)
              == "Voice match 0.43 · closer to Colleague 2 · gate closed", "the readout names the colleague")
    }

    // MARK: 1.7.0: style guards

    /// A unit vector on axis `i` of `n`.
    static func axis(_ i: Int, _ n: Int = 8) -> [Float] { var v = [Float](repeating: 0, count: n); v[i] = 1; return v }
    static func mix(_ a: [Float], _ ka: Float, _ b: [Float], _ kb: Float) -> [Float] { unit(zip(a, b).map { $0 * ka + $1 * kb }) }

    static func styleGuards() {
        let thr: Float = 0.369
        let e0 = axis(0), e1 = axis(1), e2 = axis(2), e3 = axis(3), e4 = axis(4)
        let main = GateRules.OwnerVoice(embedding: e0, windows: (0..<25).map { _ in e0 }, windowSimilarities: [Float](repeating: 0.6, count: 25))
        // A colleague on its own axis, its 50 check windows there too (own similarity 0.6).
        func colleague(_ id: String, _ v: [Float], windows: [[Float]]? = nil, sims: Float = 0.6) -> GateRules.OtherVoiceCandidate {
            let w = windows ?? (0..<50).map { _ in v }
            return GateRules.OtherVoiceCandidate(id: id, embedding: v, poorQuality: false, windows: w,
                                                 windowSimilarities: [Float](repeating: sims, count: w.count))
        }
        func style(_ v: [Float], windows: [[Float]]? = nil, sims: Float = 0.6) -> GateRules.StyleCandidate {
            let w = windows ?? (0..<30).map { _ in v }
            return GateRules.StyleCandidate(id: "mumbling", embedding: v, windows: w,
                                            windowSimilarities: [Float](repeating: sims, count: w.count))
        }
        let clean = style(mix(e0, 0.7, e1, 0.7))
        let c3 = colleague("c3", e3)
        check(GateRules.styleUse(style: clean, main: main, usableColleagues: [c3], threshold: thr) == .usable, "a clean style is used")
        check(GateRules.styleUse(style: clean, main: main, usableColleagues: [], threshold: thr) == .usable, "a clean style, no colleagues: used")
        // A style whose reference isn't all numbers (a broken model output) can't be checked (chunk 1 review, minor 2).
        var broken = clean
        broken.embedding[1] = .nan
        check(GateRules.styleUse(style: broken, main: main, usableColleagues: [c3], threshold: thr) == .wrongSize,
              "a style with a non-finite number: refused as unusable")
        var brokenWindow = clean
        brokenWindow.windows[0][0] = .infinity
        check(GateRules.styleUse(style: brokenWindow, main: main, usableColleagues: [c3], threshold: thr) == .wrongSize,
              "a style with a non-finite check window: refused")

        // (a) Not him: likeness to his main training under styleMinLikeness (pinned at the boundary).
        func atCos(_ c: Float) -> [Float] { var v = [Float](repeating: 0, count: 8); v[0] = c; v[2] = (1 - c * c).squareRoot(); return v }
        let notHim = style(atCos(0.30))
        check(GateRules.styleUse(style: notHim, main: main, usableColleagues: [c3], threshold: thr)
              == .notYou(GateRules.likeness(notHim.embedding, e0)), "(a) a style at likeness 0.30 isn't him: refused")
        if case .notYou = GateRules.styleUse(style: style(atCos(0.4499)), main: main, usableColleagues: [], threshold: thr) {} else {
            check(false, "(a) likeness 0.4499 is refused")
        }
        check(GateRules.styleUse(style: style(atCos(0.4501)), main: main, usableColleagues: [], threshold: thr) == .usable,
              "(a) likeness 0.4501 passes")

        // (b) It gives a colleague credit: the colleague's own windows score >= T on the style and
        // within the veto margin of their own profile. Style 0.6 e0 + 0.8 e1; the colleague's windows
        // 0.6 e3 + 0.8 e1 score 0.64 on it, their own similarity 0.6: credit.
        let creditStyle = style(mix(e0, 0.6, e1, 0.8))
        let leaky = mix(e3, 0.6, e1, 0.8)
        var cw = (0..<50).map { _ in e3 }
        cw[0] = leaky
        check(GateRules.styleUse(style: creditStyle, main: main, usableColleagues: [colleague("c", e3, windows: cw)], threshold: thr) == .usable,
              "(b) 1 of 50 colleague windows (2%) credited: allowed")
        cw[1] = leaky
        check(GateRules.styleUse(style: creditStyle, main: main, usableColleagues: [c3, colleague("c", e3, windows: cw)], threshold: thr)
              == .givesCredit("c", 0.04), "(b) 2 of 50 (4%): refused, naming the colleague by id")
        // Their own profile 0.05 or more closer than the style: vetoed anyway, no credit.
        check(GateRules.styleUse(style: creditStyle, main: main, usableColleagues: [colleague("c", e3, windows: cw, sims: 0.70)], threshold: thr)
              == .usable, "(b) windows the veto would catch give no credit (own 0.70 against 0.64 on the style)")
        // Under T on the style (0.25), even with a low own similarity: no credit.
        check(GateRules.likeness(mix(e3, 0.95, e1, 0.31), creditStyle.embedding) < thr, "setup: 0.25 on the style")
        check(GateRules.styleUse(style: creditStyle, main: main, usableColleagues: [colleague("c", e3, windows: (0..<50).map { _ in mix(e3, 0.95, e1, 0.31) }, sims: 0.1)], threshold: thr)
              == .usable, "(b) colleague windows under his threshold on the style give no credit")
        // No windows to check: refused, never assumed safe.
        check(GateRules.styleUse(style: creditStyle, main: main, usableColleagues: [colleague("c", e3, windows: [])], threshold: thr)
              == .givesCredit("c", 1), "(b) a colleague with no check windows: refused")

        // (c) A colleague can't mute him on this style: his style windows (own 0.6) score 0.8 on
        // colleague e4: 0.6 - 0.8 < -0.05.
        let sv = mix(e0, 0.8, e4, 0.6)
        var sw = (0..<50).map { _ in sv }
        let muting = mix(e0, 0.6, e4, 0.8)
        sw[0] = muting
        check(GateRules.styleUse(style: style(sv, windows: sw), main: main, usableColleagues: [colleague("c4", e4, windows: [e2])], threshold: thr)
              == .usable, "(c) 1 of 50 style windows muted (2%): allowed")
        sw[1] = muting
        check(GateRules.styleUse(style: style(sv, windows: sw), main: main, usableColleagues: [colleague("c4", e4, windows: [e2])], threshold: thr)
              == .mutedBy("c4", 0.04), "(c) 2 of 50 (4%): refused, naming the colleague")
        check(GateRules.styleUse(style: style(sv, windows: []), main: main, usableColleagues: [], threshold: thr) == .wrongSize,
              "a style with no check windows can't be checked: refused")

        // Wrong size: never used.
        check(GateRules.styleUse(style: style([1, 0, 0, 0]), main: main, usableColleagues: [], threshold: thr) == .wrongSize,
              "a style of another size is refused")
        check(GateRules.styleUse(style: clean, main: main, usableColleagues: [colleague("small", [1, 0, 0, 0])], threshold: thr) == .wrongSize,
              "a colleague of another size: the style can't be checked, refused")

        // Only usable styles reach the gate, by id.
        let refs = GateRules.usableStyles([clean, notHim], main: main, usableColleagues: [c3], threshold: thr)
        check(refs == [OwnerStyleRef(id: "mumbling", embedding: clean.embedding)], "only usable styles reach the gate")
    }

    /// Adding styles never changes which colleagues are used (they are vetted against his main
    /// training only), and on a clash the style is dropped, never the colleague (Q4b).
    static func colleaguesUnchangedByStyles() {
        let thr: Float = 0.369
        let e0 = axis(0)
        let main = GateRules.OwnerVoice(embedding: e0, windows: (0..<25).map { k in mix(e0, 1, axis(1 + k % 6), 0.1) },
                                        windowSimilarities: [Float](repeating: 0.6, count: 25))
        var seed: UInt64 = 0x1234_5678
        func rnd() -> Float {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Float(seed >> 40) / Float(1 << 24) * 2 - 1
        }
        func vec() -> [Float] { unit((0..<8).map { _ in rnd() }) }
        var differences = 0, clashes = 0
        for _ in 0..<200 {
            let cands: [GateRules.OtherVoiceCandidate] = (0..<3).map { k in
                let v = mix(e0, rnd(), vec(), 1)
                return GateRules.OtherVoiceCandidate(id: "c\(k)", embedding: v, poorQuality: rnd() > 0.8,
                                                     windows: (0..<20).map { _ in mix(v, 1, vec(), 0.4) },
                                                     windowSimilarities: (0..<20).map { _ in 0.5 + rnd() * 0.2 })
            }
            let styles: [GateRules.StyleCandidate] = (0..<4).map { k in
                let v = mix(e0, 1 + rnd(), vec(), 1)
                return GateRules.StyleCandidate(id: "s\(k)", embedding: v, windows: (0..<20).map { _ in mix(v, 1, vec(), 0.4) },
                                                windowSimilarities: (0..<20).map { _ in 0.5 + rnd() * 0.2 })
            }
            let without = GateRules.gateVoices(owner: main, threshold: thr, colleagues: cands, styles: [])
            let with = GateRules.gateVoices(owner: main, threshold: thr, colleagues: cands, styles: styles)
            if with.others != without.others || without.others != GateRules.usableOtherVoices(cands, owner: main) { differences += 1 }
            let usable = cands.filter { c in without.others.contains { $0.id == c.id } }
            for st in styles {
                let use = GateRules.styleUse(style: st, main: main, usableColleagues: usable, threshold: thr)
                if case .givesCredit = use { clashes += 1 }
                if case .mutedBy = use { clashes += 1 }
                check(with.styles.contains { $0.id == st.id } == (use == .usable), "a style reaches the gate exactly when its guards pass")
            }
            check(without.styles.isEmpty, "no styles given: none reach the gate")
        }
        check(differences == 0, "colleagues used are identical with and without styles (\(differences) of 200 differ)")
        check(clashes > 0, "the sweep includes styles that clash with a colleague (\(clashes)): those styles were dropped, the colleagues kept")
        check(GateRules.gateVoices(owner: nil, threshold: thr, colleagues: [], styles: [GateRules.StyleCandidate(
            id: "s", embedding: e0, windows: [e0, e0, e0, e0], windowSimilarities: [0.6, 0.6, 0.6, 0.6])]).styles.isEmpty,
              "without his main training no style reaches the gate")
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
        // 1.7.0: the profile lives in the per-model folder; the 1.6.3 one at the top level.
        let profile1 = store.profileURL(sampleKey: OtherVoices.sampleKey(s1))
        let legacy1 = store.legacyProfileURL(sampleKey: OtherVoices.sampleKey(s1))
        check(profile1.deletingLastPathComponent().lastPathComponent == SpeakerModelSpec.current.profileFolder
              && profile1.lastPathComponent == "other-voice-profile-\(OtherVoices.sampleKey(s1)).json",
              "a colleague's profile is in the per-model folder")
        check(legacy1.deletingLastPathComponent().standardizedFileURL == dir.standardizedFileURL
              && legacy1.lastPathComponent == profile1.lastPathComponent, "the 1.6.3 profile is at the top level")
        StoreHelp.makeProfileFolder(dir)
        check(StoreHelp.touch(profile1) && StoreHelp.touch(legacy1), "cached profiles for voice 1 exist (1.7.0 and 1.6.3)")
        let removed = store.delete(id: v1.id)
        check(removed?.id == v1.id && removed?.sampleKey == OtherVoices.sampleKey(s1), "delete returns the entry with its key")
        check(!FileManager.default.fileExists(atPath: profile1.path), "delete removes its cached profile")
        check(!FileManager.default.fileExists(atPath: legacy1.path), "delete removes its orphaned 1.6.3 profile too")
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
        // 1.7.0: the per-model folder is swept too; his own profiles and styles (both folders),
        // and a listed colleague's 1.6.3 profile (kept for rollback), stay.
        StoreHelp.makeProfileFolder(dir)
        let orphanProfile = store.profileURL(sampleKey: "0000-1")
        let orphanLegacy = store.legacyProfileURL(sampleKey: "0000-2")
        let orphanTmp = URL(fileURLWithPath: store.profileURL(sampleKey: v1.sampleKey ?? "").path + ".tmp")
        let keptProfile = store.profileURL(sampleKey: v1.sampleKey ?? "")
        let keptLegacy = store.legacyProfileURL(sampleKey: v1.sampleKey ?? "")
        let folder = SpeakerModelSpec.current.profileDirectory(in: dir)
        let ownProfile = dir.appendingPathComponent("voice-profile-0000-1.json") // his: never touched
        let ownNew = folder.appendingPathComponent("voice-profile-0000-1.json")
        let ownStyle = folder.appendingPathComponent("voice-style-profile-0000-1.json")
        for u in [orphanSample, orphanProfile, orphanLegacy, orphanTmp, keptProfile, keptLegacy, ownProfile, ownNew, ownStyle] {
            _ = StoreHelp.touch(u)
        }
        check(store.sweepUnlisted() == 4, "four unlisted files swept (recording, a profile in each folder, a stray temp)")
        check(!FileManager.default.fileExists(atPath: orphanSample.path) && !FileManager.default.fileExists(atPath: orphanProfile.path)
              && !FileManager.default.fileExists(atPath: orphanLegacy.path) && !FileManager.default.fileExists(atPath: orphanTmp.path),
              "unlisted recording and profiles gone, in both folders")
        check(FileManager.default.fileExists(atPath: keptProfile.path) && FileManager.default.fileExists(atPath: store.sampleURL(v1).path)
              && FileManager.default.fileExists(atPath: keptLegacy.path),
              "listed recording and its profiles kept (the 1.6.3 one for rollback)")
        check(FileManager.default.fileExists(atPath: ownProfile.path) && FileManager.default.fileExists(atPath: ownNew.path)
              && FileManager.default.fileExists(atPath: ownStyle.path), "his own profiles and styles are never swept")
        check(FileManager.default.fileExists(atPath: folder.path), "the per-model folder itself stays")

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
    static func makeProfileFolder(_ dir: URL) {
        try? FileManager.default.createDirectory(at: SpeakerModelSpec.current.profileDirectory(in: dir), withIntermediateDirectories: true)
    }
    static func count(_ dir: URL, prefix: String) -> Int {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasPrefix(prefix) && !$0.hasSuffix(".tmp") }.count
    }
}
