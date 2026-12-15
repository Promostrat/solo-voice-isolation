import AppKit
import CoreGraphics
import Foundation

/// Watches for Raycast's dictation indicator (1.4.2; rules in RaycastHUD). Polls the on-screen
/// window list 10 times a second on a utility queue, only while `setActive(true)` (an app reads
/// the virtual mic and the F18 tap is on); otherwise it doesn't poll at all.
///
/// Reads only each window's owner process id, owner name, layer and size. Never window titles or
/// content, so it needs no Screen Recording permission (without it macOS leaves titles out of the
/// list anyway; owner, layer and bounds are always there).
final class RaycastHUDWatcher: @unchecked Sendable {
    static let interval: TimeInterval = 0.1
    /// Raycast's process ids are looked up again this often (it can restart).
    static let pidRefresh: TimeInterval = 2

    private let lock = NSLock()
    private var hud = RaycastHUD()
    private let queue = DispatchQueue(label: "VoiceIsolator.RaycastHUD", qos: .utility)
    private var timer: DispatchSourceTimer? // main thread
    private var pids: Set<Int32> = []      // poll queue only
    private var pidsAt: TimeInterval = -.infinity
    /// Called on the main queue the first time the indicator is seen this session.
    var onFirstSighting: (() -> Void)?

    /// Main thread: polls while `active`.
    func setActive(_ active: Bool) {
        if active, timer == nil {
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now(), repeating: Self.interval, leeway: .milliseconds(20))
            t.setEventHandler { [weak self] in self?.poll() }
            timer = t
            t.resume()
        } else if !active, let t = timer {
            t.cancel()
            timer = nil
        }
    }

    var isActive: Bool { timer != nil }

    // MARK: - Any thread (the tap's)

    func dictation() -> (dictating: Bool, indicatorMissing: Bool) {
        let now = Self.now()
        lock.lock()
        defer { lock.unlock() }
        return (hud.dictating(now: now), hud.indicatorMissing)
    }

    func indicatorVisible() -> Bool? {
        let now = Self.now()
        lock.lock()
        defer { lock.unlock() }
        return hud.indicatorVisible(now: now)
    }

    func startPassed() {
        let now = Self.now()
        lock.lock()
        hud.startPassed(now: now)
        lock.unlock()
    }

    var indicatorMissing: Bool {
        lock.lock()
        defer { lock.unlock() }
        return hud.indicatorMissing
    }

    // MARK: - Poll queue

    private func poll() {
        let now = Self.now()
        if now - pidsAt >= Self.pidRefresh {
            pids = Set(NSRunningApplication.runningApplications(withBundleIdentifier: RaycastHUD.bundleID)
                .map(\.processIdentifier))
            pidsAt = now
        }
        let visible = Self.indicatorOnScreen(raycastPIDs: pids)
        lock.lock()
        let wasSeen = hud.everSeen
        hud.observe(visible: visible, now: now)
        lock.unlock()
        if visible && !wasSeen, let first = onFirstSighting {
            DispatchQueue.main.async(execute: first)
        }
    }

    /// One look at the on-screen window list: owner, layer and size of each window only.
    static func indicatorOnScreen(raycastPIDs: Set<Int32>) -> Bool {
        guard let list = onScreenWindowList() else { return false }
        return indicatorPresent(in: screenWindows(list), raycastPIDs: raycastPIDs)
    }

    /// The on-screen window list as macOS gives it; nil when it can't be read.
    static func onScreenWindowList() -> [[String: Any]]? {
        CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
    }

    /// One on-screen window, as the indicator rule sees it (no title, no content).
    struct ScreenWindow: Equatable {
        var ownerPID: Int32
        var ownerName: String?
        var layer: Int
        var height: Double
    }

    /// Owner, layer and height of each window; windows without a layer are skipped.
    static func screenWindows(_ list: [[String: Any]]) -> [ScreenWindow] {
        list.compactMap { w in
            guard let layer = w[kCGWindowLayer as String] as? Int else { return nil }
            let pid = (w[kCGWindowOwnerPID as String] as? Int).map { Int32($0) } ?? -1
            let bounds = w[kCGWindowBounds as String] as? [String: Double] ?? [:]
            return ScreenWindow(ownerPID: pid, ownerName: w[kCGWindowOwnerName as String] as? String,
                                layer: layer, height: bounds["Height"] ?? 0)
        }
    }

    /// Is Raycast's dictation indicator among these windows? The rule is RaycastHUD.isIndicator,
    /// shared by the F18 tap and the installer guard (`RaycastDictatingCheck`).
    static func indicatorPresent(in windows: [ScreenWindow], raycastPIDs: Set<Int32>) -> Bool {
        windows.contains {
            RaycastHUD.isIndicator(ownerPID: $0.ownerPID, ownerName: $0.ownerName, layer: $0.layer,
                                   height: $0.height, raycastPIDs: raycastPIDs)
        }
    }

    private static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }
}

