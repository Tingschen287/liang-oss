import AppKit

// Draws Liang's logo from Sources/LiangUI/Mark/MarkGeometry.swift, built by
// scripts/make-icon.sh:
//   make-icon iconset <dir>   the app icon's .iconset, for iconutil
//   make-icon export <dir>    the final logo in SVG, PDF and PNG
// The icon is white 量 filled to seven tenths on a clay squircle, its body on
// Apple's 1024 grid (824 square, 100 in). The mark is 量 alone, solid.

let mode = CommandLine.arguments[1]
let out = URL(fileURLWithPath: CommandLine.arguments[2])
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

let clayTop: UInt32 = 0xE9956F, clayBottom: UInt32 = 0xC2553A
let iconLevel = 0.7, iconFaint: CGFloat = 0.38
let markWeight: CGFloat = 6.2 // as LiangMark draws it

/// The squircle on a 100 grid, y down: 80 square, 10 in.
func squircle(_ k: CGFloat) -> CGPath {
    let path = CGMutablePath()
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * k, y: y * k) }
    path.move(to: p(10, 28))
    path.addCurve(to: p(28, 10), control1: p(10, 14), control2: p(14, 10))
    path.addLine(to: p(72, 10))
    path.addCurve(to: p(90, 28), control1: p(86, 10), control2: p(90, 14))
    path.addLine(to: p(90, 72))
    path.addCurve(to: p(72, 90), control1: p(90, 86), control2: p(86, 90))
    path.addLine(to: p(28, 90))
    path.addCurve(to: p(10, 72), control1: p(14, 90), control2: p(10, 86))
    path.closeSubpath()
    return path
}

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

let space = CGColorSpace(name: CGColorSpace.sRGB)!

/// The icon's pen: small sizes get a heavier one so the strokes stay a pixel wide.
func iconPen(_ side: CGFloat) -> (scale: CGFloat, weight: CGFloat) {
    side <= 32 ? (0.84, 7.6) : (0.78, 6)
}

