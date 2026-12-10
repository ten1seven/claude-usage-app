import SwiftUI
import AppKit

enum GaugeStyle {
    /// Green below 60%, orange to 90%, red above.
    static func color(for fraction: Double) -> Color {
        switch fraction {
        case ..<0.6: return .green
        case ..<0.9: return .orange
        default: return .red
        }
    }

    /// Warm terracotta, used when there's no gauge to colour by.
    static let brand = Color(red: 0.85, green: 0.47, blue: 0.34)
    /// Cooling water in the Footprint panel.
    static let water = Color(red: 0.43, green: 0.66, blue: 0.86)
}

/// The session limit: big percentage, when it resets, a bar with a tick for how far through the window we
/// are, and where it's heading.
struct LimitHero: View {
    let limit: UsageLimit
    let pace: Pace?
    var caption = "Session · 5-hour window"
    var stale = false

    var body: some View {
        let accent = CardTheme.accent(for: limit.fraction)
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(Formatting.percent(limit.fraction))
                    .font(.system(size: 40, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(stale ? CardTheme.secondary : CardTheme.primary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(caption)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(CardTheme.emphasis)
                    if let resets = limit.resetsAt {
                        Text("Resets \(Formatting.resetTime(resets)) · in \(Formatting.countdown(to: resets))")
                            .font(.system(size: 11))
                            .foregroundStyle(CardTheme.secondary)
                            .monospacedDigit()
                    }
                }
                Spacer(minLength: 0)
            }
            CardBar(fraction: limit.fraction, color: accent, height: 10, marker: limit.elapsedFraction())
                .help("The tick marks how far through the 5-hour window we are.")
            if let note = PaceNote.text(limit: limit, pace: pace) {
                HStack(spacing: 6) {
                    Image(systemName: note.warning ? "exclamationmark.circle.fill" : "chart.line.uptrend.xyaxis")
                        .foregroundStyle(note.warning ? CardTheme.warning : CardTheme.tertiary)
                    Text(note.text)
                }
                .font(.system(size: 11))
                .foregroundStyle(note.warning ? CardTheme.emphasis : CardTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .cardPanel(cornerRadius: 16, padding: 16)
    }
}

enum PaceNote {
    static func text(limit: UsageLimit, pace: Pace?) -> (text: String, warning: Bool)? {
        if limit.fraction >= 1 {
            return (limit.resetsAt.map { "Limit reached. Back \(Formatting.resetTime($0))." } ?? "Limit reached.", true)
        }
        guard let pace else { return nil }
        if let hits = pace.hitsLimitAt {
            return ("On pace to run out \(Formatting.resetTime(hits))\(limit.resetsAt.map { ", \(Formatting.countdown(to: $0, from: hits)) before it resets" } ?? "").", true)
        }
        let projected = min(pace.projected, 1)
        if projected - limit.fraction < 0.01 { return ("Not climbing right now.", false) }
        return ("On pace for about \(Formatting.percent(projected)) by the reset.", false)
    }
}

/// One weekly limit: title, percentage, reset, and a thin bar with the week's pace tick.
struct LimitRow: View {
    let limit: UsageLimit
    let pace: Pace?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(limit.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                if let pace, pace.isOnPaceToHit {
                    Image(systemName: "chart.line.uptrend.xyaxis")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(CardTheme.warning)
                        .help(PaceNote.text(limit: limit, pace: pace)?.text ?? "")
                }
                Spacer()
                if let resets = limit.resetsAt {
                    Text("resets \(Formatting.resetTime(resets))")
                        .font(.system(size: 11)).foregroundStyle(CardTheme.label).monospacedDigit()
                }
                Text(Formatting.percent(limit.fraction))
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .frame(minWidth: 40, alignment: .trailing)
            }
            CardBar(fraction: limit.fraction, color: CardTheme.accent(for: limit.fraction), height: 5, marker: limit.elapsedFraction())
        }
        .help(PaceNote.text(limit: limit, pace: pace)?.text ?? "")
    }
}

struct StatTile: View {
    let title: String
    let value: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            CardLabel(title, size: 9).lineLimit(1)
            Text(value)
                .font(.system(size: 18, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(detail)
                .font(.system(size: 10))
                .foregroundStyle(CardTheme.label)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .cardPanel(cornerRadius: 12, padding: 11)
    }
}

/// Label, value, and a thin bar showing its share of the whole.
struct ShareRow: View {
    let title: String
    let value: String
    var detail: String? = nil
    let fraction: Double
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Spacer()
                if let detail {
                    Text(detail).font(.system(size: 11)).foregroundStyle(CardTheme.label).monospacedDigit()
                }
                Text(value)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .frame(minWidth: 52, alignment: .trailing)
            }
            CardBar(fraction: fraction, color: color, height: 5)
        }
    }
}

