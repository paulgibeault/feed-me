// Pictures for the App Store screenshots' demo feeds (scripts/store-demo.py), drawn here from shapes and gradients, so
// every picture in a screenshot is our own; and the contact sheet of the finished screenshots.
// Usage: swift ios/scripts/store-art.swift art <spec.json> <out dir>
//        swift ios/scripts/store-art.swift sheet <out.png> <screenshot.png…>
import AppKit
import CoreGraphics

// MARK: helpers

struct Rand { // deterministic, so every run draws the same pictures
    var s: UInt64
    mutating func next() -> Double { s = s &* 6364136223846793005 &+ 1442695040888963407; return Double(s >> 11) / Double(1 << 53) }
    mutating func r(_ a: Double, _ b: Double) -> Double { a + (b - a) * next() }
}

func hex(_ h: String, _ a: CGFloat = 1) -> CGColor {
    var v: UInt64 = 0; Scanner(string: h.replacingOccurrences(of: "#", with: "")).scanHexInt64(&v)
    return CGColor(srgbRed: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: a)
}

func canvas(_ w: Int, _ h: Int) -> CGContext {
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.translateBy(x: 0, y: CGFloat(h)); c.scaleBy(x: 1, y: -1) // top-left origin
    return c
}

func vgrad(_ c: CGContext, _ r: CGRect, _ cols: [String], _ locs: [CGFloat]? = nil) {
    let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: cols.map { hex($0) } as CFArray, locations: locs)!
    c.saveGState(); c.clip(to: r)
    c.drawLinearGradient(g, start: CGPoint(x: r.midX, y: r.minY), end: CGPoint(x: r.midX, y: r.maxY), options: [])
    c.restoreGState()
}

func glow(_ c: CGContext, _ p: CGPoint, _ r: CGFloat, _ col: String, _ a: CGFloat) {
    let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [hex(col, a), hex(col, 0)] as CFArray, locations: [0, 1])!
    c.drawRadialGradient(g, startCenter: p, startRadius: 0, endCenter: p, endRadius: r, options: [])
}

func circle(_ c: CGContext, _ p: CGPoint, _ r: CGFloat, _ col: CGColor) {
    c.setFillColor(col); c.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
}

/// A ridge line across the picture: a sum of sines, filled down to the bottom.
func ridge(_ c: CGContext, _ w: CGFloat, _ h: CGFloat, base: CGFloat, amp: CGFloat, seed: Double, col: String, bottom: CGFloat? = nil) {
    let p = CGMutablePath(); p.move(to: CGPoint(x: 0, y: bottom ?? h))
    for i in stride(from: 0, through: Int(w), by: 4) {
        let x = Double(i) / Double(w)
        let y = base + amp * CGFloat(0.55 * sin(x * 5.1 + seed) + 0.3 * sin(x * 11.7 + seed * 2.3) + 0.15 * sin(x * 23.3 + seed * 0.7))
        p.addLine(to: CGPoint(x: CGFloat(i), y: y))
    }
    p.addLine(to: CGPoint(x: w, y: bottom ?? h)); p.closeSubpath()
    c.addPath(p); c.setFillColor(hex(col)); c.fillPath()
}

func text(_ c: CGContext, _ s: String, _ r: CGRect, size: CGFloat, weight: NSFont.Weight, color: String, align: NSTextAlignment = .center, kern: CGFloat = 0) {
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
    let ps = NSMutableParagraphStyle(); ps.alignment = align; ps.lineSpacing = -size * 0.12
    let col = NSColor(cgColor: hex(color)) ?? .white
    (s as NSString).draw(in: r, withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: col, .paragraphStyle: ps, .kern: kern])
    NSGraphicsContext.restoreGraphicsState()
}

func save(_ c: CGContext, _ path: String) {
    let rep = NSBitmapImageRep(cgImage: c.makeImage()!)
    let jpg = path.hasSuffix(".jpg")
    let data = rep.representation(using: jpg ? .jpeg : .png, properties: jpg ? [.compressionFactor: 0.86] : [:])!
    try! FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try! data.write(to: URL(fileURLWithPath: path))
}

// MARK: scenes (flat illustrations)

