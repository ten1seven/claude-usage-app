import AppKit
import Observation
import SwiftUI

/// Everything one frame of Ohm depends on.
struct OhmPose {
    var mood: PetMood
    var helpers = 0
    var sessions = 1
    var tool = PetTool.quill
    var big = false
    /// -1 or 1 while walking, 0 standing.
    var walking = 0
    /// Seconds since a click, for the hop.
    var sincePoke: Double = 99
    /// Seconds in this mood.
    var age: Double = 10
}

/// A small pixel canvas. Coordinates can be negative: the art was drawn on a 40×38 grid, and the margin
/// around it holds helpers, hops and confetti.
private struct Sprite {
    static let width = 64, height = 48, marginX = 12, marginY = 8
    /// 0xRRGGBB, or nil where it's see-through.
    var pixels = [UInt32?](repeating: nil, count: width * height)

    subscript(x: Int, y: Int) -> UInt32? {
        get {
            let column = x + Self.marginX, row = y + Self.marginY
            guard column >= 0, column < Self.width, row >= 0, row < Self.height else { return nil }
            return pixels[row * Self.width + column]
        }
        set {
            let column = x + Self.marginX, row = y + Self.marginY
            guard column >= 0, column < Self.width, row >= 0, row < Self.height else { return }
            pixels[row * Self.width + column] = newValue
        }
    }

    static var xs: Range<Int> { -marginX..<(width - marginX) }
    static var ys: Range<Int> { -marginY..<(height - marginY) }

    mutating func rect(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ color: UInt32) {
        for row in y..<(y + h) { for column in x..<(x + w) { self[column, row] = color } }
    }

    mutating func dots(_ color: UInt32, _ points: [(Int, Int)]) {
        for (x, y) in points { self[x, y] = color }
    }

    mutating func outline(_ color: UInt32) {
        let shape = self
        for y in Self.ys {
            for x in Self.xs where shape[x, y] == nil
                && (shape[x + 1, y] != nil || shape[x - 1, y] != nil || shape[x, y + 1] != nil || shape[x, y - 1] != nil) {
                self[x, y] = color
            }
        }
    }

    mutating func add(_ other: Sprite) {
        for index in pixels.indices { if let color = other.pixels[index] { pixels[index] = color } }
    }

