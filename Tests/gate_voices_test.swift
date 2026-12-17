// Unit test for what reaches the live speaker gate besides his training (1.7.0 chunk 2 review,
// Important 1): which colleagues and speaking styles `GateVoices.refs` passes for the mic in use,
// which styles get checked and when, and the steps after each event that `AppController.after`
// carries out. Synthetic 8-number vectors; no models, no audio. Run it with
// Tests/gate_voices_test.sh (it links the sherpa-onnx libraries because VoiceProfile.swift needs them
// to build, and checks the controller's call sites).
import Foundation

/// Stand-in for the app's diagnostics (nothing is written anywhere).
enum Diag {
    static var directory = FileManager.default.temporaryDirectory
    static func note(_ m: String) {}
    static func error(_ m: String) {}
}

@main
enum GateVoicesTest {
    static var failures = 0

    static func check(_ ok: Bool, _ what: String, line: Int = #line) {
        if !ok {
            failures += 1
            print("FAIL (line \(line)): \(what)")
        }
    }

    static func axis(_ i: Int) -> [Float] { var v = [Float](repeating: 0, count: 8); v[i] = 1; return v }
    static func mix(_ a: [Float], _ x: Float, _ b: [Float], _ y: Float) -> [Float] { zip(a, b).map { $0 * x + $1 * y } }

    /// A profile whose own windows sit on its reference (leave-one-out 0.6), quality good.
    static func profile(_ v: [Float], windows: Int = 30) -> VoiceProfile {
        VoiceProfile(version: VoiceProfile.currentVersion, sampleKey: "k", embedding: v, referenceWindows: 20,
                     checkWindows: windows, matchMedian: 0.7, matchLow: 0.6,
                     checkEmbeddings: (0..<windows).map { _ in v }, checkSimilarities: [Float](repeating: 0.6, count: windows),
                     speechSeconds: 26, speechPeakDB: -14, maxPeakDB: -6)
    }

    static func main() {
        let mic = "micA", other = "micB"
        let owner = profile(axis(0))
        let clean = profile(mix(axis(0), 0.7, axis(1), 0.7))
        var notHimV = [Float](repeating: 0, count: 8); notHimV[0] = 0.3; notHimV[2] = (1 - 0.09).squareRoot()
        let notHim = profile(notHimV)
        let colleague = OtherVoiceInfo(id: "c1", micKey: mic, label: "Colleague 1", trainedAt: Date())
        let elsewhere = OtherVoiceInfo(id: "c2", micKey: other, label: "Colleague 2", trainedAt: Date())
        func style(_ k: VoiceStyleKind, _ m: String = mic) -> VoiceStyleInfo {
            VoiceStyleInfo(micKey: m, kind: k, recordedAt: Date(), sampleKey: "\(m)-\(k.rawValue)")
        }
        // Given out of the kinds' order on purpose.
        let styles = [style(.bursts), style(.mumbling), style(.chewing), style(.tired), style(.drinking),
                      style(.dictating, other), style(.dictating)]
        let checks: [String: VoiceCheck] = [
            style(.bursts).id: .ready(clean), style(.mumbling).id: .ready(clean), style(.chewing).id: .checking,
            style(.tired).id: .failed("x"), style(.drinking).id: .ready(notHim), style(.dictating, other).id: .ready(clean),
            style(.dictating).id: .ready(clean),
        ]
        let colleagueChecks: [String: VoiceCheck] = ["c1": .ready(profile(axis(3))), "c2": .ready(profile(axis(4)))]
        func refs(owner o: VoiceCheck? = .ready(owner), changeable: Bool = true, styleChecks: [String: VoiceCheck]? = nil,
                  colleagueChecks cc: [String: VoiceCheck]? = nil) -> (others: [OtherVoiceRef], styles: [OwnerStyleRef]) {
            GateVoices.refs(activeMicKey: mic, ownerCheck: o, styles: styles, styleChecks: styleChecks ?? checks,
                            colleagues: [colleague, elsewhere], colleagueChecks: cc ?? colleagueChecks, changeable: changeable)
        }

        // Which styles reach the gate.
        let r = refs()
        check(r.styles.map(\.id) == ["dictating", "mumbling", "bursts"],
              "ready, passing styles of the mic in use, in the kinds' order (got \(r.styles.map(\.id)))")
        check(!r.styles.contains { $0.id == "chewing" }, "a style still checking is left out")
        check(!r.styles.contains { $0.id == "tired" }, "a style whose check failed is left out")
        check(!r.styles.contains { $0.id == "drinking" }, "a style its guards refuse (not him) is left out")
        check(r.styles.filter { $0.id == "dictating" }.count == 1, "another mic's style is left out")
        check(r.styles.first?.embedding == clean.embedding, "the style's own reference goes to the gate")
        check(r.others.map(\.id) == ["c1"], "only the mic in use's colleague (got \(r.others.map(\.id)))")

        // Nothing without his checked training, or while an import holds the folder.
        for o in [nil, VoiceCheck.checking, .failed("x")] {
            let n = refs(owner: o)
            check(n.others.isEmpty && n.styles.isEmpty, "his training not ready (\(String(describing: o))): nothing")
        }
        let blocked = refs(changeable: false)
        check(blocked.others.isEmpty && blocked.styles.isEmpty, "folder held by an import: nothing")

        // A colleague not checked yet is left out; styles are still used.
        let noColleague = refs(colleagueChecks: ["c1": .checking])
        check(noColleague.others.isEmpty && noColleague.styles.map(\.id) == ["dictating", "mumbling", "bursts"],
              "a colleague still checking: left out, styles unaffected")
        // A style that credits the colleague is refused, the colleague kept (R5).
        let creditor = profile(mix(axis(0), 0.6, axis(1), 0.8))
        var leaky = profile(axis(3), windows: 50)
        leaky.checkEmbeddings = (0..<50).map { $0 < 5 ? mix(axis(3), 0.6, axis(1), 0.8) : axis(3) }
        var creditChecks = checks
        creditChecks[style(.mumbling).id] = .ready(creditor)
        let credit = refs(styleChecks: creditChecks, colleagueChecks: ["c1": .ready(leaky)])
        check(credit.others.map(\.id) == ["c1"] && !credit.styles.contains { $0.id == "mumbling" },
              "a style that would let the colleague through: style left out, colleague kept")

        // Which styles get checked: not checked yet, on a mic whose training is checked.
        let toCheck = GateVoices.stylesToCheck([style(.mumbling), style(.chewing), style(.dictating, other)],
                                               styleChecks: [style(.chewing).id: .checking], readyMicKeys: [mic])
        check(toCheck.map(\.id) == [style(.mumbling).id], "only unchecked styles of mics with a checked training")
        check(GateVoices.stylesToCheck([style(.mumbling)], styleChecks: [:], readyMicKeys: []).isEmpty,
              "no checked training: no style checked (his training goes first)")

        // The steps after each event (AppController.after carries them out).
        check(GateVoices.steps(after: .trainingChecked) == [.push, .checkStyles],
              "after his training's check: push, then check the styles that can be checked now")
        check(GateVoices.steps(after: .styleChecked).contains(.push), "after a style's check: push")
        check(GateVoices.steps(after: .styleChanged).contains(.push), "after a style is saved or deleted: push")
        check(GateVoices.steps(after: .stylesLoaded).contains(.checkStyles), "after the list loads: check styles")

        if failures > 0 {
            print("gate_voices_test: \(failures) failure(s)")
            exit(1)
        }
        print("gate_voices_test: all passed")
    }
}
