import AppKit
import SwiftUI

/// Clawd, the Claude Code character, drawn from the same pixel layout the CLI uses: a 13×5 body with
/// two-pixel-tall eyes, stubby arms, and four legs. His pose says how things are going, and his body
/// doubles as a gauge, filling left to right with the limit the menu bar follows.
enum ClawdMood: String, CaseIterable {
    /// Plenty left.
    case content
    /// Past 60%: arms up, hard at work.
    case busy
    /// Past 90%: wide-eyed, arms up.
    case strained
    /// A limit is used up: asleep until it resets.
    case resting
    /// Claude is having an incident.
    case worried
    /// No fresh data (sign-in lapsed or the last refresh failed): faded, looking away.
    case away

    var label: String {
        switch self {
        case .content: return "Plenty left"
        case .busy: return "Past 60%"
        case .strained: return "Past 90%"
        case .resting: return "Limit reached"
        case .worried: return "Claude incident"
        case .away: return "No fresh data"
        }
    }
}

/// How the menu bar draws him.
enum ClawdStyle: String, CaseIterable, Identifiable {
    /// A template image: white on a dark menu bar, black on a light one, like the system icons. The default.
    case monochrome
    /// Claude's terracotta, whatever the menu bar looks like.
    case orange
    /// Green, orange or red by how much is used.
    case status

    var id: String { rawValue }
    var label: String {
        switch self {
        case .monochrome: return "White"
        case .orange: return "Claude orange"
        case .status: return "Status colors"
        }
    }
}

enum Clawd {
    static let orange = NSColor(red: 0.85, green: 0.47, blue: 0.34, alpha: 1)

    /// Grid size: 17 pixels wide (arms included), 6 tall: just his body and legs, so he sits centered in the menu bar. The "z" and "!" go beside him, within the same height.
    static let columns = 17
    static let rows = 6
    /// Extra columns to the right for the mood marks.
    static let markColumns = 6

    /// The body, arms and legs for a mood, as (x, y) pixels with y counted down from the top of the grid.
    static func pixels(for mood: ClawdMood) -> (body: Set<Pixel>, eyes: Set<Pixel>, marks: Set<Pixel>) {
        var body = Set<Pixel>()
        let top = 0
        // Body: 13 wide (x 2…14), rows 0…4 of the character.
        for y in 0..<5 { for x in 2...14 { body.insert(Pixel(x, top + y)) } }
        // Legs: four single pixels.
        for x in [2, 4, 12, 14] { body.insert(Pixel(x, top + 5)) }

        // Arms: out to the sides on the chest row, or raised.
        let armsUp = mood == .busy || mood == .strained
        if armsUp {
            // Raised: out from the shoulder, then up past the top of his head.
            for p in [Pixel(1, top + 2), Pixel(0, top + 1), Pixel(0, top), Pixel(15, top + 2), Pixel(16, top + 1), Pixel(16, top)] { body.insert(p) }
        } else {
            for x in [0, 1, 15, 16] { body.insert(Pixel(x, top + 3)) }
        }

        // Eyes are holes in the body.
        var eyes = Set<Pixel>()
        switch mood {
        case .content, .busy:
            eyes = [Pixel(5, top + 1), Pixel(5, top + 2), Pixel(11, top + 1), Pixel(11, top + 2)]
        case .strained:
            // Wide open: two pixels across.
            eyes = [Pixel(4, top + 1), Pixel(5, top + 1), Pixel(4, top + 2), Pixel(5, top + 2),
                    Pixel(11, top + 1), Pixel(12, top + 1), Pixel(11, top + 2), Pixel(12, top + 2)]
        case .resting:
            // Closed: just the lower lid line.
            eyes = [Pixel(5, top + 2), Pixel(11, top + 2)]
        case .worried:
            // Looking up and to the side, at the "!".
            eyes = [Pixel(6, top + 1), Pixel(12, top + 1)]
        case .away:
            eyes = [Pixel(4, top + 1), Pixel(4, top + 2), Pixel(10, top + 1), Pixel(10, top + 2)]
        }
        body.subtract(eyes)

        var marks = Set<Pixel>()
        switch mood {
        case .resting:
            // A small "z" above and to the right of his head, with a diagonal so it doesn't read as "I".
            for x in 18...21 { marks.insert(Pixel(x, 0)); marks.insert(Pixel(x, 3)) }
            marks.insert(Pixel(20, 1)); marks.insert(Pixel(19, 2))
        case .worried:
            // "!"
            for y in 0...3 { marks.insert(Pixel(19, y)) }
            marks.insert(Pixel(19, 5))
        default: break
        }
        return (body, eyes, marks)
    }