    /// One image pixel per sprite pixel; scaled up when it's drawn.
    func image() -> CGImage? {
        var bytes = [UInt8](repeating: 0, count: pixels.count * 4)
        for (index, pixel) in pixels.enumerated() {
            guard let color = pixel else { continue }
            bytes[index * 4] = UInt8(color >> 16 & 0xFF)
            bytes[index * 4 + 1] = UInt8(color >> 8 & 0xFF)
            bytes[index * 4 + 2] = UInt8(color & 0xFF)
            bytes[index * 4 + 3] = 255
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: Self.width, height: Self.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: Self.width * 4,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

/// Ohm: a cream pocket radio with a face on its screen. The screen says what's going on, the grille lights
/// one bar per working session, and the antenna blinks while anything runs. Pixel art drawn in code,
/// stepped a few frames a second.
enum Ohm {
    /// Points per pixel: a whole number, so it's crisp on every display.
    static let pixel: CGFloat = 2
    static let size = CGSize(width: CGFloat(Sprite.width) * pixel, height: CGFloat(Sprite.height) * pixel)
    /// Where the feet stand, in view coordinates (y down).
    static let ground = CGFloat(Sprite.marginY + 37) * pixel
    /// The part that takes clicks.
    static let body = CGRect(x: 30, y: 18, width: 68, height: 74)
    static let framesPerSecond = 8.0

    private static let ink: UInt32 = 0x1E2234, shell: UInt32 = 0xE8DCBE, shade: UInt32 = 0xB8A88E, shine: UInt32 = 0xFAF4E0
    private static let steel: UInt32 = 0x626A84, glass: UInt32 = 0x243E46, darkGlass: UInt32 = 0x1C2C34
    private static let mint: UInt32 = 0x80F0B0, faint: UInt32 = 0x54807A, gold: UInt32 = 0xFAC44E, red: UInt32 = 0xDE5454
    private static let pink: UInt32 = 0xEC8492, sky: UInt32 = 0x84B4E8, lilac: UInt32 = 0xB49AE0, sleepy: UInt32 = 0x96A0C4

    private enum Eyes { case open, working, shut, joy, none }

    static func draw(_ pose: OhmPose, at t: Double, in context: GraphicsContext) {
        guard let image = sprite(pose, frame: Int(t * framesPerSecond)).image() else { return }
        context.withCGContext { cg in
            cg.interpolationQuality = .none
            // The view's y runs down, an image's runs up.
            cg.translateBy(x: 0, y: size.height)
            cg.scaleBy(x: 1, y: -1)
            cg.draw(image, in: CGRect(origin: .zero, size: size))
        }
    }

    /// One frame at one image pixel per sprite pixel, for the desktop and the website's sprite sheet.
    static func image(_ pose: OhmPose, frame: Int) -> CGImage? { sprite(pose, frame: frame).image() }

    private static func sprite(_ pose: OhmPose, frame: Int) -> Sprite {
        let blink = frame % 34 == 0
        let poked = pose.sincePoke < 0.7
        let hop = pose.sincePoke < 0.5 ? Int((5 * sin(pose.sincePoke / 0.5 * .pi)).rounded()) : 0
        // More sessions, quicker blinking.
        let beat = pose.sessions >= 3 ? 1 : pose.sessions == 2 ? 2 : 3
        let pulse = (frame / beat) % 2 == 1
        var art = Sprite()

        if pose.walking != 0 {
            let step = (frame / 2) % 2
            radio(&art, dy: -step, leftArm: step, rightArm: 1 - step, feet: step == 0 ? (1, 0) : (0, 1))
            face(&art, blink ? .shut : .open, dy: -step, look: pose.walking)
            return art
        }
        switch pose.mood {
        case .idle:
            let glance = [0, 0, 0, 1, 1, 0, 0, -1][(frame / 12) % 8]
            radio(&art, dy: -hop, leftArm: poked ? -6 : 0, rightArm: poked ? -6 : 0)
            face(&art, poked ? .joy : blink ? .shut : .open, dy: -hop, look: glance)
        case .working, .helpers:
            radio(&art, dy: -hop, tip: pulse ? red : gold, leftArm: pulse ? -1 : 0, rightArm: pulse ? 0 : -1, lights: max(pose.sessions, 1))
            face(&art, poked ? .joy : blink ? .shut : .working, dy: -hop)
            if !poked { readout(&art, tool: pose.tool, dy: -hop, frame: frame) }
            if pulse { waves(&art, dy: -hop) }
            if pose.mood == .helpers { helpers(&art, count: pose.helpers, frame: frame) }
        case .asking:
            let wave = (frame / 2) % 2 == 0
            radio(&art, dy: -hop, tip: wave ? gold : red, rightArm: wave ? -8 : -6)
            art.dots(gold, [(17, 17), (18, 16), (19, 16), (20, 16), (21, 16), (22, 17), (22, 18), (21, 19), (20, 20), (19, 21), (19, 22),
                            (18, 17), (21, 17), (21, 18), (20, 19), (20, 21), (20, 22), (19, 24), (20, 24), (19, 25), (20, 25)].map { ($0.0, $0.1 - hop) })
            if wave { waves(&art, dy: -hop) }
        case .celebrating:
            let bounce = [0, 2, 4, 5, 4, 2][frame % 6]
            let dy = -(pose.big ? bounce : (bounce + 1) / 2)
            radio(&art, dy: dy, leftArm: -7 + frame % 2, rightArm: -6 - frame % 2)
            face(&art, .joy, dy: dy)
            confetti(&art, big: pose.big, age: pose.age)
        case .spent:
            radio(&art, dy: -hop, tip: steel, antenna: 5, leftArm: 2, rightArm: 2, screen: darkGlass)
            // A flat battery, its last sliver blinking.
            art.rect(14, 18 - hop, 11, 6, faint)
            art.rect(15, 19 - hop, 9, 4, darkGlass)
            art.rect(25, 20 - hop, 1, 2, faint)
            if (frame / 4) % 2 == 0 { art.rect(16, 20 - hop, 2, 2, red) }
        case .asleep:
            let breath = (frame / 12) % 2
            radio(&art, dy: -hop, antenna: 4 + breath, leftArm: 1 + breath, rightArm: 1 + breath, screen: darkGlass)
            face(&art, .shut, dy: -hop, color: faint)
            let drift = (frame / 4) % 4
            letterZ(&art, 33, 9 - drift)
            if drift > 0 { letterZ(&art, 39, 4 - drift) }
        }
        return art
    }

    // MARK: Parts

    /// Draws one part with its own outline, so parts in front stay separate from those behind.
    private static func part(_ art: inout Sprite, _ draw: (inout Sprite) -> Void) {
        var piece = Sprite()
        draw(&piece)
        piece.outline(ink)
        art.add(piece)
    }

    /// Everything but the face. Arms and the antenna take offsets, positive being lower.
    private static func radio(_ art: inout Sprite, dy: Int, tip: UInt32 = gold, antenna: Int = 0, leftArm: Int = 0, rightArm: Int = 0,
                              feet: (Int, Int) = (0, 0), lights: Int = 0, screen: UInt32 = glass) {
        part(&art) { $0.rect(14, 34 + dy - feet.0, 3, 2, steel) }
        part(&art) { $0.rect(23, 34 + dy - feet.1, 3, 2, steel) }
        part(&art) { $0.rect(5, 22 + dy + leftArm, 3, 7, steel) }
        part(&art) { $0.rect(32, 22 + dy + rightArm, 3, 7, steel) }
        part(&art) {
            $0.rect(25, 5 + dy + antenna, 1, 9 - antenna, shade)
            $0.rect(24, 3 + dy + antenna, 3, 3, tip)
        }
        part(&art) {
            for row in 0..<22 {
                let inset = row == 0 || row == 21 ? 2 : row == 1 || row == 20 ? 1 : 0
                $0.rect(9 + inset, 12 + row + dy, 22 - inset * 2, 1, row == 0 ? shine : row >= 20 ? shade : shell)
            }
        }
        art.rect(12, 15 + dy, 16, 12, screen)
        art.rect(11, 16 + dy, 18, 10, screen)
        // The grille doubles as a session count.
        for bar in 0..<4 { art.rect(12 + bar * 2, 29 + dy, 1, 3, bar < lights ? 0x2FA873 : shade) }
        art.rect(25, 29 + dy, 3, 3, red)
    }

    private static func face(_ art: inout Sprite, _ eyes: Eyes, dy: Int, look: Int = 0, color: UInt32 = mint) {
        for x in [15 + look, 23 + look] {
            switch eyes {
            case .open: art.rect(x, 19 + dy, 2, 3, color)
            case .working: art.rect(x, 17 + dy, 2, 2, color)
            case .shut: art.rect(x - 1, 20 + dy, 4, 1, color)
            case .joy: art.dots(color, [(x - 1, 20 + dy), (x, 19 + dy), (x + 1, 19 + dy), (x + 2, 20 + dy)])
            case .none: break
            }
        }
        switch eyes {
        case .open: art.rect(19 + look, 22 + dy, 2, 1, color)
        case .joy:
            art.rect(18, 22 + dy, 4, 1, color)
            art.rect(19, 23 + dy, 2, 1, pink)
        default: break
        }
    }

    /// What the step looks like on the lower half of the screen.
    private static func readout(_ art: inout Sprite, tool: PetTool, dy: Int, frame: Int) {
        switch tool {
        case .quill:
            // Two lines being typed, then cleared.
            let typed = frame % 26
            art.rect(13, 22 + dy, min(typed, 13) + 1, 1, mint)
            if typed > 13 { art.rect(13, 24 + dy, typed - 13, 1, mint) }
            let end = typed > 13 ? (13 + typed - 13, 24) : (14 + typed, 22)
            art.rect(min(end.0, 27), end.1 + dy, 1, 1, gold)
        case .lens:
            // Lines of text with a scanning beam.
            for (line, length) in [14, 10, 12].enumerated() { art.rect(13, 21 + line * 2 + dy, length, 1, faint) }
            let beam = 13 + [0, 2, 4, 6, 8, 10, 12, 10, 8, 6, 4, 2][frame % 12]
            art.rect(beam, 20 + dy, 2, 6, gold)
        case .gear:
            // A prompt, and level bars while something runs.
            art.dots(gold, [(13, 21 + dy), (14, 22 + dy), (15, 23 + dy), (14, 24 + dy), (13, 25 + dy)])
            for bar in 0..<5 {
                let height = 1 + (frame * 3 + bar * 7 + frame * bar) % 5
                art.rect(18 + bar * 2, 26 + dy - height, 1, height, mint)
            }
        }
    }

    private static func waves(_ art: inout Sprite, dy: Int) {
        art.dots(gold, [(29, 3), (30, 4), (29, 5), (21, 3), (20, 4), (21, 5), (32, 1), (33, 2), (34, 4), (33, 6), (32, 7),
                        (18, 1), (17, 2), (16, 4), (17, 6), (18, 7)].map { ($0.0, $0.1 + dy) })
    }

    /// Up to four tiny radios, one per subagent.
    private static func helpers(_ art: inout Sprite, count: Int, frame: Int) {
        let spots: [(Int, UInt32)] = [(-4, sky), (39, pink), (-11, gold), (46, lilac)]
        for (index, spot) in spots.prefix(max(0, count)).enumerated() {
            let up = (frame / 2 + index) % 2
            let x = spot.0, y = 30 - up
            part(&art) {
                $0.rect(x + 3, y - 3, 1, 3, shade)
                $0.rect(x, y, 5, 6, spot.1)
            }
            art.rect(x + 3, y - 3, 1, 1, up == 1 ? red : gold)
            art.rect(x, y + 1, 5, 3, glass)
            art.dots(mint, [(x + 1, y + 2), (x + 3, y + 2)])
        }
    }

    private static func letterZ(_ art: inout Sprite, _ x: Int, _ y: Int) {
        art.dots(sleepy, [(x, y), (x + 1, y), (x + 2, y), (x + 3, y), (x + 2, y + 1), (x + 1, y + 2), (x, y + 3), (x + 1, y + 3), (x + 2, y + 3), (x + 3, y + 3)])
    }

    private static func confetti(_ art: inout Sprite, big: Bool, age: Double) {
        let colors = [pink, gold, mint, sky]
        for index in 0..<(big ? 28 : 14) {
            let x = (index * 23 + index * index * 5) % 62 - 12
            let y = Int(age * 14 + Double(index * 19)) % 46 - 8
            // Behind Ohm: only where nothing's drawn.
            for column in x...(x + index % 2) where art[column, y] == nil { art[column, y] = colors[index % colors.count] }
        }
    }
}

/// Ohm, animated from the brain and whatever the window is doing. Frames go straight into a layer: a SwiftUI
/// timeline costs several times more than drawing them does. Stops while the window can't be seen.
class OhmView: NSView {
    private let brain: PetBrain
    private let motion: PetMotion
    private var timer: Timer?

    init(brain: PetBrain, motion: PetMotion) {
        self.brain = brain
        self.motion = motion
        super.init(frame: CGRect(origin: .zero, size: Ohm.size))
        let canvas = CALayer()
        canvas.magnificationFilter = .nearest
        layer = canvas
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        observe()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit { timer?.invalidate() }

    override func accessibilityLabel() -> String? { "Ohm: \(brain.shownMood.label)" }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        let center = NotificationCenter.default, name = NSWindow.didChangeOcclusionStateNotification
        if let window { center.removeObserver(self, name: name, object: window) }
        if let newWindow { center.addObserver(self, selector: #selector(refresh), name: name, object: newWindow) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refresh()
    }

    /// Redraws as soon as something changes, rather than on the next frame, which may be a while off or never come.
    private func observe() {
        withObservationTracking {
            _ = pose(at: Date())
            _ = interval
        } onChange: { [weak self] in
            // Called just before the change; the new values are there by the time this runs.
            Task { @MainActor in
                self?.refresh()
                self?.observe()
            }
        }
    }

    /// Seconds between frames. Nil with Reduce Motion: one well-chosen still per mood.
    private var interval: TimeInterval? {
        if motion.reduced { return nil }
        let calm = brain.shownMood == .asleep || brain.shownMood == .spent || motion.saving
        return calm ? 0.5 : 1 / Ohm.framesPerSecond
    }

    private func pose(at now: Date) -> OhmPose {
        OhmPose(mood: brain.shownMood, helpers: brain.shownHelpers, sessions: brain.busyCount, tool: brain.tool,
                big: brain.bigCelebration, walking: Int(motion.walking),
                sincePoke: motion.reduced ? 99 : now.timeIntervalSince(motion.poked),
                age: motion.reduced ? 0.6 : now.timeIntervalSince(brain.moodSince))
    }

    @objc private func refresh() {
        guard let window, window.occlusionState.contains(.visible) else {
            timer?.invalidate()
            timer = nil
            return
        }
        drawFrame()
        guard timer?.timeInterval != interval else { return }
        timer?.invalidate()
        timer = interval.map { interval in
            let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.drawFrame() }
            }
            timer.tolerance = interval / 10
            // Common modes: keeps going while a menu is open.
            RunLoop.main.add(timer, forMode: .common)
            return timer
        }
    }

    private func drawFrame() {
        let now = Date()
        let time = motion.reduced ? 0.4 : now.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 10_000)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.contents = Ohm.image(pose(at: now), frame: Int(time * Ohm.framesPerSecond))
        CATransaction.commit()
    }
}
