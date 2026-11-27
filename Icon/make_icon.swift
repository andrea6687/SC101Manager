// Draws the SC101 Manager app icon (1024x1024 PNG). Usage: swift make_icon.swift out.png
import AppKit

let S: CGFloat = 1024
let img = NSImage(size: NSSize(width: S, height: S))
img.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext

// macOS icon grid: 824pt rounded square centred, with soft shadow.
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: NSColor.black.withAlphaComponent(0.35).cgColor)
ctx.addPath(tilePath); ctx.setFillColor(NSColor.black.cgColor); ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(tilePath); ctx.clip()
let bg = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [
    NSColor(srgbRed: 0.10, green: 0.42, blue: 0.95, alpha: 1).cgColor,
    NSColor(srgbRed: 0.05, green: 0.16, blue: 0.45, alpha: 1).cgColor] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

// Network waves above the drive.
let c = CGPoint(x: 512, y: 480)
ctx.setLineCap(.round)
for (i, r) in [CGFloat(150), 230, 310].enumerated() {
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.95 - CGFloat(i) * 0.25).cgColor)
    ctx.setLineWidth(46)
    ctx.addArc(center: c, radius: r, startAngle: .pi * 0.28, endAngle: .pi * 0.72, clockwise: false)
    ctx.strokePath()
}

// Drive body.
let body = CGRect(x: 232, y: 200, width: 560, height: 250)
let bodyPath = CGPath(roundedRect: body, cornerWidth: 60, cornerHeight: 60, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: NSColor.black.withAlphaComponent(0.4).cgColor)
ctx.addPath(bodyPath); ctx.setFillColor(NSColor.white.cgColor); ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(bodyPath); ctx.clip()
let metal = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [
    NSColor(white: 0.98, alpha: 1).cgColor, NSColor(white: 0.80, alpha: 1).cgColor] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(metal, start: CGPoint(x: 512, y: body.maxY), end: CGPoint(x: 512, y: body.minY), options: [])
ctx.restoreGState()

// Front panel: divider, vents, green activity light.
ctx.setFillColor(NSColor(white: 0.62, alpha: 1).cgColor)
ctx.fill(CGRect(x: body.minX + 40, y: body.midY - 3, width: body.width - 80, height: 6))
for i in 0..<5 {
    let x = body.minX + 70 + CGFloat(i) * 44
    ctx.addPath(CGPath(roundedRect: CGRect(x: x, y: body.minY + 45, width: 22, height: 60), cornerWidth: 11, cornerHeight: 11, transform: nil))
}
ctx.setFillColor(NSColor(white: 0.55, alpha: 1).cgColor); ctx.fillPath()
let led = CGRect(x: body.maxX - 120, y: body.minY + 55, width: 44, height: 44)
ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 26, color: NSColor(srgbRed: 0.2, green: 1, blue: 0.4, alpha: 1).cgColor)
ctx.setFillColor(NSColor(srgbRed: 0.18, green: 0.85, blue: 0.35, alpha: 1).cgColor)
ctx.fillEllipse(in: led)
ctx.restoreGState()
ctx.restoreGState()

img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
let png = rep.representation(using: .png, properties: [:])!
try! png.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