    struct Pixel: Hashable {
        var x: Int
        var y: Int
        init(_ x: Int, _ y: Int) { self.x = x; self.y = y }
    }

    /// Draws Clawd into a 2x bitmap.
    /// - Parameters:
    ///   - fill: 0…1 of his body to fill (left to right) at full strength; the rest is drawn faint. Nil fills him completely.
    ///   - color: nil draws a template image (black, for the menu bar to tint).
    ///   - pixel: points per grid pixel.
    static func image(mood: ClawdMood, fill: Double?, color: NSColor?, fillColor: NSColor? = nil, pixel: CGFloat = 2,
                      includeMarks: Bool = true) -> NSImage {
        let scale: CGFloat = 2
        let (body, _, marks) = pixels(for: mood)
        let width = CGFloat(columns + (includeMarks ? markColumns : 0)) * pixel
        let height = CGFloat(rows) * pixel
        guard let context = CGContext(data: nil, width: Int(width * scale), height: Int(height * scale),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return NSImage() }
        context.scaleBy(x: scale, y: scale)

        let base = color ?? .black
        let strong = (fillColor ?? base).cgColor
        let faint = base.withAlphaComponent((color == nil ? 0.32 : 0.3) * base.alphaComponent).cgColor
        let fadeAll = mood == .away
        let fillWidth = CGFloat(max(0, min(1, fill ?? 1))) * CGFloat(columns) * pixel

        func rect(_ p: Pixel) -> CGRect {
            // Grid y counts down from the top; CoreGraphics counts up.
            CGRect(x: CGFloat(p.x) * pixel, y: height - CGFloat(p.y + 1) * pixel, width: pixel, height: pixel)
        }

        for p in body {
            let r = rect(p)
            if fadeAll {
                context.setFillColor(base.withAlphaComponent(0.45 * base.alphaComponent).cgColor)
                context.fill(r)
                continue
            }
            if r.maxX <= fillWidth {
                context.setFillColor(strong); context.fill(r)
            } else if r.minX >= fillWidth {
                context.setFillColor(faint); context.fill(r)
            } else {
                // The fill edge runs through this pixel: split it so the gauge moves smoothly.
                let split = fillWidth - r.minX
                context.setFillColor(strong); context.fill(CGRect(x: r.minX, y: r.minY, width: split, height: r.height))
                context.setFillColor(faint); context.fill(CGRect(x: r.minX + split, y: r.minY, width: r.width - split, height: r.height))
            }
        }
        if includeMarks {
            context.setFillColor((color == nil ? NSColor.black : (fillColor ?? base)).cgColor)
            for p in marks { context.fill(rect(p)) }
        }

        guard let cgImage = context.makeImage() else { return NSImage() }
        let image = NSImage(cgImage: cgImage, size: CGSize(width: width, height: height))
        image.isTemplate = color == nil
        return image
    }

    /// Which mood fits the current state, most pressing first.
    @MainActor
    static func mood(for model: AppModel) -> ClawdMood {
        if model.status?.isAlert == true { return .worried }
        if model.limits.contains(where: { $0.fraction >= 1 }) { return .resting }
        if model.usage == nil || model.isStale || model.authState == .expired || model.authState == .missing { return .away }
        let level = model.menuBarLimit?.fraction ?? 0
        if level >= 0.9 { return .strained }
        if level >= 0.6 { return .busy }
        return .content
    }

    /// The menu bar image for the model's state and the chosen style.
    @MainActor
    static func menuBarImage(for model: AppModel) -> NSImage {
        let mood = mood(for: model)
        let fraction = model.fillClawd ? model.menuBarLimit?.fraction : nil
        let marks = mood == .resting || mood == .worried
        switch model.clawdStyle {
        case .monochrome:
            return image(mood: mood, fill: fraction, color: nil, includeMarks: marks)
        case .orange:
            return image(mood: mood, fill: fraction, color: orange, includeMarks: marks)
        case .status:
            let tint = fraction.map { NSColor(GaugeStyle.color(for: $0)) } ?? orange
            return image(mood: mood, fill: fraction, color: tint, includeMarks: marks)
        }
    }
}

/// Clawd as a SwiftUI view, for the menu's header and empty states.
struct ClawdView: View {
    var mood: ClawdMood
    var pixel: CGFloat = 2
    var fill: Double? = nil

    var body: some View {
        Image(nsImage: Clawd.image(mood: mood, fill: fill, color: Clawd.orange, pixel: pixel,
                                   includeMarks: mood == .resting || mood == .worried))
            .interpolation(.none)
            .accessibilityLabel("Clawd: \(mood.label)")
    }
}
