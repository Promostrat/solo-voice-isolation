import Foundation

/// Why the real mic is open, and whether its audio counts as dictation (Promostrat fork,
/// Caleb 15 Dec 2026). Pure, so the rules are tested without audio (Tests/mic_demand_test.swift).
struct MicDemand: Equatable {
    /// An app reads Voice Isolator Microphone (or the driver can't say, so assume one does).
    var appListening = false
    /// The voice training window is open.
    var enrollmentWindowOpen = false
    /// The menu bar panel or the Settings window is showing (after the close delay).
    var previewOpen = false
    /// F18 was just pressed to start dictation (1.4.0): open the mic before the app starts
    /// reading, so the first words aren't clipped. On for `prewarmSeconds`; if no app listens
    /// by then, the normal rules close the mic again.
    var prewarm = false

    static let prewarmSeconds: TimeInterval = 4

    /// Whether the real mic should be open.
    var micNeeded: Bool { appListening || enrollmentWindowOpen || previewOpen || prewarm }

    /// Raw audio goes into the replay report's store only while an app listens: that is
    /// real dictation. Audio heard only to show levels (the panel, Settings, the training
    /// window between recordings) is never kept.
    var collectsDictation: Bool { appListening }

    /// The processing thread's test for each raw block: kept for the replay report only while
    /// dictation is being collected, and never while recording voice training.
    static func keepsRawBlock(collectingDictation: Bool, enrolling: Bool) -> Bool {
        collectingDictation && !enrolling
    }

    /// The mic is open only so the panel or Settings can show levels: no app listens and
    /// the training window isn't open.
    var previewOnly: Bool { previewOpen && !appListening && !enrollmentWindowOpen }

    /// Drivers from before the listener count can't report it (`users` nil): the mic then
    /// stays open as before. No virtual mic means nobody can be listening.
    static func appListening(virtualMicPresent: Bool, users: Int?) -> Bool {
        guard virtualMicPresent else { return false }
        guard let users else { return true }
        return users > 0
    }
}

/// Windows that want the mic open to show levels.
enum PreviewSource: Hashable {
    case panel
    case settings
}

/// Keeps the preview on while any source shows, and turns it off only after every source
/// has been hidden for `closeDelay`, so a quick close and reopen doesn't stop and restart
/// the audio units. Every hide that leaves nothing showing asks for a close check, and the
/// check turns the preview off if still nothing shows, so it can't stay on by itself.
struct PreviewHold: Equatable {
    static let closeDelay: TimeInterval = 1.0

    private(set) var showing: Set<PreviewSource> = []
    private(set) var isOn = false

    enum Change: Equatable {
        case none
        /// Turned on: open the mic now.
        case turnedOn
        /// Nothing shows any more: call `closeIfStillHidden()` after `closeDelay`.
        case scheduleClose
    }

    mutating func set(_ source: PreviewSource, visible: Bool) -> Change {
        if visible {
            showing.insert(source)
            if isOn { return .none }
            isOn = true
            return .turnedOn
        }
        guard showing.remove(source) != nil, showing.isEmpty, isOn else { return .none }
        return .scheduleClose
    }

    /// The delayed check: turns the preview off (returns true) only if nothing shows.
    mutating func closeIfStillHidden() -> Bool {
        guard isOn, showing.isEmpty else { return false }
        isOn = false
        return true
    }
}
