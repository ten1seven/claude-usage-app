import SwiftUI

struct MenuView: View {
    @Environment(AppModel.self) private var model
    @Environment(Updater.self) private var updater
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openURL) private var openURL
    @State private var contentHeight: CGFloat = 0

    static let width: CGFloat = 380
    /// Snapshots raise this to render every section.
    static var maxContentHeight: CGFloat = 560

    static let usagePage = URL(string: "https://claude.ai/settings/usage")!

    private var accent: Color {
        model.accentFraction.map { CardTheme.accent(for: $0) } ?? GaugeStyle.brand
    }

    /// Sign-in problems and outages go above the gauges; everything else waits at the bottom.
    private var urgentMessages: Bool {
        model.messages.contains { [.auth, .incident, .signIn].contains($0.kind) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            CardHairline()
            if model.hasUsage || model.local != nil {
                // A ScrollView in a MenuBarExtra window gets no height proposal, so measure and cap it.
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if urgentMessages {
                            MessagesSection()
                            CardHairline()
                        }
                        if model.hasUsage {
                            LimitsSection()
                            CardHairline()
                            if model.showSessions, !model.sessions.isEmpty {
                                SessionsSection()
                                CardHairline()
                            }
                            HistorySection()
                            CardHairline()
                        } else {
                            onboardingPanel
                            CardHairline()
                        }
                        if model.showLocalStats, model.local != nil {
                            LocalSection()
                            CardHairline()
                        }
                        if !urgentMessages {
                            MessagesSection()
                        }
                    }
                    .padding(16)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                }
                .frame(height: min(max(contentHeight, 1), Self.maxContentHeight))
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    onboardingPanel
                    if !model.messages.isEmpty {
                        CardHairline()
                        MessagesSection()
                    }
                }
                .padding(16)
            }
            if let version = updater.availableVersion {
                CardHairline()
                updateBanner(version)
            }
            CardHairline()
            footer
        }
        .frame(width: Self.width)
        .background(CardBackground(accent: accent, glowRadius: 420, glowOpacity: 0.2))
        .environment(\.colorScheme, .dark)
        .foregroundStyle(CardTheme.primary)
        .tint(.white)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            HeaderClawd()
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(model.accountLabel ?? "Claude Usage")
                        .font(.system(size: 17, weight: .semibold))
                        .lineLimit(1)
                    if let plan = model.planLabel { CardChip(plan) }
                }
                HStack(spacing: 6) {
                    StatusDot(state: model.status?.dotState, size: 7)
                    Text(model.status?.headline ?? "Checking Claude status…")
                        .font(.system(size: 12))
                        .foregroundStyle(CardTheme.secondary)
                        .lineLimit(1)
                }
                .contentShape(Rectangle())
                .onTapGesture { openURL(StatusAPI.page) }
                .help("Open status.claude.com")
            }
            Spacer()
            if model.isStale {
                Image(systemName: "clock.badge.exclamationmark")
                    .foregroundStyle(.orange)
                    .help("Usage is from \(model.usageFetchedAt.map(Formatting.relativeString) ?? "earlier"): the latest refresh couldn't get through.")
            }
            if model.isRefreshing || model.isRenewing {
                ProgressView().controlSize(.small)
                    .help(model.isRenewing ? "Renewing the Claude Code sign-in…" : "Refreshing…")
            } else {
                Button { Task { await model.refresh() } } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(CardTheme.secondary)
                }
                .buttonStyle(.borderless)
                .keyboardShortcut("r")
                .help(model.lastRefresh.map { "Updated \(Formatting.relativeString($0))" } ?? "Refresh")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    @ViewBuilder
    private var onboardingPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch model.authState {
            case .missing:
                ClawdView(mood: .away, pixel: 4).padding(.bottom, 4)
                Text("Sign in to Claude Code")
                    .font(.system(size: 15, weight: .semibold))
                Text("Claude Usage reads the sign-in the Claude Code CLI keeps in your Keychain. Run `claude` in Terminal and sign in with your Claude account, then refresh.")
                    .font(.system(size: 12))
                    .foregroundStyle(CardTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Refresh") { Task { await model.refresh() } }.padding(.top, 4)
            case .expired:
                ClawdView(mood: .resting, pixel: 4).padding(.bottom, 4)
                Text("Claude Code sign-in needs renewing")
                    .font(.system(size: 15, weight: .semibold))
                Text("The access token Claude Code keeps in the Keychain has lapsed. Renewing sends one tiny Haiku request through the `claude` command, which saves a fresh token.")
                    .font(.system(size: 12))
                    .foregroundStyle(CardTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button(model.isRenewing ? "Renewing…" : "Renew Now") { Task { await model.renewNow() } }
                        .disabled(model.isRenewing || model.cliPath == nil)
                    Button("Settings…") { showSettings() }
                }
                .padding(.top, 4)
                if let error = model.renewError {
                    Text(error).font(.system(size: 11)).foregroundStyle(CardTheme.danger).fixedSize(horizontal: false, vertical: true)
                }
            default:
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(model.lastError ?? "Loading usage…")
                        .font(.system(size: 12))
                        .foregroundStyle(CardTheme.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardPanel(cornerRadius: 16, padding: 16)
    }

    private func updateBanner(_ version: String) -> some View {
        Button { updater.checkForUpdates() } label: {
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundStyle(GaugeStyle.brand)
                Text("Version \(version) is available")
                Spacer()
                Text("Update…").foregroundStyle(CardTheme.secondary)
            }
            .font(.system(size: 12, weight: .medium))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
    }

    private var footer: some View {
        HStack(spacing: 14) {
            Button { showSettings() } label: {
                Image(systemName: "gearshape").font(.system(size: 14, weight: .medium))
            }
            .keyboardShortcut(",")
            .help("Settings")
            .accessibilityLabel("Settings")
            Button("Usage") { openURL(Self.usagePage) }
                .help("claude.ai/settings/usage")
            Button("Status") { openURL(StatusAPI.page) }
            Spacer()
            if let last = model.lastRefresh {
                Text(Formatting.relativeString(last))
                    .font(.system(size: 10))
                    .foregroundStyle(CardTheme.tertiary)
            }
            Button("Quit") { NSApplication.shared.terminate(nil) }
                .keyboardShortcut("q")
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(CardTheme.secondary)
        .buttonStyle(.borderless)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func showSettings() {
        NSApp.activate(ignoringOtherApps: true)
        openSettings()
    }
}

/// A view of its own so a typing frame or blink redraws only him, not the whole menu, which stays in memory
/// and keeps updating after it closes.
private struct HeaderClawd: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ClawdView(pose: Clawd.pose(for: model))
            .help("Clawd: \(Clawd.mood(for: model).label)")
    }
}

struct StatusDot: View {
    /// none, minor, major, critical, maintenance (Statuspage indicators)
    let state: String?
    var size: CGFloat = 10

    var color: Color {
        switch state {
        case "none": return .green
        case "minor": return .yellow
        case "major": return .orange
        case "critical": return .red
        case "maintenance": return .blue
        default: return .gray
        }
    }

    var body: some View {
        Circle().fill(color).frame(width: size, height: size)
    }
}

/// Session hero, weekly limits, this week's split by surface, and extra usage.
struct LimitsSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        // Redraw countdowns and pace ticks while the menu stays open.
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            VStack(alignment: .leading, spacing: 12) {
                if let session = model.session {
                    LimitHero(limit: session, pace: model.pace(for: session), stale: model.isStale)
                }
                let weeklies = model.limits.filter { $0.kind != .session }
                if !weeklies.isEmpty || breakdown != nil || model.usage?.extraSpend != nil {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            CardLabel("Weekly limits")
                            Spacer()
                            if let weekly = model.weekly, let resets = weekly.resetsAt {
                                Text("in \(Formatting.countdown(to: resets))")
                                    .font(.system(size: 10)).foregroundStyle(CardTheme.tertiary)
                            }
                        }
                        ForEach(weeklies) { limit in
                            LimitRow(limit: limit, pace: model.pace(for: limit))
                        }
                        if let breakdown {
                            if !weeklies.isEmpty { CardHairline() }
                            VStack(alignment: .leading, spacing: 6) {
                                Text("This week by surface")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(CardTheme.secondary)
                                StackedShareBar(segments: breakdown)
                            }
                        }
                        if let extra = model.usage?.extraSpend {
                            CardHairline()
                            ShareRow(title: "Extra usage",
                                     value: Formatting.currency(extra.used, code: extra.currency),
                                     detail: extra.limit.map { "of \(Formatting.currency($0, code: extra.currency, cents: false))" } ?? "no cap",
                                     fraction: extra.limit.map { extra.used / $0 } ?? 0,
                                     color: GaugeStyle.brand)
                        }
                    }
                    .cardPanel(cornerRadius: 16, padding: 14)
                }
            }
        }
    }

    private static let surfaceColors: [String: Color] = [
        "claude_code": GaugeStyle.brand,
        "chat": Color(red: 0.55, green: 0.70, blue: 1.0),
        "cowork": Color(red: 0.72, green: 0.58, blue: 1.0),
    ]

    private var breakdown: [StackedShareBar.Segment]? {
        guard let rows = model.usage?.sevenDayBreakdown?.rows, rows.contains(where: { ($0.percent ?? 0) > 0 }) else { return nil }
        return rows.map { row in
            StackedShareBar.Segment(id: row.key, title: row.displayName ?? row.key.capitalized,
                                    fraction: (row.percent ?? 0) / 100,
                                    color: Self.surfaceColors[row.key] ?? .white.opacity(0.45))
        }
    }
}

