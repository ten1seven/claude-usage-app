import SwiftUI

/// Shared visual language for the dropdown and the exported usage card: an always-dark surface with a
/// soft accent glow, translucent panels, small tracked labels, and fixed-geometry bars.
enum CardTheme {
    static let surfaceTop = Color(red: 0.07, green: 0.07, blue: 0.08)
    static let surfaceBottom = Color(red: 0.02, green: 0.02, blue: 0.03)
    static let panelFill = Color.white.opacity(0.05)
    static let panelStroke = Color.white.opacity(0.08)
    static let hairline = Color.white.opacity(0.08)
    static let chip = Color.white.opacity(0.12)

    static let primary = Color.white
    static let emphasis = Color.white.opacity(0.75)
    static let secondary = Color.white.opacity(0.6)
    static let label = Color.white.opacity(0.5)
    static let tertiary = Color.white.opacity(0.4)

    /// Status tints for icons and small marks; lighter than the system colours so they stay legible on
    /// the near-black surface.
    static let positive = Color(red: 0.45, green: 0.86, blue: 0.55)
    static let warning = Color(red: 1.0, green: 0.74, blue: 0.38)
    static let danger = Color(red: 1.0, green: 0.52, blue: 0.48)

    static func accent(for fraction: Double) -> Color { GaugeStyle.color(for: fraction) }
}

/// Dark gradient with a radial accent glow in the top-right corner.
struct CardBackground: View {
    let accent: Color
    var glowRadius: CGFloat = 520
    var glowOpacity: Double = 0.22

    var body: some View {
        ZStack {
            LinearGradient(colors: [CardTheme.surfaceTop, CardTheme.surfaceBottom], startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [accent.opacity(glowOpacity), .clear], center: .topTrailing, startRadius: 0, endRadius: glowRadius)
        }
        .ignoresSafeArea()
    }
}

struct CardPanelModifier: ViewModifier {
    var cornerRadius: CGFloat
    var padding: CGFloat

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(CardTheme.panelFill, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).stroke(CardTheme.panelStroke))
    }
}

extension View {
    /// Translucent rounded panel with a hairline stroke.
    func cardPanel(cornerRadius: CGFloat = 14, padding: CGFloat = 14) -> some View {
        modifier(CardPanelModifier(cornerRadius: cornerRadius, padding: padding))
    }
}

/// Small uppercase tracked label used for section titles and tile captions.
struct CardLabel: View {
    let text: String
    var size: CGFloat = 10

    init(_ text: String, size: CGFloat = 10) {
        self.text = text
        self.size = size
    }

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: size, weight: .semibold))
            .tracking(0.8)
            .foregroundStyle(CardTheme.label)
    }
}

/// Plan / framework chip.
struct CardChip: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 9, weight: .bold))
            .tracking(1)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(CardTheme.chip, in: Capsule())
    }
}

struct CardHairline: View {
    var body: some View {
        Rectangle().fill(CardTheme.hairline).frame(height: 1)
    }
}

/// Fixed-geometry bar: works inside ImageRenderer (no GeometryReader) and animates in the app.
struct CardBar: View, Animatable {
    var fraction: Double
    let color: Color
    var height: CGFloat = 10
    /// Optional tick (0...1) marking where the fill "should" be, e.g. the even-spend pace point.
    var marker: Double? = nil

    var animatableData: Double {
        get { fraction }
        set { fraction = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let track = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: size.height / 2)
            context.fill(track, with: .color(.white.opacity(0.1)))
            let clamped = max(0, min(1, fraction))
            let width = clamped > 0 ? max(size.height, size.width * clamped) : 0
            if width > 0 {
                let fill = Path(roundedRect: CGRect(x: 0, y: 0, width: width, height: size.height), cornerRadius: size.height / 2)
                context.fill(fill, with: .color(color))
            }
            if let marker {
                let x = (size.width * max(0, min(1, marker))).clamped(to: 1...(size.width - 1))
                let tick = CGRect(x: x - 1, y: 0, width: 2, height: size.height)
                context.fill(Path(roundedRect: tick, cornerRadius: 1), with: .color(.white.opacity(0.9)))
            }
        }
        .frame(height: height)
    }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self { min(max(self, range.lowerBound), range.upperBound) }
}
