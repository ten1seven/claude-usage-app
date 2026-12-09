import Foundation

/// `GET https://api.anthropic.com/api/oauth/usage`, decoded with `.convertFromSnakeCase`.
///
/// Undocumented, and the payload carries a lot of placeholder keys (`tangelo`, `iguana_necktie`…) that are
/// null for most plans, so only the parts the menu uses are decoded, and every field is optional.
struct OAuthUsage: Decodable, Equatable {
    var fiveHour: Window?
    var sevenDay: Window?
    var sevenDayOpus: Window?
    var sevenDaySonnet: Window?
    var extraUsage: ExtraUsage?
    var spend: Spend?
    var limits: [Limit]?
    var sevenDayBreakdown: Breakdown?

    struct Window: Decodable, Equatable {
        /// Percent, 0–100 (rounded); `utilizationPrecise` has a decimal.
        var utilization: Double?
        var utilizationPrecise: Double?
        var resetsAt: String?

        var percent: Double? { utilizationPrecise ?? utilization }
    }

    struct Limit: Decodable, Equatable {
        /// session, weekly_all, weekly_scoped (and possibly others later).
        var kind: String
        var group: String?
        var percent: Double?
        var percentPrecise: Double?
        /// normal, warning, critical… (seen: normal)
        var severity: String?
        var resetsAt: String?
        var isActive: Bool?
        var scope: Scope?

        struct Scope: Decodable, Equatable {
            var model: Named?
            var surface: Named?
        }

        struct Named: Decodable, Equatable {
            var id: String?
            var displayName: String?
        }
    }

    struct ExtraUsage: Decodable, Equatable {
        var isEnabled: Bool?
        /// Minor units (cents) per `decimalPlaces`.
        var monthlyLimit: Double?
        var usedCredits: Double?
        var utilization: Double?
        var currency: String?
        var decimalPlaces: Int?
        var spendLimitReached: Bool?
        var disabledReason: String?
    }

    /// Usage credits, with explicit minor units: `amount_minor / 10^exponent`.
    struct Spend: Decodable, Equatable {
        var used: Money?
        var limit: Money?
        var percent: Double?
        var severity: String?
        var enabled: Bool?

        struct Money: Decodable, Equatable {
            var amountMinor: Double?
            var currency: String?
            var exponent: Int?

            var value: Double? { amountMinor.map { $0 / pow(10, Double(exponent ?? 2)) } }
        }
    }

    struct Breakdown: Decodable, Equatable {
        var asOf: String?
        var windowStartedAt: String?
        var rows: [Row]?

        struct Row: Decodable, Equatable {
            var key: String
            var displayName: String?
            /// Share of this week's usage.
            var percent: Double?
            /// Share of the weekly limit.
            var percentOfLimit: Double?
        }
    }
}

/// `GET https://api.anthropic.com/api/oauth/profile`: who's signed in and on which plan.
struct OAuthProfile: Decodable, Equatable {
    var account: Account?
    var organization: Organization?

    struct Account: Decodable, Equatable {
        var email: String?
        var displayName: String?
        var fullName: String?
        var hasClaudeMax: Bool?
        var hasClaudePro: Bool?
    }

    struct Organization: Decodable, Equatable {
        var name: String?
        /// claude_team, claude_enterprise, claude_max, claude_pro…
        var organizationType: String?
        /// default_claude_max_5x, default_claude_max_20x, default_claude_pro…
        var rateLimitTier: String?
        var seatTier: String?
        var subscriptionStatus: String?
    }

