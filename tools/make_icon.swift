// Draws the Solo app icon (design 1C: dark graphite tile, one luminous Solo-green waveform,
// fainter grey waveforms above and below fading towards the edges, subtle vignette) as vector
// CoreGraphics, at every iconset size, plus an SVG of the full-detail design. Off-screen only.
//
//   swift tools/make_icon.swift <out-dir>
//   iconutil -c icns <out-dir>/AppIcon.iconset -o App/Resources/AppIcon.icns
//   cp <out-dir>/AppIcon.iconset/icon_512x512@2x.png App/Resources/AppIcon.png   (and docs/icon.png)
//   cp <out-dir>/solo-icon-1C.svg docs/design/
//
// Writes <out-dir>/AppIcon.iconset/*.png (16 to 1024 px) and <out-dir>/solo-icon-1C.svg.
// Geometry is on Apple's macOS icon grid: a 1024 canvas with an 824 px tile at 100 px, corner
// shape a continuous-curvature squircle, soft drop shadow. Small sizes are simplified: at 16 px
// only the green wave (thicker), at 32 px one faint wave above and below (thicker).
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Palette (Solo green sampled from the 1C draft's stroke core: median #0EF9BE)

struct RGB { var r, g, b: Double
    func cg(_ a: Double = 1) -> CGColor { CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a) }
    var hex: String { String(format: "#%02X%02X%02X", Int(r), Int(g), Int(b)) }
}
let soloGreen = RGB(r: 14, g: 249, b: 190)
let greenHighlight = RGB(r: 170, g: 255, b: 232)
let greenGlow = RGB(r: 6, g: 200, b: 150)
let faintGrey = RGB(r: 112, g: 136, b: 142)
let tileTop = RGB(r: 40, g: 52, b: 58)
let tileMid = RGB(r: 24, g: 36, b: 41)
let tileBottom = RGB(r: 15, g: 23, b: 28)
let tealCentre = RGB(r: 14, g: 58, b: 54)

// MARK: - Geometry (1024 canvas, y down)

let tileOrigin = 100.0, tileSize = 824.0
let tileCentreY = 512.0

/// The tile: the macOS grid's 824 square with its standard corner radius (22.37%, 184 px).
let tileCorner = 0.2237 * tileSize
func tilePath(inset: Double = 0) -> CGPath {
    let r = CGRect(x: tileOrigin + inset, y: tileOrigin + inset, width: tileSize - 2 * inset, height: tileSize - 2 * inset)
    return CGPath(roundedRect: r, cornerWidth: CGFloat(tileCorner - inset), cornerHeight: CGFloat(tileCorner - inset), transform: nil)
}

/// The green wave: flat at the ends, a side peak, a shallow trough, a tall centre peak, and
/// the mirror image (the 1C draft's shape, symmetric). Height above the baseline at x (canvas).
struct GreenWave {
    var baseline: Double
    var amplitude: Double          // centre peak height above the baseline
    var halfWidth = 0.47 * tileSize // flat beyond this (from the centre)
    var period = 0.262 * tileSize   // peak to peak
    var bias = 0.30                 // lifts the troughs (0: as deep as the peaks are high)
    var taperAmount = 0.12          // side peaks are (1 - this) of the centre
    func height(_ x: Double) -> Double {
        let u = (x - 512) / period              // in periods from the centre
        let w = (x - 512) / halfWidth           // -1...1 across the active part
        // Envelope: broad, flat-topped, falling to zero well before the flat ends.
        let env = exp(-pow(abs(w) / 0.70, 4))
        // Peaks at 0 and +-1 period; shallow troughs between.
        // Beyond the side peaks the wave only falls to the baseline (no dip before the flat ends).
        let osc = abs(u) <= 1 ? (1 - bias) * cos(2 * .pi * u) + bias : (1 + cos(2 * .pi * u)) / 2
        // Side peaks ~0.68 of the centre (draft: 150 vs 223).
        let taper = 1 - taperAmount * min(1, pow(abs(u), 2))
        return amplitude * env * osc * taper
    }
    func path(from x0: Double, to x1: Double) -> CGPath {
        let p = CGMutablePath()
        var x = x0
        p.move(to: CGPoint(x: x, y: baseline - height(x)))
        while x < x1 { x = min(x1, x + 1); p.addLine(to: CGPoint(x: x, y: baseline - height(x))) }
        return p
    }
}

