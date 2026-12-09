import AppKit

// Renders the app icon at 1024x1024 following the macOS icon grid:
// an 824pt rounded square centered on the canvas, with a soft shadow.
let canvas: CGFloat = 1024
let out = CommandLine.arguments[1]

guard let ctx = CGContext(data: nil, width: Int(canvas), height: Int(canvas), bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
    fatalError("no context")
}
ctx.setAllowsAntialiasing(true)
ctx.interpolationQuality = .high

let tile: CGFloat = 824
let origin = (canvas - tile) / 2
let tileRect = CGRect(x: origin, y: origin, width: tile, height: tile)
let radius = tile * 0.2237
let tilePath = CGPath(roundedRect: tileRect, cornerWidth: radius, cornerHeight: radius, transform: nil)

// Shadow
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 40, color: CGColor(gray: 0, alpha: 0.45))
ctx.addPath(tilePath)
ctx.setFillColor(CGColor(gray: 0.05, alpha: 1))
ctx.fillPath()
ctx.restoreGState()

// Background gradient (deep charcoal to near-black)
ctx.saveGState()
ctx.addPath(tilePath)
ctx.clip()
let colors = [CGColor(red: 0.16, green: 0.16, blue: 0.18, alpha: 1), CGColor(red: 0.02, green: 0.02, blue: 0.03, alpha: 1)] as CFArray
let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: colors, locations: [0, 1])!
ctx.drawLinearGradient(gradient, start: CGPoint(x: canvas / 2, y: tileRect.maxY), end: CGPoint(x: canvas / 2, y: tileRect.minY), options: [])

// Soft terracotta glow in the upper right, echoing the menu
let glow = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                      colors: [CGColor(red: 0.85, green: 0.47, blue: 0.34, alpha: 0.30), CGColor(red: 0.85, green: 0.47, blue: 0.34, alpha: 0)] as CFArray,
                      locations: [0, 1])!
ctx.drawRadialGradient(glow, startCenter: CGPoint(x: tileRect.maxX - 120, y: tileRect.maxY - 120), startRadius: 0,
                       endCenter: CGPoint(x: tileRect.maxX - 120, y: tileRect.maxY - 120), endRadius: 620, options: [])

// Inner highlight edge
ctx.addPath(CGPath(roundedRect: tileRect.insetBy(dx: 3, dy: 3), cornerWidth: radius - 3, cornerHeight: radius - 3, transform: nil))
ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.07))
ctx.setLineWidth(6)
ctx.strokePath()
ctx.restoreGState()

// Clawd, the Claude Code character, from the same pixel layout as the menu bar: 13x8 body, eyes 1x2,
// arms out on the chest row, four legs. Rows are counted down from the top.
let unit: CGFloat = 34
var body = Set<[Int]>()
for y in 0...7 { for x in 2...14 { body.insert([x, y]) } }
for x in [2, 4, 12, 14] { for y in 8...9 { body.insert([x, y]) } }
for x in [0, 1, 15, 16] { for y in 4...5 { body.insert([x, y]) } }
let eyes: Set<[Int]> = [[4, 2], [4, 3], [12, 2], [12, 3]]
body.subtract(eyes)

let clawdWidth = 17 * unit
let clawdHeight = 10 * unit
let clawdOrigin = CGPoint(x: (canvas - clawdWidth) / 2, y: canvas / 2 - clawdHeight / 2 + 95)
func pixelRect(_ x: Int, _ y: Int) -> CGRect {
    CGRect(x: clawdOrigin.x + CGFloat(x) * unit, y: clawdOrigin.y + clawdHeight - CGFloat(y + 1) * unit, width: unit, height: unit)
}

// Soft shadow under his feet.
ctx.saveGState()
let shadow = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                        colors: [CGColor(gray: 0, alpha: 0.45), CGColor(gray: 0, alpha: 0)] as CFArray, locations: [0, 1])!
ctx.translateBy(x: canvas / 2, y: clawdOrigin.y - 6)
ctx.scaleBy(x: 1, y: 0.16)
ctx.drawRadialGradient(shadow, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: clawdWidth * 0.5, options: [])
ctx.restoreGState()

// Body: terracotta, a lighter top row and a darker bottom row for a little depth.
let main = CGColor(red: 0.85, green: 0.47, blue: 0.34, alpha: 1)
let light = CGColor(red: 0.95, green: 0.60, blue: 0.47, alpha: 1)
let dark = CGColor(red: 0.70, green: 0.36, blue: 0.25, alpha: 1)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 30, color: CGColor(red: 0.85, green: 0.47, blue: 0.34, alpha: 0.35))
// One layer, so the glow is cast by the whole silhouette instead of once per pixel (which leaves seams).
ctx.beginTransparencyLayer(auxiliaryInfo: nil)
for pixel in body {
    let (x, y) = (pixel[0], pixel[1])
    let color: CGColor
    if y == 0 { color = light } else if y >= 7 { color = dark } else { color = main }
    ctx.setFillColor(color)
    ctx.fill(pixelRect(x, y))
}
ctx.endTransparencyLayer()
ctx.restoreGState()
// A highlight along the top edge of the head.
ctx.setFillColor(CGColor(gray: 1, alpha: 0.18))
ctx.fill(CGRect(x: pixelRect(2, 0).minX, y: pixelRect(2, 0).maxY - unit * 0.18, width: 13 * unit, height: unit * 0.18))
// Eyes: near-black.
ctx.setFillColor(CGColor(red: 0.06, green: 0.05, blue: 0.05, alpha: 1))
for pixel in eyes { ctx.fill(pixelRect(pixel[0], pixel[1])) }

let glyphOrigin = CGPoint(x: 0, y: clawdOrigin.y + 10)

// Usage bar beneath the glyph: translucent track, terracotta fill
let barWidth: CGFloat = 430
let barHeight: CGFloat = 54
let barRect = CGRect(x: (canvas - barWidth) / 2, y: glyphOrigin.y - 150, width: barWidth, height: barHeight)
ctx.addPath(CGPath(roundedRect: barRect, cornerWidth: barHeight / 2, cornerHeight: barHeight / 2, transform: nil))
ctx.setFillColor(CGColor(gray: 1, alpha: 0.16))
ctx.fillPath()
let fillRect = CGRect(x: barRect.minX, y: barRect.minY, width: barWidth * 0.62, height: barHeight)
ctx.addPath(CGPath(roundedRect: fillRect, cornerWidth: barHeight / 2, cornerHeight: barHeight / 2, transform: nil))
ctx.setFillColor(CGColor(red: 0.96, green: 0.72, blue: 0.60, alpha: 1))
ctx.fillPath()

let image = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: image)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
