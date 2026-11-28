import AppKit
let dir = CommandLine.arguments[1]
let W = 2560.0, H = 1280.0
let img = NSImage(size: NSSize(width: W, height: H))
img.lockFocus()
NSGradient(starting: NSColor(calibratedRed: 0.10, green: 0.12, blue: 0.18, alpha: 1),
           ending: NSColor(calibratedRed: 0.16, green: 0.25, blue: 0.40, alpha: 1))!.draw(in: NSRect(x: 0, y: 0, width: W, height: H), angle: 35)
func draw(_ name: String, _ r: NSRect) {
    let i = NSImage(contentsOfFile: "\(dir)/assets/\(name)")!
    NSGraphicsContext.saveGraphicsState()
    let s = NSShadow(); s.shadowBlurRadius = 60; s.shadowOffset = NSSize(width: 0, height: -20)
    s.shadowColor = NSColor.black.withAlphaComponent(0.55); s.set()
    let p = NSBezierPath(roundedRect: r, xRadius: 22, yRadius: 22)
    NSColor.black.setFill(); p.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGraphicsContext.saveGraphicsState()
    p.addClip(); i.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1)
    NSGraphicsContext.restoreGraphicsState()
}
// icon + title
let icon = NSImage(contentsOfFile: "\(dir)/Icon/icon_1024.png")!
icon.draw(in: NSRect(x: 150, y: 760, width: 300, height: 300))
let t: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 110, weight: .bold), .foregroundColor: NSColor.white]
"SC101 Manager".draw(at: NSPoint(x: 150, y: 560), withAttributes: t)
let st: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 52, weight: .medium), .foregroundColor: NSColor(white: 0.85, alpha: 1)]
"Netgear SC101 volumes in Finder".draw(at: NSPoint(x: 150, y: 470), withAttributes: st)
"on modern macOS, no kernel extension.".draw(at: NSPoint(x: 150, y: 400), withAttributes: st)
draw("main-window.png", NSRect(x: 1420, y: 250, width: 790, height: 783))
img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(dir)/assets/hero.png"))