/// A faint background wave: a gentle irregular ripple.
struct FaintWave {
    var y: Double, amplitude: Double, phase: Double, cycles: Double
    func offset(_ x: Double) -> Double {
        let t = (x - tileOrigin) / tileSize
        return amplitude * (0.85 * sin(2 * .pi * cycles * t + phase) + 0.22 * sin(2 * .pi * cycles * 2.13 * t + phase * 1.7))
    }
    func path(from x0: Double, to x1: Double) -> CGPath {
        let p = CGMutablePath()
        var x = x0
        p.move(to: CGPoint(x: x, y: y + offset(x)))
        while x < x1 { x = min(x1, x + 1); p.addLine(to: CGPoint(x: x, y: y + offset(x))) }
        return p
    }
}

/// How much detail a size gets.
struct Detail {
    var greenWidth: Double     // canvas units
    var faint: [(FaintWave, Double, Double, Double)] // wave, width, alpha, extent (fraction of tile, centred)
    var glow: Bool
    var shadow: Bool
    var wideGlow = true

    static func forPixels(_ px: Int) -> Detail {
        let inner1 = FaintWave(y: tileCentreY - 172, amplitude: 22, phase: 0.6, cycles: 2.8)
        let inner2 = FaintWave(y: tileCentreY + 172, amplitude: 22, phase: 2.4, cycles: 2.8)
        let outer1 = FaintWave(y: tileCentreY - 245, amplitude: 15, phase: 1.9, cycles: 3.6)
        let outer2 = FaintWave(y: tileCentreY + 245, amplitude: 15, phase: 4.0, cycles: 3.6)
        switch px {
        case ..<24:
            return Detail(greenWidth: 84, faint: [], glow: false, shadow: false)
        case ..<48:
            let a = FaintWave(y: tileCentreY - 205, amplitude: 0, phase: 0, cycles: 1)
            let b = FaintWave(y: tileCentreY + 205, amplitude: 0, phase: 0, cycles: 1)
            return Detail(greenWidth: 62, faint: [(a, 30, 0.55, 0.62), (b, 30, 0.55, 0.62)], glow: true, shadow: true, wideGlow: false)
        case ..<100:
            return Detail(greenWidth: 44, faint: [(inner1, 13, 0.65, 0.84), (inner2, 13, 0.65, 0.84),
                                                   (outer1, 11, 0.38, 0.70), (outer2, 11, 0.38, 0.70)], glow: true, shadow: true)
        default:
            return Detail(greenWidth: 36, faint: [(inner1, 9, 0.74, 0.86), (inner2, 9, 0.74, 0.86),
                                                   (outer1, 8, 0.48, 0.74), (outer2, 8, 0.48, 0.74)], glow: true, shadow: true)
        }
    }

    /// The green wave for this detail level, its envelope centred on the tile.
    var greenWave: GreenWave {
        let amp = greenWidth > 80 ? 215.0 : (greenWidth > 50 ? 205.0 : 180.0)
        var w = GreenWave(baseline: 0, amplitude: amp)
        if greenWidth > 80 {
            // 16 px: three wide, deep strokes (the full shape is a blob at this size).
            w.period = 0.34 * tileSize; w.bias = 0.0; w.taperAmount = 0.35; w.halfWidth = 0.56 * tileSize
        }
        // Centre the envelope (peak top to trough bottom) vertically.
        var top = Double.infinity, bottom = -Double.infinity
        for x in stride(from: 100.0, through: 924, by: 1) { let h = w.height(x); top = min(top, -h); bottom = max(bottom, -h) }
        w.baseline = tileCentreY - (top + bottom) / 2
        return w
    }
}

// MARK: - Drawing

/// Fills the current transparency layer's alpha with a horizontal fade: opaque in the middle
/// `extent` of the tile, fading to zero over `fade` at each end.
func fadeHorizontally(_ ctx: CGContext, extent: Double, fade: Double) {
    let x0 = 512 - extent * tileSize / 2, x1 = 512 + extent * tileSize / 2
    let f = fade * tileSize
    let colors = [CGColor(gray: 0, alpha: 0), CGColor(gray: 0, alpha: 1), CGColor(gray: 0, alpha: 1), CGColor(gray: 0, alpha: 0)] as CFArray
    let span = x1 - x0
    let locs: [CGFloat] = [0, CGFloat(f / span), CGFloat(1 - f / span), 1]
    let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: locs)!
    ctx.setBlendMode(.destinationIn)
    ctx.drawLinearGradient(g, start: CGPoint(x: x0, y: 0), end: CGPoint(x: x1, y: 0),
                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.setBlendMode(.normal)
}

