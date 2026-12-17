import Foundation

/// The speaker gate's decision rules, pure so the test bench checks exactly what the live gate
/// (`VoiceGate`) and the replay report run. No models, no audio.
enum GateRules {
    // MARK: Onset (the first ~0.5 s of a fresh stretch of speech, before any voice match)

    /// Before the first voice match of a fresh stretch of speech, a frame is passed if its level
    /// is within this many dB of his trained speech level. Was 12 dB until 1.4.2; 9 dB since
    /// 1.5.0 (controller ruling, 15 Dec 2026, from his real audio): on his real dictation (8
    /// phrase starts) and a 35 s holdout (68 starts), 9 dB lost 0 ms of his first words at his
    /// normal level (his real starts sit +0.2 to +9.6 dB against the training; the quietest
    /// anywhere was -2.8 dB), and it roughly halves what quieter colleagues leak at each start
    /// (colleague A 281 -> 143 ms per start, colleague B 269 -> 157). The voice match still
    /// corrects the onset moments later, as before.
    static let onsetWindowDB: Float = 9

    /// Whether an onset frame at `levelDB` is passed on level alone.
    static func onsetPasses(levelDB: Float, speechLevelDB: Float) -> Bool {
        levelDB >= speechLevelDB - onsetWindowDB
    }

    // MARK: Voice match with other voices to reject (1.5.0)

    /// A voice match window counts as him only if his similarity is at or above his personal
    /// threshold AND no more than this much below the best other voice's similarity (before the
    /// stretch is confirmed as his; see `step`). -0.05: a colleague must be at least 0.05 closer
    /// than he is to win. Evidence (controller ruling, 15 Dec 2026, his real recordings with
    /// colleague B mixed over his holdout, scratchpad experiment RESULTS-overlap.md): his speech
    /// passed 84% at 0.00 and 87% at -0.05 with B 6 dB under him (1.4.2: 89%), 99% -> 100% with B
    /// 12 dB under, and B alone still leaked 0.00 s per 35 s (0.98 s with no colleagues trained);
    /// -0.10 added nothing for him and let more of B's starts through (207 against 163 ms per
    /// start with the 0.30 first bar). Earlier solo-speech split: "his similarity minus the best
    /// colleague's" +0.38 median for him (10th percentile +0.18), -0.34 for colleagues (90th
    /// percentile -0.19). Overlap still costs him some words, mostly as in 1.4.2 (his own match
    /// drops below his threshold when another voice is mixed in); the veto's own share is small.
    /// A constant on purpose: not a setting. With no other voices trained the rule is 1.4.2's.
    /// 1.7.0: from `SpeakerModelSpec.current` (TitaNet-small: -0.05, tested unchanged).
    static let otherVoiceMargin: Float = SpeakerModelSpec.current.vetoMargin

    struct VoiceMatchDecision: Equatable {
        /// The window counts as him (the gate may open).
        var isHim: Bool
        /// He cleared the threshold but an other voice was closer (within the margin): a window
        /// that 1.4.2 would have let through (counted per session in the log).
        var vetoed: Bool
        /// Index of the other voice that won (closer to it than to him by more than the margin
        /// allows), for the panel's readout; nil when none did.
        var closerTo: Int?
    }

    static func voiceMatch(ownerSimilarity sim: Float, threshold: Float, otherSimilarities others: [Float],
                           margin: Float = otherVoiceMargin) -> VoiceMatchDecision {
        var best = -1
        var bestSim: Float = 0
        for i in others.indices where best < 0 || others[i] > bestSim {
            best = i
            bestSim = others[i]
        }
        let otherWins = best >= 0 && sim - bestSim < margin
        let over = sim >= threshold
        return VoiceMatchDecision(isHim: over && !otherWins, vetoed: over && otherWins,
                                  closerTo: otherWins ? best : nil)
    }

