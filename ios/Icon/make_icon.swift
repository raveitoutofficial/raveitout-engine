// Renders the Rave It Out iOS/iPadOS app icon to a 1024px PNG: the Audio Sync icon's
// look ("RIO", Miami Nights colors), with five glowing pad arrows instead of sound bars.
// iOS rounds the corners itself, so the tile is full-bleed and opaque.
// Usage: swift make_icon.swift <out.png>
import AppKit
import CoreText

let S: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon_1024.png"

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: r, green: g, blue: b, alpha: a)
}
let pink = rgb(1.00, 0.18, 0.65), purple = rgb(0.58, 0.25, 0.95), cyan = rgb(0.18, 0.85, 0.95)
let space = CGColorSpace(name: CGColorSpace.sRGB)!

let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0,
                    space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!

// Full-bleed square; iOS applies its own rounded mask.
let tile = CGRect(x: 0, y: 0, width: S, height: S)
let tilePath = CGPath(rect: tile, transform: nil)
ctx.addPath(tilePath); ctx.setFillColor(rgb(0.05, 0.02, 0.13)); ctx.fillPath()

// Background: deep night gradient + pink glow from below (Miami sunset).
ctx.saveGState()
ctx.addPath(tilePath); ctx.clip()
let bg = CGGradient(colorsSpace: space, colors: [rgb(0.17, 0.06, 0.36), rgb(0.05, 0.02, 0.13)] as CFArray,
                    locations: [0, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 512, y: 1024), end: CGPoint(x: 512, y: 0), options: [])
let glow = CGGradient(colorsSpace: space, colors: [rgb(1, 0.18, 0.65, 0.55), rgb(1, 0.18, 0.65, 0)] as CFArray,
                      locations: [0, 1])!
ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 512, y: -20), startRadius: 0,
                       endCenter: CGPoint(x: 512, y: -20), endRadius: 640, options: [])
// Retro grid floor lines
ctx.setStrokeColor(rgb(0.58, 0.25, 0.95, 0.35)); ctx.setLineWidth(3)
for i in 0..<5 {
    let y = 40 + CGFloat(i * i) * 16 + CGFloat(i) * 26
    ctx.move(to: CGPoint(x: 0, y: y)); ctx.addLine(to: CGPoint(x: 1024, y: y))
}
for i in -6...6 {
    ctx.move(to: CGPoint(x: 512 + CGFloat(i) * 32, y: 300)); ctx.addLine(to: CGPoint(x: 512 + CGFloat(i) * 200, y: 0))
}
ctx.strokePath()
ctx.restoreGState()

// "RIO" as a path so it can take a gradient fill and layered outlines like the game logo.
let font = CTFontCreateWithName("HelveticaNeue-CondensedBlack" as CFString, 470, nil)
let italic = CTFontCreateCopyWithSymbolicTraits(font, 470, nil, .traitItalic, .traitItalic) ?? font
let line = CTLineCreateWithAttributedString(NSAttributedString(string: "RIO",
                                            attributes: [.font: italic, .kern: 6]))
let textPath = CGMutablePath()
for run in CTLineGetGlyphRuns(line) as! [CTRun] {
    let n = CTRunGetGlyphCount(run)
    var glyphs = [CGGlyph](repeating: 0, count: n), pos = [CGPoint](repeating: .zero, count: n)
    CTRunGetGlyphs(run, CFRange(), &glyphs); CTRunGetPositions(run, CFRange(), &pos)
    let runFont = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! CTFont
    for i in 0..<n {
        if let g = CTFontCreatePathForGlyph(runFont, glyphs[i], nil) {
            textPath.addPath(g, transform: CGAffineTransform(translationX: pos[i].x, y: pos[i].y))
        }
    }
}
// Slant (fake italic in case the font has no italic) and center.
var shear = CGAffineTransform(a: 1, b: 0, c: italic == font ? 0.2 : 0, d: 1, tx: 0, ty: 0)
let sheared = textPath.copy(using: &shear)!
let box = sheared.boundingBoxOfPath
var center = CGAffineTransform(translationX: 512 - box.midX, y: 580 - box.midY)
let rio = sheared.copy(using: &center)!

