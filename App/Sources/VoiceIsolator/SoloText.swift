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
    /// On a mic not trained yet, the row's button. Its menu holds only the ways and Off: retraining
    /// and deleting live in Settings (Caleb, 17 Dec 2026, 1.7.1).
    static let trainMyVoice = "Train my voice…"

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

    // MARK: Main training in Settings (Caleb, 17 Dec 2026, 1.7.1)

    /// Where his voice training is retrained or deleted (warnings and captions point here).
    static let voiceTrainingPlace = "Settings → Voice training"
    /// The first item under each mic in Settings.
    static let mainTraining = "My voice (main training)"
    static let mainTrainingMissing = "My voice: not trained"
    static let retrainButton = "Retrain…"
    static let trainButton = "Train…"
    /// A mic not in use can't be recorded through.
    static let trainingNeedsThisMic = "To train or retrain, use this mic."

    /// The in-window confirmation before deleting a mic's main training.
    static func deleteMainTrainingQuestion(micName: String) -> String { "Delete your voice training on \(micName)?" }
    /// `last`: no other mic is trained, so Only my voice also turns off.
    static func deleteMainTrainingEffect(last: Bool) -> String {
        "Only my voice stops removing other voices on this mic until you train it again. "
            + "Your speaking styles on this mic are kept, but not used until then."
            + (last ? " Only my voice turns off until you train again." : "")
    }
    static let deleteMainTrainingConfirm = "Delete training"

    /// Ends a warning that his training needs recording again.
    static let trainAgainInSettings = "Train it again in \(voiceTrainingPlace)."

    // MARK: Speaking styles (1.7.0, Caleb 17 Dec 2026)

    /// The training window's menu: his main training, then the six styles.
    static let whatToRecord = "What to record"
    static let myVoice = "My voice"

    /// A menu item as VoiceOver reads it: the tick beside a recorded style is the visible sign,
    /// this says it in words.
    static func whatToRecordItem(title: String, recorded: Bool) -> String {
        recorded ? "\(title), recorded" : title
    }

    /// Settings' line under each mic: "4 of 6 recorded".
    static func stylesRecorded(_ count: Int) -> String {
        "\(count) of \(VoiceStyleKind.allCases.count) recorded"
    }

    /// A style needs his own training on the mic first (the window and its message say this).
    static let recordMyVoiceFirst = "Record your own voice (\(myVoice)) on this mic first: styles are checked against it."

    /// Settings, when the chosen way of keeping others out doesn't use his styles.
    static func stylesNotUsedByMode(_ modeTitle: String) -> String {
        "Only the voice-match ways use these. You're on \(modeTitle), so they aren't used right now."
    }

    /// Settings and the window when the styles' list can't be read.
    static let stylesListUnreadable = "The list of speaking styles on this Mac can't be read, so none are used and nothing can be recorded "
        + "or deleted here. Quit the app and remove voice-styles.json and voice-style-* from the app's folder to start again."

    static let stylesInfo = "Solo also recognises you when you mumble, chew, sound tired, drink or dictate in short bursts, "
        + "once you've recorded 30 seconds of each on this mic (Record… beside each style in \(voiceTrainingPlace)). "
        + "A style is used only if it sounds like your training and doesn't let a colleague through. "
        + "Recordings stay on this Mac; delete any of them here."
}

/// His speaking styles (1.7.0, Caleb 17 Dec 2026): ways he sounds that his main training doesn't
/// cover. 30 s of each per mic; the speaker gate scores him as the best of his training and these.
/// The raw value is the style's id everywhere (files, the gate, the log), never a name.
enum VoiceStyleKind: String, CaseIterable, Codable, Identifiable {
    case dictating, mumbling, chewing, tired, drinking, bursts

    var id: String { rawValue }

    /// The name he sees.
    var title: String {
        switch self {
        case .dictating: return "Dictating"
        case .mumbling: return "Mumbling"
        case .chewing: return "Chewing"
        case .tired: return "Tired"
        case .drinking: return "Drinking"
        case .bursts: return "Dictation bursts"
        }
    }

    /// The name in the session-ended log line.
    var summaryName: String { title.lowercased() }

    /// The training window's one-line instruction.
    var instruction: String {
        switch self {
        case .dictating: return "Dictate as you normally do, in your usual voice."
        case .mumbling: return "Mumble: low, lazy, half-swallowed words."
        case .chewing: return "Dictate as usual while chewing (gum or food)."
        case .tired: return "Talk as you do when you're tired: slow, flat, low energy."
        case .drinking: return "Talk between sips of a drink, and straight after swallowing."
        case .bursts: return "Short dictation bursts with pauses: a few words, stop, a few more."
        }
    }
}
