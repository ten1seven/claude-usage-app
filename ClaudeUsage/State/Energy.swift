import Foundation

/// A rough estimate of the electricity and cooling water behind Claude Code's requests, and everyday things that
/// use as much.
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

    // MARK: Water

    /// Liters of water evaporated cooling the data center, per kWh of electricity. Google measured a median
    /// Gemini prompt at 0.24 Wh and 0.26 mL (August 2025), about 1.1 L per kWh. On-site cooling only: counting
    /// the water power plants use to make the electricity, studies such as UC Riverside's "Making AI Less
    /// Thirsty" put the total at roughly 3 to 5 times that.
    static let coolingLitersPerKWh = 1.1

    static func coolingLiters(forJoules joules: Double) -> Double {
        joules / 3_600_000 * coolingLitersPerKWh
    }

    /// "45 mL", "0.7 L", "4.8 L", "22 L".
    static func formatWater(_ liters: Double) -> String {
        if liters < 0.1 { return "\(max(1, Int((liters * 1_000).rounded()))) mL" }
        if liters < 10 { return "\(liters.formatted(.number.precision(.fractionLength(1)))) L" }
        return "\(Int(liters.rounded()).formatted()) L"
    }

    /// "3.5" as "4": for things that only come whole.
    private static func whole(_ number: String) -> String {
        Double(number.replacingOccurrences(of: ",", with: "")).map { Int($0.rounded()).formatted() } ?? number
    }

    /// Each fits a range of amounts; the menu picks at random among those that fit. Figures: a teaspoon is
    /// 5 mL, a sip about
    /// 30 mL, a glass 250 mL, a cup of coffee 240 mL, a water bottle 500 mL, a full kettle 1.7 L, washing
    /// hands with the tap running about 2 L, brushing teeth with it running about 8 L, a toilet flush 6 L, an
    /// efficient dishwasher 13 L a load, a washing machine 50 L a load, a shower 8 L a minute, a bathtub 150 L.
    private static var waterComparisons: [Comparison] {
        let minute: TimeInterval = 60
        func times(_ verb: String, _ once: String) -> (String, Bool) -> String { { n, one in one ? once : "\(verb) \(n) times" } }
        return [
            Comparison(id: "teaspoon", symbol: "drop.fill",
                       amount: .count(each: 0.005, range: 1...12) { n, _ in whole(n) == "1" ? "A teaspoon of water" : "\(whole(n)) teaspoons of water" }),
            Comparison(id: "sip", symbol: "drop.fill",
                       amount: .count(each: 0.03, range: 1...15) { n, _ in whole(n) == "1" ? "A sip of water" : "\(whole(n)) sips of water" }),
            Comparison(id: "glass", symbol: "drop.fill",
                       amount: .count(each: 0.25, range: 0.5...24) { n, one in
                           n == "0.5" ? "Half a glass of water" : one ? "A glass of water" : "\(n) glasses of water"
                       }),
            Comparison(id: "coffee", symbol: "cup.and.saucer.fill",
                       amount: .count(each: 0.24, range: 1...30) { n, one in one ? "Brewing a cup of coffee" : "Brewing \(n) cups of coffee" }),
            Comparison(id: "bottle", symbol: "waterbottle.fill",
                       amount: .count(each: 0.5, range: 1...40) { n, one in one ? "A bottle of water" : "\(n) bottles of water" }),
            Comparison(id: "kettle", symbol: "mug.fill",
                       amount: .count(each: 1.7, range: 1...60, text: times("Filling a kettle", "Filling a kettle"))),
            Comparison(id: "hands", symbol: "hands.and.sparkles.fill",
                       amount: .count(each: 2, range: 1...100, text: times("Washing your hands", "Washing your hands once"))),
            Comparison(id: "teeth", symbol: "mouth.fill",
                       amount: .count(each: 8, range: 1...60) { n, one in
                           one ? "Brushing your teeth with the tap running" : "Brushing your teeth \(n) times with the tap running"
                       }),
            Comparison(id: "flush", symbol: "toilet.fill",
                       amount: .count(each: 6, range: 1...80, text: times("Flushing a toilet", "Flushing a toilet once"))),
            Comparison(id: "dishwasher", symbol: "dishwasher.fill",
                       amount: .count(each: 13, range: 1...150) { n, one in one ? "Running a dishwasher" : "Running a dishwasher \(n) times" }),
            Comparison(id: "laundry", symbol: "washer.fill",
                       amount: .count(each: 50, range: 1...200) { n, one in one ? "Doing a load of laundry" : "Doing \(n) loads of laundry" }),
            Comparison(id: "shower", symbol: "shower.fill",
                       amount: .running(perSecond: 8 / minute, phrase: "Running a shower for", range: 3 * minute...24 * 3_600)),
            Comparison(id: "bath", symbol: "bathtub.fill",
                       amount: .count(each: 150, range: 1...10_000) { n, one in one ? "Filling a bathtub" : "Filling a bathtub \(n) times" }),
        ]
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
        /// Running something for a while: how much it uses per second (watts, or liters a second), and the
        /// phrase before the duration.
        case running(perSecond: Double, phrase: String, range: ClosedRange<TimeInterval>)
        /// Doing something a number of times: how much each takes (joules, or liters), and the sentence for a
        /// count ("8", is it one).
        case count(each: Double, range: ClosedRange<Double>, text: (String, Bool) -> String)
    }

    private struct Comparison {
        var id: String
        var symbol: String
        var amount: Amount
    }

    /// Each fits a range of amounts; the menu picks at random among those that fit. Figures: an average US
    /// home uses about 10,500 kWh a year (≈1.2 kW around the clock); a phone battery takes about 15 Wh to fill
    /// and a laptop's about 60 Wh; an electric car goes about 3.3 miles (5.3 km) per kWh and an e-bike about 65
    /// miles (110 km); a full kettle takes about 0.1 kWh, a dishwasher load about 1.2 kWh, a washing machine
    /// load about 0.5 kWh, a slice of toast about 0.04 kWh; a microwave draws 1,100 W, a hair dryer 1,500 W, a
    /// game console 200 W, a TV 100 W, a laptop in use about 30 W, a fridge about 50 W averaged over the day, an LED bulb 10 W; a medium
    /// banana has about 105 kcal; a gallon of gasoline holds about 33.7 kWh (a liter about 8.9 kWh).
    private static var comparisons: [Comparison] {
        let minute: TimeInterval = 60, hour: TimeInterval = 3_600, day: TimeInterval = 86_400
        let kWh = 3_600_000.0
        let miles = Locale.current.measurementSystem == .us
        func times(_ verb: String, _ once: String) -> (String, Bool) -> String { { n, one in one ? once : "\(verb) \(n) times" } }
        return [
            Comparison(id: "home", symbol: "house.fill",
                       amount: .running(perSecond: 1_200, phrase: "Running an average home for", range: 10 * minute...45 * day)),
            Comparison(id: "phone", symbol: "iphone.gen3",
                       amount: .count(each: 0.015 * kWh, range: 1...2_000, text: times("Charging a phone", "Charging a phone once"))),
            Comparison(id: "laptop", symbol: "laptopcomputer",
                       amount: .count(each: 0.06 * kWh, range: 1...500, text: times("Charging a laptop", "Charging a laptop once"))),
            Comparison(id: "ev", symbol: "car.fill",
                       amount: .count(each: miles ? kWh / 3.3 : kWh / 5.3, range: 1...5_000) { n, one in
                           "Driving an electric car \(n) \(miles ? (one ? "mile" : "miles") : "km")"
                       }),
            Comparison(id: "ebike", symbol: "bicycle",
                       amount: .count(each: miles ? kWh / 65 : kWh / 110, range: 1...5_000) { n, one in
                           "Riding an e-bike \(n) \(miles ? (one ? "mile" : "miles") : "km")"
                       }),
            Comparison(id: "kettle", symbol: "cup.and.saucer.fill",
                       amount: .count(each: 0.1 * kWh, range: 1...500, text: times("Boiling a full kettle", "Boiling a full kettle"))),
            Comparison(id: "toast", symbol: "flame.fill",
                       amount: .count(each: 0.04 * kWh, range: 1...300) { n, one in one ? "Toasting a slice of bread" : "Toasting \(n) slices of bread" }),
            Comparison(id: "dishwasher", symbol: "dishwasher.fill",
                       amount: .count(each: 1.2 * kWh, range: 1...300) { n, one in one ? "Running a dishwasher" : "Running a dishwasher \(n) times" }),
            Comparison(id: "laundry", symbol: "washer.fill",
                       amount: .count(each: 0.5 * kWh, range: 1...300) { n, one in one ? "Washing a load of laundry" : "Washing \(n) loads of laundry" }),
            Comparison(id: "microwave", symbol: "microwave.fill",
                       amount: .running(perSecond: 1_100, phrase: "Running a microwave for", range: 15...12 * hour)),
            Comparison(id: "hairdryer", symbol: "wind",
                       amount: .running(perSecond: 1_500, phrase: "Running a hair dryer for", range: 10...10 * hour)),
            Comparison(id: "laptopuse", symbol: "laptopcomputer",
                       amount: .running(perSecond: 30, phrase: "Using a laptop for", range: 5 * minute...30 * day)),
            Comparison(id: "console", symbol: "gamecontroller.fill",
                       amount: .running(perSecond: 200, phrase: "Playing on a game console for", range: 10 * minute...20 * day)),
            Comparison(id: "tv", symbol: "tv.fill",
                       amount: .running(perSecond: 100, phrase: "Watching TV for", range: 10 * minute...30 * day)),
            Comparison(id: "fridge", symbol: "refrigerator.fill",
                       amount: .running(perSecond: 50, phrase: "Running a fridge for", range: 1 * hour...365 * day)),
            Comparison(id: "bulb", symbol: "lightbulb.fill",
                       amount: .running(perSecond: 10, phrase: "Lighting an LED bulb for", range: 5...120 * day)),
            Comparison(id: "banana", symbol: "fork.knife",
                       amount: .count(each: 440_000, range: 1...500) { n, one in one ? "The food energy in a banana" : "The food energy in \(n) bananas" }),
            Comparison(id: "gas", symbol: "fuelpump.fill",
                       amount: .count(each: miles ? 33.7 * kWh : 8.9 * kWh, range: 1...500) { n, one in
                           miles ? (one ? "The energy in a gallon of gas" : "The energy in \(n) gallons of gas")
                                 : (one ? "The energy in a liter of petrol" : "The energy in \(n) liters of petrol")
                       }),
        ]
    }

    /// Up to `limit` comparisons whose amount reads naturally for this much energy, picked at random among
    /// those that fit. The same `seed` gives the same picks, so the panel only changes when the seed does.
    static func analogies(for joules: Double, limit: Int = 3, seed: UInt64 = 0) -> [Analogy] {
        pick(comparisons, for: joules, limit: limit, seed: seed)
    }

    /// Up to `limit` comparisons for this much cooling water, picked like `analogies`.
    static func waterAnalogies(forLiters liters: Double, limit: Int = 1, seed: UInt64 = 0) -> [Analogy] {
        pick(waterComparisons, for: liters, limit: limit, seed: seed)
    }

    /// Every comparison that fits, in list order: for checking ranges.
    static func allAnalogies(forJoules joules: Double? = nil, liters: Double? = nil) -> [Analogy] {
        if let joules { return pick(comparisons, for: joules, limit: .max, seed: nil) }
        if let liters { return pick(waterComparisons, for: liters, limit: .max, seed: nil) }
        return []
    }

    private static func pick(_ comparisons: [Comparison], for amount: Double, limit: Int, seed: UInt64?) -> [Analogy] {
        guard amount > 0 else { return [] }
        var fitting: [Analogy] = []
        for comparison in comparisons {
            switch comparison.amount {
            case let .running(perSecond, phrase, range):
                let seconds = amount / perSecond
                guard range.contains(seconds) else { continue }
                fitting.append(Analogy(id: comparison.id, symbol: comparison.symbol, text: "\(phrase) \(duration(seconds))"))
            case let .count(each, range, text):
                let count = amount / each
                guard range.contains(count) else { continue }
                let rounded = count < 10 ? (count * 2).rounded() / 2 : count.rounded()
                let number = rounded.formatted(.number.precision(.fractionLength(0...1)))
                fitting.append(Analogy(id: comparison.id, symbol: comparison.symbol, text: text(number, rounded == 1)))
            }
        }
        guard let seed else { return Array(fitting.prefix(limit)) }
        var generator = SeededGenerator(seed: seed)
        return Array(fitting.shuffled(using: &generator).prefix(limit))
    }

    /// SplitMix64: small and repeatable, so a seed always shuffles the same way.
    private struct SeededGenerator: RandomNumberGenerator {
        var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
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
