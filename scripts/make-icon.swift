// Draws the app icon (two calendar pages with sync arrows) and writes an .iconset.
// Compiled and run by scripts/build-app.sh; no Xcode asset catalog needed.
import AppKit

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "build/AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

func draw(size: CGFloat) -> NSImage {
    let image = NSImage(size: NSSize(width: size, height: size))
    image.lockFocus()
    guard let ctx = NSGraphicsContext.current?.cgContext else { return image }
    let s = size
    let inset = s * 0.08
    let rect = CGRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let radius = s * 0.2

    // Background: rounded square with a blue→teal gradient.
    let bg = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
    let gradient = NSGradient(colors: [NSColor(calibratedRed: 0.13, green: 0.42, blue: 0.95, alpha: 1), NSColor(calibratedRed: 0.10, green: 0.72, blue: 0.70, alpha: 1)])!
    gradient.draw(in: bg, angle: -60)

    // Two overlapping calendar pages.
    func page(_ r: CGRect, header: NSColor, alpha: CGFloat) {
        let p = NSBezierPath(roundedRect: r, xRadius: r.width * 0.12, yRadius: r.width * 0.12)
        NSColor.white.withAlphaComponent(alpha).setFill()
        p.fill()
        let h = CGRect(x: r.minX, y: r.maxY - r.height * 0.26, width: r.width, height: r.height * 0.26)
        let hp = NSBezierPath()
        hp.move(to: CGPoint(x: h.minX, y: h.minY))
        hp.line(to: CGPoint(x: h.maxX, y: h.minY))
        hp.line(to: CGPoint(x: h.maxX, y: h.maxY - r.width * 0.12))
        hp.appendArc(withCenter: CGPoint(x: h.maxX - r.width * 0.12, y: h.maxY - r.width * 0.12), radius: r.width * 0.12, startAngle: 0, endAngle: 90)
        hp.line(to: CGPoint(x: h.minX + r.width * 0.12, y: h.maxY))
        hp.appendArc(withCenter: CGPoint(x: h.minX + r.width * 0.12, y: h.maxY - r.width * 0.12), radius: r.width * 0.12, startAngle: 90, endAngle: 180)
        hp.close()
        header.withAlphaComponent(alpha).setFill()
        hp.fill()
        // grid dots
        NSColor(calibratedWhite: 0.55, alpha: alpha).setFill()
        let cols = 3, rows = 2
        let cell = r.width / CGFloat(cols + 1)
        for i in 0..<cols {
            for j in 0..<rows {
                let d = CGRect(x: r.minX + cell * CGFloat(i) + cell * 0.72, y: r.minY + r.height * 0.14 + CGFloat(j) * r.height * 0.22, width: r.width * 0.11, height: r.width * 0.11)
                NSBezierPath(ovalIn: d).fill()
            }
        }
    }
    let w = s * 0.42, hgt = s * 0.44
    page(CGRect(x: s * 0.14, y: s * 0.38, width: w, height: hgt), header: NSColor(calibratedRed: 0.0, green: 0.30, blue: 0.75, alpha: 1), alpha: 0.95)
    page(CGRect(x: s * 0.44, y: s * 0.18, width: w, height: hgt), header: NSColor(calibratedRed: 0.85, green: 0.25, blue: 0.20, alpha: 1), alpha: 0.95)

    // Sync arrows (circular arrows) in the bottom-left / top-right corners.
    ctx.setLineWidth(s * 0.055)
    ctx.setLineCap(.round)
    NSColor.white.setStroke()
    func arrow(center: CGPoint, radius: CGFloat, start: CGFloat, end: CGFloat) {
        let path = NSBezierPath()
        path.appendArc(withCenter: center, radius: radius, startAngle: start, endAngle: end, clockwise: false)
        path.lineWidth = s * 0.055
        path.lineCapStyle = .round
        path.stroke()
        // arrow head at the end angle
        let endRad = end * .pi / 180
        let tip = CGPoint(x: center.x + radius * cos(endRad), y: center.y + radius * sin(endRad))
        let tangent = CGPoint(x: -sin(endRad), y: cos(endRad))
        let head = NSBezierPath()
        let len = s * 0.11
        head.move(to: CGPoint(x: tip.x - tangent.x * len * 0.2 + tangent.y * len * 0.6, y: tip.y - tangent.y * len * 0.2 - tangent.x * len * 0.6))
        head.line(to: CGPoint(x: tip.x + tangent.x * len * 0.5, y: tip.y + tangent.y * len * 0.5))
        head.line(to: CGPoint(x: tip.x - tangent.x * len * 0.2 - tangent.y * len * 0.6, y: tip.y - tangent.y * len * 0.2 + tangent.x * len * 0.6))
        head.lineWidth = s * 0.055
        head.lineCapStyle = .round
        head.lineJoinStyle = .round
        head.stroke()
    }
    arrow(center: CGPoint(x: s * 0.5, y: s * 0.5), radius: s * 0.36, start: 200, end: 250)
    arrow(center: CGPoint(x: s * 0.5, y: s * 0.5), radius: s * 0.36, start: 20, end: 70)

    image.unlockFocus()
    return image
}

func write(_ image: NSImage, pixels: Int, name: String) {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: pixels, height: pixels)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels), from: .zero, operation: .copy, fraction: 1)
    NSGraphicsContext.restoreGraphicsState()
    let data = rep.representation(using: .png, properties: [:])!
    try! data.write(to: URL(fileURLWithPath: "\(outDir)/\(name).png"))
}

for (points, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let pixels = points * scale
    let img = draw(size: CGFloat(pixels))
    write(img, pixels: pixels, name: scale == 1 ? "icon_\(points)x\(points)" : "icon_\(points)x\(points)@2x")
}
print("icon set written to \(outDir)")