/// Saved readings: the last 24 hours of the session limit, or four weeks of the weekly limit.
struct HistorySection: View {
    @Environment(AppModel.self) private var model
    @AppStorage("historyRange") private var range = "session"
    var previewHover: CGFloat? = nil

    var body: some View {
        let isSession = range == "session"
        let limit = isSession ? model.session : model.weekly
        let end = Date()
        let start = end.addingTimeInterval(isSession ? -86_400 : -28 * 86_400)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                CardLabel("History")
                Spacer()
                Picker("", selection: $range) {
                    Text("Session · 24h").tag("session")
                    Text("Weekly · 4 wk").tag("weekly")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
            }
            if let limit {
                let points = model.history.series(limit.id, since: start.addingTimeInterval(-3_600))
                if points.count < 2 {
                    Text("History builds up as the app runs: one reading every refresh while usage changes.")
                        .font(.system(size: 11))
                        .foregroundStyle(CardTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .cardPanel(cornerRadius: 12, padding: 12)
                } else {
                    UtilizationChart(points: points, resets: model.history.resets(limit.id, since: start),
                                     start: start, end: end, accent: GaugeStyle.brand,
                                     maxGap: isSession ? 45 * 60 : 3 * 3_600, previewHover: previewHover)
                        .id(model.historyVersion)
                        .cardPanel(cornerRadius: 14, padding: 12)
                }
            }
        }
    }
}

