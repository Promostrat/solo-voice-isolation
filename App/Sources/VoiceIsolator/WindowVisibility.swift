import AppKit
import SwiftUI

/// Reports whether the window hosting this view is on screen (Promostrat fork, Caleb
/// 15 Dec 2026), so the panel and Settings can open the mic while they show levels.
///
/// SwiftUI's onAppear/onDisappear don't fire reliably for a MenuBarExtra window (it is
/// ordered out, not closed, and its view tree is kept), so this watches the hosting
/// NSWindow itself: occlusion changes (fired on every order in and out), key changes and
/// close. Visible means ordered in and at least partly unobscured. Reports only changes,
/// and "hidden" when the view leaves its window.
struct WindowVisibilityReader: NSViewRepresentable {
    let onChange: @MainActor (Bool) -> Void

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ view: ReaderView, context: Context) {
        view.onChange = onChange
    }

    static func dismantleNSView(_ view: ReaderView, coordinator: ()) {
        view.detach()
    }

    final class ReaderView: NSView {
        var onChange: (@MainActor (Bool) -> Void)?
        private weak var watched: NSWindow?
        private var observers: [NSObjectProtocol] = []
        private var reported: Bool?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window !== watched else { return }
            stopObserving()
            watched = window
            guard let window else {
                report(false)
                return
            }
            let center = NotificationCenter.default
            let names: [Notification.Name] = [
                NSWindow.didChangeOcclusionStateNotification,
                NSWindow.didBecomeKeyNotification,
                NSWindow.didResignKeyNotification,
                NSWindow.didMiniaturizeNotification,
                NSWindow.didDeminiaturizeNotification,
            ]
            observers = names.map { name in
                center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.evaluate() }
                }
            }
            // At willClose the window still counts as visible, so report hidden directly.
            observers.append(center.addObserver(forName: NSWindow.willCloseNotification, object: window,
                                                queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.report(false) }
            })
            evaluate()
        }

        /// The view is being removed for good: report hidden and stop watching.
        func detach() {
            stopObserving()
            watched = nil
            report(false)
        }

        private func evaluate() {
            guard let window = watched else { return report(false) }
            report(window.isVisible && window.occlusionState.contains(.visible) && !window.isMiniaturized)
        }

        private func report(_ visible: Bool) {
            guard visible != reported else { return }
            // The first report of a hidden window is news to no one.
            if reported == nil && !visible {
                reported = false
                return
            }
            reported = visible
            onChange?(visible)
        }

        private func stopObserving() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
        }

        deinit {
            observers.forEach(NotificationCenter.default.removeObserver)
        }
    }
}