func drawIcon(_ ctx: CGContext, pixels: Int) {
    let d = Detail.forPixels(pixels)
    let s = Double(pixels) / 1024
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    ctx.saveGState()
    // y down, canvas units.
    ctx.translateBy(x: 0, y: CGFloat(pixels))
    ctx.scaleBy(x: CGFloat(s), y: CGFloat(-s))
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    let tile = tilePath()

    // Drop shadow (soft, below).
    if d.shadow {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -10 * s), blur: CGFloat(28 * s), color: CGColor(gray: 0, alpha: 0.45))
        ctx.addPath(tile); ctx.setFillColor(tileMid.cg()); ctx.fillPath()
        ctx.restoreGState()
    }

    ctx.saveGState()
    ctx.addPath(tile); ctx.clip()
    // Body: graphite, lighter at the top, darker at the bottom.
    let body = CGGradient(colorsSpace: space, colors: [tileTop.cg(), tileMid.cg(), tileBottom.cg()] as CFArray, locations: [0, 0.5, 1])!
    ctx.drawLinearGradient(body, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])
    // Teal glow in the middle, behind the wave.
    let teal = CGGradient(colorsSpace: space, colors: [tealCentre.cg(0.85), tealCentre.cg(0)] as CFArray, locations: [0, 1])!
    ctx.saveGState()
    ctx.translateBy(x: 512, y: 512); ctx.scaleBy(x: 1.25, y: 0.8)
    ctx.drawRadialGradient(teal, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 360, options: [])
    ctx.restoreGState()
    // Vignette: darker towards the edges and corners.
    let vig = CGGradient(colorsSpace: space, colors: [CGColor(gray: 0, alpha: 0), CGColor(gray: 0, alpha: 0), CGColor(gray: 0, alpha: 0.38)] as CFArray,
                         locations: [0, 0.55, 1])!
    ctx.drawRadialGradient(vig, startCenter: CGPoint(x: 512, y: 500), startRadius: 0,
                           endCenter: CGPoint(x: 512, y: 500), endRadius: 600, options: [.drawsAfterEndLocation])

    // Faint waves, fading towards the edges.
    for (wave, width, alpha, extent) in d.faint {
        // Opaque inside a layer drawn at `alpha` (a translucent stroke would darken where it overlaps itself).
        ctx.setAlpha(CGFloat(alpha))
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        let x0 = 512 - extent * tileSize / 2, x1 = 512 + extent * tileSize / 2
        ctx.addPath(wave.path(from: x0, to: x1))
        ctx.setLineWidth(CGFloat(width)); ctx.setLineCap(.round); ctx.setLineJoin(.round)
        ctx.setStrokeColor(faintGrey.cg()); ctx.strokePath()
        fadeHorizontally(ctx, extent: extent, fade: extent * 0.30)
        ctx.endTransparencyLayer()
        ctx.setAlpha(1)
    }

    // The green wave: glow, core, highlight; ends fade into the tile.
    let green = d.greenWave
    let gx0 = 512 - 0.47 * tileSize, gx1 = 512 + 0.47 * tileSize
    let gp = green.path(from: gx0, to: gx1)
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    ctx.setLineCap(.round); ctx.setLineJoin(.round)
    if d.glow {
        // Wide soft halo, then a tighter glow.
        for (blur, a, wMul) in (d.wideGlow ? [(70.0, 0.55, 1.0)] : []) + [(26.0, 0.75, 1.0)] {
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: CGFloat(blur * s), color: greenGlow.cg(a))
            ctx.addPath(gp); ctx.setLineWidth(CGFloat(d.greenWidth * wMul)); ctx.setStrokeColor(soloGreen.cg()); ctx.strokePath()
            ctx.restoreGState()
        }
    }
    ctx.addPath(gp); ctx.setLineWidth(CGFloat(d.greenWidth)); ctx.setStrokeColor(soloGreen.cg()); ctx.strokePath()
    if pixels >= 64 {
        // Luminous core: a thinner, lighter line along the middle.
        ctx.setAlpha(0.22)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.addPath(gp); ctx.setLineWidth(CGFloat(d.greenWidth * 0.42)); ctx.setStrokeColor(greenHighlight.cg()); ctx.strokePath()
        ctx.endTransparencyLayer()
        ctx.setAlpha(1)
    }
    fadeHorizontally(ctx, extent: 0.94, fade: pixels < 48 ? 0.06 : 0.09)
    ctx.endTransparencyLayer()

    // Rim: a faint light edge at the top, as on the draft.
    ctx.restoreGState()
    if pixels >= 64 {
        ctx.saveGState()
        ctx.addPath(tile); ctx.clip()
        ctx.addPath(tilePath(inset: 2)); ctx.setLineWidth(4)
        ctx.replacePathWithStrokedPath(); ctx.clip()
        let rim = CGGradient(colorsSpace: space, colors: [CGColor(gray: 1, alpha: 0.22), CGColor(gray: 1, alpha: 0.03), CGColor(gray: 1, alpha: 0.06)] as CFArray,
                             locations: [0, 0.55, 1])!
        ctx.drawLinearGradient(rim, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])
        ctx.restoreGState()
    }
    ctx.restoreGState()
}

