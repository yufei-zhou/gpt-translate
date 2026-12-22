// Writes the app icon's layers as SVGs (1024×1024, y down) into <dir>/AppIcon.icon/Assets:
//   swift Scripts/make_icon.swift Resources
// AppIcon.icon is an Icon Composer document. Its icon.json (kept by hand next to Assets) stacks the layers and sets
// the glass, and the system renders it in the current macOS style, including the dark and tinted appearances.
// The icon: two speech bubbles on a coral gradient, a frosted one behind with "é" and a white one in front with "A".
import AppKit
import CoreText

let out = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("AppIcon.icon")
let assets = out.appendingPathComponent("Assets")
try! FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)

func f(_ v: CGFloat) -> String { String(format: "%.2f", v) }

/// Bubble body and tail as SVG path data. The tail is short and plump, under one bottom corner, leaning outward.
func bubble(x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat, r: CGFloat, tailRight: Bool) -> String {
    let body = "M\(f(x + r)),\(f(y)) H\(f(x + w - r)) A\(f(r)),\(f(r)) 0 0 1 \(f(x + w)),\(f(y + r)) V\(f(y + h - r)) "
        + "A\(f(r)),\(f(r)) 0 0 1 \(f(x + w - r)),\(f(y + h)) H\(f(x + r)) A\(f(r)),\(f(r)) 0 0 1 \(f(x)),\(f(y + h - r)) "
        + "V\(f(y + r)) A\(f(r)),\(f(r)) 0 0 1 \(f(x + r)),\(f(y)) Z"
    let d: CGFloat = tailRight ? 1 : -1
    let bottom = y + h
    let inner = tailRight ? x + w - r * 1.55 : x + r * 1.55      // where the tail leaves the bottom edge, toward the middle
    let outer = tailRight ? x + w - r * 0.62 : x + r * 0.62      // and near the corner
    let tip = CGPoint(x: outer + d * 26, y: bottom + 58)
    let tail = "M\(f(inner)),\(f(bottom - 24)) L\(f(inner)),\(f(bottom)) "
        + "C\(f(inner + d * 34)),\(f(bottom + 4)) \(f(tip.x - d * 40)),\(f(tip.y - 8)) \(f(tip.x)),\(f(tip.y)) "
        + "C\(f(tip.x - d * 6)),\(f(tip.y - 22)) \(f(outer + d * 4)),\(f(bottom + 2)) \(f(outer)),\(f(bottom - 30)) Z"
    return body + "\"/><path d=\"" + tail   // two paths: overlapping subpaths of opposite winding would punch a hole
}

/// A glyph's outline as SVG path data, its bounding box centred on `center`.
func glyph(_ s: String, size: CGFloat, center: CGPoint) -> String {
    let base = NSFont.systemFont(ofSize: size, weight: .bold)
    let font = NSFont(descriptor: base.fontDescriptor.withDesign(.rounded)!, size: size)!
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.font: font]))
    let path = CGMutablePath()
    for run in CTLineGetGlyphRuns(line) as! [CTRun] {
        let runFont = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! CTFont
        for i in 0..<CTRunGetGlyphCount(run) {
            var g = CGGlyph(), p = CGPoint.zero
            CTRunGetGlyphs(run, CFRange(location: i, length: 1), &g)
            CTRunGetPositions(run, CFRange(location: i, length: 1), &p)
            if let gp = CTFontCreatePathForGlyph(runFont, g, nil) { path.addPath(gp, transform: CGAffineTransform(translationX: p.x, y: p.y)) }
        }
    }
    let b = path.boundingBoxOfPath
    // Flip to y-down and move the box's centre onto `center`.
    var t = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: center.x - b.midX, ty: center.y + b.midY)
    let moved = path.copy(using: &t)!
    var d = ""
    moved.applyWithBlock { e in
        let p = e.pointee.points
        switch e.pointee.type {
        case .moveToPoint: d += "M\(f(p[0].x)),\(f(p[0].y)) "
        case .addLineToPoint: d += "L\(f(p[0].x)),\(f(p[0].y)) "
        case .addQuadCurveToPoint: d += "Q\(f(p[0].x)),\(f(p[0].y)) \(f(p[1].x)),\(f(p[1].y)) "
        case .addCurveToPoint: d += "C\(f(p[0].x)),\(f(p[0].y)) \(f(p[1].x)),\(f(p[1].y)) \(f(p[2].x)),\(f(p[2].y)) "
        case .closeSubpath: d += "Z "
        @unknown default: break
        }
    }
    return d
}

func svg(_ name: String, _ d: String, fill: String) {
    let s = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"1024\" height=\"1024\" viewBox=\"0 0 1024 1024\" fill=\"\(fill)\"><path d=\"\(d)\"/></svg>\n"
    try! s.write(to: assets.appendingPathComponent(name), atomically: true, encoding: .utf8)
}

// Layout. Two equal bubbles, the front one down and to the right; the overlap stays clear of the back glyph, so both
// glyphs sit at the centre of their bubble.
let w: CGFloat = 440, h: CGFloat = 320, r: CGFloat = 120
let args = CommandLine.arguments
// The pair sits a little above centre, since the front bubble's tail hangs below it.
let bx = args.count > 2 ? CGFloat(Double(args[2])!) : 182, by = args.count > 3 ? CGFloat(Double(args[3])!) : 196
let dx: CGFloat = 204, dy: CGFloat = 266
let backFill = args.count > 4 ? args[4] : "#FFFFFF", backGlyph = args.count > 5 ? args[5] : "#CC6F54"
svg("back.svg", bubble(x: bx, y: by, w: w, h: h, r: r, tailRight: false), fill: backFill)
svg("back-glyph.svg", glyph("é", size: 194, center: CGPoint(x: bx + w / 2, y: by + h / 2)), fill: backGlyph)
svg("front.svg", bubble(x: bx + dx, y: by + dy, w: w, h: h, r: r, tailRight: true), fill: "#FFFFFF")
svg("front-glyph.svg", glyph("A", size: 228, center: CGPoint(x: bx + dx + w / 2, y: by + dy + h / 2)), fill: "#CC6F54")
print("ok")
