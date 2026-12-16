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

    /// When neither the driver nor macOS can say how many apps listen (`users` nil): the mic
    /// then stays open as before. No virtual mic means nobody can be listening.
    static func appListening(virtualMicPresent: Bool, users: Int?) -> Bool {
        guard virtualMicPresent else { return false }
        guard let users else { return true }
        return users > 0
    }
}

/// Where the count of apps listening to the virtual mic comes from. Pure: the app reads the
/// driver's count and macOS's list of reading processes and passes them in.
/// macOS's list (macOS 14+) wins whenever it is known: the driver's count can go stale (a
/// phantom listener) and, since 1.6.2, is not required at all (it read back empty after an
/// app-only install, which kept the real mic open for hours). Only when neither can say is the
/// count unknown (nil), which keeps the mic open (`MicDemand.appListening`).
enum VirtualMicReaders {
    enum Source: Equatable { case macOS, driver, unknown }

    static func decide(driverCount: Int?, macOSPids: [Int32]?)
        -> (count: Int?, pids: [Int32]?, source: Source) {
        if let macOSPids { return (macOSPids.count, macOSPids, .macOS) }
        if let driverCount { return (driverCount, nil, .driver) }
        return (nil, nil, .unknown)
    }
}

/// Who the green status names (1.6.1, owner's choice 16 Dec 2026): the apps reading Solo's
/// virtual mic per macOS's list of reading processes ("Raycast listening"). Pure: the app looks
/// the names up (NSRunningApplication, main thread, only when the list changes) and passes them in.
enum ListeningApps {
    /// "Raycast listening", "Raycast and Zoom listening", "3 apps listening", or "Listening" when
    /// no name is known (macOS can't say, nobody reads yet, or only unnamed helpers read).
    /// `name` returns nil for processes that aren't user apps (daemons, system helpers) and for
    /// Solo itself; those are left out. Two processes of one app count once.
    static func status(pids: [Int32]?, name: (Int32) -> String?) -> String {
        var names = Set<String>()
        for pid in pids ?? [] {
            if let n = name(pid), !n.isEmpty { names.insert(n) }
        }
        let sorted = names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        switch sorted.count {
        case 0: return "Listening"
        case 1: return "\(sorted[0]) listening"
        case 2: return "\(sorted[0]) and \(sorted[1]) listening"
        default: return "\(sorted.count) apps listening"
        }
    }
}

/// The green status's name for a reading process (1.6.2, Caleb's live test 16 Dec 2026: Zoom
/// showed as "zoom.us", and Google Meet in Chrome as plain "Listening" because the reader is a
/// Chrome helper macOS gives no running app for). Pure: the app passes the executable path
/// (proc_pidpath) and a bundle-id lookup in.
enum ReaderAppName {
    /// Names people know an app by, where its own name differs, by bundle identifier.
    static let friendlyNames: [String: String] = ["us.zoom.xos": "Zoom"]

    static func friendlyName(bundleID: String?) -> String? {
        bundleID.flatMap { friendlyNames[$0] }
    }

    /// The outermost .app in `executablePath`, by its friendly name or its file name without
    /// ".app"; nil for a path with no .app (system daemons, WebKit's GPU process) and for Solo's
    /// own bundle or anything inside it. `bundleID` maps the outer .app's path to its bundle id.
    static func name(executablePath: String, ownBundlePath: String,
                     bundleID: (String) -> String?) -> String? {
        let parts = executablePath.split(separator: "/", omittingEmptySubsequences: false)
        guard let i = parts.firstIndex(where: { $0.hasSuffix(".app") }) else { return nil }
        let outer = parts[...i].joined(separator: "/")
        guard outer != ownBundlePath, !outer.hasPrefix(ownBundlePath + "/") else { return nil }
        if let friendly = friendlyName(bundleID: bundleID(outer)) { return friendly }
        let file = parts[i].dropLast(4)
        return file.isEmpty ? nil : String(file)
    }
}

/// When the green status looks the reading apps' names up (review m5): once per list of reading
/// processes, except that a list with a process macOS can't name yet (an app still launching)
/// isn't kept: it is looked up again on the next check, `maxRetries` times at most (a daemon or
/// system helper never gets a name).
struct ListeningNames {
    static let maxRetries = 5

    /// The list last named for good (outer nil: none yet; inner nil: macOS couldn't say).
    private var settled: [Int32]?? = .none
    private var pending: [Int32]?
    private var retries = 0

    /// The status text and whether to look again shortly, or nil when the list is unchanged
    /// and settled (nothing to do).
    mutating func update(pids: [Int32]?, name: (Int32) -> String?) -> (text: String, retry: Bool)? {
        let sorted = pids?.sorted()
        if case let .some(last) = settled, last == sorted { return nil }
        if sorted != pending { retries = 0 }
        pending = sorted
        var unnamed = false
        let text = ListeningApps.status(pids: sorted) { pid in
            let n = name(pid)
            if n == nil || n?.isEmpty == true { unnamed = true }
            return n
        }
        if unnamed && retries < Self.maxRetries {
            retries += 1
            settled = .none
            return (text, true)
        }
        settled = .some(sorted)
        return (text, false)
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