/// `VoiceIsolator --raycast-dictating` (Solo rebrand): the install and uninstall scripts ask the
/// app binary, before they quit or replace anything, whether Raycast is dictating right now, so
/// an install never cuts off a dictation. Runs instead of the app (checked first thing at launch,
/// before the driver ping, any audio, window or menu bar item), prints one line and exits:
/// 0 not dictating, 3 dictating, 2 couldn't tell (scripts/raycast-guard.sh refuses on anything
/// but 0, so a crash, a kill or a failed exec also refuses; 3 rather than 1 so "dictating" can't
/// be mistaken for a generic failure). One look at the on-screen window list with the tap's own
/// rule (`RaycastHUD.isIndicator`).
enum RaycastDictatingCheck {
    static let flag = "--raycast-dictating"

    enum Answer: Equatable {
        case notDictating, dictating, unknown
        var exitCode: Int32 {
            switch self {
            case .notDictating: return 0
            case .dictating: return 3
            case .unknown: return 2
            }
        }
    }

    static func isAsked(_ args: [String]) -> Bool { args.dropFirst().contains(flag) }

    /// The answer for one window list. Unreadable (nil) or empty is "couldn't tell", never "not
    /// dictating": a logged-in session always has on-screen windows (menu bar, Dock), so an empty
    /// list means the window server didn't really answer.
    static func answer(windowList: [[String: Any]]?, raycastPIDs: Set<Int32>) -> Answer {
        guard let windowList, !windowList.isEmpty else { return .unknown }
        return RaycastHUDWatcher.indicatorPresent(in: RaycastHUDWatcher.screenWindows(windowList),
                                                  raycastPIDs: raycastPIDs) ? .dictating : .notDictating
    }

    /// What the check reads: the on-screen window list and Raycast's process ids. Production
    /// passes `.live`; tests hand in their own (Tests/raycast_dictating_test.swift).
    struct Inputs {
        var windowList: () -> [[String: Any]]?
        var raycastPIDs: () -> Set<Int32>
        /// Where the one-line answer goes (standard output in production).
        var say: (String) -> Void = { print($0) }
        static var live: Inputs {
            Inputs(windowList: RaycastHUDWatcher.onScreenWindowList, raycastPIDs: {
                Set(NSRunningApplication.runningApplications(withBundleIdentifier: RaycastHUD.bundleID)
                    .map(\.processIdentifier))
            })
        }
    }

    /// nil when not asked; otherwise the exit code, after one line on standard output.
    static func runIfAsked(_ args: [String], inputs: Inputs = .live) -> Int32? {
        guard isAsked(args) else { return nil }
        let a = answer(windowList: inputs.windowList(), raycastPIDs: inputs.raycastPIDs())
        switch a {
        case .notDictating: inputs.say("Raycast is not dictating.")
        case .dictating: inputs.say("Raycast is dictating.")
        case .unknown: inputs.say("Couldn't tell whether Raycast is dictating (the window list can't be read or is empty).")
        }
        return a.exitCode
    }
}
