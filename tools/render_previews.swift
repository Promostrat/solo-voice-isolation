// Off-screen previews of the Solo icons for review (Solo rebrand). Draws into bitmaps only: no
// window, no menu bar item, no NSApplication.
//   swiftc -parse-as-library App/Sources/VoiceIsolator/MenuBarIcon.swift tools/render_previews.swift \
//     -o /tmp/render_previews && /tmp/render_previews <iconset-dir> <draft.png> <out-dir>
// Writes:
//   app-icon-contact-sheet.png   the draft, then every iconset size at actual pixels and at 4x
//                                (nearest neighbour, small sizes), on light and dark backgrounds
//   menubar-<variant>.png        a 24 pt menu bar strip per glyph variant: light and dark bar,
//                                1x and 2x, normal and red alert, beside SF Symbols (wifi,
//                                battery, the old waveform.circle) at the old icon's size
//   menubar-variants.png         the three variants side by side at 2x, on both bars, magnified
import AppKit
import Foundation

/// Stand-in for the app's state type (AppController.swift), so MenuBarIcon.swift compiles alone.
struct MenuBarIconState: Equatable {
    var name: String
    var alert: Bool
}

@main
enum RenderPreviews {
    static func main() {
        let a = CommandLine.arguments
        guard a.count == 4 else {
            FileHandle.standardError.write(Data("usage: render_previews <iconset-dir> <draft.png> <out-dir>\n".utf8))
            exit(64)
        }
        let out = URL(fileURLWithPath: a[3], isDirectory: true)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        do {
            try contactSheet(iconset: URL(fileURLWithPath: a[1]), draft: URL(fileURLWithPath: a[2]),
                             to: out.appendingPathComponent("app-icon-contact-sheet.png"))
            for v in MenuBarGlyph.Variant.allCases {
                try menuBarStrip(v, to: out.appendingPathComponent("menubar-\(v.rawValue).png"))
            }
            try variantsOverview(to: out.appendingPathComponent("menubar-variants.png"))
            print("wrote \(out.path)")
        } catch {
            FileHandle.standardError.write(Data("render_previews: \(error)\n".utf8))
            exit(1)
        }
    }

    struct Err: Error { let what: String }

    // MARK: Bitmap helpers