func shore(_ c: CGContext, _ w: CGFloat, _ h: CGFloat, _ R: inout Rand) {
    vgrad(c, CGRect(x: 0, y: 0, width: w, height: h * 0.56), ["#8fb6d6", "#d9c7c9", "#f8c9a0"])
    let sun = CGPoint(x: w * 0.68, y: h * 0.47)
    glow(c, sun, w * 0.22, "#fff0d0", 0.8); circle(c, sun, w * 0.045, hex("#fff6e4"))
    vgrad(c, CGRect(x: 0, y: h * 0.555, width: w, height: h * 0.2), ["#7fa6bd", "#4f7f99"])
    for _ in 0..<70 { // the sun on the water, and the swell
        let y = R.r(Double(h) * 0.56, Double(h) * 0.75), nearSun = R.next() < 0.6
        let x = nearSun ? Double(sun.x) + R.r(-1, 1) * Double(w) * 0.07 * (y / Double(h)) * 2 : R.r(0, Double(w))
        c.setFillColor(hex(nearSun ? "#ffe8c8" : "#a9c6d6", nearSun ? 0.85 : 0.5))
        c.fill(CGRect(x: x, y: y, width: R.r(10, 60) * (nearSun ? 1 : 1.6), height: 2.2))
    }
    let sand = CGMutablePath(); sand.move(to: CGPoint(x: 0, y: h * 0.74))
    sand.addCurve(to: CGPoint(x: w, y: h * 0.70), control1: CGPoint(x: w * 0.35, y: h * 0.80), control2: CGPoint(x: w * 0.7, y: h * 0.66))
    sand.addLine(to: CGPoint(x: w, y: h)); sand.addLine(to: CGPoint(x: 0, y: h)); sand.closeSubpath()
    c.addPath(sand); c.setFillColor(hex("#b8a58a")); c.fillPath() // wet sand
    let dry = CGMutablePath(); dry.move(to: CGPoint(x: 0, y: h * 0.84))
    dry.addCurve(to: CGPoint(x: w, y: h * 0.80), control1: CGPoint(x: w * 0.4, y: h * 0.9), control2: CGPoint(x: w * 0.7, y: h * 0.76))
    dry.addLine(to: CGPoint(x: w, y: h)); dry.addLine(to: CGPoint(x: 0, y: h)); dry.closeSubpath()
    c.addPath(dry); c.setFillColor(hex("#e3cfab")); c.fillPath()
    for (px, py, s) in [(0.22, 0.79, 1.0), (0.46, 0.76, 0.7), (0.8, 0.86, 1.2)] { // tide pools, with the sky in them
        let r = CGRect(x: w * px - w * 0.08 * s, y: h * py - h * 0.025 * s, width: w * 0.16 * s, height: h * 0.05 * s)
        c.setFillColor(hex("#8a7a64")); c.fillEllipse(in: r.insetBy(dx: -6, dy: -3))
        c.saveGState(); c.addEllipse(in: r); c.clip(); vgrad(c, r, ["#f3d3b5", "#9dbbd4"]); c.restoreGState()
    }
    for (px, py, s) in [(0.06, 0.9, 1.4), (0.12, 0.93, 0.9), (0.92, 0.74, 1.0), (0.62, 0.95, 0.8)] { // rocks
        let r = CGRect(x: w * px - 60 * s, y: h * py - 34 * s, width: 120 * s, height: 70 * s)
        c.setFillColor(hex("#4b4a4f")); c.fillEllipse(in: r)
        c.setFillColor(hex("#6b6a70")); c.fillEllipse(in: r.insetBy(dx: 18 * s, dy: 14 * s).offsetBy(dx: -10 * s, dy: -10 * s))
    }
}