    // MARK: One stretch of speech, window by window (1.5.0, review C1 and the first-match hole)

    enum Verdict { case unknown, him, notHim }

    /// What the speaker gate knows about the current stretch of speech.
    struct Stretch: Equatable {
        var verdict = Verdict.unknown
        /// A window has counted as him at his personal threshold: from then on other voices can't
        /// close this stretch (his words matter more than a colleague slipping through while both
        /// talk; controller ruling, 15 Dec 2026). His own below-threshold windows still stop it
        /// opening new frames, as in 1.4.2.
        /// On his real recordings this equals the plain veto at -0.05; on the review's synthetic
        /// overlap bench it protected him strongly (at 0.00, his speech with a colleague 3 dB under
        /// him fell 88% -> 62% without it), so it stays as cheap insurance.
        var confirmed = false
        /// Consecutive windows of a confirmed stretch that other voices would have vetoed
        /// (`confirmationLapseWindows`).
        var vetoRun = 0
        /// Open only because the lowered first-match bar passed (below his personal threshold):
        /// if the next window isn't him, the stretch closes at once, look-ahead and hold included.
        var provisional = false
    }

    /// What to do with the frames still waiting in the look-ahead.
    enum FrameAction: Equatable {
        case none
        /// Him: open the speech frames in the look-ahead that the level rule kept shut.
        case openLookAhead
        /// Not him: close this stretch's frames still waiting, hold included.
        case closeStretch
    }

    struct Step: Equatable {
        var decision: VoiceMatchDecision
        var action: FrameAction
    }

    /// A confirmed stretch stops being confirmed after this many windows in a row that cleared his
    /// threshold but an other voice won (vetoed windows): a colleague who scores like him and
    /// replies within the hold (which joins his turn and theirs into one stretch) is then kept out
    /// again, while one mixed window while both talk can't cut him. 0 would switch the lapse off
    /// (the round-1 "structural" rule: confirmation lasts the whole stretch).
    /// Evidence (controller ruling, 15 Dec 2026, his real recordings, RESULTS-turns.md): K=2 equals
    /// the structural rule on overlap (his speech kept 89/79/59% with colleague B at -6/-3/0 dB,
    /// against 87/76/59% with the plain veto), costs nothing in first words (5 of 68 starts lose
    /// 100 ms or more, 25 ms mean, as every 1.5.0 variant), and on replies equals the structural
    /// rule (B replying after 150 ms: 30% of the reply passes; 1.4.2 34%). It closes the
    /// synthetic bench's worst case, a colleague who scores like him replying inside the hold
    /// (review round 2: 82.6% passed with the structural rule, 44.3% with K=2).
    /// Not fixed by any veto rule, 1.4.2 included: about 1 s of a colleague's reply with no gap
    /// passes (B: 10.7 s of 29.8 s over ten replies), because the 1 s match window still holds
    /// his speech, plus the 300 ms look-ahead and the 400 ms hold.
    /// 1.7.0: from `SpeakerModelSpec.current` (TitaNet-small: 2, tested unchanged).
    static let confirmationLapseWindows = SpeakerModelSpec.current.confirmationLapseWindows

