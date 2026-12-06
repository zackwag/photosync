// Draws PhotoSync's app icon: a framed landscape photo inside a pair of sync
// arrows, on the macOS icon grid (an 824 pt rounded square in a 1024 pt
// canvas). Writes a 1024x1024 PNG to the path given as the only argument.
// Same layout as ReminderSync's icon, in warm colors so the two tell apart.
//
// Usage: swift packaging/make-icon.swift /tmp/icon.png
// scripts/make-icon.sh turns the PNG into packaging/AppIcon.icns.

import AppKit

let size: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"

let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

func color(_ hex: Int, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(
        srgbRed: CGFloat((hex >> 16) & 0xff) / 255,
        green: CGFloat((hex >> 8) & 0xff) / 255,
        blue: CGFloat(hex & 0xff) / 255,
        alpha: alpha)
}

// Background: the standard rounded square, with a sunset gradient and a soft
// drop shadow.
let body = NSRect(x: 100, y: 100, width: 824, height: 824)
let squircle = NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185)
NSGraphicsContext.saveGraphicsState()
let shadow = NSShadow()
shadow.shadowColor = color(0x000000, 0.3)
shadow.shadowOffset = NSSize(width: 0, height: -10)
shadow.shadowBlurRadius = 20
shadow.set()
color(0xF2683C).setFill()
squircle.fill()
NSGraphicsContext.restoreGraphicsState()
NSGradient(starting: color(0xFFB347), ending: color(0xE8475F))!.draw(in: squircle, angle: -90)

// Sync arrows: two arcs around the centre, each ending in an arrowhead.
let centre = NSPoint(x: 512, y: 512)
let radius: CGFloat = 300
let arrowColor = color(0xFFF6EE)
func arc(from start: CGFloat, to end: CGFloat) {
    let path = NSBezierPath()
    // A square end runs into the arrowhead's base, and a dot rounds off the
    // tail.
    path.appendArc(withCenter: centre, radius: radius, startAngle: start, endAngle: end, clockwise: false)
    path.lineWidth = 46
    path.lineCapStyle = .butt
    arrowColor.setStroke()
    path.stroke()
    let s = start * .pi / 180
    let tail = NSPoint(x: centre.x + radius * cos(s), y: centre.y + radius * sin(s))
    arrowColor.setFill()
    NSBezierPath(ovalIn: NSRect(x: tail.x - 23, y: tail.y - 23, width: 46, height: 46)).fill()

    // Arrowhead at the end of the arc, pointing along it.
    let a = end * .pi / 180
    let tip = NSPoint(x: centre.x + radius * cos(a), y: centre.y + radius * sin(a))
    let along = NSPoint(x: -sin(a), y: cos(a))
    let out = NSPoint(x: cos(a), y: sin(a))
    let head = NSBezierPath()
    head.move(to: NSPoint(x: tip.x + along.x * 70, y: tip.y + along.y * 70))
    head.line(to: NSPoint(x: tip.x + out.x * 62 - along.x * 20, y: tip.y + out.y * 62 - along.y * 20))
    head.line(to: NSPoint(x: tip.x - out.x * 62 - along.x * 20, y: tip.y - out.y * 62 - along.y * 20))
    head.close()
    arrowColor.setFill()
    head.fill()
}
arc(from: 20, to: 150)
arc(from: 200, to: 330)

// Photo in the middle: a white mat around a landscape.
let mat = NSRect(x: 332, y: 377, width: 360, height: 270)
NSGraphicsContext.saveGraphicsState()
let matShadow = NSShadow()
matShadow.shadowColor = color(0x7A1F2B, 0.35)
matShadow.shadowOffset = NSSize(width: 0, height: -8)
matShadow.shadowBlurRadius = 18
matShadow.set()
color(0xFFFFFF).setFill()
NSBezierPath(roundedRect: mat, xRadius: 36, yRadius: 36).fill()
NSGraphicsContext.restoreGraphicsState()

let picture = mat.insetBy(dx: 26, dy: 26)
let pictureClip = NSBezierPath(roundedRect: picture, xRadius: 16, yRadius: 16)
NSGraphicsContext.saveGraphicsState()
pictureClip.addClip()
NSGradient(starting: color(0xBFE6FF), ending: color(0x5AB2F0))!.draw(in: picture, angle: -90)

// Sun, then two hills, the nearer one darker.
color(0xFFD23F).setFill()
NSBezierPath(ovalIn: NSRect(x: picture.maxX - 96, y: picture.maxY - 92, width: 58, height: 58)).fill()

let farHill = NSBezierPath()
farHill.move(to: NSPoint(x: picture.minX, y: picture.minY))
farHill.line(to: NSPoint(x: picture.minX, y: picture.minY + 70))
farHill.line(to: NSPoint(x: picture.minX + 110, y: picture.minY + 150))
farHill.line(to: NSPoint(x: picture.minX + 230, y: picture.minY + 60))
farHill.line(to: NSPoint(x: picture.minX + 230, y: picture.minY))
farHill.close()
color(0x5FBF6A).setFill()
farHill.fill()

let nearHill = NSBezierPath()
nearHill.move(to: NSPoint(x: picture.minX + 90, y: picture.minY))
nearHill.line(to: NSPoint(x: picture.minX + 210, y: picture.minY + 118))
nearHill.line(to: NSPoint(x: picture.maxX, y: picture.minY + 40))
nearHill.line(to: NSPoint(x: picture.maxX, y: picture.minY))
nearHill.close()
color(0x2E9447).setFill()
nearHill.fill()
NSGraphicsContext.restoreGraphicsState()

NSGraphicsContext.current = nil
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
