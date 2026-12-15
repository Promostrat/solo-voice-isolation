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
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return false }
        for w in list {
            guard let layer = w[kCGWindowLayer as String] as? Int, layer == RaycastHUD.layer else { continue }
            let pid = (w[kCGWindowOwnerPID as String] as? Int).map { Int32($0) } ?? -1
            let bounds = w[kCGWindowBounds as String] as? [String: Double] ?? [:]
            if RaycastHUD.isIndicator(ownerPID: pid, ownerName: w[kCGWindowOwnerName as String] as? String,
                                      layer: layer, height: bounds["Height"] ?? 0, raycastPIDs: raycastPIDs) {
                return true
            }
        }
        return false
    }

    private static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }
}
