// Gate-level test of "other voices to reject" (1.5.0): the real VoiceGate with the real speech
// models and synthetic macOS voices ("Fred" plays the owner, "Ralph" a colleague with a similar
// voice). Run it with Tests/voice_gate_test.sh, which makes the voices and builds this.
// Checks (review 1.5.0, I5 and C1):
//   - a trained colleague is used by the speaker gate (his file is shut out);
//   - the owner's own speech isn't vetoed;
//   - the owner talking with the colleague over him 3 dB quieter keeps (almost) everything the
//     gate keeps without colleagues (a colleague can't close a stretch confirmed as his);
//   - with no colleagues the speaker gate's output is byte-identical to the 1.4.2 gate (7cba1ea,
//     onset at 9 dB), also when colleagues are swapped out to none;
//   - turn-taking: a trained colleague replying 150 ms after him is cut well below what passes
//     with nobody trained (the confirmation lapse), while his own share stays (round 2, N1);
//   - the Level gate ignores other voices (byte-identical output);
//   - swapping colleagues into a running gate (setOthers) equals building it with them;
//   - with real profiles, the guard uses the colleague and refuses a recording of the owner.
// 1.7.0 (TitaNet-small, speaker-titanet-small.onnx):
//   - the voice matcher gives 192 numbers per voice; a 256-number (ResNet) profile makes the speaker
//     gate refuse to start (loud), and colleagues or styles of the wrong size are dropped;
//   - a speaking style ("mumbled Fred": low-passed and 8 dB down) lets more of his mumbled speech
//     through, while the colleague leaks no more than without it (plus 0.5 points);
//   - styles swapped into a running gate (setStyles) equal building the gate with them;
//   - the gate's match histogram and per-profile win counts add up.
import AVFoundation
import Foundation

/// Stand-in for the app's diagnostics (nothing is written to the app's folder).
enum Diag {
    static var directory = FileManager.default.temporaryDirectory
    static func note(_ m: String) {}
    static func error(_ m: String) { FileHandle.standardError.write(Data(("error: " + m + "\n").utf8)) }
}

@main
enum VoiceGateTest {
    static var failures = 0

    static func check(_ ok: Bool, _ what: String, line: Int = #line) {
        if !ok {
            failures += 1
            print("FAIL (line \(line)): \(what)")
        } else {
            print("ok: \(what)")
        }
    }

