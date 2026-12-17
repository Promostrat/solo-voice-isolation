// Unit test for the Solo rebrand's visible names and the panel's voice match readout split
// (App/Sources/VoiceIsolator/SoloText.swift; pure, no UI):
//   swiftc -parse-as-library App/Sources/VoiceIsolator/SoloText.swift Tests/solo_text_test.swift \
//     -o /tmp/solo_text_test && /tmp/solo_text_test
import Foundation

@main
enum SoloTextTest {
    static var failures = 0

    static func check(_ ok: Bool, _ what: String, line: Int = #line) {
        if !ok {
            failures += 1
            print("FAIL (line \(line)): \(what)")
        }
    }

    static func main() {
        // Names he sees (Caleb, 15 Dec 2026).
        check(SoloText.appName == "Solo", "app name")
        check(SoloText.fullTitle == "Solo - Voice Isolation Utility", "full title")
        check(SoloText.micName == "Solo Microphone (Isolated)", "virtual mic name")
        check(SoloText.settingsTitle == "Solo Settings", "Settings window title")
        check(SoloText.credit.contains("ilirhushi/mac-voice-isolator"), "About credit names the upstream project")
        check(SoloText.versionLine("1.6.0") == "Version 1.6.0", "version line")

        // Status wording (owner's choice, 16 Dec 2026, 1.6.1).
        check(SoloText.readyStatus(mic: "Wireless microphone") == "Ready · Wireless microphone", "grey status")
        check(SoloText.readyCaption == "Filtering for the meters; no app is using Solo", "grey caption")
        check(SoloText.listeningStatus(apps: "Raycast listening", mic: "Wireless microphone")
              == "Raycast listening · Wireless microphone", "green status")
        check(SoloText.listeningStatus(apps: "Listening", mic: "Wireless microphone") == "Listening · Wireless microphone",
              "green status, names unknown")
        check(SoloText.readyInfo.contains("No app is using") && SoloText.readyInfo.contains(SoloText.micHint),
              "grey status i explains the state and where to pick the mic")
        check(SoloText.listeningInfo.contains("reading") && SoloText.listeningInfo.contains(SoloText.micHint),
              "green status i explains who is named")

        // The readout splits into the match (left) and the gate (right), as in the mock-up.
        let a = SoloText.readoutParts("Voice match 0.62 · you · gate open")
        check(a.left == "Voice match 0.62 · you" && a.right == "gate open", "speaker gate readout: \(a)")
        let b = SoloText.readoutParts("Voice match 0.41 · closer to Colleague 1 · gate closed")
        check(b.left == "Voice match 0.41 · closer to Colleague 1" && b.right == "gate closed", "closer-to readout: \(b)")
        let c = SoloText.readoutParts("Voice match: listening… · gate closed")
        check(c.left == "Voice match: listening…" && c.right == "gate closed", "listening readout: \(c)")
        // No gate part: the whole line stays on the left, nothing is lost.
        let d = SoloText.readoutParts("Level gate: open")
        check(d.left == "Level gate: open" && d.right == nil, "level gate readout: \(d)")
        // A right part that isn't the gate's state stays in the left part (never reorders text).
        let e = SoloText.readoutParts("Voice match 0.50 · you (first check)")
        check(e.left == "Voice match 0.50 · you (first check)" && e.right == nil, "no gate word: \(e)")

        // Long mic names are cut in the middle for the panel's menu; short ones stay whole.
        check(SoloText.shortName("Wireless microphone") == "Wireless microphone", "short name kept")
        let long = SoloText.shortName("External USB Audio Interface Microphone Input 3")
        check(long.count == SoloText.shortNameLimit && long.hasPrefix("External") && long.hasSuffix("Input 3") && long.contains("…"),
              "long name cut in the middle: \(long)")

        // "Only my voice" is one row (Caleb, 15 Dec 2026): a pill showing the way it works, or
        // "Off"; on a mic not trained yet, no pill (nil), just the Train my voice button.
        check(SoloText.onlyMyVoicePill(micTrained: true, on: true, modeTitle: "Speaker gate") == "Speaker gate",
              "trained and on: the pill shows the way it works")
        check(SoloText.onlyMyVoicePill(micTrained: true, on: false, modeTitle: "Speaker gate") == "Off",
              "trained and off: the pill shows Off")
        check(SoloText.onlyMyVoicePill(micTrained: false, on: true, modeTitle: "Speaker gate") == nil,
              "untrained mic, on: no pill, the Train button")
        check(SoloText.onlyMyVoicePill(micTrained: false, on: false, modeTitle: "Speaker gate") == nil,
              "untrained mic, off: no pill, the Train button")
        check(SoloText.onlyMyVoiceOff == "Off" && SoloText.trainMyVoice.hasPrefix("Train my voice"), "row choice names")

        // The "i" text: trained mic and the chosen way; off says what that means; untrained asks for training.
        let onInfo = SoloText.onlyMyVoiceInfo(trainedOn: "Wireless microphone", on: true,
                                              modeTitle: "Speaker gate", modeCaption: "Lets sound through.")
        check(onInfo.contains("Trained on Wireless microphone.") && onInfo.hasSuffix("Speaker gate: Lets sound through."),
              "info, on: \(onInfo)")
        let offInfo = SoloText.onlyMyVoiceInfo(trainedOn: "Wireless microphone", on: false,
                                               modeTitle: "Speaker gate", modeCaption: "Lets sound through.")
        check(offInfo.contains("Off") && !offInfo.contains("Lets sound through."), "info, off: \(offInfo)")
        let untrainedInfo = SoloText.onlyMyVoiceInfo(trainedOn: nil, on: true,
                                                     modeTitle: "Speaker gate", modeCaption: "Lets sound through.")
        check(untrainedInfo.contains("once your voice is trained on this mic"), "info, untrained: \(untrainedInfo)")

        // The panel's mic pill names the CHOSEN mic; an unplugged one says so instead of
        // showing the mic standing in for it (review finding, 15 Dec 2026).
        let none = SoloText.chosenMic(selectedUID: "", connectedName: nil, knownName: nil, activeName: "Wireless microphone")
        check(none.full == "System default" && none.short == "System default", "no mic chosen: \(none)")
        let plugged = SoloText.chosenMic(selectedUID: "u1", connectedName: "MacBook Pro Microphone", knownName: nil,
                                         activeName: "MacBook Pro Microphone")
        check(plugged.full == "MacBook Pro Microphone" && plugged.short == "MacBook Pro Microphone", "chosen and connected: \(plugged)")
        let gone = SoloText.chosenMic(selectedUID: "u2", connectedName: nil, knownName: "USB studio microphone",
                                      activeName: "Wireless microphone")
        check(gone.full == "USB studio microphone (not connected)" && gone.short == "USB studio microphone"
              && gone.notConnected, "chosen and unplugged names the chosen mic, not the one in use: \(gone)")
        check(!plugged.notConnected && !none.notConnected, "connected mics aren't flagged")
        let longGone = SoloText.chosenMic(selectedUID: "u3", connectedName: nil,
                                          knownName: "External USB Audio Interface Microphone Input 3", activeName: "Wireless microphone")
        check(longGone.full.hasSuffix("(not connected)") && longGone.short.count == SoloText.shortNameLimit && longGone.notConnected,
              "long unplugged name: \(longGone)")
        let unknown = SoloText.chosenMic(selectedUID: "u4", connectedName: nil, knownName: nil, activeName: "Wireless microphone")
        check(unknown.full == "Wireless microphone" && !unknown.notConnected,
              "unknown chosen name falls back to the mic in use: \(unknown)")

        // Where the cleaned voice goes: one text, shown in the panel's "i" and in Settings.
        check(SoloText.micHint.contains(SoloText.micName), "mic hint names the virtual mic")
        check(SoloText.replayPrivacy == "The saved audio includes colleagues' voices near you.", "replay privacy line")

        // Speaking styles (Caleb, 17 Dec 2026, 1.7.0): the training window's menu and Settings.
        check(SoloText.whatToRecord == "What to record" && SoloText.myVoice == "My voice", "menu title and first item")
        check(VoiceStyleKind.allCases.map(\.title) == ["Dictating", "Mumbling", "Chewing", "Tired", "Drinking", "Dictation bursts"],
              "the six styles, in the menu's order")
        check(SoloText.stylesRecorded(6) == "6 of 6 recorded", "Settings' count")
        check(SoloText.whatToRecordItem(title: "Tired", recorded: true) == "Tired, recorded", "spoken tick")
        check(VoiceStyleKind.allCases.allSatisfy { $0.instruction.count < 80 }, "each instruction fits one line")
        check(SoloText.stylesInfo.contains(SoloText.voiceTrainingPlace) && SoloText.stylesInfo.contains("this Mac")
              && !SoloText.stylesInfo.contains("Retrain my voice"),
              "the styles' i says where to record them (Settings, not the panel) and that they stay on this Mac")

        // Main training in Settings (Caleb, 17 Dec 2026, 1.7.1): retrain and delete live there, the
        // panel's menu only holds the ways and Off.
        check(SoloText.voiceTrainingPlace == "Settings → Voice training", "where training lives")
        check(SoloText.mainTraining == "My voice (main training)", "main training item")
        check(SoloText.mainTrainingMissing == "My voice: not trained", "untrained mic item")
        check(SoloText.retrainButton == "Retrain…" && SoloText.trainButton == "Train…", "item buttons")
        check(SoloText.deleteMainTrainingQuestion(micName: "Wireless microphone")
              == "Delete your voice training on Wireless microphone?", "delete question names the mic")
        let effect = SoloText.deleteMainTrainingEffect(last: false)
        check(effect.contains("Only my voice stops removing other voices on this mic until you train it again")
              && effect.contains("speaking styles on this mic are kept")
              && effect.contains("not used until then") && !effect.contains("turns off"),
              "delete says what happens: \(effect)")
        let lastEffect = SoloText.deleteMainTrainingEffect(last: true)
        check(lastEffect.hasPrefix(effect) && lastEffect.hasSuffix(" Only my voice turns off until you train again."),
              "the last training also says Only my voice turns off: \(lastEffect)")
        check(SoloText.trainAgainInSettings.contains(SoloText.voiceTrainingPlace), "warnings point to Settings")

        // Review wording (chunk 2 review, item 4).
        check(SoloText.recordMyVoiceFirst == "Record your own voice (My voice) on this mic first: styles are checked against it.",
              "styles need his own training first")
        check(SoloText.stylesNotUsedByMode("Level gate") == "Only the voice-match ways use these. You're on Level gate, so they aren't used right now.",
              "styles off in a mode that doesn't use them")

        if failures == 0 { print("solo_text_test: all passed") } else { print("solo_text_test: \(failures) failed"); exit(1) }
    }
}