/// A stacked bar of shares (this week's usage by surface) with a legend.
struct StackedShareBar: View {
    struct Segment: Identifiable {
        var id: String
        var title: String
        var fraction: Double
        var color: Color
    }

    let segments: [Segment]

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Canvas { context, size in
                let track = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: size.height / 2)
                context.fill(track, with: .color(.white.opacity(0.1)))
                context.clip(to: track)
                var x: CGFloat = 0
                let total = max(1, segments.reduce(0) { $0 + $1.fraction })
                for segment in segments where segment.fraction > 0 {
                    let width = size.width * segment.fraction / total
                    context.fill(Path(CGRect(x: x, y: 0, width: max(0, width - 1.5), height: size.height)), with: .color(segment.color))
                    x += width
                }
            }
            .frame(height: 6)
            HStack(spacing: 12) {
                ForEach(segments.filter { $0.fraction > 0 }) { segment in
                    HStack(spacing: 5) {
                        Circle().fill(segment.color).frame(width: 6, height: 6)
                        Text(segment.title).foregroundStyle(CardTheme.secondary)
                        Text(Formatting.percent(segment.fraction)).foregroundStyle(CardTheme.tertiary).monospacedDigit()
                    }
                    .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .font(.system(size: 10))
        }
    }
}

/// One bar per local day; hovering a day shows its exact value.
struct DayBarChart: View {
    let days: [LocalStats.Day]
    let value: (TokenTotals) -> Double
    let format: (Double) -> String
    let accent: Color
    let label: String

    @State private var hoverIndex: Int?
    @State private var width: CGFloat = 0
    /// Snapshots only.
    var previewHover: Int? = nil
    private var hovered: Int? { hoverIndex ?? previewHover }

    var body: some View {
        let values = days.map { value($0.totals) }
        let top = max(values.max() ?? 0, 0.000_001)
        let peak = values.enumerated().max { $0.element < $1.element }
        VStack(alignment: .leading, spacing: 6) {
            Canvas { context, size in
                let gap: CGFloat = 2
                let count = max(1, values.count)
                let barWidth = max(1, (size.width - gap * CGFloat(count - 1)) / CGFloat(count))
                for (index, value) in values.enumerated() {
                    let x = CGFloat(index) * (barWidth + gap)
                    let isHovered = index == hovered
                    if isHovered {
                        context.fill(Path(roundedRect: CGRect(x: x - 1, y: 0, width: barWidth + 2, height: size.height), cornerRadius: 2),
                                     with: .color(.white.opacity(0.08)))
                    }
                    if value > 0 {
                        let height = max(2, size.height * CGFloat(value / top))
                        let opacity = hovered == nil ? 0.85 : (isHovered ? 1 : 0.45)
                        context.fill(Path(roundedRect: CGRect(x: x, y: size.height - height, width: barWidth, height: height), cornerRadius: min(2, barWidth / 2)),
                                     with: .color(accent.opacity(opacity)))
                    } else {
                        context.fill(Path(roundedRect: CGRect(x: x, y: size.height - 2, width: barWidth, height: 2), cornerRadius: 1),
                                     with: .color(.white.opacity(isHovered ? 0.25 : 0.1)))
                    }
                }
            }
            .frame(height: 48)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    guard width > 0, !days.isEmpty else { return }
                    let index = Int(point.x / (width / CGFloat(days.count)))
                    hoverIndex = days.indices.contains(index) ? index : nil
                case .ended: hoverIndex = nil
                }
            }
            .accessibilityElement()
            .accessibilityLabel(label)

            HStack {
                if let hovered, days.indices.contains(hovered) {
                    Text(days[hovered].date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                    Spacer()
                    Text("\(format(values[hovered])) · \(Formatting.tokens(days[hovered].totals.fresh)) tokens")
                        .monospacedDigit()
                } else {
                    Text(label)
                    Spacer()
                    if let peak, peak.element > 0 {
                        Text("peak \(format(peak.element)) on \(Formatting.shortDate(days[peak.offset].date))")
                    }
                }
            }
            .font(.system(size: 10))
            .foregroundStyle(hovered == nil ? CardTheme.tertiary : CardTheme.emphasis)
        }
    }
}

/// Utilization over time for one limit: a filled step line from 0 to 100%, with resets marked by dashed
/// lines and gaps where the Mac was asleep.
struct UtilizationChart: View {
    let points: [(date: Date, value: Double)]
    let resets: [Date]
    let start: Date
    let end: Date
    let accent: Color
    /// Longest gap between samples still drawn as a line.
    var maxGap: TimeInterval = 45 * 60

    @State private var hoverX: CGFloat?
    @State private var width: CGFloat = 0
    /// Snapshots only: draw as if hovered at this fraction of the width.
    var previewHover: CGFloat? = nil

