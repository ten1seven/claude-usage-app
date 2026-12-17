import AppKit
import SwiftUI

/// Clawd, the Claude Code character. The CLI draws him with quarter-block characters in terminal cells about
/// twice as tall as they are wide, so each of its pixels is twice as tall as it is wide. Here every CLI row
/// becomes two square rows: a 13×8 body, eyes one pixel wide and two tall, arms at chest height and four legs.
/// His pose says how things are going, and his body doubles as a gauge, filling left to right with the limit
/// the menu bar follows.
enum ClawdMood: String, CaseIterable {
    /// Plenty left. Blinks now and then.
    case content
    /// The first few minutes of a fresh 5-hour window.
    case happy
    /// A Claude Code session on this Mac is working: typing, eyes down.
    case working
    /// Past 60%: arms up.
    case busy
    /// Past 90%: arms up, wide-eyed, sweating.
    case strained
    /// A limit is used up: asleep until it resets.
    case resting
    /// Claude is having an incident.
    case worried
    /// The last refresh failed.
    case dizzy
    /// Signed out, or no usage yet: faded, looking away.
    case away

    var label: String {
        switch self {
        case .content: return "Plenty left"
        case .happy: return "Fresh window"
        case .working: return "Session working"
        case .busy: return "Past 60%"
        case .strained: return "Past 90%"
        case .resting: return "Limit reached"
        case .worried: return "Claude incident"
        case .dizzy: return "Refresh failed"
        case .away: return "Signed out"
        }
    }

    /// When he shows this pose, for the legend.
    var trigger: String {
        switch self {
        case .content: return "under 60% used"
        case .happy: return "first 15 min of a new session window"
        case .working: return "a Claude Code session is busy"
        case .busy: return "60–90% used"
        case .strained: return "90% or more"
        case .resting: return "a limit at 100%"
        case .worried: return "status.claude.com incident"
        case .dizzy: return "the last refresh failed"
        case .away: return "Claude Code sign-in lapsed"
        }
    }

    /// Poses that blink while idle.
    var blinks: Bool { self == .content || self == .busy }
}

/// One frame of Clawd: a mood plus what the animation adds.
struct ClawdPose: Equatable {
    var mood: ClawdMood
    /// Typing frame, 0 or 1, for `.working`.
    var frame = 0
    /// Eyes shut for a blink.
    var blink = false
    /// A sweat drop: past 90%, whether he's working or not.
    var sweat = false