func renderPNG(pixels: Int, to url: URL) throws {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    guard let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw Err("no bitmap context") }
    drawIcon(ctx, pixels: pixels)
    guard let img = ctx.makeImage(),
          let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw Err("no image") }
    CGImageDestinationAddImage(dest, img, nil)
    guard CGImageDestinationFinalize(dest) else { throw Err("couldn't write \(url.lastPathComponent)") }
}

struct Err: Error, CustomStringConvertible { let description: String; init(_ d: String) { description = d } }

// MARK: - SVG (full detail)

func svgPath(_ points: [(Double, Double)]) -> String {
    points.enumerated().map { i, p in String(format: "%@%.1f %.1f", i == 0 ? "M" : "L", p.0, p.1) }.joined(separator: " ")
}

func makeSVG() -> String {
    let d = Detail.forPixels(1024)
    let tileRect = String(format: "x=\"%.0f\" y=\"%.0f\" width=\"%.0f\" height=\"%.0f\" rx=\"%.1f\"", tileOrigin, tileOrigin, tileSize, tileSize, tileCorner)
    let green = d.greenWave
    let gx0 = 512 - 0.47 * tileSize, gx1 = 512 + 0.47 * tileSize
    let greenPts = stride(from: gx0, through: gx1, by: 4).map { ($0, green.baseline - green.height($0)) }
    var faint = ""
    for (i, (wave, width, alpha, extent)) in d.faint.enumerated() {
        let x0 = 512 - extent * tileSize / 2, x1 = 512 + extent * tileSize / 2
        let pts = stride(from: x0, through: x1, by: 4).map { ($0, wave.y + wave.offset($0)) }
        let f = 0.30 * extent * tileSize / (x1 - x0)
        faint += """
          <linearGradient id="ff\(i)" gradientUnits="userSpaceOnUse" x1="\(x0)" y1="0" x2="\(x1)" y2="0">
            <stop offset="0" stop-color="\(faintGrey.hex)" stop-opacity="0"/><stop offset="\(f)" stop-color="\(faintGrey.hex)" stop-opacity="\(alpha)"/>
            <stop offset="\(1 - f)" stop-color="\(faintGrey.hex)" stop-opacity="\(alpha)"/><stop offset="1" stop-color="\(faintGrey.hex)" stop-opacity="0"/>
          </linearGradient>
          <path d="\(svgPath(pts))" fill="none" stroke="url(#ff\(i))" stroke-width="\(width)" stroke-linecap="round" clip-path="url(#tile)"/>

        """
    }
    return """
    <?xml version="1.0" encoding="UTF-8"?>
    <!-- Solo app icon, design 1C. Generated by tools/make_icon.swift (the PNGs and .icns come from the same geometry). -->
    <svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">
      <defs>
        <clipPath id="tile"><rect \(tileRect)/></clipPath>
        <linearGradient id="body" x1="0" y1="0" x2="0" y2="1">
          <stop offset="0" stop-color="\(tileTop.hex)"/><stop offset="0.5" stop-color="\(tileMid.hex)"/><stop offset="1" stop-color="\(tileBottom.hex)"/>
        </linearGradient>
        <radialGradient id="teal" cx="512" cy="512" r="360" gradientUnits="userSpaceOnUse" gradientTransform="translate(512 512) scale(1.25 0.8) translate(-512 -512)">
          <stop offset="0" stop-color="\(tealCentre.hex)" stop-opacity="0.85"/><stop offset="1" stop-color="\(tealCentre.hex)" stop-opacity="0"/>
        </radialGradient>
        <radialGradient id="vig" cx="512" cy="500" r="600" gradientUnits="userSpaceOnUse">
          <stop offset="0.55" stop-color="#000" stop-opacity="0"/><stop offset="1" stop-color="#000" stop-opacity="0.38"/>
        </radialGradient>
        <linearGradient id="gstroke" gradientUnits="userSpaceOnUse" x1="\(gx0)" y1="0" x2="\(gx1)" y2="0">
          <stop offset="0" stop-color="\(soloGreen.hex)" stop-opacity="0"/><stop offset="0.096" stop-color="\(soloGreen.hex)" stop-opacity="1"/><stop offset="0.904" stop-color="\(soloGreen.hex)" stop-opacity="1"/><stop offset="1" stop-color="\(soloGreen.hex)" stop-opacity="0"/>
        </linearGradient>
        <linearGradient id="hstroke" gradientUnits="userSpaceOnUse" x1="\(gx0)" y1="0" x2="\(gx1)" y2="0">
          <stop offset="0" stop-color="\(greenHighlight.hex)" stop-opacity="0"/><stop offset="0.096" stop-color="\(greenHighlight.hex)" stop-opacity="0.22"/><stop offset="0.904" stop-color="\(greenHighlight.hex)" stop-opacity="0.22"/><stop offset="1" stop-color="\(greenHighlight.hex)" stop-opacity="0"/>
        </linearGradient>
        <filter id="shadow" x="-20%" y="-20%" width="140%" height="140%"><feDropShadow dx="0" dy="10" stdDeviation="14" flood-opacity="0.45"/></filter>
        <filter id="glow" filterUnits="userSpaceOnUse" x="0" y="0" width="1024" height="1024">
          <feGaussianBlur stdDeviation="35" result="wide"/><feGaussianBlur in="SourceGraphic" stdDeviation="13" result="tight"/>
          <feMerge><feMergeNode in="wide"/><feMergeNode in="tight"/><feMergeNode in="SourceGraphic"/></feMerge>
        </filter>
      </defs>
      <rect \(tileRect) fill="url(#body)" filter="url(#shadow)"/>
      <g clip-path="url(#tile)">
        <rect width="1024" height="1024" fill="url(#teal)"/>
        <rect width="1024" height="1024" fill="url(#vig)"/>
      </g>
    \(faint)  <g clip-path="url(#tile)">
        <path d="\(svgPath(greenPts))" fill="none" stroke="url(#gstroke)" stroke-width="\(d.greenWidth)" stroke-linecap="round" stroke-linejoin="round" filter="url(#glow)"/>
        <path d="\(svgPath(greenPts))" fill="none" stroke="url(#hstroke)" stroke-width="\(d.greenWidth * 0.42)" stroke-linecap="round" stroke-linejoin="round"/>
      </g>
    </svg>

    """
}

// MARK: - Main

let args = CommandLine.arguments
guard args.count == 2 else {
    FileHandle.standardError.write(Data("usage: swift tools/make_icon.swift <out-dir>\n".utf8))
    exit(64)
}
let out = URL(fileURLWithPath: args[1], isDirectory: true)
let iconset = out.appendingPathComponent("AppIcon.iconset", isDirectory: true)
do {
    try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
    for pt in [16, 32, 128, 256, 512] {
        try renderPNG(pixels: pt, to: iconset.appendingPathComponent("icon_\(pt)x\(pt).png"))
        try renderPNG(pixels: pt * 2, to: iconset.appendingPathComponent("icon_\(pt)x\(pt)@2x.png"))
    }
    try makeSVG().write(to: out.appendingPathComponent("solo-icon-1C.svg"), atomically: true, encoding: .utf8)
    print("Solo green \(soloGreen.hex); wrote \(iconset.path) and solo-icon-1C.svg")
} catch {
    FileHandle.standardError.write(Data("make_icon: \(error)\n".utf8))
    exit(1)
}
