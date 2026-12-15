import AppKit
import SwiftUI

/// Solo's menu bar icon (Solo rebrand, Caleb 15 Dec 2026): a heavily simplified, single-colour
/// version of the app icon's waveform (design 1C), drawn in code so it's crisp at 1x and 2x.
/// A template image (macOS draws it white or black with the menu bar); drawn red when something
/// needs attention (`MenuBarIconState.alert`). If the glyph can't be drawn, the SF Symbol in
/// `state.name` is shown instead, as before.
struct MenuBarIcon: View {
    let state: MenuBarIconState
    /// The SF Symbol fallback's size: SwiftUI draws a plain SF Symbol in the menu bar noticeably
    /// smaller than other apps' icons, so it's rendered at a fixed size like the system's own.
    static let pointSize: CGFloat = 16

    var body: some View {
        if let image = Self.render(state) {
            Image(nsImage: image).accessibilityLabel(MenuBarGlyph.accessibilityName)
        } else {
            Image(systemName: state.name).accessibilityLabel(MenuBarGlyph.accessibilityName)
        }
    }

    static func render(_ state: MenuBarIconState) -> NSImage? {
        MenuBarGlyph.image(MenuBarGlyph.variant, alert: state.alert) ?? symbolImage(state)
    }

    /// The SF Symbol fallback.
    static func symbolImage(_ state: MenuBarIconState) -> NSImage? {
        var config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)
        if state.alert {
            // Same icon, drawn red, so it's clear which app needs attention.
            config = config.applying(NSImage.SymbolConfiguration(paletteColors: [.systemRed]))
        }
        let image = NSImage(systemSymbolName: state.name, accessibilityDescription: MenuBarGlyph.accessibilityName)?
            .withSymbolConfiguration(config)
        image?.isTemplate = !state.alert
        return image
    }
}

/// The glyph itself: three variants, chosen by `variant` (one constant).
enum MenuBarGlyph {
    enum Variant: String, CaseIterable {
        /// The 1C wave alone.
        case wave
        /// The wave inside a circle, like the old `waveform.circle` icon (the default).
        case waveInCircle
        /// The wave with one faint line above and one below (1C's grey waves, simplified).
        case waveWithLines
    }

    /// Which glyph the menu bar shows.
    static let variant: Variant = .waveInCircle
    static let accessibilityName = "Solo"

    /// Canvas in points, and stroke weights close to the system's status icons (SF Symbols at
    /// medium weight draw ~1.5 pt lines at this size).
    static func size(_ v: Variant) -> NSSize {
        switch v {
        case .wave: return NSSize(width: 22, height: 16)
        case .waveInCircle: return NSSize(width: 18, height: 18)
        case .waveWithLines: return NSSize(width: 22, height: 18)
        }
    }
    static let waveWeight: CGFloat = 1.6
    static let circleWeight: CGFloat = 1.45
    static let lineWeight: CGFloat = 1.3
    /// The faint lines' opacity (a template image keeps alpha, so they draw dimmer).
    static let faintAlpha: CGFloat = 0.5

    /// One stroked part of the glyph.
    struct Stroke {
        var path: NSBezierPath
        var width: CGFloat
        var alpha: CGFloat
    }

