import Foundation

/// What the live speaker gate gets besides his training (1.7.0): which colleagues and which of his
/// speaking styles, and in what order the app checks and pushes them. Pure decisions over the app's
/// state (no models, no audio, no UI), so Tests/gate_voices_test.sh checks exactly what
/// `AppController` runs; the controller only gathers its state and carries the steps out.
enum GateVoices {
    // MARK: Candidates from profiles

    static func ownerVoice(_ p: VoiceProfile) -> GateRules.OwnerVoice {
        GateRules.OwnerVoice(embedding: p.embedding, windows: p.checkEmbeddings, windowSimilarities: p.checkSimilarities)
    }

    static func colleagueCandidate(id: String, _ p: VoiceProfile) -> GateRules.OtherVoiceCandidate {
        GateRules.OtherVoiceCandidate(id: id, embedding: p.embedding, poorQuality: p.quality == .poor,
                                      windows: p.checkEmbeddings, windowSimilarities: p.checkSimilarities)
    }

    static func styleCandidate(_ kind: VoiceStyleKind, _ p: VoiceProfile) -> GateRules.StyleCandidate {
        GateRules.StyleCandidate(id: kind.rawValue, embedding: p.embedding, windows: p.checkEmbeddings,
                                 windowSimilarities: p.checkSimilarities)
    }

    /// Whether the gate may use one style, judged against his training and the colleagues the gate
    /// uses on that mic (`GateRules.styleUse`); the window, Settings and the import say the same.
    static func styleUse(_ kind: VoiceStyleKind, style p: VoiceProfile, owner: VoiceProfile,
                         colleagues: [GateRules.OtherVoiceCandidate]) -> GateRules.StyleUse {
        let main = ownerVoice(owner)
        let usable = colleagues.filter { GateRules.use(of: $0, owner: main) == .usable }
        return GateRules.styleUse(style: styleCandidate(kind, p), main: main, usableColleagues: usable, threshold: owner.threshold)
    }

    // MARK: What reaches the gate

    /// The colleagues and styles for the mic in use (`activeMicKey`): nothing unless his own
    /// training there is checked and the folder may be used (`changeable`: no import holds it);
    /// only that mic's colleagues and styles whose own checks are ready; colleagues as
    /// `GateRules.use` passes them (never depending on styles); styles that pass their guards
    /// against those colleagues, in the kinds' order (the gate's slots).
    static func refs(activeMicKey: String, ownerCheck: VoiceCheck?, styles: [VoiceStyleInfo], styleChecks: [String: VoiceCheck],
                     colleagues: [OtherVoiceInfo], colleagueChecks: [String: VoiceCheck],
                     changeable: Bool) -> (others: [OtherVoiceRef], styles: [OwnerStyleRef]) {
        guard changeable, case let .ready(owner)? = ownerCheck else { return ([], []) }
        let colleagueCandidates = colleagues.filter { $0.micKey == activeMicKey }.compactMap { v -> GateRules.OtherVoiceCandidate? in
            guard case let .ready(p)? = colleagueChecks[v.id] else { return nil }
            return colleagueCandidate(id: v.id, p)
        }
        let order = VoiceStyleKind.allCases
        let styleCandidates = styles.filter { $0.micKey == activeMicKey }
            .sorted { order.firstIndex(of: $0.kind)! < order.firstIndex(of: $1.kind)! }
            .compactMap { s -> GateRules.StyleCandidate? in
                guard case let .ready(p)? = styleChecks[s.id] else { return nil }
                return styleCandidate(s.kind, p)
            }
        return GateRules.gateVoices(owner: ownerVoice(owner), threshold: owner.threshold,
                                    colleagues: colleagueCandidates, styles: styleCandidates)
    }

    // MARK: When to check and push

    /// The stored styles to check now: not checked yet in this run, on a mic whose own training is
    /// checked (`readyMicKeys`). So on first launch his training goes first, then the colleagues
    /// (queued at launch), then the styles.
    static func stylesToCheck(_ styles: [VoiceStyleInfo], styleChecks: [String: VoiceCheck],
                              readyMicKeys: Set<String>) -> [VoiceStyleInfo] {
        styles.filter { styleChecks[$0.id] == nil && readyMicKeys.contains($0.micKey) }
    }

    /// Something that changes what the gate may use.
    enum Event {
        /// His own training on a mic finished its check (passed or failed).
        case trainingChecked
        /// A style finished its check.
        case styleChecked
        /// A style was recorded, replaced or deleted.
        case styleChanged
        /// The styles' list was loaded.
        case stylesLoaded
    }

    struct Steps: OptionSet {
        let rawValue: Int
        /// Push the colleagues and styles to the gate again (`refs`).
        static let push = Steps(rawValue: 1)
        /// Start checks for styles that can be checked now (`stylesToCheck`).
        static let checkStyles = Steps(rawValue: 2)
    }

    /// What the app does after each event; `AppController.after(_:)` carries it out.
    static func steps(after e: Event) -> Steps {
        switch e {
        case .trainingChecked: return [.push, .checkStyles]
        case .styleChecked, .styleChanged: return [.push]
        case .stylesLoaded: return [.checkStyles]
        }
    }
}