    /// One voice match window of a stretch. With no other voices this is exactly 1.4.2: him at or
    /// above his threshold; the stretch's first "not him" closes it, a later one only stops new
    /// frames opening; "him" opens the look-ahead.
    /// `ownerSimilarity` is his score for the window: since 1.7.0 the best of his main training and
    /// his speaking styles (`ownerScore`); with no styles, his main training's similarity as before.
    static func step(_ s: inout Stretch, ownerSimilarity sim: Float, personalThreshold: Float,
                     otherSimilarities others: [Float], margin: Float = otherVoiceMargin,
                     lapseAfter: Int = confirmationLapseWindows,
                     firstMatchBar: Float = firstMatchThresholdWithOthers) -> Step {
        let firstMatch = s.verdict == .unknown
        var decision: VoiceMatchDecision
        if s.confirmed {
            // Confirmed as him: other voices don't stop him (1.4.2's rule) unless they win
            // `lapseAfter` windows in a row; then the stretch is no longer confirmed.
            decision = voiceMatch(ownerSimilarity: sim, threshold: personalThreshold, otherSimilarities: [])
            if !others.isEmpty {
                let full = voiceMatch(ownerSimilarity: sim, threshold: personalThreshold, otherSimilarities: others, margin: margin)
                // Windows that cleared his threshold but an other voice won, in a row (the
                // measured rule, the review's CurDecay2); any other window breaks the run.
                s.vetoRun = full.vetoed ? s.vetoRun + 1 : 0
                if lapseAfter > 0 && s.vetoRun >= lapseAfter {
                    s.confirmed = false
                    s.vetoRun = 0
                    decision = full
                }
            }
        } else {
            let thr = matchThreshold(personal: personalThreshold, firstMatch: firstMatch, otherVoicesTrained: !others.isEmpty,
                                     bar: firstMatchBar)
            decision = voiceMatch(ownerSimilarity: sim, threshold: thr, otherSimilarities: others, margin: margin)
        }
        let was = s.verdict
        var action = FrameAction.none
        if decision.isHim {
            if sim >= personalThreshold {
                s.confirmed = true
                s.provisional = false
            } else if firstMatch {
                s.provisional = true
            }
            s.verdict = .him
            if was != .him { action = .openLookAhead }
        } else {
            if was == .unknown || (was == .him && s.provisional) { action = .closeStretch }
            s.provisional = false
            s.verdict = .notHim
        }
        return Step(decision: decision, action: action)
    }

    /// The panel's voice match line once a match exists. Never "not you · gate open": while the
    /// gate still plays out a stretch whose newest match isn't him it says "gate closing".
    static func readoutLine(similarity: Float, countsAsHim: Bool, provisional: Bool, closerTo: String?, open: Bool) -> String {
        let who: String
        if let closerTo {
            who = "closer to " + closerTo
        } else if countsAsHim {
            who = provisional ? "you (first check)" : "you"
        } else {
            who = "not you"
        }
        let him = countsAsHim && closerTo == nil // a colleague closer is never him
        let gate = !open ? "gate closed" : (him ? "gate open" : "gate closing")
        return String(format: "Voice match %.2f · %@ · %@", similarity, who, gate)
    }

    // MARK: First match of a fresh stretch (1.5.0)

    /// The first voice match of a fresh stretch of speech is made on a shorter snippet (0.5 s),
    /// which scores him lower (median 0.53 against 0.64 for his later windows), so about 1 in 5
    /// of his phrase starts was shut on that one early doubt. While other voices are trained, the
    /// first match needs only this similarity; every later match uses his personal threshold.
    /// Evidence (15 Dec 2026, the app's own gate code with onset at 9 dB, his holdout recording,
    /// 68 starts, plus 8 real phrase starts): his doubted starts 15 -> 4 of 68 and 2 -> 0 of 8,
    /// mean first-word loss 63 -> 18 ms; colleague leak per start unchanged (desk 143 ms, nearby
    /// 170 ms) because the other-voice veto still applies to that first match. Without other
    /// voices the same bar roughly doubled the nearby colleague's leak (224 -> 426 ms), so with
    /// none trained the rule stays exactly as before. Other speakers' first scores seen: 0.12 to
    /// 0.27, so 0.30 is a thin margin that the veto, not the bar, is relied on to hold.
    /// A stretch opened only on this lowered bar has no hold: if its next window isn't him it closes
    /// at once (`step`, `Stretch.provisional`). On his real recordings (RESULTS-overlap.md): his
    /// first-word loss 63 -> 25 ms per start (14 -> 5 of 68 starts losing 100 ms or more); an
    /// untrained visitor's leak 0.98 -> 1.23 s per 35 s, against 1.97 s if the hold were kept.
    /// 1.7.0: from `SpeakerModelSpec.current`. That evidence is ResNet's (0.30); TitaNet-small
    /// scores lower, and the harness's 0.30 was 0.217 in raw TitaNet scores, so 0.22 (ruling R8: no trained
    /// colleague's first window passed at 0.20 to 0.30 on his real recordings).
    static let firstMatchThresholdWithOthers: Float = SpeakerModelSpec.current.firstMatchBarWithOthers

