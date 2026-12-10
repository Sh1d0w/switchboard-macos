// Renders Resources/AppIcon.icns: swiftc -O Tools/make-icon.swift -o /tmp/mi && /tmp/mi /tmp/AppIcon.iconset && iconutil -c icns /tmp/AppIcon.iconset -o Resources/AppIcon.icns
import AppKit
import CoreGraphics

func render(_ px: Int) -> Data {
    let s = CGFloat(px) / 1024
    let cs = CGColorSpace(name: CGColorSpace.displayP3)!
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: s, y: s)
    // Apple's macOS grid: a 824 pt body centred on the 1024 canvas, corner ≈ 185
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let path = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: CGColor(gray: 0, alpha: 0.35))
    ctx.addPath(path); ctx.setFillColor(CGColor(red: 0.48, green: 0.64, blue: 0.97, alpha: 1)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(path); ctx.clip()
    let grad = CGGradient(colorsSpace: cs, colors: [
        CGColor(red: 0.56, green: 0.71, blue: 1.0, alpha: 1),
        CGColor(red: 0.35, green: 0.50, blue: 0.93, alpha: 1)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    // a soft top sheen
    let sheen = CGGradient(colorsSpace: cs, colors: [CGColor(gray: 1, alpha: 0.22), CGColor(gray: 1, alpha: 0)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(sheen, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 560), options: [])
    ctx.restoreGState()
    // the two arrows of the desktop icon (64-unit viewBox → body), y flipped
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: 100 + x / 64 * 824, y: 924 - y / 64 * 824) }
    let arrows = CGMutablePath()
    arrows.move(to: p(16, 24)); arrows.addLine(to: p(44, 24)); arrows.addLine(to: p(38, 18))
    arrows.move(to: p(48, 40)); arrows.addLine(to: p(20, 40)); arrows.addLine(to: p(26, 46))
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 12, color: CGColor(gray: 0, alpha: 0.25))
    ctx.addPath(arrows)
    ctx.setLineWidth(5 / 64 * 824); ctx.setLineCap(.round); ctx.setLineJoin(.round)
    ctx.setStrokeColor(CGColor(red: 0.075, green: 0.08, blue: 0.11, alpha: 1)); ctx.strokePath()
    ctx.restoreGState()
    let img = ctx.makeImage()!
    return NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])!
}

let out = CommandLine.arguments[1]
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256),
                   ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! render(px).write(to: URL(fileURLWithPath: "\(out)/icon_\(name).png"))
}
