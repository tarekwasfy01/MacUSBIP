import AppKit

let side = 1024
let image = NSImage(size: NSSize(width: side, height: side))
image.lockFocus()
let bounds = NSRect(x: 0, y: 0, width: side, height: side)
let background = NSBezierPath(roundedRect: bounds.insetBy(dx: 20, dy: 20), xRadius: 220, yRadius: 220)
NSColor(calibratedRed: 0.035, green: 0.075, blue: 0.16, alpha: 1).setFill()
background.fill()

let blue = NSColor(calibratedRed: 0.14, green: 0.66, blue: 0.98, alpha: 1)
let aqua = NSColor(calibratedRed: 0.28, green: 0.92, blue: 0.83, alpha: 1)
let line = NSBezierPath()
line.lineWidth = 42
line.lineCapStyle = .round
line.lineJoinStyle = .round
line.move(to: NSPoint(x: 280, y: 512))
line.line(to: NSPoint(x: 744, y: 512))
line.move(to: NSPoint(x: 512, y: 512))
line.line(to: NSPoint(x: 512, y: 742))
line.move(to: NSPoint(x: 512, y: 512))
line.line(to: NSPoint(x: 512, y: 282))
blue.setStroke()
line.stroke()

func node(_ center: NSPoint, radius: CGFloat, color: NSColor) {
    let path = NSBezierPath(ovalIn: NSRect(x: center.x-radius, y: center.y-radius, width: radius*2, height: radius*2))
    color.setFill()
    path.fill()
}
node(NSPoint(x: 280, y: 512), radius: 86, color: aqua)
node(NSPoint(x: 744, y: 512), radius: 86, color: aqua)
node(NSPoint(x: 512, y: 742), radius: 86, color: blue)
node(NSPoint(x: 512, y: 282), radius: 86, color: blue)

let arrow = NSBezierPath()
arrow.move(to: NSPoint(x: 512, y: 860))
arrow.line(to: NSPoint(x: 462, y: 790))
arrow.line(to: NSPoint(x: 562, y: 790))
arrow.close()
blue.setFill()
arrow.fill()
image.unlockFocus()

guard let tiff = image.tiffRepresentation,
      let bitmap = NSBitmapImageRep(data: tiff),
      let png = bitmap.representation(using: .png, properties: [:]) else {
    fatalError("Could not render app icon")
}
try png.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
