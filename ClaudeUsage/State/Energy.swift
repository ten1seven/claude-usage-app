import Foundation

/// A rough estimate of the electricity behind Claude Code's requests, and everyday things that use as much.
///
/// Anthropic doesn't publish energy per token, so these are order-of-magnitude figures from public estimates
/// for large models served on modern GPUs, including data-center overhead: Epoch AI put a typical ~500-token
/// chatbot reply at about 0.3 Wh (≈2 J per generated token), and Google measured a median Gemini prompt at
/// 0.24 Wh. Reading input (prefill) is batched and far cheaper per token than generating output, and a cache
/// read skips most of that work, so the per-kind ratios follow the API's own price ratios (output 5x input,
/// cache reads a tenth of input). Smaller model families get a smaller share.
enum Energy {
    /// Joules per token for a frontier-size model (Opus, Fable).
    static let outputJoules = 2.0
    static let inputJoules = 0.4
    /// Writing the cache costs the same prefill as reading the input fresh.
    static let cacheWriteJoules = 0.4
    static let cacheReadJoules = 0.04

    /// Relative to a frontier-size model; matched by substring of the model id. Unknown models count as frontier.
    static func scale(for model: String) -> Double {
        if model.contains("haiku") { return 0.2 }
        if model.contains("sonnet") { return 0.5 }
        return 1
    }

    static func joules(input: Int, output: Int, cacheWrite: Int, cacheRead: Int, model: String) -> Double {
        (Double(input) * inputJoules
            + Double(output) * outputJoules
            + Double(cacheWrite) * cacheWriteJoules
            + Double(cacheRead) * cacheReadJoules) * scale(for: model)
    }

    // MARK: Formatting

    /// "850 J", "2,700 kJ", "48 MJ": kilojoules up to 10,000, so a typical day reads in kJ.
    static func format(_ joules: Double) -> String {
        func number(_ value: Double) -> String {
            value.formatted(.number.precision(value < 10 ? .significantDigits(1...2) : .fractionLength(0)))
        }
        if joules < 1_000 { return "\(number(joules)) J" }
        if joules < 10_000_000 { return "\(number(joules / 1_000)) kJ" }
        return "\(number(joules / 1_000_000)) MJ"
    }

    /// The same energy as electricity: "45 Wh", "0.76 kWh", "12 kWh".
    static func formatElectric(_ joules: Double) -> String {
        let wh = joules / 3_600
        if wh < 1_000 { return "\(wh.formatted(.number.precision(.significantDigits(1...2)))) Wh" }
        let kwh = wh / 1_000
        return "\(kwh.formatted(.number.precision(kwh < 10 ? .significantDigits(1...2) : .fractionLength(0)))) kWh"
    }

    // MARK: Analogies

    struct Analogy: Identifiable, Equatable {
        var id: String
        var symbol: String
        var text: String
    }

    private enum Amount {
        /// Running something for a while: its draw in watts, and the phrase before the duration.
        case running(watts: Double, phrase: String, range: ClosedRange<TimeInterval>)
        /// Doing something a number of times: joules each, and the sentence for a count ("8", is it one).
        case count(joules: Double, range: ClosedRange<Double>, text: (String, Bool) -> String)
    }

    private struct Comparison {
        var id: String
        var symbol: String
        var amount: Amount
    }

    /// In order of preference. Figures: an average US home uses about 10,500 kWh a year (≈1.2 kW around the
    /// clock); a phone battery takes about 15 Wh to fill; an electric car goes about 3.3 miles (5.3 km) per kWh;
    /// boiling a full kettle takes about 0.1 kWh; a medium banana has about 105 kcal.
    private static var comparisons: [Comparison] {
        let minute: TimeInterval = 60, hour: TimeInterval = 3_600, day: TimeInterval = 86_400
        let miles = Locale.current.measurementSystem == .us
        return [
            Comparison(id: "home", symbol: "house.fill",
                       amount: .running(watts: 1_200, phrase: "Running an average home for", range: 10 * minute...45 * day)),
            Comparison(id: "phone", symbol: "iphone.gen3",
                       amount: .count(joules: 54_000, range: 1...2_000) { n, one in one ? "Charging a phone once" : "Charging a phone \(n) times" }),
            Comparison(id: "ev", symbol: "car.fill",
                       amount: .count(joules: miles ? 1_090_000 : 680_000, range: 1...5_000) { n, one in
                           "Driving an electric car \(n) \(miles ? (one ? "mile" : "miles") : "km")"
                       }),
            Comparison(id: "kettle", symbol: "cup.and.saucer.fill",
                       amount: .count(joules: 360_000, range: 1...500) { n, one in one ? "Boiling a full kettle" : "Boiling a full kettle \(n) times" }),
            Comparison(id: "microwave", symbol: "microwave.fill",
                       amount: .running(watts: 1_100, phrase: "Running a microwave for", range: 1 * minute...12 * hour)),
            Comparison(id: "bulb", symbol: "lightbulb.fill",
                       amount: .running(watts: 10, phrase: "Lighting an LED bulb for", range: 5...120 * day)),
            Comparison(id: "banana", symbol: "fork.knife",
                       amount: .count(joules: 440_000, range: 1...500) { n, one in one ? "The food energy in a banana" : "The food energy in \(n) bananas" }),
        ]
    }

    /// Up to `limit` comparisons whose amount reads naturally for this much energy, most familiar first.
    static func analogies(for joules: Double, limit: Int = 3) -> [Analogy] {
        guard joules > 0 else { return [] }
        var result: [Analogy] = []
        for comparison in comparisons {
            switch comparison.amount {
            case let .running(watts, phrase, range):
                let seconds = joules / watts
                guard range.contains(seconds) else { continue }
                result.append(Analogy(id: comparison.id, symbol: comparison.symbol, text: "\(phrase) \(duration(seconds))"))
            case let .count(each, range, text):
                let count = joules / each
                guard range.contains(count) else { continue }
                let rounded = count < 10 ? (count * 2).rounded() / 2 : count.rounded()
                let number = rounded.formatted(.number.precision(.fractionLength(0...1)))
                result.append(Analogy(id: comparison.id, symbol: comparison.symbol, text: text(number, rounded == 1)))
            }
            if result.count == limit { break }
        }
        return result
    }

    /// "30 sec", "40 min", "3 hr", "2.5 hr", "4 days".
    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = seconds / 60, hours = seconds / 3_600, days = seconds / 86_400
        if seconds < 59.5 { return "\(Int(seconds.rounded())) sec" }
        if minutes < 60 { return "\(Int(minutes.rounded())) min" }
        if hours < 10 { return "\(((hours * 2).rounded() / 2).formatted(.number.precision(.fractionLength(0...1)))) hr" }
        if hours < 48 { return "\(Int(hours.rounded())) hr" }
        let roundedDays = days < 10 ? (days * 2).rounded() / 2 : days.rounded()
        return "\(roundedDays.formatted(.number.precision(.fractionLength(0...1)))) days"
    }
}