    /// The similarity a voice match needs to count as him. `bar` defaults to the current model's
    /// first-match bar (a parameter so the bench can compare models).
    static func matchThreshold(personal: Float, firstMatch: Bool, otherVoicesTrained: Bool,
                               bar: Float = firstMatchThresholdWithOthers) -> Float {
        guard firstMatch, otherVoicesTrained else { return personal }
        return min(personal, bar)
    }

    // MARK: His score over his main training and his speaking styles (1.7.0)

    /// A style's similarity counts toward his score only at or above this (TitaNet 0.42; controller
    /// ruling 17 Dec 2026, evidence in `SpeakerModelSpec.titanetSmall`).
    static let styleBar: Float = SpeakerModelSpec.current.styleBar

    /// His score for one window: the best of his similarity to his main training (slot 0, always
    /// counted) and his similarities to each speaking style in use (slots 1...) that reach
    /// `styleBar`, and which slot won (a tie goes to the lower slot, so to his main training). A
    /// style under its bar is left out, for the first match too. Empty: (-1, -1), never him. One
    /// threshold for the decision (his main training's), as tested; the colleague veto works on
    /// this score, so a colleague can never win on a style's credit (`step`). Allocates nothing.
    static func ownerScore(_ similarities: [Float], styleBar bar: Float = styleBar) -> (value: Float, index: Int) {
        var best = -1
        var value: Float = -1
        for i in similarities.indices where best < 0 || (similarities[i] > value && (i == 0 || similarities[i] >= bar)) {
            best = i
            value = similarities[i]
        }
        return (value, best)
    }

    // MARK: Guard: an "other voice" that would veto him (review 1.5.0, I1)

    /// Main check: profile-to-profile similarity at or above which an other voice's recording is
    /// taken to be mostly his own voice and is never used. Synthetic bench (macOS voices, the
    /// app's own profile build): same voice on different text 0.98; two different male voices
    /// 0.59; a female and a male voice 0.17; a colleague recording that was 30% him 0.747 (used),
    /// 40% him 0.83 and 60% him (refused). A recording partly him but under this line is still
    /// used; with the confirmation rule (`step`) its harm to him measured small (review round 2:
    /// a 30%-him profile kept 96.4% / 88.3% of his speech with a colleague 6 / 3 dB under him,
    /// against 96.9% / 88.3% with a clean one).
    /// 1.7.0: from `SpeakerModelSpec.current` (0.75 tuned on ResNet, kept for TitaNet by ruling R11).
    static let tooLikeOwner: Float = SpeakerModelSpec.current.tooLikeOwner

    /// Backstop: his own training windows (1 s, each with its leave-one-out similarity to his
    /// reference) are scored against the candidate with the gate's rule at the margin; if more
    /// than this share of them would be vetoed, the candidate is never used. 2%: his training
    /// gives about 25 windows, so a single vetoed window refuses it. On the synthetic bench it
    /// never fired (0% for recordings up to 60% him: a mixed profile is never 0.05 closer to his
    /// windows than his own reference); it guards a profile that is closer to him than his own.
    static let maxOwnerVetoShare: Float = SpeakerModelSpec.current.maxOwnerVetoShare

    /// His voice as the guard sees it: his reference and his own training windows.
    struct OwnerVoice {
        var embedding: [Float]
        /// His 1 s training windows' embeddings and their leave-one-out similarity to him.
        var windows: [[Float]]
        var windowSimilarities: [Float]
    }