    private func x(_ date: Date, _ width: CGFloat) -> CGFloat {
        CGFloat(date.timeIntervalSince(start) / end.timeIntervalSince(start)) * width
    }

    private var hoveredPoint: (date: Date, value: Double)? {
        guard let hx = hoverX ?? previewHover.map({ $0 * width }), width > 0, !points.isEmpty else { return nil }
        let date = start.addingTimeInterval(Double(hx / width) * end.timeIntervalSince(start))
        return points.last { $0.date <= date }.flatMap { date.timeIntervalSince($0.date) <= maxGap ? $0 : nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Canvas { context, size in
                let h = size.height
                func y(_ value: Double) -> CGFloat { h - CGFloat(min(value, 1)) * (h - 1) }
                // Guides at 50% and 100%.
                for level in [0.5, 1.0] {
                    var line = Path()
                    line.move(to: CGPoint(x: 0, y: y(level).rounded() + 0.5))
                    line.addLine(to: CGPoint(x: size.width, y: y(level).rounded() + 0.5))
                    context.stroke(line, with: .color(.white.opacity(level == 1 ? 0.18 : 0.08)), lineWidth: 1)
                }
                for reset in resets where reset > start && reset < end {
                    var line = Path()
                    let rx = x(reset, size.width).rounded() + 0.5
                    line.move(to: CGPoint(x: rx, y: 0))
                    line.addLine(to: CGPoint(x: rx, y: h))
                    context.stroke(line, with: .color(.white.opacity(0.3)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                }

                // Split into runs at gaps, then draw each as a step line with a soft fill below.
                var runs: [[(date: Date, value: Double)]] = []
                for point in points where point.date >= start.addingTimeInterval(-maxGap) {
                    if let last = runs.last?.last, point.date.timeIntervalSince(last.date) <= maxGap {
                        runs[runs.count - 1].append(point)
                    } else {
                        runs.append([point])
                    }
                }
                for run in runs {
                    var line = Path()
                    for (index, point) in run.enumerated() {
                        let px = max(0, x(point.date, size.width)), py = y(point.value)
                        if index == 0 { line.move(to: CGPoint(x: px, y: py)) } else {
                            line.addLine(to: CGPoint(x: px, y: line.currentPoint?.y ?? py))
                            line.addLine(to: CGPoint(x: px, y: py))
                        }
                    }
                    if let last = run.last, last.date < end, Date().timeIntervalSince(last.date) < maxGap, last.date == points.last?.date {
                        line.addLine(to: CGPoint(x: x(min(end, Date()), size.width), y: y(last.value)))
                    }
                    guard let current = line.currentPoint, let firstPoint = run.first else { continue }
                    var area = line
                    area.addLine(to: CGPoint(x: current.x, y: h))
                    area.addLine(to: CGPoint(x: max(0, x(firstPoint.date, size.width)), y: h))
                    area.closeSubpath()
                    context.fill(area, with: .linearGradient(Gradient(colors: [accent.opacity(0.35), accent.opacity(0.03)]),
                                                             startPoint: .zero, endPoint: CGPoint(x: 0, y: h)))
                    context.stroke(line, with: .color(accent), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
                }

                if let hx = hoverX ?? previewHover.map({ $0 * size.width }) {
                    var line = Path()
                    line.move(to: CGPoint(x: hx, y: 0))
                    line.addLine(to: CGPoint(x: hx, y: h))
                    context.stroke(line, with: .color(.white.opacity(0.5)), lineWidth: 1)
                }
            }
            .frame(height: 64)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): hoverX = point.x
                case .ended: hoverX = nil
                }
            }

            HStack {
                if let point = hoveredPoint {
                    Text(point.date.formatted(.dateTime.weekday(.abbreviated).hour().minute()))
                    Spacer()
                    Text(Formatting.percent(point.value)).monospacedDigit()
                } else if hoverX != nil || previewHover != nil {
                    Text("No reading")
                    Spacer()
                } else {
                    Text(axisLabel(start))
                    Spacer()
                    if !resets.filter({ $0 > start && $0 < end }).isEmpty {
                        HStack(spacing: 4) {
                            Path { path in
                                path.move(to: CGPoint(x: 0.5, y: 0))
                                path.addLine(to: CGPoint(x: 0.5, y: 9))
                            }
                            .stroke(.white.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                            .frame(width: 1, height: 9)
                            Text("reset")
                        }
                        Spacer()
                    }
                    Text("now")
                }
            }
            .font(.system(size: 10))
            .foregroundStyle(hoveredPoint == nil ? CardTheme.tertiary : CardTheme.emphasis)
        }
    }

    private func axisLabel(_ date: Date) -> String {
        end.timeIntervalSince(start) > 2 * 86_400
            ? date.formatted(.dateTime.month(.abbreviated).day())
            : date.formatted(.dateTime.weekday(.abbreviated).hour())
    }
}