func clouds(_ c: CGContext, _ w: CGFloat, _ h: CGFloat, _ R: inout Rand) {
    vgrad(c, CGRect(x: 0, y: 0, width: w, height: h), ["#4d8fcf", "#9cc6ea", "#e6f1f8"])
    for (cx, cy, s) in [(0.2, 0.28, 1.1), (0.62, 0.18, 0.8), (0.82, 0.42, 1.25), (0.42, 0.55, 0.9)] {
        for _ in 0..<14 {
            let x = w * cx + CGFloat(R.r(-110, 110) * s), y = h * cy + CGFloat(R.r(-22, 30) * s), r = CGFloat(R.r(34, 70) * s)
            circle(c, CGPoint(x: x, y: y + 8), r, hex("#b9cde0", 0.7))
            circle(c, CGPoint(x: x, y: y), r, hex("#ffffff", 0.92))
        }
    }
    ridge(c, w, h, base: h * 0.8, amp: h * 0.05, seed: 1.3, col: "#7f9fb3")
    ridge(c, w, h, base: h * 0.88, amp: h * 0.04, seed: 4.1, col: "#56786a")
}

func radio(_ c: CGContext, _ w: CGFloat, _ h: CGFloat, _ R: inout Rand) {
    vgrad(c, CGRect(x: 0, y: 0, width: w, height: h * 0.72), ["#efe3cf", "#e4d3b8"])
    vgrad(c, CGRect(x: 0, y: h * 0.72, width: w, height: h * 0.28), ["#9a6a48", "#7a5036"])
    c.setFillColor(hex("#000000", 0.18)); c.fillEllipse(in: CGRect(x: w * 0.22, y: h * 0.74, width: w * 0.56, height: h * 0.06))
    let body = CGRect(x: w * 0.25, y: h * 0.2, width: w * 0.5, height: h * 0.56)
    c.addPath(CGPath(roundedRect: body, cornerWidth: 40, cornerHeight: 40, transform: nil)); c.setFillColor(hex("#2f6f73")); c.fillPath()
    c.setStrokeColor(hex("#3b3b3b")); c.setLineWidth(5); c.move(to: CGPoint(x: body.maxX - 60, y: body.minY + 10))
    c.addLine(to: CGPoint(x: body.maxX + 60, y: h * 0.04)); c.strokePath() // aerial
    let panel = body.insetBy(dx: 28, dy: 28)
    c.addPath(CGPath(roundedRect: panel, cornerWidth: 24, cornerHeight: 24, transform: nil)); c.setFillColor(hex("#f3ead8")); c.fillPath()
    let sp = CGPoint(x: panel.minX + panel.height * 0.5, y: panel.midY), sr = panel.height * 0.38
    circle(c, sp, sr, hex("#d9ccb2"))
    for i in stride(from: -sr, through: sr, by: 16) { for j in stride(from: -sr, through: sr, by: 16) where i * i + j * j < (sr - 10) * (sr - 10) {
        circle(c, CGPoint(x: sp.x + i, y: sp.y + j), 4, hex("#8c7c62"))
    } }
    let dial = CGRect(x: sp.x + sr + 40, y: panel.minY + 40, width: panel.maxX - sp.x - sr - 70, height: panel.height * 0.32)
    c.addPath(CGPath(roundedRect: dial, cornerWidth: 10, cornerHeight: 10, transform: nil)); c.setFillColor(hex("#fbf3dd")); c.fillPath()
    c.setStrokeColor(hex("#7d6a4c")); c.setLineWidth(2)
    for i in 0...20 { let x = dial.minX + 14 + CGFloat(i) * (dial.width - 28) / 20
        c.move(to: CGPoint(x: x, y: dial.maxY - 12)); c.addLine(to: CGPoint(x: x, y: dial.maxY - (i % 5 == 0 ? 40 : 26))) }
    c.strokePath()
    c.setStrokeColor(hex("#c0392b")); c.setLineWidth(4); c.move(to: CGPoint(x: dial.minX + dial.width * 0.62, y: dial.minY + 8))
    c.addLine(to: CGPoint(x: dial.minX + dial.width * 0.62, y: dial.maxY - 8)); c.strokePath()
    for k in 0..<2 { let p = CGPoint(x: dial.minX + dial.width * (0.25 + 0.5 * CGFloat(k)), y: panel.maxY - panel.height * 0.24)
        circle(c, p, 34, hex("#5a4632")); circle(c, p, 24, hex("#7a6248")); circle(c, CGPoint(x: p.x, y: p.y - 15), 4, hex("#f3ead8")) }
}

