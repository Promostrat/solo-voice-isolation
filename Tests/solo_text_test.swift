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

        if failures == 0 { print("solo_text_test: all passed") } else { print("solo_text_test: \(failures) failed"); exit(1) }
    }
}
