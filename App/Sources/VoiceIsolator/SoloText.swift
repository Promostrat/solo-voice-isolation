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
    static func shortName(_ name: String) -> String {
        guard name.count > shortNameLimit else { return name }
        let keep = shortNameLimit - 1
        let head = (keep + 1) / 2
        return String(name.prefix(head)) + "…" + String(name.suffix(keep - head))
    }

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