    static func readWAV(_ path: String) -> [Float] {
        guard let f = try? AVAudioFile(forReading: URL(fileURLWithPath: path)),
              let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)),
              (try? f.read(into: b)) != nil, f.processingFormat.sampleRate == 48000 else {
            print("FAIL: can't read \(path)"); exit(1)
        }
        return Array(UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength)))
    }

    struct Run {
        var output: [Float]
        var open: Double
        var vetoes: Int
        var windows: Int
        var histogram: [Int]
        var wins: [Int]
    }

    static func run(_ kind: VoiceGate.Kind, _ ref: VoiceGate.Reference, _ x: [Float], models: URL,
                    embedder: SpeakerEmbedder, swapIn: [OtherVoiceRef]? = nil, swapStyles: [OwnerStyleRef]? = nil) -> Run {
        guard let live = LiveSpeechDetector(model: models.appendingPathComponent("silero_vad.onnx")),
              let gate = VoiceGate(kind: kind, reference: ref, detector: live, embedder: embedder) else {
            print("FAIL: gate"); exit(1)
        }
        if let swapIn { gate.setOthers(swapIn) }
        if let swapStyles { gate.setStyles(swapStyles) }
        let padded = x + [Float](repeating: 0, count: 48000 / 2 + 48000 * 3 / 10)
        let chunk = 80 * 48
        var out: [Float] = []
        var i = 0
        while i + chunk <= padded.count { out += gate.process(Array(padded[i..<i + chunk])); i += chunk }
        return Run(output: out, open: gate.openFraction, vetoes: gate.otherVetoes, windows: gate.embeddingsRun,
                   histogram: gate.matchHistogram, wins: gate.styleWins)
    }

    /// Two-pole Butterworth low-pass (RBJ biquad) at 48 kHz, for the synthetic "mumbled" voice.
    static func lowPass(_ x: [Float], hz: Double) -> [Float] {
        let w = 2 * Double.pi * hz / 48000, c = cos(w), a = sin(w) / (2 * 0.70710678)
        let b0 = (1 - c) / 2, b1 = 1 - c, b2 = (1 - c) / 2, a0 = 1 + a, a1 = -2 * c, a2 = 1 - a
        var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
        return x.map { v in
            let xv = Double(v)
            let y = (b0 * xv + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2) / a0
            x2 = x1; x1 = xv; y2 = y1; y1 = y
            return Float(y)
        }
    }

    static func main() {
        let models = URL(fileURLWithPath: CommandLine.arguments[1])
        let dir = CommandLine.arguments[2]
        func wav(_ n: String) -> [Float] { readWAV("\(dir)/\(n).wav") }
        guard let embedder = SpeakerEmbedder(model: models.appendingPathComponent(SpeakerModelSpec.current.fileName), threads: 1),
              let detector = SpeechDetector(model: models.appendingPathComponent("silero_vad.onnx")) else {
            print("FAIL: models"); exit(1)
        }
        // A model file of another size than the current matcher's is refused, never used (chunk 1
        // review, Important 1): TitaNet loaded as if it had to give 256 numbers, and the ResNet
        // speaker.onnx (an old dev checkout's copy, if present) as if it were TitaNet.
        check(SpeakerEmbedder(model: models.appendingPathComponent(SpeakerModelSpec.current.fileName), threads: 1, expectedDim: 256) == nil,
              "a model of another size is refused")
        let resnet = models.appendingPathComponent("speaker.onnx")
        if FileManager.default.fileExists(atPath: resnet.path) {
            check(SpeakerEmbedder(model: resnet, threads: 1, expectedDim: SpeakerModelSpec.current.dim) == nil,
                  "the ResNet speaker.onnx under TitaNet's size is refused")
        } else {
            print("note: no ResNet speaker.onnx beside the models, so that refusal isn't checked here")
        }
        func profile(_ x: [Float]) -> VoiceProfile {
            guard case let .success(p) = VoiceProfile.build(sample48k: Array(x.prefix(48000 * 30)), embedder: embedder, detector: detector) else {
                print("FAIL: profile"); exit(1)
            }
            return p
        }
        let ownerTrain = wav("Fred1"), owner = profile(ownerTrain)
        let colleague = profile(wav("Ralph1"))
        let ownerAgain = profile(wav("Fred3")) // a "colleague" recording that is really him
        guard case var .success(ref) = VoiceGate.reference(sample48k: ownerTrain, voiceProfile: { .success(owner) }) else {
            print("FAIL: reference"); exit(1)
        }
        print(String(format: "owner threshold %.3f; colleague likeness %.2f", owner.threshold,
                     GateRules.likeness(colleague.embedding, owner.embedding)))

        // The guard on real profiles: the colleague is used; a recording of him is not.
        let ownerVoice = GateRules.OwnerVoice(embedding: owner.embedding, windows: owner.checkEmbeddings,
                                              windowSimilarities: owner.checkSimilarities)
        check(owner.checkEmbeddings.count == owner.checkWindows && owner.checkSimilarities.count == owner.checkWindows,
              "his profile keeps his \(owner.checkWindows) check windows for the guard")
        let colleagueUse = GateRules.use(of: .init(id: "c", embedding: colleague.embedding, poorQuality: colleague.quality == .poor), owner: ownerVoice)
        check(colleagueUse == .usable, "the colleague's profile is usable (\(colleagueUse))")
        let himUse = GateRules.use(of: .init(id: "h", embedding: ownerAgain.embedding, poorQuality: false), owner: ownerVoice)
        check(himUse != .usable, "a 'colleague' recording of him is refused (\(himUse))")
        check(GateRules.usableOtherVoices([.init(id: "c", embedding: colleague.embedding, poorQuality: false)], owner: nil).isEmpty,
              "without his profile no colleague reaches the gate")

        let others = [OtherVoiceRef(id: "c", embedding: colleague.embedding)]
        var withOthers = ref
        withOthers.others = others
        ref.others = []

        // A trained colleague is used: his file is shut out.
        let colTest = wav("Ralph2")
        let colAlone = run(.speaker, ref, colTest, models: models, embedder: embedder)
        let colRejected = run(.speaker, withOthers, colTest, models: models, embedder: embedder)
        print(String(format: "colleague file open: %.1f%% without colleagues, %.1f%% with", colAlone.open * 100, colRejected.open * 100))
        check(colAlone.open > 0.3, "the synthetic colleague is close enough to leak without colleagues (sanity)")
        check(colRejected.open < 0.1 && colRejected.vetoes > 0, "with the colleague trained, his speech is shut out")

        // The setOthers path (colleagues changing while the gate runs) equals building with them.
        let swapped = run(.speaker, ref, colTest, models: models, embedder: embedder, swapIn: others)
        check(swapped.output == colRejected.output, "colleagues swapped in place give the same output as a rebuilt gate")

        // His own speech isn't vetoed.
        let me = wav("Fred2")
        let meAlone = run(.speaker, ref, me, models: models, embedder: embedder)
        let meWith = run(.speaker, withOthers, me, models: models, embedder: embedder)
        print(String(format: "owner file open: %.1f%% without colleagues, %.1f%% with (%d vetoes)", meAlone.open * 100, meWith.open * 100, meWith.vetoes))
        check(meWith.open >= meAlone.open - 0.005, "his own speech is kept as without colleagues")

        // C1: the colleague talking over him 3 dB quieter.
        let n = min(me.count, colTest.count)
        let g = powf(10, -3 / 20)
        let mix = (0..<n).map { me[$0] + g * colTest[$0] }
        let mixAlone = run(.speaker, ref, mix, models: models, embedder: embedder)
        let mixWith = run(.speaker, withOthers, mix, models: models, embedder: embedder)
        print(String(format: "overlap (colleague -3 dB) open: %.1f%% without colleagues, %.1f%% with (%d vetoes)",
                     mixAlone.open * 100, mixWith.open * 100, mixWith.vetoes))
        check(mixWith.open >= mixAlone.open - 0.03,
              "with a colleague talking over him, the gate keeps what it keeps without colleagues (within 3 points)")

        // No colleagues = 1.4.2 (onset 9), byte for byte; swapping colleagues out gives the same.
        let ref142 = VoiceGate142.Reference(speechLevelDB: ref.speechLevelDB, voice: owner)
        for (name, x) in [("owner", me), ("colleague", colTest), ("overlap", mix)] {
            guard let live = LiveSpeechDetector(model: models.appendingPathComponent("silero_vad.onnx")),
                  let old = VoiceGate142(kind: .speaker, reference: ref142, detector: live, embedder: embedder) else {
                print("FAIL: 1.4.2 gate"); exit(1)
            }
            let padded = x + [Float](repeating: 0, count: 48000 / 2 + 48000 * 3 / 10)
            var out: [Float] = []
            var i = 0
            while i + 3840 <= padded.count { out += old.process(Array(padded[i..<i + 3840])); i += 3840 }
            let new = name == "owner" ? meAlone.output : name == "colleague" ? colAlone.output : mixAlone.output
            check(new == out, "no colleagues: speaker gate output byte-identical to 1.4.2 with onset 9 (\(name))")
        }
        let swappedOut = run(.speaker, withOthers, colTest, models: models, embedder: embedder, swapIn: [])
        check(swappedOut.output == colAlone.output, "colleagues swapped out to none: identical to never having them")

        // Turn-taking (N1): him 3 s, 150 ms gap, the colleague 3 s, five times each.
        let sr = 48000, turn = 3 * sr, gap = sr * 150 / 1000
        var talk: [Float] = []
        var hisRanges: [Range<Int>] = [], theirRanges: [Range<Int>] = []
        for k in 0..<5 {
            let a = Array(me[(k * turn)..<min(me.count, (k + 1) * turn)])
            let b = Array(colTest[(k * turn)..<min(colTest.count, (k + 1) * turn)])
            hisRanges.append(talk.count..<(talk.count + a.count)); talk += a; talk += [Float](repeating: 0, count: gap)
            theirRanges.append(talk.count..<(talk.count + b.count)); talk += b; talk += [Float](repeating: 0, count: gap)
        }
        func passed(_ r: Run, _ ranges: [Range<Int>]) -> Double {
            // Output is the input delayed by the look-ahead; count speech samples that came out.
            let d = 48000 * VoiceGate.lookAheadMs / 1000
            var speech = 0, out = 0
            for rg in ranges { for i in rg where abs(talk[i]) > 1e-3 {
                speech += 1
                if i + d < r.output.count, abs(r.output[i + d]) > 1e-6 { out += 1 }
            } }
            return speech == 0 ? 0 : Double(out) / Double(speech)
        }
        let turnsAlone = run(.speaker, ref, talk, models: models, embedder: embedder)
        let turnsWith = run(.speaker, withOthers, talk, models: models, embedder: embedder)
        let theirAlone = passed(turnsAlone, theirRanges), theirWith = passed(turnsWith, theirRanges)
        let hisAlone = passed(turnsAlone, hisRanges), hisWith = passed(turnsWith, hisRanges)
        print(String(format: "turns (150 ms gaps): colleague passes %.1f%% without colleagues, %.1f%% with; his %.1f%% / %.1f%%",
                     theirAlone * 100, theirWith * 100, hisAlone * 100, hisWith * 100))
        // Without the lapse (structural rule) this colleague's replies pass as with nobody trained.
        check(theirWith <= theirAlone - 0.10, "a trained colleague replying right after him is cut by 10 points or more")
        check(hisWith >= hisAlone - 0.06, "his own turns stay (within 6 points) as without colleagues")

        // The Level gate ignores other voices.
        let levelAlone = run(.level, ref, mix, models: models, embedder: embedder)
        let levelWith = run(.level, withOthers, mix, models: models, embedder: embedder)
        check(levelAlone.output == levelWith.output && levelWith.vetoes == 0, "the Level gate's output is identical with colleagues")

        // MARK: 1.7.0: TitaNet-small, sizes, speaking styles, histogram

        check(embedder.dim == SpeakerModelSpec.current.dim && embedder.dim == 192, "the voice matcher gives 192 numbers per voice (\(embedder.dim))")
        check(owner.model == SpeakerModelSpec.current.id && owner.embedding.count == 192, "his profile is a TitaNet-small profile")
        // A 256-number (ResNet) profile: the speaker gate refuses to start (the loud "could not start").
        var resnetRef = ref
        resnetRef.voice?.embedding = (0..<256).map { Float(($0 % 7) - 3) / 10 }
        let vad = models.appendingPathComponent("silero_vad.onnx")
        check(VoiceGate(kind: .speaker, reference: resnetRef, detector: LiveSpeechDetector(model: vad), embedder: embedder) == nil,
              "a 256-number profile makes the speaker gate nil (never a silent 'not him')")
        check(VoiceGate(kind: .level, reference: resnetRef, detector: LiveSpeechDetector(model: vad), embedder: nil) != nil,
              "the level gate doesn't use the profile: still starts")
        // A colleague or a style of the wrong size is dropped (and logged), never compared as 0.
        let badOther = OtherVoiceRef(id: "bad", embedding: [Float](repeating: 0.1, count: 256))
        let badStyle = OwnerStyleRef(id: "bad", embedding: [Float](repeating: 0.1, count: 256))
        var mixedRef = withOthers
        mixedRef.others.append(badOther)
        mixedRef.styles = [badStyle]
        if let g = VoiceGate(kind: .speaker, reference: mixedRef, detector: LiveSpeechDetector(model: vad), embedder: embedder) {
            check(g.reference.others.map(\.id) == ["c"] && g.reference.styles.isEmpty, "wrong-size colleague and style dropped at start")
            g.setOthers([badOther] + others)
            g.setStyles([badStyle])
            check(g.reference.others.map(\.id) == ["c"] && g.reference.styles.isEmpty, "wrong-size colleague and style dropped when swapped in")
        } else {
            check(false, "the gate starts with its good colleague")
        }
        let mixedRun = run(.speaker, mixedRef, colTest, models: models, embedder: embedder)
        check(mixedRun.output == colRejected.output, "a dropped wrong-size colleague or style changes nothing")

        // Histogram and wins: every window is counted once; wins only for windows that counted as him.
        check(meAlone.histogram.count == 100 && meAlone.wins.count == VoiceGate.maxOwnerStyles + 1, "fixed-size histogram (100) and win slots (main + 6)")
        check(meAlone.histogram.reduce(0, +) == meAlone.windows, "every voice match window lands in the histogram (\(meAlone.windows))")
        check(meAlone.wins[0] > 0 && meAlone.wins.dropFirst().allSatisfy { $0 == 0 }, "no styles: every win is the main training's")
        check(meAlone.wins.reduce(0, +) <= meAlone.windows, "wins never exceed windows")
        check(colRejected.wins.reduce(0, +) < colRejected.windows, "the colleague's vetoed windows aren't wins")

        // A speaking style: "mumbled Fred" (low-passed at 700 Hz and 8 dB down).
        func mumble(_ x: [Float]) -> [Float] { lowPass(lowPass(x, hz: 700), hz: 700).map { $0 * powf(10, -8 / 20) } }
        let mumbleProfile = profile(mumble(ownerTrain))
        let style = OwnerStyleRef(id: "mumbling", embedding: mumbleProfile.embedding)
        print(String(format: "mumbled style: likeness to his training %.2f, to the colleague %.2f; quality %@ (median %.2f, low %.2f)",
                     GateRules.likeness(mumbleProfile.embedding, owner.embedding), GateRules.likeness(mumbleProfile.embedding, colleague.embedding),
                     mumbleProfile.quality.rawValue, mumbleProfile.matchMedian, mumbleProfile.matchLow))
        let mumbleUse = GateRules.styleUse(
            style: .init(id: "mumbling", embedding: mumbleProfile.embedding, windows: mumbleProfile.checkEmbeddings,
                         windowSimilarities: mumbleProfile.checkSimilarities),
            main: ownerVoice,
            usableColleagues: [.init(id: "c", embedding: colleague.embedding, poorQuality: false,
                                     windows: colleague.checkEmbeddings, windowSimilarities: colleague.checkSimilarities)],
            threshold: owner.threshold)
        check(mumbleUse == .usable, "the mumbled style passes its guards against the colleague (\(mumbleUse))")
        var styled = ref
        styled.styles = [style]
        var styledWith = withOthers
        styledWith.styles = [style]
        let meMumbled = mumble(me)
        let mumAlone = run(.speaker, ref, meMumbled, models: models, embedder: embedder)
        let mumStyled = run(.speaker, styled, meMumbled, models: models, embedder: embedder)
        let mumStyledWith = run(.speaker, styledWith, meMumbled, models: models, embedder: embedder)
        print(String(format: "mumbled owner file open: %.1f%% main only, %.1f%% with the style (%.1f%% with the colleague trained too); style won %d of %d windows",
                     mumAlone.open * 100, mumStyled.open * 100, mumStyledWith.open * 100, mumStyled.wins[1], mumStyled.windows))
        check(mumStyled.open > mumAlone.open + 0.01, "the mumbled style lets more of his mumbled speech through")
        check(mumStyled.wins[1] > 0, "the style slot wins windows")
        let colStyled = run(.speaker, styled, colTest, models: models, embedder: embedder)
        let colStyledWith = run(.speaker, styledWith, colTest, models: models, embedder: embedder)
        print(String(format: "colleague file open with the style: %.1f%% (untrained; %.1f%% without the style), %.1f%% trained (%.1f%% without)",
                     colStyled.open * 100, colAlone.open * 100, colStyledWith.open * 100, colRejected.open * 100))
        check(colStyled.open <= colAlone.open + 0.005, "sanity only (untrained colleague leaks almost everything anyway): no more with the style, within 0.5 points")
        check(colStyledWith.open <= colRejected.open + 0.005, "the colleague leaks no more with the style (trained), within 0.5 points")
        let meStyled = run(.speaker, styled, me, models: models, embedder: embedder)
        check(meStyled.open >= meAlone.open - 0.005, "his normal speech keeps what it kept without the style")

        // setStyles in place equals a rebuilt gate; styles swapped out equal never having them.
        let swappedStyle = run(.speaker, ref, meMumbled, models: models, embedder: embedder, swapStyles: [style])
        check(swappedStyle.output == mumStyled.output, "a style swapped in place gives the same output as a rebuilt gate")
        let swappedStyleOut = run(.speaker, styled, me, models: models, embedder: embedder, swapStyles: [])
        check(swappedStyleOut.output == meAlone.output, "styles swapped out to none: identical to never having them (1.4.2 bytes)")

        // A session whose gate is replaced mid-way (1.7.0 chunk 2, controller's ask): gate A with no
        // styles on his normal speech, then gate B with the mumbled style on his mumbled speech. The
        // tallies add up as the processor adds them (`addMatchTallies` into fixed session arrays), the
        // app books the wins to the slots they were won in (`StyleWinTally`), and the session-ended
        // line (`VoiceMatchSummary`) counts every window of both gates.
        func gateRun(_ r: VoiceGate.Reference, _ x: [Float]) -> VoiceGate {
            guard let live = LiveSpeechDetector(model: models.appendingPathComponent("silero_vad.onnx")),
                  let g = VoiceGate(kind: .speaker, reference: r, detector: live, embedder: embedder) else {
                print("FAIL: gate"); exit(1)
            }
            var i = 0
            while i + 3840 <= x.count { _ = g.process(Array(x[i..<i + 3840])); i += 3840 }
            return g
        }
        var sessionHistogram = [Int](repeating: 0, count: VoiceGate.histogramBins)
        var sessionWins = [Int](repeating: 0, count: VoiceGate.maxOwnerStyles + 1)
        var tally = StyleWinTally(slots: [])
        let gateA = gateRun(ref, me)
        gateA.addMatchTallies(histogram: &sessionHistogram, wins: &sessionWins)
        tally.reslot([.mumbling], cumulative: sessionWins) // the app pushes the style; the processor rebuilds
        let gateB = gateRun(styled, meMumbled)
        gateB.addMatchTallies(histogram: &sessionHistogram, wins: &sessionWins)
        let totals = tally.totals(cumulative: sessionWins)
        check(sessionHistogram.reduce(0, +) == gateA.embeddingsRun + gateB.embeddingsRun,
              "the session histogram holds every window of both gates (\(gateA.embeddingsRun) + \(gateB.embeddingsRun))")
        check(totals.training == gateA.styleWins[0] + gateB.styleWins[0], "training wins from both gates")
        check(totals.styles[.mumbling, default: 0] == gateB.styleWins[1] && gateB.styleWins[1] > 0,
              "mumbling wins only from the gate that had it (\(gateB.styleWins[1]))")
        let line = VoiceMatchSummary.line(histogram: sessionHistogram, wins: totals)
        print("session line across a replaced gate:\(line)")
        check(line.contains("over \(gateA.embeddingsRun + gateB.embeddingsRun) windows") && line.contains("mumbling"),
              "the session-ended line counts both gates and names the style")

        if failures > 0 {
            print("voice_gate_test: \(failures) failure(s)")
            exit(1)
        }
        print("voice_gate_test: all passed")
    }
}
