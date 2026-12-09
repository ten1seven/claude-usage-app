// Renders docs/img/og.png, the 1200×630 social preview, from docs/img/popup.jpg.
// Usage: swift scripts/render-og.swift
import AppKit

let W: CGFloat = 1200, H: CGFloat = 630
let image = NSImage(size: NSSize(width: W, height: H))
image.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext

// Warm dark background with a clay glow top right.
NSColor(red: 0.051, green: 0.039, blue: 0.031, alpha: 1).setFill()
NSRect(x: 0, y: 0, width: W, height: H).fill()
let glow = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                      colors: [NSColor(red: 0.85, green: 0.47, blue: 0.34, alpha: 0.42).cgColor, NSColor.clear.cgColor] as CFArray,
                      locations: [0, 1])!
ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 980, y: 640), startRadius: 0, endCenter: CGPoint(x: 980, y: 640), endRadius: 700, options: [])

// Clawd, content pose, from the app's grid.
let clay = NSColor(red: 0.851, green: 0.467, blue: 0.341, alpha: 1)
let px: CGFloat = 9, ox: CGFloat = 72, top: CGFloat = H - 70
var body = Set<[Int]>()
for x in 2...14 { for y in 0...7 { body.insert([x, y]) } }
for x in [2, 4, 12, 14] { for y in 8...9 { body.insert([x, y]) } }
for x in 0...1 { for y in 4...5 { body.insert([x, y]); body.insert([x + 15, y]) } }
for y in 2...3 { body.remove([4, y]); body.remove([12, y]) }
clay.setFill()
for p in body { NSRect(x: ox + CGFloat(p[0]) * px, y: top - CGFloat(p[1] + 1) * px, width: px, height: px).fill() }

/// Draws text whose top edge sits at `top` (measured from the bottom, as AppKit does).
func text(_ s: String, _ size: CGFloat, _ weight: NSFont.Weight, _ color: NSColor, _ x: CGFloat, _ top: CGFloat, width: CGFloat = 640) {
    let font = NSFont.systemFont(ofSize: size, weight: weight)
    let rounded = font.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? font
    let style = NSMutableParagraphStyle(); style.lineHeightMultiple = 0.92
    let string = NSAttributedString(string: s, attributes: [.font: rounded, .foregroundColor: color, .paragraphStyle: style, .kern: -size * 0.02])
    let height = ceil(string.boundingRect(with: NSSize(width: width, height: 1000), options: .usesLineFragmentOrigin).height)
    string.draw(in: NSRect(x: x, y: top - height, width: width, height: height))
}
let ink = NSColor(red: 0.96, green: 0.93, blue: 0.90, alpha: 1)
let muted = NSColor(red: 0.69, green: 0.64, blue: 0.59, alpha: 1)
text("Claude Usage", 32, .semibold, ink, 72 + 17 * px + 26, H - 96)
text("Know your limits\nbefore you hit them.", 66, .heavy, ink, 68, H - 200, width: 740)

// The popup, tilted slightly, fading at the bottom.
if let popup = NSImage(contentsOfFile: "docs/img/popup.jpg") {
    let w: CGFloat = 380, h = w * popup.size.height / popup.size.width
    ctx.saveGState()
    ctx.translateBy(x: 800, y: H - 40)
    let rect = NSRect(x: 0, y: -h, width: w, height: h)
    let path = NSBezierPath(roundedRect: rect, xRadius: 18, yRadius: 18)
    ctx.setShadow(offset: CGSize(width: 0, height: -20), blur: 60, color: NSColor.black.withAlphaComponent(0.8).cgColor)
    NSColor.black.setFill(); path.fill()
    ctx.setShadow(offset: .zero, blur: 0)
    path.addClip()
    popup.draw(in: rect)
    ctx.restoreGState()
}
// Fade the bottom edge into the background.
let fade = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                      colors: [NSColor(red: 0.051, green: 0.039, blue: 0.031, alpha: 1).cgColor, NSColor(red: 0.051, green: 0.039, blue: 0.031, alpha: 0).cgColor] as CFArray,
                      locations: [0, 1])!
ctx.drawLinearGradient(fade, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: 170), options: [])
text("Session and weekly limits, pace, history and\nlive Claude Code sessions, in your Mac's menu bar.", 25, .regular, muted, 72, H - 395)
text("Free · macOS 14+ · Unofficial, not affiliated with Anthropic", 18, .medium, NSColor(red: 0.46, green: 0.41, blue: 0.36, alpha: 1), 72, 78)

image.unlockFocus()
let rep = NSBitmapImageRep(data: image.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "docs/img/og.png"))
print("wrote docs/img/og.png \(rep.pixelsWide)x\(rep.pixelsHigh)")