func circuit(_ c: CGContext, _ w: CGFloat, _ h: CGFloat, _ R: inout Rand) {
    vgrad(c, CGRect(x: 0, y: 0, width: w, height: h), ["#1d4a3a", "#153a2d"])
    c.setLineCap(.round); c.setLineJoin(.round)
    for _ in 0..<46 { // traces: right angles and 45° turns, ending in pads
        var p = CGPoint(x: R.r(0, Double(w)), y: R.r(0, Double(h))); let path = CGMutablePath(); path.move(to: p)
        for _ in 0..<Int(R.r(2, 5)) {
            let d = [CGPoint(x: 1, y: 0), CGPoint(x: 0, y: 1), CGPoint(x: -1, y: 0), CGPoint(x: 0, y: -1), CGPoint(x: 0.7, y: 0.7)][Int(R.r(0, 4.99))]
            let l = CGFloat(R.r(40, 180)); p = CGPoint(x: p.x + d.x * l, y: p.y + d.y * l); path.addLine(to: p)
        }
        c.addPath(path); c.setStrokeColor(hex("#c9a24a", 0.85)); c.setLineWidth(5); c.strokePath()
        circle(c, p, 10, hex("#e2bd62")); circle(c, p, 4, hex("#153a2d"))
    }
    let chip = CGRect(x: w * 0.38, y: h * 0.32, width: w * 0.24, height: h * 0.36)
    c.setFillColor(hex("#000000", 0.3)); c.fill(chip.offsetBy(dx: 8, dy: 10))
    for i in 0..<9 { let y = chip.minY + 18 + CGFloat(i) * (chip.height - 36) / 8
        c.setFillColor(hex("#d8d8d8")); c.fill(CGRect(x: chip.minX - 18, y: y - 4, width: chip.width + 36, height: 8)) }
    c.addPath(CGPath(roundedRect: chip, cornerWidth: 10, cornerHeight: 10, transform: nil)); c.setFillColor(hex("#26292d")); c.fillPath()
    circle(c, CGPoint(x: chip.minX + 26, y: chip.minY + 26), 8, hex("#3c4046"))
}

func soup(_ c: CGContext, _ w: CGFloat, _ h: CGFloat, _ R: inout Rand) {
    c.setFillColor(hex("#f2e4cf")); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
    c.setFillColor(hex("#e3c9a8", 0.6))
    for i in stride(from: 0, to: w, by: 90) { c.fill(CGRect(x: i, y: 0, width: 36, height: h)) }
    for j in stride(from: 0, to: h, by: 90) { c.fill(CGRect(x: 0, y: j, width: w, height: 36)) }
    let ctr = CGPoint(x: w * 0.46, y: h * 0.52), r = h * 0.4
    circle(c, CGPoint(x: ctr.x + 14, y: ctr.y + 18), r, hex("#000000", 0.16))
    circle(c, ctr, r, hex("#3d6f8f")); circle(c, ctr, r * 0.86, hex("#f6efe2")); circle(c, ctr, r * 0.78, hex("#de8a3a"))
    glow(c, CGPoint(x: ctr.x - r * 0.25, y: ctr.y - r * 0.25), r * 0.6, "#f5b768", 0.7)
    for _ in 0..<26 { // vegetables and herbs
        let a = R.r(0, 2 * .pi), d = CGFloat(R.r(0, 0.68)) * r, p = CGPoint(x: ctr.x + d * CGFloat(cos(a)), y: ctr.y + d * CGFloat(sin(a)))
        let k = R.next()
        if k < 0.35 { circle(c, p, CGFloat(R.r(10, 18)), hex("#7aa64a")); circle(c, p, 5, hex("#a6c873")) }
        else if k < 0.65 { c.setFillColor(hex("#f6c56a")); c.fill(CGRect(x: p.x - 11, y: p.y - 11, width: 22, height: 22)) }
        else { c.saveGState(); c.translateBy(x: p.x, y: p.y); c.rotate(by: CGFloat(R.r(0, 3)))
            c.setFillColor(hex("#3f7f3a")); c.fillEllipse(in: CGRect(x: -12, y: -5, width: 24, height: 10)); c.restoreGState() }
    }
    c.saveGState(); c.translateBy(x: w * 0.8, y: h * 0.5); c.rotate(by: -0.5) // spoon
    c.setFillColor(hex("#000000", 0.14)); c.fill(CGRect(x: -14 + 8, y: -230 + 10, width: 28, height: 330))
    c.setFillColor(hex("#b8bcc2")); c.fill(CGRect(x: -14, y: -230, width: 28, height: 330))
    c.fillEllipse(in: CGRect(x: -48, y: 70, width: 96, height: 130)); c.restoreGState()
}