    /// The parts of a variant, in points (origin bottom left), for a screen with `pixelsPerPoint`
    /// (1 on a non-Retina screen: thinner lines placed on pixel centres, so they stay crisp).
    /// Nil if the geometry came out empty.
    static func strokes(_ v: Variant, pixelsPerPoint: CGFloat = 2) -> [Stroke]? {
        let crisp1x = pixelsPerPoint < 1.5
        let s = size(v)
        let cx = s.width / 2, cy = s.height / 2
        var parts: [Stroke] = []
        switch v {
        case .wave:
            parts.append(Stroke(path: wavePath(centreX: cx, baseline: cy - 1.8, halfWidth: 10.2, peak: 6.4), width: waveWeight, alpha: 1))
        case .waveInCircle:
            let r = crisp1x ? 7.5 : s.width / 2 - circleWeight / 2 - 0.25
            parts.append(Stroke(path: NSBezierPath(ovalIn: NSRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r)),
                                width: crisp1x ? 1.0 : circleWeight, alpha: 1))
            parts.append(Stroke(path: wavePath(centreX: cx, baseline: cy - (crisp1x ? 1.5 : 1.4), halfWidth: 6.9,
                                               peak: crisp1x ? 5.0 : 4.6, ends: 1.5 * sidePeakAt),
                                width: crisp1x ? 1.15 : waveWeight * 0.9, alpha: 1))
        case .waveWithLines:
            parts.append(Stroke(path: wavePath(centreX: cx, baseline: cy - 1.5, halfWidth: 10.2, peak: 5.4), width: waveWeight, alpha: 1))
            for y in [s.height - 1.4, 1.4] {
                let line = NSBezierPath()
                line.move(to: NSPoint(x: cx - 7, y: y))
                line.line(to: NSPoint(x: cx + 7, y: y))
                parts.append(Stroke(path: line, width: lineWeight, alpha: faintAlpha))
            }
        }
        guard parts.allSatisfy({ !$0.path.isEmpty && $0.path.bounds.width > 0 }) else { return nil }
        return parts
    }

    /// 1C's wave, simplified: flat ends, a side peak, a shallow trough, a taller centre peak and
    /// the mirror image. `peak` is the centre peak's height above the baseline; `ends` < 1 stops
    /// short of the flat ends (1.5 x `sidePeakAt`: where the wave meets the baseline).
    static func wavePath(centreX: CGFloat, baseline: CGFloat, halfWidth: CGFloat, peak: CGFloat, ends: Double = 1) -> NSBezierPath {
        let p = NSBezierPath()
        let steps = 120
        for i in 0...steps {
            let t = ends * (-1 + 2 * Double(i) / Double(steps))
            let pt = NSPoint(x: centreX + CGFloat(t) * halfWidth, y: baseline + peak * CGFloat(waveHeight(t)))
            if i == 0 { p.move(to: pt) } else { p.line(to: pt) }
        }
        p.lineCapStyle = .round
        p.lineJoinStyle = .round
        return p
    }

    /// Height at t (-1...1 across the wave), centre peak 1: side peaks at +-`sidePeakAt`,
    /// shallow troughs between, then falling to 0 (no dip) into short flat ends.
    static let sidePeakAt = 0.55
    static func waveHeight(_ t: Double) -> Double {
        let u = t / sidePeakAt                         // side peaks at u = +-1
        let env = exp(-pow(abs(t) / 0.8, 6))           // flat-topped, gone by the ends
        let bias = 0.32
        let osc = abs(u) <= 1 ? (1 - bias) * cos(2 * .pi * u) + bias : (1 + cos(2 * .pi * u)) / 2
        let taper = 1 - 0.14 * min(1, u * u)           // side peaks a little lower than the centre
        return env * osc * taper
    }

    /// The image: a template (drawn by macOS in the menu bar's colour), or red on alert.
    static func image(_ v: Variant, alert: Bool) -> NSImage? {
        guard strokes(v) != nil else { return nil }
        let image = NSImage(size: size(v), flipped: false) { _ in
            // Called again for each screen the menu bar is on, with that screen's scale.
            let scale = NSGraphicsContext.current.map { abs($0.cgContext.ctm.a) } ?? 2
            guard let parts = strokes(v, pixelsPerPoint: scale) else { return false }
            let colour: NSColor = alert ? .systemRed : .black
            for part in parts {
                colour.withAlphaComponent(part.alpha).setStroke()
                part.path.lineWidth = part.width
                part.path.stroke()
            }
            return true
        }
        image.isTemplate = !alert
        image.accessibilityDescription = accessibilityName
        return image
    }
}