/// What Claude Code on this Mac has used, from its session logs, priced at API rates.
struct LocalSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let local = model.local {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    CardLabel("Claude Code on this Mac")
                    Spacer()
                    if model.isScanning { ProgressView().controlSize(.mini) }
                    else if let last = local.lastActivity {
                        Text("active \(Formatting.relativeString(last))")
                            .font(.system(size: 10)).foregroundStyle(CardTheme.tertiary)
                    }
                }
                HStack(spacing: 8) {
                    tile("Today", local.today)
                    tile("7 days", local.last7)
                    tile("30 days", local.last30)
                }
                .fixedSize(horizontal: false, vertical: true)

                DayBarChart(days: local.days, value: { $0.cost }, format: { Formatting.currency($0, cents: $0 < 100) },
                            accent: GaugeStyle.brand, label: "API-equivalent cost per day")
                    .cardPanel(cornerRadius: 14, padding: 12)

                if model.showEnergy {
                    FootprintPanel(local: local)
                }

                if !local.byModel.isEmpty {
                    shares("Models", local.byModel.prefix(3), total: local.last30)
                }
                if !local.byProject.isEmpty {
                    shares("Projects", local.byProject.prefix(4), total: local.last30)
                }
                Text("Estimated from Claude Code's logs at API list prices, as a sense of scale: your plan isn't billed this way.\(local.last30.unpriced > 0 ? " Some models have no known price and are left out." : "")")
                    .font(.system(size: 10))
                    .foregroundStyle(CardTheme.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func tile(_ title: String, _ totals: TokenTotals) -> some View {
        StatTile(title: title, value: Formatting.currency(totals.cost, cents: totals.cost < 100),
                 detail: "\(Formatting.tokens(totals.fresh)) tokens")
            .help("\(totals.requests.formatted()) requests · \(totals.input.formatted()) input, \(totals.output.formatted()) output, \((totals.cacheWrite5m + totals.cacheWrite1h).formatted()) cache-write and \(totals.cacheRead.formatted()) cache-read tokens")
    }

    private func shares(_ title: String, _ items: ArraySlice<LocalStats.Share>, total: TokenTotals) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(CardTheme.secondary)
            ForEach(Array(items)) { item in
                ShareRow(title: item.name, value: Formatting.currency(item.totals.cost, cents: item.totals.cost < 100),
                         detail: "\(Formatting.tokens(item.totals.fresh)) tok",
                         fraction: total.cost > 0 ? item.totals.cost / total.cost : Double(item.totals.fresh) / Double(max(1, total.fresh)),
                         color: GaugeStyle.brand.opacity(0.85))
            }
        }
        .cardPanel(cornerRadius: 14, padding: 14)
    }
}