func nightsky(_ c: CGContext, _ w: CGFloat, _ h: CGFloat, _ R: inout Rand) {
    vgrad(c, CGRect(x: 0, y: 0, width: w, height: h), ["#0a1430", "#1e2b5a", "#4b4880", "#8a6f95"], [0, 0.45, 0.78, 1])
    for _ in 0..<420 { circle(c, CGPoint(x: R.r(0, Double(w)), y: R.r(0, Double(h) * 0.8)), CGFloat(R.r(0.6, 2.2)), hex("#ffffff", CGFloat(R.r(0.3, 0.95)))) }
    for (px, py, col, r) in [(0.3, 0.22, "#ffe7b0", 7.0), (0.58, 0.3, "#ffd2a8", 5.5), (0.74, 0.17, "#e6f0ff", 6.0)] {
        let p = CGPoint(x: w * px, y: h * py); glow(c, p, CGFloat(r) * 6, col, 0.5); circle(c, p, CGFloat(r), hex(col))
    }
    ridge(c, w, h, base: h * 0.74, amp: h * 0.07, seed: 2.2, col: "#2a2b4d")
    ridge(c, w, h, base: h * 0.84, amp: h * 0.05, seed: 5.4, col: "#151831")
    for i in 0..<40 { // pines
        let x = CGFloat(i) * w / 40 + CGFloat(R.r(-8, 8)), base = h * 0.9 + CGFloat(R.r(-6, 6)), th = CGFloat(R.r(50, 110))
        let p = CGMutablePath(); p.move(to: CGPoint(x: x, y: base - th)); p.addLine(to: CGPoint(x: x + th * 0.22, y: base))
        p.addLine(to: CGPoint(x: x - th * 0.22, y: base)); p.closeSubpath(); c.addPath(p); c.setFillColor(hex("#0b0e1f")); c.fillPath()
    }
    c.setFillColor(hex("#0b0e1f")); c.fill(CGRect(x: 0, y: h * 0.9, width: w, height: h * 0.1))
}

func orchard(_ c: CGContext, _ w: CGFloat, _ h: CGFloat, _ R: inout Rand) {
    vgrad(c, CGRect(x: 0, y: 0, width: w, height: h * 0.6), ["#9fd0ec", "#e9f4ee"])
    glow(c, CGPoint(x: w * 0.8, y: h * 0.16), w * 0.18, "#fff6d8", 0.9); circle(c, CGPoint(x: w * 0.8, y: h * 0.16), w * 0.04, hex("#fffbe8"))
    ridge(c, w, h, base: h * 0.5, amp: h * 0.05, seed: 0.4, col: "#9cc58e")
    ridge(c, w, h, base: h * 0.58, amp: h * 0.03, seed: 3.0, col: "#7eb26c")
    c.setFillColor(hex("#8d939a")); c.fill(CGRect(x: 0, y: h * 0.64, width: w, height: h * 0.36)) // the old car park
    c.setFillColor(hex("#f4f4f0", 0.85))
    for i in 0..<9 { // its painted lines, in perspective
        let x0 = w * (CGFloat(i) - 4) * 0.2 + w * 0.5, x1 = w * (CGFloat(i) - 4) * 0.14 + w * 0.5
        let p = CGMutablePath(); p.move(to: CGPoint(x: x1 - 3, y: h * 0.66)); p.addLine(to: CGPoint(x: x1 + 3, y: h * 0.66))
        p.addLine(to: CGPoint(x: x0 + 7, y: h)); p.addLine(to: CGPoint(x: x0 - 7, y: h)); p.closeSubpath(); c.addPath(p); c.fillPath()
    }
    for row in 0..<3 { // the young trees, in planters
        let y = h * [0.68, 0.76, 0.9][row], s = [0.55, 0.75, 1.0][row]
        for i in 0..<[9, 7, 5][row] {
            let n = CGFloat([9, 7, 5][row]), x = w * (CGFloat(i) + 0.5) / n + CGFloat(R.r(-10, 10))
            c.setFillColor(hex("#6b4a32")); c.fill(CGRect(x: x - 5 * s, y: y - 70 * s, width: 10 * s, height: 70 * s))
            c.setFillColor(hex("#8a6a4c")); c.fill(CGRect(x: x - 34 * s, y: y - 18 * s, width: 68 * s, height: 26 * s))
            circle(c, CGPoint(x: x, y: y - 100 * s), 52 * s, hex("#4f8a3c"))
            circle(c, CGPoint(x: x - 18 * s, y: y - 112 * s), 30 * s, hex("#66a24e"))
            for _ in 0..<5 { circle(c, CGPoint(x: x + CGFloat(R.r(-36, 36)) * s, y: y - 100 * s + CGFloat(R.r(-34, 30)) * s), 6 * s, hex("#d9493a")) }
        }
    }
}

