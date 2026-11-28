// Draws the app icon: a stack of photo prints with a pick badge. Run: swift tools/icon.swift out.png
import AppKit
let size: CGFloat = 1024
let img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext
let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
NSGradient(colors: [NSColor(calibratedRed: 0.16, green: 0.15, blue: 0.19, alpha: 1),
                    NSColor(calibratedRed: 0.07, green: 0.07, blue: 0.09, alpha: 1)])!.draw(in: tile, angle: -90)
func card(_ angle: CGFloat, _ dx: CGFloat, _ dy: CGFloat, _ top: NSColor, _ bottom: NSColor) {
    ctx.saveGState()
    ctx.translateBy(x: 512 + dx, y: 500 + dy)
    ctx.rotate(by: angle * .pi / 180)
    let r = NSRect(x: -230, y: -175, width: 460, height: 350)
    let shadow = NSShadow(); shadow.shadowBlurRadius = 30; shadow.shadowOffset = NSSize(width: 0, height: -12)
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.55); shadow.set()
    NSColor(white: 0.96, alpha: 1).setFill()
    NSBezierPath(roundedRect: r, xRadius: 18, yRadius: 18).fill()
    NSShadow().set()
    let inner = NSBezierPath(roundedRect: r.insetBy(dx: 22, dy: 22), xRadius: 8, yRadius: 8)
    NSGradient(colors: [top, bottom])!.draw(in: inner, angle: -90)
    ctx.restoreGState()
}
card(-14, -40, -10, NSColor(calibratedRed: 0.55, green: 0.42, blue: 0.62, alpha: 1), NSColor(calibratedRed: 0.25, green: 0.18, blue: 0.35, alpha: 1))
card(8, 30, 10, NSColor(calibratedRed: 0.98, green: 0.72, blue: 0.45, alpha: 1), NSColor(calibratedRed: 0.80, green: 0.36, blue: 0.30, alpha: 1))
// Sun/bokeh on the front print
NSColor(calibratedRed: 1, green: 0.93, blue: 0.75, alpha: 0.9).setFill()
NSBezierPath(ovalIn: NSRect(x: 600, y: 520, width: 90, height: 90)).fill()
// Pick badge
let badge = NSRect(x: 640, y: 210, width: 230, height: 230)
let s2 = NSShadow(); s2.shadowBlurRadius = 24; s2.shadowColor = NSColor.black.withAlphaComponent(0.5); s2.set()
NSColor(calibratedRed: 0.20, green: 0.78, blue: 0.40, alpha: 1).setFill()
NSBezierPath(ovalIn: badge).fill()
NSShadow().set()
let check = NSBezierPath()
check.move(to: NSPoint(x: 695, y: 328)); check.line(to: NSPoint(x: 740, y: 280)); check.line(to: NSPoint(x: 820, y: 375))
check.lineWidth = 30; check.lineCapStyle = .round; check.lineJoinStyle = .round
NSColor.white.setStroke(); check.stroke()
img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