    /// A bitmap of `points` at `scale` pixels per point; `draw` runs with it as the current context.
    static func bitmap(points: NSSize, scale: CGFloat, _ draw: () -> Void) throws -> NSBitmapImageRep {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(points.width * scale), pixelsHigh: Int(points.height * scale),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { throw Err(what: "bitmap") }
        rep.size = points
        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { throw Err(what: "context") }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        ctx.imageInterpolation = .high
        draw()
        ctx.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    static func save(_ rep: NSBitmapImageRep, _ url: URL) throws {
        guard let data = rep.representation(using: .png, properties: [:]) else { throw Err(what: "png") }
        try data.write(to: url)
    }

    static func label(_ s: String, at p: NSPoint, colour: NSColor, size: CGFloat = 12, bold: Bool = false) {
        NSAttributedString(string: s, attributes: [
            .font: bold ? NSFont.boldSystemFont(ofSize: size) : NSFont.systemFont(ofSize: size),
            .foregroundColor: colour,
        ]).draw(at: p)
    }

    /// A template image as the menu bar draws it: its shape in `colour` (alpha kept).
    static func tinted(_ image: NSImage, _ colour: NSColor) -> NSImage {
        NSImage(size: image.size, flipped: false) { r in
            image.draw(in: r)
            colour.set()
            r.fill(using: .sourceAtop)
            return true
        }
    }

    // MARK: App icon contact sheet

    static func contactSheet(iconset: URL, draft: URL, to url: URL) throws {
        // Every distinct pixel size in the iconset (16@2x and 32 are both 32 px, and so on).
        let files = [(16, "16x16"), (32, "32x32"), (64, "32x32@2x"), (128, "128x128"), (256, "256x256"), (512, "512x512"), (1024, "512x512@2x")]
        var images: [Int: NSImage] = [:]
        for (px, n) in files {
            guard let img = NSImage(contentsOf: iconset.appendingPathComponent("icon_\(n).png")) else { throw Err(what: "missing icon_\(n).png") }
            img.size = NSSize(width: px, height: px) // 1 pixel per point on the sheet
            images[px] = img
        }
        guard let draftImage = NSImage(contentsOf: draft) else { throw Err(what: "draft") }
        let gap: CGFloat = 36
        let rowSizes = [16, 32, 64, 128, 256, 512]
        let panelW = CGFloat(rowSizes.reduce(0, +)) + gap * CGFloat(rowSizes.count + 1)
        let panelH: CGFloat = 512 + 60 + 64 * 4 + 70
        let left: CGFloat = 560
        let sheet = NSSize(width: left * 2 + panelW + 40, height: panelH * 2 + 90)
        let rep = try bitmap(points: sheet, scale: 1) {
            NSColor(white: 0.97, alpha: 1).setFill(); NSRect(origin: .zero, size: sheet).fill()
            label("Solo app icon (1C): vector redraw at every iconset size, beside the raster draft",
                  at: NSPoint(x: 20, y: sheet.height - 40), colour: .black, size: 20, bold: true)
            let top = sheet.height - 80
            label("Draft (raster AI draft, reference)", at: NSPoint(x: 20, y: top - 20), colour: .darkGray, size: 14)
            draftImage.draw(in: NSRect(x: 20, y: top - 40 - 512, width: 512, height: 512))
            label("Vector, 1024 px (shown at 512)", at: NSPoint(x: left + 20, y: top - 20), colour: .darkGray, size: 14)
            images[1024]!.draw(in: NSRect(x: left + 20, y: top - 40 - 512, width: 512, height: 512))
            label("Grid: 824 px tile at 100 px, corner radius 184 px; Solo green \(String(describing: "#0EF9BE"))",
                  at: NSPoint(x: 20, y: top - 580), colour: .darkGray, size: 13)
            for (i, (bg, fg, name)) in [(NSColor(white: 0.93, alpha: 1), NSColor.black, "light"),
                                        (NSColor(white: 0.12, alpha: 1), NSColor.white, "dark")].enumerated() {
                let y0 = top - panelH * CGFloat(i + 1)
                let panel = NSRect(x: left * 2 + 20, y: y0 + 10, width: panelW, height: panelH - 10)
                bg.setFill(); NSBezierPath(roundedRect: panel, xRadius: 12, yRadius: 12).fill()
                label("On \(name): actual pixels", at: NSPoint(x: panel.minX + 16, y: panel.maxY - 30), colour: fg, size: 14, bold: true)
                // Row 1: actual size, bottoms aligned.
                var x = panel.minX + gap
                let base = panel.maxY - 50 - 512
                for px in rowSizes {
                    let s = CGFloat(px)
                    images[px]!.draw(in: NSRect(x: x, y: base, width: s, height: s))
                    label("\(px)", at: NSPoint(x: x, y: base - 22), colour: fg, size: 12)
                    x += s + gap
                }
                // Row 2: 16, 32 and 64 px at 4x, nearest neighbour (simplified at 16 and 32).
                label("16, 32 and 64 px magnified 4x (nearest neighbour)", at: NSPoint(x: panel.minX + 16, y: base - 56),
                      colour: fg, size: 13, bold: true)
                x = panel.minX + gap
                let base2 = panel.minY + 16
                NSGraphicsContext.current?.imageInterpolation = .none
                for px in [16, 32, 64] {
                    let s = CGFloat(px * 4)
                    images[px]!.draw(in: NSRect(x: x, y: base2, width: s, height: s))
                    x += s + gap * 2
                }
                NSGraphicsContext.current?.imageInterpolation = .high
            }
        }
        try save(rep, url)
    }

    // MARK: Menu bar strips

    static let barHeight: CGFloat = 24

    struct Bar { let name: String; let background: NSColor; let template: NSColor; let appearance: NSAppearance.Name }
    static let bars = [
        Bar(name: "light menu bar", background: NSColor(srgbRed: 0.93, green: 0.93, blue: 0.94, alpha: 1),
            template: NSColor(white: 0, alpha: 0.85), appearance: .aqua),
        Bar(name: "dark menu bar", background: NSColor(srgbRed: 0.13, green: 0.13, blue: 0.14, alpha: 1),
            template: NSColor(white: 1, alpha: 0.9), appearance: .darkAqua),
    ]

    static func symbol(_ name: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: MenuBarIcon.pointSize, weight: .medium))
    }

    /// Draws one menu bar (points) at the origin: SF Symbols, then the glyph normal and on alert.
    static func drawBar(_ bar: Bar, variant: MenuBarGlyph.Variant, width: CGFloat, origin: NSPoint) {
        bar.background.setFill()
        NSRect(x: origin.x, y: origin.y, width: width, height: barHeight).fill()
        NSAppearance(named: bar.appearance)?.performAsCurrentDrawingAppearance {
            var x = origin.x + 10
            func place(_ img: NSImage) {
                let s = img.size
                // Menu bar items are centred vertically; snapped to whole points like AppKit does.
                let y = (origin.y + (barHeight - s.height) / 2).rounded()
                img.draw(in: NSRect(x: x.rounded(), y: y, width: s.width, height: s.height))
                x += s.width + 14
            }
            for name in ["wifi", "battery.100", "waveform.circle"] {
                if let img = symbol(name) { place(tinted(img, bar.template)) }
            }
            x += 10
            if let normal = MenuBarGlyph.image(variant, alert: false) { place(tinted(normal, bar.template)) }
            if let alert = MenuBarGlyph.image(variant, alert: true) { place(alert) }
        }
    }

    static func menuBarStrip(_ v: MenuBarGlyph.Variant, to url: URL) throws {
        // Each bar at 1x and 2x, magnified so 1x pixels stay visible.
        let barWidth: CGFloat = 210
        let rows = bars.count * 2
        let rowH: CGFloat = barHeight * 4 + 34
        let size = NSSize(width: barWidth * 4 + 40, height: CGFloat(rows) * rowH + 50)
        // Draw each bar into its own bitmap at 1x / 2x, then scale up with nearest neighbour.
        var tiles: [(String, NSBitmapImageRep)] = []
        for bar in bars {
            for scale: CGFloat in [1, 2] {
                let rep = try bitmap(points: NSSize(width: barWidth, height: barHeight), scale: scale) {
                    drawBar(bar, variant: v, width: barWidth, origin: .zero)
                }
                tiles.append(("\(bar.name), \(Int(scale))x (pixels shown 4x / 2x larger): wifi, battery, old waveform.circle | Solo normal, Solo alert", rep))
            }
        }
        let sheet = try bitmap(points: size, scale: 1) {
            NSColor.white.setFill(); NSRect(origin: .zero, size: size).fill()
            label("Menu bar glyph: \(v.rawValue)\(v == MenuBarGlyph.variant ? " (default)" : "")",
                  at: NSPoint(x: 20, y: size.height - 32), colour: .black, size: 16, bold: true)
            NSGraphicsContext.current?.imageInterpolation = .none
            for (i, (title, rep)) in tiles.enumerated() {
                let top = size.height - 50 - CGFloat(i) * rowH
                label(title, at: NSPoint(x: 20, y: top - 18), colour: .darkGray, size: 12)
                rep.draw(in: NSRect(x: 20, y: top - 22 - barHeight * 4, width: barWidth * 4, height: barHeight * 4),
                         from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: [.interpolation: NSNumber(value: NSImageInterpolation.none.rawValue)])
            }
        }
        try save(sheet, url)
    }

    static func variantsOverview(to url: URL) throws {
        let barWidth: CGFloat = 210
        let variants = MenuBarGlyph.Variant.allCases
        let size = NSSize(width: barWidth * 3 + 40, height: CGFloat(variants.count) * (barHeight * 3 * 2 + 40) + 50)
        var reps: [[NSBitmapImageRep]] = []
        for v in variants {
            reps.append(try bars.map { bar in
                try bitmap(points: NSSize(width: barWidth, height: barHeight), scale: 2) { drawBar(bar, variant: v, width: barWidth, origin: .zero) }
            })
        }
        let sheet = try bitmap(points: size, scale: 1) {
            NSColor.white.setFill(); NSRect(origin: .zero, size: size).fill()
            label("Glyph variants at 2x (Retina), shown 1.5x: wifi, battery, old icon | Solo, Solo alert",
                  at: NSPoint(x: 20, y: size.height - 32), colour: .black, size: 14, bold: true)
            for (i, v) in variants.enumerated() {
                let top = size.height - 50 - CGFloat(i) * (barHeight * 3 * 2 + 40)
                label(v.rawValue + (v == MenuBarGlyph.variant ? " (default)" : ""), at: NSPoint(x: 20, y: top - 18), colour: .black, size: 13, bold: true)
                for (j, rep) in reps[i].enumerated() {
                    rep.draw(in: NSRect(x: 20, y: top - 22 - barHeight * 3 * CGFloat(j + 1), width: barWidth * 3, height: barHeight * 3),
                             from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
                }
            }
        }
        try save(sheet, url)
    }
}