// MARK: icons and podcast covers

func glyph(_ c: CGContext, _ g: String, _ ctr: CGPoint, _ u: CGFloat, _ fg: String) {
    c.setStrokeColor(hex(fg)); c.setFillColor(hex(fg)); c.setLineWidth(u * 0.09); c.setLineCap(.round); c.setLineJoin(.round)
    switch g {
    case "wave":
        for k in 0..<3 {
            let y = ctr.y - u * 0.3 + CGFloat(k) * u * 0.3, p = CGMutablePath(); p.move(to: CGPoint(x: ctr.x - u * 0.6, y: y))
            for i in 1...4 { let x = ctr.x - u * 0.6 + CGFloat(i) * u * 0.3
                p.addQuadCurve(to: CGPoint(x: x, y: y), control: CGPoint(x: x - u * 0.15, y: y + (i % 2 == 0 ? u * 0.18 : -u * 0.18))) }
            c.addPath(p); c.strokePath()
        }
    case "circuit":
        c.addPath(CGPath(roundedRect: CGRect(x: ctr.x - u * 0.28, y: ctr.y - u * 0.28, width: u * 0.56, height: u * 0.56), cornerWidth: u * 0.08, cornerHeight: u * 0.08, transform: nil)); c.strokePath()
        for k in [-0.14, 0.14] { for (dx, dy) in [(0.0, -1.0), (0.0, 1.0), (-1.0, 0.0), (1.0, 0.0)] {
            let a = CGPoint(x: ctr.x + CGFloat(dy == 0 ? dx * 0.28 : k) * u, y: ctr.y + CGFloat(dx == 0 ? dy * 0.28 : k) * u)
            c.move(to: a); c.addLine(to: CGPoint(x: a.x + CGFloat(dx) * u * 0.22, y: a.y + CGFloat(dy) * u * 0.22)) } }
        c.strokePath()
    case "bowl":
        let p = CGMutablePath(); p.move(to: CGPoint(x: ctr.x - u * 0.62, y: ctr.y)); p.addLine(to: CGPoint(x: ctr.x + u * 0.62, y: ctr.y))
        p.addCurve(to: CGPoint(x: ctr.x - u * 0.62, y: ctr.y), control1: CGPoint(x: ctr.x + u * 0.6, y: ctr.y + u * 0.7), control2: CGPoint(x: ctr.x - u * 0.6, y: ctr.y + u * 0.7))
        c.addPath(p); c.fillPath()
        for k in [-0.25, 0.0, 0.25] { c.move(to: CGPoint(x: ctr.x + CGFloat(k) * u, y: ctr.y - u * 0.12))
            c.addCurve(to: CGPoint(x: ctr.x + CGFloat(k) * u, y: ctr.y - u * 0.6), control1: CGPoint(x: ctr.x + CGFloat(k) * u + u * 0.14, y: ctr.y - u * 0.3), control2: CGPoint(x: ctr.x + CGFloat(k) * u - u * 0.14, y: ctr.y - u * 0.42)) }
        c.strokePath()
    case "moon":
        c.saveGState() // a crescent: the disc, less an offset one
        c.addRect(CGRect(x: ctr.x - 2 * u, y: ctr.y - 2 * u, width: 4 * u, height: 4 * u))
        c.addEllipse(in: CGRect(x: ctr.x + u * 0.16 - u * 0.4, y: ctr.y - u * 0.12 - u * 0.4, width: u * 0.8, height: u * 0.8))
        c.clip(using: .evenOdd)
        circle(c, CGPoint(x: ctr.x - u * 0.08, y: ctr.y + u * 0.04), u * 0.46, hex(fg))
        c.restoreGState()
        circle(c, CGPoint(x: ctr.x + u * 0.42, y: ctr.y + u * 0.3), u * 0.07, hex(fg))
    case "light":
        let p = CGMutablePath(); p.move(to: CGPoint(x: ctr.x - u * 0.16, y: ctr.y - u * 0.3)); p.addLine(to: CGPoint(x: ctr.x + u * 0.16, y: ctr.y - u * 0.3))
        p.addLine(to: CGPoint(x: ctr.x + u * 0.26, y: ctr.y + u * 0.6)); p.addLine(to: CGPoint(x: ctr.x - u * 0.26, y: ctr.y + u * 0.6)); p.closeSubpath()
        c.addPath(p); c.fillPath()
        c.fill(CGRect(x: ctr.x - u * 0.12, y: ctr.y - u * 0.52, width: u * 0.24, height: u * 0.18))
        c.setLineWidth(u * 0.06)
        for s in [-1.0, 1.0] { c.move(to: CGPoint(x: ctr.x + CGFloat(s) * u * 0.22, y: ctr.y - u * 0.43)); c.addLine(to: CGPoint(x: ctr.x + CGFloat(s) * u * 0.62, y: ctr.y - u * 0.55)) }
        c.strokePath()
    case "orbit":
        circle(c, ctr, u * 0.3, hex(fg))
        c.saveGState(); c.translateBy(x: ctr.x, y: ctr.y); c.rotate(by: -0.4); c.setLineWidth(u * 0.07)
        c.strokeEllipse(in: CGRect(x: -u * 0.62, y: -u * 0.16, width: u * 1.24, height: u * 0.32)); c.restoreGState()
        circle(c, CGPoint(x: ctr.x + u * 0.52, y: ctr.y - u * 0.5), u * 0.08, hex(fg))
    case "compass":
        c.setLineWidth(u * 0.07); c.strokeEllipse(in: CGRect(x: ctr.x - u * 0.6, y: ctr.y - u * 0.6, width: u * 1.2, height: u * 1.2))
        let p = CGMutablePath(); p.move(to: CGPoint(x: ctr.x, y: ctr.y - u * 0.48)); p.addLine(to: CGPoint(x: ctr.x + u * 0.14, y: ctr.y))
        p.addLine(to: CGPoint(x: ctr.x, y: ctr.y + u * 0.48)); p.addLine(to: CGPoint(x: ctr.x - u * 0.14, y: ctr.y)); p.closeSubpath()
        c.addPath(p); c.fillPath()
    default: break
    }
}

