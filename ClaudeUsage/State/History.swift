import Foundation

/// One reading of every limit, saved after each refresh that changed something (or every 10 minutes).
struct UsageSample: Codable, Equatable {
    var date: Date
    /// Limit id → fraction used.
    var values: [String: Double]
    /// Limit id → when that window resets, which marks where one window ends and the next begins.
    var resets: [String: Date]
}

/// Keeps 90 days of samples in Application Support, as JSON.
@MainActor
final class HistoryStore {
    static let retention: TimeInterval = 90 * 86_400
    private static let minimumGap: TimeInterval = 10 * 60

    private(set) var samples: [UsageSample] = []
    private let url: URL?

    init(persist: Bool = true) {
        if persist {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("ClaudeUsage", isDirectory: true)
            try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
            url = support.appendingPathComponent("history.json")
        } else {
            url = nil
        }
        if let url, let data = try? Data(contentsOf: url) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .secondsSince1970
            samples = (try? decoder.decode([UsageSample].self, from: data)) ?? []
        }
    }

    /// Snapshots and previews: no disk.
    init(samples: [UsageSample]) {
        self.samples = samples
        url = nil
    }

    func record(_ limits: [UsageLimit], at date: Date = Date()) {
        guard !limits.isEmpty else { return }
        let sample = UsageSample(date: date,
                                 values: Dictionary(limits.map { ($0.id, $0.fraction) }, uniquingKeysWith: { a, _ in a }),
                                 resets: Dictionary(limits.compactMap { limit in limit.resetsAt.map { (limit.id, $0) } }, uniquingKeysWith: { a, _ in a }))
        if let last = samples.last {
            let unchanged = last.values == sample.values && last.resets == sample.resets
            if unchanged && date.timeIntervalSince(last.date) < Self.minimumGap { return }
        }
        samples.append(sample)
        let cutoff = date.addingTimeInterval(-Self.retention)
        samples.removeAll { $0.date < cutoff }
        save()
    }

    /// Adds a sample without the de-duplication or saving `record` does (sample data).
    func appendRaw(_ sample: UsageSample) {
        samples.append(sample)
    }

    func clear() {
        samples = []
        save()
    }

    /// Points for one limit since `start`, oldest first.
    func series(_ id: String, since start: Date) -> [(date: Date, value: Double)] {
        samples.compactMap { sample in
            guard sample.date >= start, let value = sample.values[id] else { return nil }
            return (sample.date, value)
        }
    }

    /// Times inside the range where a window reset: the reset time recorded before a sample whose reset
    /// time moved on.
    func resets(_ id: String, since start: Date, until end: Date = Date()) -> [Date] {
        var result = Set<Date>()
        var previous: Date?
        for sample in samples {
            guard let reset = sample.resets[id] else { continue }
            if let previous, reset.timeIntervalSince(previous) > 60, previous >= start, previous <= end {
                result.insert(previous)
            }
            previous = reset
        }
        return result.sorted()
    }

    private func save() {
        guard let url else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        if let data = try? encoder.encode(samples) { try? data.write(to: url, options: .atomic) }
    }
}

/// Where a limit is heading, from how fast it has filled so far in this window.
struct Pace: Equatable {
    /// Fraction expected by the time the window resets, at the current rate.
    var projected: Double
    /// When it would reach 100%, if that's before the reset.
    var hitsLimitAt: Date?
    /// True when the rate came from the last hour or so of history rather than the whole window.
    var isRecent: Bool

    var isOnPaceToHit: Bool { hitsLimitAt != nil }

    /// - Parameters:
    ///   - history: recent readings of this limit, used for the current rate when they cover enough time.
    static func estimate(_ limit: UsageLimit, history: [(date: Date, value: Double)], now: Date = Date()) -> Pace? {
        guard let resetsAt = limit.resetsAt, let start = limit.windowStart(), resetsAt > now else { return nil }
        let elapsed = now.timeIntervalSince(start)
        let remaining = resetsAt.timeIntervalSince(now)
        // Too early in the window to say anything useful.
        let minimumElapsed: TimeInterval = limit.kind == .session ? 20 * 60 : 12 * 3_600
        guard elapsed >= minimumElapsed, limit.fraction < 1 else {
            return limit.fraction >= 1 ? Pace(projected: limit.fraction, hitsLimitAt: nil, isRecent: false) : nil
        }

        var rate = limit.fraction / elapsed
        var isRecent = false
        // The last hour (session) or day (weekly) within this window says more about what's next than the
        // window's average, which a quiet morning drags down.
        let lookback: TimeInterval = limit.kind == .session ? 60 * 60 : 24 * 3_600
        let windowSamples = history.filter { $0.date >= start && $0.date <= now }
        if let reference = windowSamples.last(where: { now.timeIntervalSince($0.date) >= lookback * 0.5 && now.timeIntervalSince($0.date) <= lookback * 1.5 }) {
            let span = now.timeIntervalSince(reference.date)
            rate = max(0, limit.fraction - reference.value) / span
            isRecent = true
        }

        let projected = limit.fraction + rate * remaining
        var hits: Date?
        if rate > 0 {
            let secondsToFull = (1 - limit.fraction) / rate
            if secondsToFull < remaining { hits = now.addingTimeInterval(secondsToFull) }
        }
        return Pace(projected: projected, hitsLimitAt: hits, isRecent: isRecent)
    }
}
