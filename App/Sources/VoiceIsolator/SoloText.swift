import Foundation

/// The names he sees (Solo rebrand, Caleb 15 Dec 2026), in one place, and small text helpers the
/// panel uses. Pure, so they're tested without the app (Tests/solo_text_test.swift).
/// Only visible names: the bundle ID, the Application Support folder and the driver UID stay as
/// they were, so permissions and his voice training survive.
enum SoloText {
    /// "Solo" alone: the menu bar panel, Dock and Finder.
    static let appName = "Solo"
    /// The full title: the About window and the Settings header.
    static let fullTitle = "Solo - Voice Isolation Utility"
    /// The virtual mic, as apps list it (renamed with the driver).
    static let micName = "Solo Microphone (Isolated)"
    static let settingsTitle = "Solo Settings"
    /// The About window's credit line: this is a fork (licence and attribution kept).
    static let credit = "A fork of ilirhushi/mac-voice-isolator, with thanks to its authors."

    static func versionLine(_ version: String) -> String { "Version \(version)" }

    /// The panel's mic menu never asks for more than this many characters (it cuts further itself).
    static let shortNameLimit = 28

    /// A long name cut in the middle ("External USB…Input 3"), so the menu keeps its row; the
    /// menu itself lists every name in full.
    static func shortName(_ name: String, limit: Int = shortNameLimit) -> String {
        guard name.count > limit else { return name }
        let keep = limit - 1
        let head = (keep + 1) / 2
        return String(name.prefix(head)) + "…" + String(name.suffix(keep - head))
    }

    static let notConnectedSuffix = " (not connected)"

    /// The mic pill's text: the CHOSEN mic, in full (VoiceOver, the menu) and its name as shown.
    /// A chosen mic that is unplugged says so ("USB mic (not connected)"; the pill keeps the
    /// suffix whole and shortens the name) rather than showing the mic standing in for it.
    /// `connectedName` is the chosen mic's name if it's in the inputs list; `knownName` its name
    /// from elsewhere (its voice training). Only if neither is known does it show the mic in use.
    static func chosenMic(selectedUID: String, connectedName: String?, knownName: String?,
                          activeName: String) -> (full: String, short: String, notConnected: Bool) {
        if selectedUID.isEmpty { return ("System default", "System default", false) }
        if let connectedName { return (connectedName, shortName(connectedName), false) }
        if let knownName { return (knownName + notConnectedSuffix, shortName(knownName), true) }
        return (activeName, shortName(activeName), false)
    }

    // MARK: "Only my voice" (one row, Caleb 15 Dec 2026)

    static let onlyMyVoiceOff = "Off"
    static let trainMyVoice = "Train my voice…"
    static let retrainMyVoice = "Retrain my voice…"

    /// What the row's pill shows: the way it works when on, "Off" when off. nil on a mic not
    /// trained yet: then the row has no pill, only the Train my voice button.
    static func onlyMyVoicePill(micTrained: Bool, on: Bool, modeTitle: String) -> String? {
        guard micTrained else { return nil }
        return on ? modeTitle : onlyMyVoiceOff
    }

    /// The row's "i": what it does, which mic it's trained on, and the chosen way (or what Off means).
    static func onlyMyVoiceInfo(trainedOn micName: String?, on: Bool, modeTitle: String, modeCaption: String) -> String {
        guard let micName else {
            return "Mutes other people talking near you, once your voice is trained on this mic. "
                + "Each mic needs its own training."
        }
        let base = "Mutes other people talking near you. Trained on \(micName)."
        return base + "\n\n" + (on ? "\(modeTitle): \(modeCaption)"
                                   : "Off: other voices aren't removed. Pick a way in the menu to turn it on.")
    }

    /// Where the cleaned voice goes: in the panel's status "i" and in Settings.
    static let micHint = "In Raycast, Zoom, Meet, Teams or Discord, pick \u{201C}\(micName)\u{201D} as your mic."

    // MARK: Status line (owner's choice, 16 Dec 2026, 1.6.1)

    /// Grey: the mic is open only because the panel or Settings shows; filtered, but no app
    /// receives it.
    static func readyStatus(mic: String) -> String { "Ready · \(mic)" }
    static let readyCaption = "Filtering for the meters; no app is using Solo"
    static let readyInfo = "No app is using \u{201C}\(micName)\u{201D} right now, so the mic is on only for the meters, "
        + "filtered as an app would hear it. It closes with this panel. "
        + "Not dictation: this audio isn't kept for the replay report.\n\n" + micHint

    /// Green: `apps` is ListeningApps.status ("Raycast listening", "Listening").
    static func listeningStatus(apps: String, mic: String) -> String { "\(apps) · \(mic)" }
    static let listeningInfo = "Named from the apps macOS reports reading \u{201C}\(micName)\u{201D} "
        + "(\u{201C}Listening\u{201D} alone when it can't say which).\n\n" + micHint

    /// Under the replay report's Create button, always in sight (privacy).
    static let replayPrivacy = "The saved audio includes colleagues' voices near you."

    /// The panel shows the voice match readout in two parts, as in the approved mock-up: the
    /// match on the left, the gate's state on the right. Splits only at the last " · " when what
    /// follows is the gate's state; otherwise the whole line stays on the left. Never reorders
    /// or drops text.
    static func readoutParts(_ line: String) -> (left: String, right: String?) {
        guard let r = line.range(of: " · ", options: .backwards) else { return (line, nil) }
        let right = String(line[r.upperBound...])
        guard right.hasPrefix("gate ") else { return (line, nil) }
        return (String(line[..<r.lowerBound]), right)
    }
}