func icon(_ c: CGContext, _ w: CGFloat, _ h: CGFloat, _ spec: [String: Any]) {
    vgrad(c, CGRect(x: 0, y: 0, width: w, height: h), [spec["bg"] as! String, spec["bg2"] as? String ?? spec["bg"] as! String])
    glyph(c, spec["glyph"] as! String, CGPoint(x: w / 2, y: h / 2), w * 0.5, spec["fg"] as? String ?? "#ffffff")
}

func cover(_ c: CGContext, _ w: CGFloat, _ h: CGFloat, _ spec: [String: Any], _ R: inout Rand) {
    vgrad(c, CGRect(x: 0, y: 0, width: w, height: h), [spec["bg"] as! String, spec["bg2"] as? String ?? spec["bg"] as! String])
    if spec["glyph"] as? String == "orbit" { for _ in 0..<90 { circle(c, CGPoint(x: R.r(0, Double(w)), y: R.r(0, Double(h))), CGFloat(R.r(0.8, 2.6)), hex("#ffffff", CGFloat(R.r(0.2, 0.8)))) } }
    else { for i in 0..<8 { c.setStrokeColor(hex("#ffffff", 0.08)); c.setLineWidth(w * 0.012)
        c.strokeEllipse(in: CGRect(x: w * 0.5 - CGFloat(i) * w * 0.09, y: h * 0.38 - CGFloat(i) * w * 0.09, width: CGFloat(i) * w * 0.18, height: CGFloat(i) * w * 0.18)) } }
    glyph(c, spec["glyph"] as! String, CGPoint(x: w / 2, y: h * 0.38), w * 0.34, spec["fg"] as? String ?? "#ffffff")
    let title = (spec["title"] as! String).uppercased()
    text(c, title, CGRect(x: w * 0.04, y: h * 0.66, width: w * 0.92, height: h * 0.2), size: w * (title.count > 12 ? 0.078 : 0.105), weight: .heavy, color: spec["fg"] as? String ?? "#ffffff", kern: w * 0.006)
    if let sub = spec["sub"] as? String { text(c, sub, CGRect(x: w * 0.06, y: h * 0.81, width: w * 0.88, height: h * 0.1), size: w * 0.045, weight: .semibold, color: spec["fg"] as? String ?? "#ffffff", kern: w * 0.01) }
}