/// Draws the app icon into `ctx`, already flipped to y down, `side` square.
func drawIcon(_ ctx: CGContext, side: CGFloat) {
    let k = side / 100
    let body = squircle(k)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -1 * k), blur: 2 * k, color: color(0x000000, 0.3))
    ctx.addPath(body)
    ctx.setFillColor(color(clayBottom))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(body)
    ctx.clip()
    let clay = CGGradient(colorsSpace: space, colors: [color(clayTop), color(clayBottom)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(clay, start: CGPoint(x: 0, y: 10 * k), end: CGPoint(x: 0, y: 90 * k), options: [])
    let sheen = CGGradient(colorsSpace: space, colors: [color(0xFFFFFF, 0.22), color(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(sheen, start: CGPoint(x: 0, y: 10 * k), end: CGPoint(x: 0, y: 50 * k), options: [])

    let (scale, weight) = iconPen(side)
    let mark = MarkGeometry.path(side: side, scale: scale)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.setLineWidth(MarkGeometry.lineWidth(side: side, scale: scale, weight: weight))
    ctx.addPath(mark)
    ctx.setStrokeColor(color(0xFFFFFF, iconFaint))
    ctx.strokePath()
    let line = MarkGeometry.waterline(level: iconLevel, side: side, scale: scale)
    ctx.clip(to: CGRect(x: 0, y: line, width: side, height: side - line))
    ctx.addPath(mark)
    ctx.setStrokeColor(color(0xFFFFFF))
    ctx.strokePath()
    ctx.restoreGState()

    ctx.addPath(body)
    ctx.setStrokeColor(color(0x141413, 0.1))
    ctx.setLineWidth(0.5 * k)
    ctx.strokePath()
}

/// Draws the solid mark into `ctx`, already flipped to y down, filling `rect`.
func drawMark(_ ctx: CGContext, in rect: CGRect, ink: CGColor) {
    let mark = MarkGeometry.fitted(into: rect, weight: markWeight)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.setLineWidth(mark.lineWidth)
    ctx.addPath(mark.path)
    ctx.setStrokeColor(ink)
    ctx.strokePath()
}

func png(width: Int, height: Int, _ draw: (CGContext) -> Void) -> Data {
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.translateBy(x: 0, y: CGFloat(height))
    ctx.scaleBy(x: 1, y: -1) // y down, as the mark is drawn
    draw(ctx)
    return NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
}

func pdf(to url: URL, width: CGFloat, height: CGFloat, _ draw: (CGContext) -> Void) {
    var box = CGRect(x: 0, y: 0, width: width, height: height)
    let ctx = CGContext(url as CFURL, mediaBox: &box, nil)!
    ctx.beginPDFPage(nil)
    ctx.translateBy(x: 0, y: height)
    ctx.scaleBy(x: 1, y: -1)
    draw(ctx)
    ctx.endPDFPage()
    ctx.closePDF()
}

/// A path as SVG path data.
func svgData(_ path: CGPath) -> String {
    var d: [String] = []
    let f = { (p: CGPoint) in String(format: "%.2f %.2f", p.x, p.y) }
    path.applyWithBlock { element in
        let e = element.pointee, p = e.points
        switch e.type {
        case .moveToPoint: d.append("M\(f(p[0]))")
        case .addLineToPoint: d.append("L\(f(p[0]))")
        case .addQuadCurveToPoint: d.append("Q\(f(p[0])) \(f(p[1]))")
        case .addCurveToPoint: d.append("C\(f(p[0])) \(f(p[1])) \(f(p[2]))")
        case .closeSubpath: d.append("Z")
        @unknown default: break
        }
    }
    return d.joined(separator: " ")
}

func iconSVG() -> String {
    let side: CGFloat = 1024, (scale, weight) = iconPen(side)
    let mark = svgData(MarkGeometry.path(side: side, scale: scale))
    let width = String(format: "%.2f", MarkGeometry.lineWidth(side: side, scale: scale, weight: weight))
    let line = MarkGeometry.waterline(level: iconLevel, side: side, scale: scale)
    let body = svgData(squircle(side / 100))
    let pen = "fill=\"none\" stroke=\"#FFFFFF\" stroke-width=\"\(width)\" stroke-linecap=\"round\" stroke-linejoin=\"round\""
    return """
    <svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">
      <defs>
        <linearGradient id="clay" x1="0" y1="102.4" x2="0" y2="921.6" gradientUnits="userSpaceOnUse">
          <stop offset="0" stop-color="#E9956F"/><stop offset="1" stop-color="#C2553A"/>
        </linearGradient>
        <linearGradient id="sheen" x1="0" y1="102.4" x2="0" y2="512" gradientUnits="userSpaceOnUse">
          <stop offset="0" stop-color="#FFFFFF" stop-opacity="0.22"/><stop offset="1" stop-color="#FFFFFF" stop-opacity="0"/>
        </linearGradient>
        <clipPath id="water"><rect x="0" y="\(String(format: "%.2f", line))" width="1024" height="1024"/></clipPath>
      </defs>
      <path d="\(body)" fill="url(#clay)"/>
      <path d="\(body)" fill="url(#sheen)"/>
      <path d="\(mark)" \(pen) stroke-opacity="\(iconFaint)"/>
      <path d="\(mark)" \(pen) clip-path="url(#water)"/>
      <path d="\(body)" fill="none" stroke="#141413" stroke-opacity="0.1" stroke-width="5.12"/>
    </svg>

    """
}

func markSVG(ink: String) -> String {
    let height: CGFloat = 512, width = (height * markAspect).rounded()
    let mark = MarkGeometry.fitted(into: CGRect(x: 0, y: 0, width: width, height: height), weight: markWeight)
    return """
    <svg xmlns="http://www.w3.org/2000/svg" width="\(Int(width))" height="\(Int(height))" viewBox="0 0 \(Int(width)) \(Int(height))">
      <path d="\(svgData(mark.path))" fill="none" stroke="\(ink)" stroke-width="\(String(format: "%.2f", mark.lineWidth))" stroke-linecap="round" stroke-linejoin="round"/>
    </svg>

    """
}

let markAspect: CGFloat = {
    let ink = MarkGeometry.ink(weight: markWeight)
    return ink.width / ink.height
}()

switch mode {
case "iconset":
    for (points, name) in [(16, "16x16"), (32, "32x32"), (128, "128x128"), (256, "256x256"), (512, "512x512")] {
        for (px, suffix) in [(points, ""), (points * 2, "@2x")] {
            try png(width: px, height: px) { drawIcon($0, side: CGFloat(px)) }
                .write(to: out.appendingPathComponent("icon_\(name)\(suffix).png"))
        }
    }
case "export":
    try iconSVG().write(to: out.appendingPathComponent("liang-icon.svg"), atomically: true, encoding: .utf8)
    pdf(to: out.appendingPathComponent("liang-icon.pdf"), width: 1024, height: 1024) { drawIcon($0, side: 1024) }
    for px in [1024, 512, 256, 128, 64, 32, 16] {
        try png(width: px, height: px) { drawIcon($0, side: CGFloat(px)) }
            .write(to: out.appendingPathComponent("liang-icon-\(px).png"))
    }
    for (name, hex, ink) in [("black", "#141413", color(0x141413)), ("white", "#FFFFFF", color(0xFFFFFF)), ("clay", "#C96A4A", color(0xC96A4A))] {
        try markSVG(ink: hex).write(to: out.appendingPathComponent("liang-mark-\(name).svg"), atomically: true, encoding: .utf8)
        let h: CGFloat = 512, w = (h * markAspect).rounded()
        pdf(to: out.appendingPathComponent("liang-mark-\(name).pdf"), width: w, height: h) {
            drawMark($0, in: CGRect(x: 0, y: 0, width: w, height: h), ink: ink)
        }
        for px in [512, 128, 32] {
            let w = Int((CGFloat(px) * markAspect).rounded())
            try png(width: w, height: px) { drawMark($0, in: CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(px)), ink: ink) }
                .write(to: out.appendingPathComponent("liang-mark-\(name)-\(px).png"))
        }
    }
default:
    FileHandle.standardError.write(Data("usage: make-icon iconset|export <dir>\n".utf8))
    exit(2)
}