    struct OtherVoiceCandidate {
        var id: String
        var embedding: [Float]
        /// Its training was rated poor (it recognises them inconsistently): never used.
        var poorQuality: Bool
        /// Its 1 s check windows and their leave-one-out similarity to its own profile (since
        /// profile version 2), for the style guard (b). Empty: no style can be checked against it.
        var windows: [[Float]] = []
        var windowSimilarities: [Float] = []
    }

    enum OtherVoiceUse: Equatable {
        case usable
        /// His own voice isn't trained (or checked yet) on this mic: nothing to compare with.
        case noOwnerVoice
        case poorQuality
        /// Profile similarity to his own (second check).
        case tooLikeYou(Float)
        /// Share of his own training windows it would veto (main check).
        case vetoesYou(Float)
        case wrongSize
    }

    /// Share of his training windows where the candidate wins at the margin.
    static func ownerVetoShare(owner: OwnerVoice, candidate: [Float], margin: Float = otherVoiceMargin) -> Float {
        let n = min(owner.windows.count, owner.windowSimilarities.count)
        guard n > 0 else { return 1 } // nothing to show it's safe: treat as vetoing him
        var vetoed = 0
        for i in 0..<n where owner.windowSimilarities[i] - likeness(owner.windows[i], candidate) < margin { vetoed += 1 }
        return Float(vetoed) / Float(n)
    }

    static func use(of c: OtherVoiceCandidate, owner: OwnerVoice?) -> OtherVoiceUse {
        guard let owner, !owner.embedding.isEmpty else { return .noOwnerVoice }
        guard c.embedding.count == owner.embedding.count else { return .wrongSize }
        if c.poorQuality { return .poorQuality }
        let like = likeness(c.embedding, owner.embedding)
        if like >= tooLikeOwner { return .tooLikeYou(like) }
        let share = ownerVetoShare(owner: owner, candidate: c.embedding)
        if share > maxOwnerVetoShare { return .vetoesYou(share) }
        return .usable
    }

    /// Cosine similarity (0 for vectors of different sizes).
    static func likeness(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot: Float = 0, na: Float = 0, nb: Float = 0
        for i in a.indices {
            dot += a[i] * b[i]
            na += a[i] * a[i]
            nb += b[i] * b[i]
        }
        return dot / max(1e-9, (na * nb).squareRoot())
    }

    /// The other voices the gate may use: only those `use(of:owner:)` passes (none without his
    /// own voice on that mic).
    static func usableOtherVoices(_ candidates: [OtherVoiceCandidate], owner: OwnerVoice?) -> [OtherVoiceRef] {
        candidates.filter { use(of: $0, owner: owner) == .usable }.map { OtherVoiceRef(id: $0.id, embedding: $0.embedding) }
    }

    // MARK: Guards: a speaking style that isn't him or helps a colleague (1.7.0)

    /// Share of a colleague's windows a style may credit, or of a style's windows a colleague may
    /// mute (2%, as for colleagues).
    static let maxStyleShare: Float = SpeakerModelSpec.current.maxStyleShare
    /// A style less like his main training than this isn't him (0.45, ruling R9: his most similar colleague
    /// 0.322, his weakest real style 0.594).
    static let styleMinLikeness: Float = SpeakerModelSpec.current.styleMinLikeness

    /// One of his speaking styles as the guards see it: its id (the style's kind, never a name),
    /// its reference, and its own 1 s check windows with their leave-one-out similarity.
    struct StyleCandidate {
        var id: String
        var embedding: [Float]
        var windows: [[Float]]
        var windowSimilarities: [Float]
    }

