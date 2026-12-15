import AppKit
import SwiftUI

/// Watches the menu bar panel's own window (Promostrat fork, 1.3.2):
///   - The first time the panel shows after launch, writes its window and view hierarchy to
///     the diagnostics log (one shot), so the strips Caleb saw above and below the panel can
///     be explained from his own Mac (they couldn't be reproduced without opening the panel).
///   - Keeps the window as tall as the content (`PanelFit`): the window didn't shrink when
///     the status line got shorter while the panel was open, leaving the strips.
/// Placed as a background of the panel's content, so this view's frame is the content's size.
/// Unverified until the panel is opened on his Mac: the log says whether it had to fit, and
/// whether the fit held.
struct PanelWindowProbe: NSViewRepresentable {
    func makeNSView(context: Context) -> ProbeView { ProbeView() }
    func updateNSView(_ view: ProbeView, context: Context) {}

    final class ProbeView: NSView {
        private static var dumped = false
        private static var fitLogged = 0
        private weak var watched: NSWindow?
        private var observer: NSObjectProtocol?
        /// Content heights already fitted to while the panel shows, and how many fits; both
        /// cleared when it hides. Never twice for one height, never more than
        /// `PanelFit.maxFitsPerShow`, so a fit can't feed itself (1.3.2 review I3).
        private var fittedHeights: Set<CGFloat> = []
        private var fitsThisShow = 0

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window !== watched else { return }
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            watched = window
            guard let window else { return }
            observer = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.windowChanged() }
            }
            windowChanged()
        }

        override func setFrameSize(_ newSize: NSSize) {
            let changed = newSize.height != frame.height
            super.setFrameSize(newSize)
            // The content's height changed: fit the window once layout has settled.
            if changed { DispatchQueue.main.async { [weak self] in self?.fit() } }
        }

        deinit {
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }

        private var isShowing: Bool {
            guard let w = watched else { return false }
            return w.isVisible && w.occlusionState.contains(.visible)
        }

        private func windowChanged() {
            guard isShowing, let w = watched else {
                fittedHeights = []
                fitsThisShow = 0
                return
            }
            if !Self.dumped {
                Self.dumped = true
                Diag.note("panel dump (first show after launch):\n" + Self.describe(window: w, content: self).joined(separator: "\n"))
            }
            fit()
        }

        private func fit() {
            guard isShowing, let w = watched, let contentView = w.contentView else { return }
            let contentHeight = convert(bounds, to: nil).height
            let ideal = hostingView?.fittingSize.height ?? 0
            let areaHeight = contentView.bounds.height
            guard let target = PanelFit.frame(window: w.frame, windowContentHeight: areaHeight,
                                              contentHeight: contentHeight, idealContentHeight: ideal) else { return }
            let first = !fittedHeights.contains(contentHeight) && fitsThisShow < PanelFit.maxFitsPerShow
            if Self.fitLogged < 8 {
                Self.fitLogged += 1
                Diag.note(String(format: "panel: window content %.0f pt tall for %.0f pt of panel (ideal %.0f); %@",
                                 areaHeight, contentHeight, ideal,
                                 first ? "fitted to the content (strips fix)" : "already fitted this show; leaving it"))
            }
            guard first else { return }
            fittedHeights.insert(contentHeight)
            fitsThisShow += 1
            w.setFrame(target, display: true)
        }

        /// The SwiftUI host this probe sits in: its fitting size is the content's ideal size.
        private var hostingView: NSView? {
            var v = superview
            while let cur = v {
                if String(describing: type(of: cur)).hasPrefix("NSHostingView") { return cur }
                v = cur.superview
            }
            return nil
        }

        // MARK: Dump

        static func describe(window w: NSWindow, content: NSView) -> [String] {
            var lines: [String] = []
            lines.append("window \(type(of: w)) styleMask 0x\(String(w.styleMask.rawValue, radix: 16)) frame \(rect(w.frame)) "
                + "opaque \(w.isOpaque) background \(color(w.backgroundColor)) shadow \(w.hasShadow) level \(w.level.rawValue) "
                + "titlebar transparent \(w.titlebarAppearsTransparent) appearance \(w.effectiveAppearance.name.rawValue)")
            if let cv = w.contentView {
                lines.append("contentView \(type(of: cv)) frame \(rect(cv.frame)); panel content \(rect(content.convert(content.bounds, to: nil))) in window coordinates")
            }
            // From the window's top view (the frame view around the content), ~6 levels down.
            var root: NSView? = w.contentView
            while let up = root?.superview { root = up }
            if let root { walk(root, depth: 0, into: &lines) }
            return lines
        }

        private static func walk(_ v: NSView, depth: Int, into lines: inout [String]) {
            guard depth <= 6, lines.count < 80 else { return }
            var line = String(repeating: "  ", count: depth) + "\(type(of: v)) \(rect(v.frame))"
            if v.isHidden { line += " hidden" }
            if v.alphaValue < 1 { line += String(format: " alpha %.2f", v.alphaValue) }
            if let fx = v as? NSVisualEffectView {
                line += " effect(material \(fx.material.rawValue), state \(fx.state.rawValue), blending \(fx.blendingMode.rawValue), emphasized \(fx.isEmphasized))"
            }
            if let layer = v.layer {
                if let bg = layer.backgroundColor { line += " layer bg \(cgColor(bg))" }
                if layer.borderWidth > 0 { line += " border \(layer.borderWidth) \(layer.borderColor.map(cgColor) ?? "none")" }
                if layer.cornerRadius > 0 { line += String(format: " corner %.1f", layer.cornerRadius) }
                if layer.masksToBounds { line += " masks" }
            }
            lines.append(line)
            for sub in v.subviews { walk(sub, depth: depth + 1, into: &lines) }
        }

        private static func rect(_ r: NSRect) -> String {
            String(format: "(%.0f,%.0f %.0fx%.0f)", r.minX, r.minY, r.width, r.height)
        }

        private static func color(_ c: NSColor?) -> String {
            guard let c else { return "none" }
            if let rgb = c.usingColorSpace(.sRGB) {
                return String(format: "rgba(%.2f,%.2f,%.2f,%.2f)", rgb.redComponent, rgb.greenComponent, rgb.blueComponent, rgb.alphaComponent)
            }
            return "\(c)"
        }

        private static func cgColor(_ c: CGColor) -> String {
            NSColor(cgColor: c).map(color) ?? "?"
        }
    }
}