    /// "Team · Max 5x", "Max 20x", "Pro".
    var planLabel: String? {
        var parts: [String] = []
        switch organization?.organizationType {
        case "claude_team": parts.append("Team")
        case "claude_enterprise": parts.append("Enterprise")
        default: break
        }
        let tier = organization?.rateLimitTier ?? ""
        if let match = tier.firstMatch(of: /max_(\d+)x/) {
            parts.append("Max \(match.1)x")
        } else if tier.contains("pro") || account?.hasClaudePro == true {
            parts.append("Pro")
        } else if account?.hasClaudeMax == true {
            parts.append("Max")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// One usage limit as the menu shows it, built from `limits` (preferred) or the older per-window fields.
struct UsageLimit: Identifiable, Equatable, Codable {
    enum Kind: String, Codable { case session, weekly, weeklyModel }

    var id: String
    var kind: Kind
    /// "Session", "Weekly", "Fable".
    var title: String
    /// 0…1 (can exceed 1 when over the limit).
    var fraction: Double
    var resetsAt: Date?
    var severity: String?
    /// The limit currently holding you back, when the API says so.
    var isActive: Bool

    /// Length of the window, for the pace tick.
    var windowLength: TimeInterval { kind == .session ? 5 * 3_600 : 7 * 86_400 }

    /// How far through the window we are, 0…1, or nil without a reset time.
    func elapsedFraction(now: Date = Date()) -> Double? {
        guard let resetsAt else { return nil }
        let remaining = resetsAt.timeIntervalSince(now)
        guard remaining >= 0 else { return 1 }
        return max(0, min(1, 1 - remaining / windowLength))
    }

    func windowStart() -> Date? { resetsAt.map { $0.addingTimeInterval(-windowLength) } }
}

extension OAuthUsage {
    /// The limits to show, session first. Uses the generic `limits` array when present (it carries model-scoped
    /// weekly limits and severities), else falls back to `five_hour` / `seven_day` / `seven_day_*`.
    var displayLimits: [UsageLimit] {
        if let limits, !limits.isEmpty {
            var seen = Set<String>()
            return limits.compactMap { limit -> UsageLimit? in
                guard let percent = limit.percentPrecise ?? limit.percent else { return nil }
                let kind: UsageLimit.Kind
                let title: String
                switch limit.kind {
                case "session":
                    kind = .session; title = "Session"
                case "weekly_all":
                    kind = .weekly; title = "Weekly"
                default:
                    guard limit.group == "weekly" || limit.kind.hasPrefix("weekly") else { return nil }
                    kind = .weeklyModel
                    title = limit.scope?.model?.displayName ?? limit.scope?.surface?.displayName
                        ?? limit.kind.replacingOccurrences(of: "_", with: " ").capitalized
                }
                var id = "\(limit.kind):\(title)"
                while seen.contains(id) { id += "'" }
                seen.insert(id)
                return UsageLimit(id: id, kind: kind, title: title, fraction: percent / 100,
                                  resetsAt: Formatting.parseISO(limit.resetsAt), severity: limit.severity,
                                  isActive: limit.isActive ?? false)
            }
        }
        var result: [UsageLimit] = []
        func add(_ window: Window?, _ id: String, _ kind: UsageLimit.Kind, _ title: String) {
            guard let window, let percent = window.percent else { return }
            result.append(UsageLimit(id: id, kind: kind, title: title, fraction: percent / 100,
                                     resetsAt: Formatting.parseISO(window.resetsAt), severity: nil, isActive: false))
        }
        add(fiveHour, "session", .session, "Session")
        add(sevenDay, "weekly_all", .weekly, "Weekly")
        add(sevenDayOpus, "weekly_opus", .weeklyModel, "Opus")
        add(sevenDaySonnet, "weekly_sonnet", .weeklyModel, "Sonnet")
        return result
    }

    var session: UsageLimit? { displayLimits.first { $0.kind == .session } }
    var weekly: UsageLimit? { displayLimits.first { $0.kind == .weekly } }

    /// Extra usage (usage credits) in currency units, or nil when it's off or there's nothing to show
    /// (no spend and no cap, as on seats that can't buy credits). `limit` is nil when no cap is set.
    var extraSpend: (used: Double, limit: Double?, currency: String)? {
        guard let spend = rawExtraSpend, spend.used > 0 || spend.limit != nil else { return nil }
        return spend
    }

    private var rawExtraSpend: (used: Double, limit: Double?, currency: String)? {
        if let spend, spend.enabled == true, let used = spend.used?.value {
            let limit = spend.limit?.value.flatMap { $0 > 0 ? $0 : nil }
            return (used, limit, spend.used?.currency ?? spend.limit?.currency ?? "USD")
        }
        guard let extra = extraUsage, extra.isEnabled == true else { return nil }
        let divisor = pow(10, Double(extra.decimalPlaces ?? 2))
        let limit = extra.monthlyLimit.flatMap { $0 > 0 ? $0 / divisor : nil }
        return ((extra.usedCredits ?? 0) / divisor, limit, extra.currency ?? "USD")
    }
}