/// Roughly how much electricity Claude Code's requests took, and everyday things that use as much.
/// The estimated electricity and cooling water behind Claude Code's tokens. How it's estimated, and the
/// caveats, are in Settings next to the switch that hides it.
struct FootprintPanel: View {
    let local: LocalStats
    @AppStorage("energyRange") private var range = "today"
    /// Which comparisons show, out of those that fit: new each time the menu opens, steady while it's open.
    @State private var seed = UInt64.random(in: .min ... .max)

    private var totals: TokenTotals {
        switch range {
        case "7": return local.last7
        case "30": return local.last30
        default: return local.today
        }
    }

    private var period: String {
        switch range {
        case "7": return "in the last 7 days"
        case "30": return "in the last 30 days"
        default: return "today"
        }
    }

    var body: some View {
        let totals = totals
        let liters = Energy.coolingLiters(forJoules: totals.energy)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Footprint")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(CardTheme.secondary)
                Spacer()
                Picker("", selection: $range) {
                    Text("Today").tag("today")
                    Text("7 days").tag("7")
                    Text("30 days").tag("30")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.mini)
                .fixedSize()
            }
            if totals.energy > 0 {
                HStack(alignment: .top, spacing: 12) {
                    figure("≈ \(Energy.formatElectric(totals.energy))", "electricity", color: .primary)
                        .help("About \(Energy.format(totals.energy)). \(Formatting.tokens(totals.output)) output, \(Formatting.tokens(totals.input + totals.cacheWrite5m + totals.cacheWrite1h)) input and cache-write, and \(Formatting.tokens(totals.cacheRead)) cache-read tokens. Generating output takes the most energy per token; cache reads the least.")
                    figure("≈ \(Energy.formatWater(liters))", "cooling water", color: GaugeStyle.water)
                        .help("Water evaporated cooling the data center. Counting the water power plants use to make the electricity, it's roughly 3 to 5 times as much.")
                }
                Text("From \(Formatting.tokens(totals.fresh)) tokens \(period). That's about as much as:")
                    .font(.system(size: 11))
                    .foregroundStyle(CardTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(Energy.analogies(for: totals.energy, limit: 2, seed: seed)) { row($0, tint: GaugeStyle.brand) }
                    ForEach(Energy.waterAnalogies(forLiters: liters, seed: seed &+ 1)) { row($0, tint: GaugeStyle.water) }
                }
            } else {
                Text("No Claude Code requests \(range == "today" ? "yet today" : "in this period").")
                    .font(.system(size: 11))
                    .foregroundStyle(CardTheme.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardPanel(cornerRadius: 14, padding: 14)
        // The menu's window comes forward each time it opens. Other windows (Settings) do too, which only
        // reshuffles a panel nobody is looking at.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            seed = UInt64.random(in: .min ... .max)
        }
    }

    private func figure(_ value: String, _ label: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value)
                .font(.system(size: 20, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(color)
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(CardTheme.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ analogy: Energy.Analogy, tint: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: analogy.symbol)
                .font(.system(size: 11))
                .foregroundStyle(tint)
                .frame(width: 16)
            Text(analogy.text)
                .font(.system(size: 12))
        }
    }
}