ctx.saveGState()
ctx.addPath(tilePath); ctx.clip()
// Outer black outline, then white outline (logo style), with pink glow.
ctx.setLineJoin(.round)
ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 40, color: rgb(1, 0.18, 0.65, 0.9))
ctx.addPath(rio); ctx.setLineWidth(56); ctx.setStrokeColor(rgb(0.02, 0.0, 0.06)); ctx.strokePath()
ctx.restoreGState()
ctx.addPath(rio); ctx.setLineWidth(26); ctx.setStrokeColor(rgb(1, 1, 1)); ctx.strokePath()
// Gradient fill: pink top -> purple bottom.
ctx.saveGState()
ctx.addPath(rio); ctx.clip()
let fill = CGGradient(colorsSpace: space, colors: [rgb(1.0, 0.35, 0.78), pink, purple, rgb(0.33, 0.10, 0.55)] as CFArray,
                      locations: [0, 0.35, 0.75, 1])!
let rb = rio.boundingBoxOfPath
ctx.drawLinearGradient(fill, start: CGPoint(x: 512, y: rb.maxY), end: CGPoint(x: 512, y: rb.minY), options: [])
ctx.restoreGState()

// Five pad arrows under the letters: DownLeft, UpLeft, Center, UpRight, DownRight.
// Same arrow shape as the on-screen pads (pointing up-left, then rotated).
func arrowPath(_ s: CGFloat) -> CGMutablePath {
    // Drawn in y-up coordinates: mirror the pad's y-down shape.
    let pts: [(CGFloat, CGFloat)] = [(-0.5, -0.5), (0.25, -0.5), (0.02, -0.27), (0.5, 0.21),
                                     (0.21, 0.5), (-0.27, 0.02), (-0.5, 0.25)]
    let p = CGMutablePath()
    for (i, q) in pts.enumerated() {
        let pt = CGPoint(x: q.0 * s, y: -q.1 * s)
        if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
    }
    p.closeSubpath()
    return p
}
let arrowS: CGFloat = 118, arrowGap: CGFloat = 52
let arrowY: CGFloat = 215
let blue = rgb(0.25, 0.60, 1.0), red = rgb(1.0, 0.25, 0.40), yellow = rgb(1.0, 0.85, 0.22)
let arrowColors = [blue, red, yellow, red, blue]
// y-up rotations: UL is the base shape; DL = rotate +90 (ccw), UR = -90, DR = 180.
let arrowAngles: [CGFloat] = [.pi / 2, 0, 0, -.pi / 2, .pi]
let rowW = 5 * arrowS + 4 * arrowGap
for i in 0..<5 {
    let cx = 512 - rowW / 2 + arrowS / 2 + CGFloat(i) * (arrowS + arrowGap)
    let shape: CGPath
    if i == 2 {
        let c = arrowS * 0.78
        shape = CGPath(roundedRect: CGRect(x: -c / 2, y: -c / 2, width: c, height: c),
                       cornerWidth: c * 0.18, cornerHeight: c * 0.18, transform: nil)
    } else {
        var r = CGAffineTransform(rotationAngle: arrowAngles[i])
        shape = arrowPath(arrowS).copy(using: &r)!
    }
    var move = CGAffineTransform(translationX: cx, y: arrowY)
    let placed = shape.copy(using: &move)!
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 26, color: arrowColors[i])
    ctx.setLineJoin(.round)
    ctx.addPath(placed); ctx.setLineWidth(16); ctx.setStrokeColor(rgb(0.02, 0.0, 0.06)); ctx.strokePath()
    ctx.restoreGState()
    ctx.addPath(placed); ctx.setFillColor(arrowColors[i]); ctx.fillPath()
    ctx.addPath(placed); ctx.setLineWidth(5); ctx.setStrokeColor(rgb(1, 1, 1, 0.9)); ctx.strokePath()
}
ctx.restoreGState()

// Neon rim, inset so it survives the iOS corner mask.
ctx.addPath(CGPath(roundedRect: tile.insetBy(dx: 26, dy: 26), cornerWidth: 205, cornerHeight: 205, transform: nil))
ctx.setLineWidth(10); ctx.setStrokeColor(rgb(1, 0.18, 0.65, 0.8))
ctx.setShadow(offset: .zero, blur: 16, color: pink)
ctx.strokePath()

let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