    enum StyleUse: Equatable {
        case usable
        /// (a) Likeness to his main training under `styleMinLikeness`: not him (say, a colleague
        /// talking during the recording).
        case notYou(Float)
        /// (b) It would let this share of the colleague's (id) own windows count as him, unvetoed.
        case givesCredit(String, Float)
        /// (c) This share of the style's own windows would be vetoed by the colleague (id).
        case mutedBy(String, Float)
        /// Another size than his main training (or a colleague's), no check windows, or a number that
    /// isn't finite (a broken model output): can't be checked.
        case wrongSize
    }

    /// Whether a style may reach the gate. Colleagues are vetted against his main training only
    /// (`use(of:owner:)`), so styles never change which colleagues are used; on a clash the style
    /// is refused and the colleague kept (ruling R5). `threshold` is his main training's.
    static func styleUse(style: StyleCandidate, main: OwnerVoice, usableColleagues: [OtherVoiceCandidate],
                         threshold: Float, margin: Float = otherVoiceMargin) -> StyleUse {
        let n = style.embedding.count
        guard n > 0, n == main.embedding.count, !style.windows.isEmpty,
              style.windows.count == style.windowSimilarities.count,
              style.windows.allSatisfy({ $0.count == n }),
              style.embedding.allSatisfy(\.isFinite), style.windows.allSatisfy({ $0.allSatisfy(\.isFinite) }),
              usableColleagues.allSatisfy({ $0.embedding.count == n })
        else { return .wrongSize }
        let like = likeness(style.embedding, main.embedding)
        if like < styleMinLikeness { return .notYou(like) }
        for c in usableColleagues {
            // (b) Its own windows that would count as him on this style and not be vetoed by its
            // own profile. No windows: nothing shows it's safe, refused.
            let m = min(c.windows.count, c.windowSimilarities.count)
            var credited = 0
            for j in 0..<m {
                let s = likeness(c.windows[j], style.embedding)
                if s >= threshold && s - c.windowSimilarities[j] >= margin { credited += 1 }
            }
            let credit: Float = m == 0 ? 1 : Float(credited) / Float(m)
            if credit > maxStyleShare { return .givesCredit(c.id, credit) }
            // (c) The style's own windows the colleague would veto.
            var muted = 0
            for i in style.windows.indices where style.windowSimilarities[i] - likeness(style.windows[i], c.embedding) < margin {
                muted += 1
            }
            let mute = Float(muted) / Float(style.windows.count)
            if mute > maxStyleShare { return .mutedBy(c.id, mute) }
        }
        return .usable
    }

    /// The styles the gate may use: only those `styleUse` passes.
    static func usableStyles(_ styles: [StyleCandidate], main: OwnerVoice, usableColleagues: [OtherVoiceCandidate],
                             threshold: Float) -> [OwnerStyleRef] {
        styles.filter { styleUse(style: $0, main: main, usableColleagues: usableColleagues, threshold: threshold) == .usable }
            .map { OwnerStyleRef(id: $0.id, embedding: $0.embedding) }
    }

    /// Everything the speaker gate gets besides his main training: the colleagues `use(of:owner:)`
    /// passes (never depending on the styles) and the styles that pass their guards against those
    /// colleagues. None without his main training on that mic.
    static func gateVoices(owner: OwnerVoice?, threshold: Float, colleagues: [OtherVoiceCandidate],
                           styles: [StyleCandidate]) -> (others: [OtherVoiceRef], styles: [OwnerStyleRef]) {
        let usable = colleagues.filter { use(of: $0, owner: owner) == .usable }
        let others = usable.map { OtherVoiceRef(id: $0.id, embedding: $0.embedding) }
        guard let owner, !owner.embedding.isEmpty else { return (others, []) }
        return (others, usableStyles(styles, main: owner, usableColleagues: usable, threshold: threshold))
    }
}

/// One of his speaking styles as the gate sees it (1.7.0): an id (the style's kind, never a name)
/// and the unit-length reference embedding from its voice profile.
struct OwnerStyleRef: Equatable {
    var id: String
    var embedding: [Float]
}
