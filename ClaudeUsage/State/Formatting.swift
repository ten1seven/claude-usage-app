import Foundation

enum Formatting {
    static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f
    }()

    static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static let isoNoFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    /// Parses ISO 8601 with or without fractional seconds. The usage API sends microseconds
    /// ("2026-12-09T18:19:59.964529+00:00"), which ISO8601DateFormatter rejects, so extra digits are trimmed.
    static func parseISO(_ string: String?) -> Date? {
        guard var string, !string.isEmpty else { return nil }
        if let dot = string.firstIndex(of: ".") {
            let digitsEnd = string[string.index(after: dot)...].firstIndex { !$0.isNumber } ?? string.endIndex
            let digits = string[string.index(after: dot)..<digitsEnd]
            if digits.count > 3 {
                string.replaceSubrange(dot..<digitsEnd, with: "." + digits.prefix(3))
            }
        }
        return iso.date(from: string) ?? isoNoFraction.date(from: string)
    }

    static func relativeString(_ date: Date) -> String {
        if abs(date.timeIntervalSinceNow) < 60 { return "just now" }
        return relative.localizedString(for: date, relativeTo: Date())
    }

    static func currency(_ value: Double, code: String = "USD", cents: Bool = true) -> String {
        let f = NumberFormatter()
        f.numberStyle = .currency
        f.currencyCode = code.uppercased()
        f.maximumFractionDigits = cents || value < 100 ? 2 : 0
        f.minimumFractionDigits = f.maximumFractionDigits
        return f.string(from: NSNumber(value: value)) ?? String(format: "$%.2f", value)
    }

    /// Compact count: 1,234 → "1.2K", 178,000 → "178K", 2.4e9 → "2.4B".
    static func count(_ value: Double) -> String {
        value < 1_000 ? String(Int(value.rounded())) : value.formatted(.number.notation(.compactName).precision(.significantDigits(1...3)))
    }

    static func tokens(_ value: Int) -> String { count(Double(value)) }

    static func percent(_ fraction: Double) -> String {
        let value = fraction * 100
        if value > 0 && value < 1 { return "<1%" }
        return "\(Int(value.rounded()))%"
    }

    static func shortDate(_ date: Date) -> String {
        date.formatted(.dateTime.month(.abbreviated).day())
    }

    /// "3:45 PM" today, "Tue 11:00 AM" this week, "Dec 16" further out.
    static func resetTime(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDate(date, inSameDayAs: now) { return time }
        if date.timeIntervalSince(now) < 6 * 86_400 {
            return "\(date.formatted(.dateTime.weekday(.abbreviated))) \(time)"
        }
        return shortDate(date)
    }

    /// "4 days", "1 day 3 hr", "5 hr 20 min", "40 min".
    static func countdown(to date: Date, from now: Date = Date()) -> String {
        let seconds = max(0, Int(date.timeIntervalSince(now)))
        let days = seconds / 86_400, hours = (seconds % 86_400) / 3_600, minutes = (seconds % 3_600) / 60
        if days > 1 { return "\(days) days" }
        if days == 1 { return hours > 0 ? "1 day \(hours) hr" : "1 day" }
        if hours > 0 { return minutes > 0 ? "\(hours) hr \(minutes) min" : "\(hours) hr" }
        return "\(max(1, minutes)) min"
    }
}