// MARK: main

let args = CommandLine.arguments
if args.count >= 4 && args[1] == "art" {
    let specs = try! JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: args[2]))) as! [[String: Any]]
    for (i, s) in specs.enumerated() {
        let w = s["w"] as! Int, h = s["h"] as! Int, c = canvas(w, h), W = CGFloat(w), H = CGFloat(h)
        var R = Rand(s: UInt64(1000 + i * 7919))
        switch s["kind"] as! String {
        case "shore": shore(c, W, H, &R)
        case "clouds": clouds(c, W, H, &R)
        case "radio": radio(c, W, H, &R)
        case "circuit": circuit(c, W, H, &R)
        case "soup": soup(c, W, H, &R)
        case "nightsky": nightsky(c, W, H, &R)
        case "orchard": orchard(c, W, H, &R)
        case "icon": icon(c, W, H, s)
        case "cover": cover(c, W, H, s, &R)
        default: fatalError("unknown kind")
        }
        save(c, args[3] + "/" + (s["file"] as! String))
    }
} else if args.count >= 4 && args[1] == "sheet" {
    let files = Array(args[3...]), cols = min(4, files.count), rows = (files.count + cols - 1) / cols
    let tw: CGFloat = 330, pad: CGFloat = 28, label: CGFloat = 34
    let first = NSImage(contentsOfFile: files[0])!.representations[0]
    let th = tw * CGFloat(first.pixelsHigh) / CGFloat(first.pixelsWide)
    let W = Int(pad + CGFloat(cols) * (tw + pad)), H = Int(pad + CGFloat(rows) * (th + label + pad))
    let c = canvas(W, H)
    c.setFillColor(hex("#ececef")); c.fill(CGRect(x: 0, y: 0, width: W, height: H))
    for (i, f) in files.enumerated() {
        let x = pad + CGFloat(i % cols) * (tw + pad), y = pad + CGFloat(i / cols) * (th + label + pad)
        guard let img = NSImage(contentsOfFile: f)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { continue }
        c.saveGState(); c.translateBy(x: x, y: y + th); c.scaleBy(x: 1, y: -1) // CGImage draws bottom-up
        c.setShadow(offset: CGSize(width: 0, height: -3), blur: 10, color: hex("#000000", 0.25))
        c.draw(img, in: CGRect(x: 0, y: 0, width: tw, height: th)); c.restoreGState()
        text(c, ((f as NSString).lastPathComponent as NSString).deletingPathExtension, CGRect(x: x, y: y + th + 8, width: tw, height: label),
             size: 15, weight: .medium, color: "#333333")
    }
    save(c, args[2])
} else {
    FileHandle.standardError.write("usage: store-art.swift art <spec.json> <out dir> | sheet <out.png> <png…>\n".data(using: .utf8)!)
    exit(2)
}
