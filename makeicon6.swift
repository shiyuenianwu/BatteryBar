import AppKit
import Foundation

let size: CGFloat = 1024

let img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()

// 背景
let inset: CGFloat = 76
let bgRect = NSRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
let bg = NSBezierPath(roundedRect: bgRect, xRadius: 200, yRadius: 200)
NSGradient(starting: NSColor(calibratedRed: 0.38, green: 0.72, blue: 1.0, alpha: 1),
           ending: NSColor(calibratedRed: 0.04, green: 0.14, blue: 0.42, alpha: 1))?.draw(in: bg, angle: -90)

// 顶部柔光
NSGraphicsContext.saveGraphicsState()
bg.addClip()
NSGradient(starting: NSColor.white.withAlphaComponent(0.25), ending: NSColor.white.withAlphaComponent(0))?.draw(
    in: NSRect(x: bgRect.minX, y: bgRect.midY, width: bgRect.width, height: bgRect.height / 2), angle: -90)
NSGraphicsContext.restoreGraphicsState()

// 电池几何（略微缩小，留白更多）
let bw: CGFloat = 556, bh: CGFloat = 268
let bx = (size - bw) / 2 - 20
let by = (size - bh) / 2

// 投影
NSGraphicsContext.saveGraphicsState()
let shadow = NSShadow()
shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
shadow.shadowBlurRadius = 46
shadow.shadowOffset = NSSize(width: 0, height: -14)
shadow.set()

let bodyRect = NSRect(x: bx, y: by, width: bw, height: bh)
let shell = NSBezierPath(roundedRect: bodyRect, xRadius: 56, yRadius: 56)
shell.lineWidth = 32
NSColor.white.setStroke()
shell.stroke()

let cap = NSBezierPath(roundedRect: NSRect(x: bx + bw + 14, y: by + bh * 0.32, width: 48, height: bh * 0.36), xRadius: 22, yRadius: 22)
NSColor.white.setFill()
cap.fill()
NSGraphicsContext.restoreGraphicsState()

// 电量填充 70%
let pad: CGFloat = 30
let fillRect = NSRect(x: bx + pad, y: by + pad, width: (bw - pad * 2) * 0.70, height: bh - pad * 2)
let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: 32, yRadius: 32)
NSColor.white.setFill()
fillPath.fill()

NSGraphicsContext.saveGraphicsState()
fillPath.addClip()
NSGradient(starting: NSColor.white, ending: NSColor(calibratedWhite: 0.88, alpha: 1))?.draw(in: fillRect, angle: -90)
NSGraphicsContext.restoreGraphicsState()

img.unlockFocus()

if let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
   let png = rep.representation(using: .png, properties: [:]) {
    try? png.write(to: URL(fileURLWithPath: "/Users/lisan/.hermes/cache/scratch/BatteryBar/icon-v6.png"))
    print("done")
}