    init(_ mood: ClawdMood, frame: Int = 0, blink: Bool = false, sweat: Bool? = nil) {
        self.mood = mood
        self.frame = frame
        self.blink = blink
        self.sweat = sweat ?? (mood == .strained)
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

    /// 17 pixels wide with his arms out, 10 tall with his legs. Marks ("z", "!", a sweat drop) go to his
    /// right, within the same height, so he sits centered in the menu bar either way.
    static let columns = 17
    static let rows = 10
    static let markColumns = 6
    /// Points per pixel in the menu bar: 3 device pixels on a Retina display, so edges stay crisp.
    static let menuBarPixel: CGFloat = 1.5

    struct Pixel: Hashable {
        var x: Int
        var y: Int
        init(_ x: Int, _ y: Int) { self.x = x; self.y = y }
    }

    private static func block(_ xs: ClosedRange<Int>, _ ys: ClosedRange<Int>) -> Set<Pixel> {
        var set = Set<Pixel>()
        for x in xs { for y in ys { set.insert(Pixel(x, y)) } }
        return set
    }

    /// His pixels for a pose, with y counted down from the top. Eyes are holes in the body.
    static func pixels(for pose: ClawdPose) -> (body: Set<Pixel>, marks: Set<Pixel>) {
        let mood = pose.mood
        // Body x 2…14, y 0…7; legs two pixels tall under its corners and a step in from each.
        var body = block(2...14, 0...7)
        for x in [2, 4, 12, 14] { body.formUnion(block(x...x, 8...9)) }

        // Arms.
        switch mood {
        case .busy, .strained:
            // Raised: out from the shoulder, then straight up beside his head.
            body.formUnion([Pixel(1, 5), Pixel(1, 4), Pixel(0, 4), Pixel(0, 3), Pixel(0, 2), Pixel(0, 1)])
            body.formUnion([Pixel(15, 5), Pixel(15, 4), Pixel(16, 4), Pixel(16, 3), Pixel(16, 2), Pixel(16, 1)])
        case .working:
            // Typing: one arm down on the keys while the other lifts, swapping each frame.
            let leftDown = pose.frame % 2 == 0
            body.formUnion(block(0...1, leftDown ? 5...6 : 4...5))
            body.formUnion(block(15...16, leftDown ? 4...5 : 5...6))
        default:
            body.formUnion(block(0...1, 4...5))
            body.formUnion(block(15...16, 4...5))
        }

        // Eyes.
        let closed: Set<Pixel> = [Pixel(3, 3), Pixel(4, 3), Pixel(12, 3), Pixel(13, 3)]
        let eyes: Set<Pixel>
        if pose.blink && mood.blinks {
            eyes = closed
        } else {
            switch mood {
            case .content, .busy:
                eyes = block(4...4, 2...3).union(block(12...12, 2...3))
            case .happy:
                // ^ ^
                eyes = [Pixel(3, 3), Pixel(4, 2), Pixel(5, 3), Pixel(11, 3), Pixel(12, 2), Pixel(13, 3)]
            case .working:
                // Looking down at the keys.
                eyes = block(4...4, 3...4).union(block(12...12, 3...4))
            case .strained:
                // Wide open.
                eyes = block(3...4, 2...3).union(block(12...13, 2...3))
            case .resting:
                eyes = closed
            case .worried:
                // Up and to the right, at the "!".
                eyes = block(5...5, 1...2).union(block(13...13, 1...2))
            case .dizzy:
                // X X
                eyes = [Pixel(3, 2), Pixel(5, 2), Pixel(4, 3), Pixel(3, 4), Pixel(5, 4),
                        Pixel(11, 2), Pixel(13, 2), Pixel(12, 3), Pixel(11, 4), Pixel(13, 4)]
            case .away:
                // Down and to the left.
                eyes = block(3...3, 3...4).union(block(11...11, 3...4))
            }
        }
        body.subtract(eyes)

        var marks = Set<Pixel>()
        switch mood {
        case .resting:
            // A "z", with a diagonal so it doesn't read as "I".
            marks = block(18...21, 0...0).union(block(18...21, 3...3)).union([Pixel(20, 1), Pixel(19, 2)])
        case .worried:
            marks = block(19...19, 0...5).union(block(19...19, 7...8))
        default:
            break
        }
        if pose.sweat, marks.isEmpty {
            // A drop by his temple.
            marks = [Pixel(18, 1), Pixel(18, 2), Pixel(19, 2), Pixel(18, 3), Pixel(19, 3)]
        }
        return (body, marks)
    }

    static func hasMarks(_ pose: ClawdPose) -> Bool { !pixels(for: pose).marks.isEmpty }

    /// Draws Clawd into a 2x bitmap.
    /// - Parameters:
    ///   - fill: 0…1 of his body to fill (left to right) at full strength; the rest is drawn faint. Nil fills him completely.
    ///   - color: nil draws a template image (black, for the menu bar to tint).
    ///   - pixel: points per grid pixel.
    ///   - includeMarks: leave room for and draw the "z", "!" or sweat drop, when the pose has one.
    static func image(pose: ClawdPose, fill: Double?, color: NSColor?, fillColor: NSColor? = nil, pixel: CGFloat = 2,
                      includeMarks: Bool = true) -> NSImage {
        let scale: CGFloat = 2
        let (body, marks) = pixels(for: pose)
        let showMarks = includeMarks && !marks.isEmpty
        let width = CGFloat(columns + (showMarks ? markColumns : 0)) * pixel
        let height = CGFloat(rows) * pixel
        guard let context = CGContext(data: nil, width: Int(width * scale), height: Int(height * scale),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return NSImage() }
        context.scaleBy(x: scale, y: scale)

        let base = color ?? .black
        let strong = (fillColor ?? base).cgColor
        let faint = base.withAlphaComponent((color == nil ? 0.32 : 0.3) * base.alphaComponent).cgColor
        let fadeAll = pose.mood == .away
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
        if showMarks {
            context.setFillColor((color == nil ? NSColor.black : (fillColor ?? base)).cgColor)
            for p in marks { context.fill(rect(p)) }
        }

        guard let cgImage = context.makeImage() else { return NSImage() }
        let image = NSImage(cgImage: cgImage, size: CGSize(width: width, height: height))
        image.isTemplate = color == nil
        return image
    }

    static func image(mood: ClawdMood, fill: Double?, color: NSColor?, fillColor: NSColor? = nil, pixel: CGFloat = 2,
                      includeMarks: Bool = true) -> NSImage {
        image(pose: ClawdPose(mood), fill: fill, color: color, fillColor: fillColor, pixel: pixel, includeMarks: includeMarks)
    }

    /// The current mood with the current animation frame.
    @MainActor
    static func pose(for model: AppModel) -> ClawdPose {
        let mood = mood(for: model)
        let level = model.menuBarLimit?.fraction ?? 0
        return ClawdPose(mood, frame: model.clawdFrame, blink: model.clawdBlink,
                         sweat: mood == .strained || (mood == .working && level >= 0.9))
    }

    /// Which mood fits the current state, most pressing first. Doesn't read the animation frame, so views that
    /// only need the mood aren't redrawn with every frame.
    @MainActor
    static func mood(for model: AppModel, now: Date = Date()) -> ClawdMood {
        let level = model.menuBarLimit?.fraction ?? 0
        let mood: ClawdMood
        if model.status?.isAlert == true {
            mood = .worried
        } else if model.limits.contains(where: { $0.fraction >= 1 }) {
            mood = .resting
        } else if model.usage == nil || model.authState == .expired || model.authState == .missing {
            mood = .away
        } else if model.lastError != nil || model.isStale {
            mood = .dizzy
        } else if model.sessions.contains(where: \.isBusy) {
            mood = .working
        } else if level >= 0.9 {
            mood = .strained
        } else if level >= 0.6 {
            mood = .busy
        } else if let start = model.session?.windowStart(), now.timeIntervalSince(start) < 15 * 60, now >= start {
            mood = .happy
        } else {
            mood = .content
        }
        return mood
    }

    /// The menu bar image for the model's state and the chosen style.
    @MainActor
    static func menuBarImage(for model: AppModel) -> NSImage {
        let pose = pose(for: model)
        let fraction = model.fillClawd ? model.menuBarLimit?.fraction : nil
        switch model.clawdStyle {
        case .monochrome:
            return image(pose: pose, fill: fraction, color: nil, pixel: menuBarPixel)
        case .orange:
            return image(pose: pose, fill: fraction, color: orange, pixel: menuBarPixel)
        case .status:
            let tint = fraction.map { NSColor(GaugeStyle.color(for: $0)) } ?? orange
            return image(pose: pose, fill: fraction, color: tint, pixel: menuBarPixel)
        }
    }
}

/// Clawd as a SwiftUI view, for the menu's header, empty states and the legend.
struct ClawdView: View {
    var pose: ClawdPose
    var pixel: CGFloat = 2
    var fill: Double? = nil

    init(pose: ClawdPose, pixel: CGFloat = 2, fill: Double? = nil) {
        self.pose = pose
        self.pixel = pixel
        self.fill = fill
    }

    init(mood: ClawdMood, pixel: CGFloat = 2, fill: Double? = nil) {
        self.init(pose: ClawdPose(mood), pixel: pixel, fill: fill)
    }

    var body: some View {
        Image(nsImage: Clawd.image(pose: pose, fill: fill, color: Clawd.orange, pixel: pixel))
            .interpolation(.none)
            .accessibilityLabel("Clawd: \(pose.mood.label)")
    }
}
