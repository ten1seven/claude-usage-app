import Foundation
import Observation
import ServiceManagement
import AppKit

/// A line in the Messages section.
struct StatusMessage: Identifiable, Equatable {
    enum Kind: Equatable {
        case incident, maintenance, auth, limit, pace, signIn, error

        var symbol: String {
            switch self {
            case .incident: return "exclamationmark.triangle.fill"
            case .maintenance: return "wrench.and.screwdriver.fill"
            case .auth: return "key.fill"
            case .limit: return "gauge.with.dots.needle.100percent"
            case .pace: return "chart.line.uptrend.xyaxis"
            case .signIn: return "person.badge.clock.fill"
            case .error: return "wifi.exclamationmark"
            }
        }
    }

    enum Action: Equatable {
        case open(URL)
        case renew
    }

    var id: String
    var kind: Kind
    var title: String
    var detail: String?
    var date: Date?
    var action: Action?
}

enum AuthState: Equatable {
    case unknown
    case ok
    /// The access token lapsed and couldn't be renewed (yet).
    case expired
    /// No Claude Code sign-in on this Mac.
    case missing
}

/// Which number the menu bar shows.
enum MenuBarMetric: String, CaseIterable, Identifiable {
    case session, weekly, highest
    var id: String { rawValue }
    var label: String {
        switch self {
        case .session: return "Session (5-hour)"
        case .weekly: return "Weekly"
        case .highest: return "Whichever is highest"
        }
    }
}

@MainActor
@Observable
final class AppModel {
    // MARK: Data

    var usage: OAuthUsage? { didSet { limits = usage?.displayLimits ?? [] } }
    /// `usage`'s limits, worked out once per refresh: that parses dates, and the menu bar reads these constantly.
    private(set) var limits: [UsageLimit] = []
    var profile: OAuthProfile?
    var credential: ClaudeCredential?
    var status: StatusPageSummary?
    var local: LocalStats?
    /// Claude Code sessions running on this Mac.
    var sessions: [ActiveSession] = []
    /// Clawd's typing frame and blink, advanced by the animation loop.
    var clawdFrame = 0
    var clawdBlink = false
    let history: HistoryStore
    /// Bumped when history changes, so views reading `history` (a plain class) redraw.
    private(set) var historyVersion = 0

    var authState: AuthState = .unknown
    var lastError: String?
    var lastRefresh: Date?
    /// When `usage` was last fetched successfully (it can be older than `lastRefresh` when the token lapsed).
    var usageFetchedAt: Date?
    var isRefreshing = false
    var isRenewing = false
    var isScanning = false
    var renewError: String?
    var cliPath: String?

    // MARK: Settings

    private let defaults = UserDefaults.standard

    var refreshInterval: Int { didSet { defaults.set(refreshInterval, forKey: "refreshInterval") } }
    var showPercentInMenuBar: Bool { didSet { defaults.set(showPercentInMenuBar, forKey: "showPercentInMenuBar") } }
    var menuBarMetric: MenuBarMetric { didSet { defaults.set(menuBarMetric.rawValue, forKey: "menuBarMetric") } }
    var clawdStyle: ClawdStyle { didSet { defaults.set(clawdStyle.rawValue, forKey: "clawdStyle") } }
    /// Clawd's body fills left to right with the limit the menu bar follows.
    var fillClawd: Bool { didSet { defaults.set(fillClawd, forKey: "fillClawd") } }
    /// Clawd types while a session works and blinks now and then.
    var animateClawd: Bool {
        didSet {
            defaults.set(animateClawd, forKey: "animateClawd")
            if !animateClawd { clawdFrame = 0; clawdBlink = false }
        }
    }
    var autoRenew: Bool { didSet { defaults.set(autoRenew, forKey: "autoRenew") } }
    var showSessions: Bool {
        didSet {
            defaults.set(showSessions, forKey: "showSessions")
            if showSessions { Task { await scanSessions() } }
        }
    }
    /// A line under each session saying what it's doing; idle sessions show your latest prompt.
    var showSessionActivity: Bool {
        didSet {
            defaults.set(showSessionActivity, forKey: "showSessionActivity")
            Task { await scanSessions() }
        }
    }
    var showLocalStats: Bool {
        didSet {
            defaults.set(showLocalStats, forKey: "showLocalStats")
            if showLocalStats { Task { await scanLogs(force: true) } } else { local = nil }
        }
    }
    /// Estimated electricity behind Claude Code's requests, with everyday comparisons.
    var showEnergy: Bool { didSet { defaults.set(showEnergy, forKey: "showEnergy") } }
    var cliPathOverride: String {
        didSet {
            defaults.set(cliPathOverride, forKey: "cliPathOverride")
            Task { cliPath = await ClaudeCLI.locate(override: cliPathOverride) }
        }
    }
    var notifyOnUsage: Bool {
        didSet {
            defaults.set(notifyOnUsage, forKey: "notifyOnUsage")
            if notifyOnUsage { Task { await checkNotificationPermission(request: true) } }
        }
    }
    /// Percentages that trigger an alert, once per window.
    var alertThresholds: [Int] { didSet { defaults.set(alertThresholds, forKey: "alertThresholds") } }
    var notifyOnPace: Bool { didSet { defaults.set(notifyOnPace, forKey: "notifyOnPace") } }
    var notifyOnReset: Bool { didSet { defaults.set(notifyOnReset, forKey: "notifyOnReset") } }
    var notifyOnIncident: Bool { didSet { defaults.set(notifyOnIncident, forKey: "notifyOnIncident") } }
    var launchAtLogin: Bool { didSet { applyLaunchAtLogin() } }
    var launchAtLoginError: String?
    var notificationsDenied = false

    // MARK: Private state

    /// Alert key → when it was sent, so each alert fires once per window.
    private var notified: [String: Double]
    private var pollTask: Task<Void, Never>?
    private var sessionTask: Task<Void, Never>?
    private var animationTask: Task<Void, Never>?
    private var lastRenewAttempt: Date?
    private var lastProfileFetch: Date?
    private var lastScan: Date?
    private var retryAfter: Date?
    private let isLive: Bool
    @ObservationIgnored private var sessionWatcher: FolderWatcher?

    init(startPolling: Bool = true) {
        isLive = startPolling
        history = HistoryStore(persist: startPolling)
        refreshInterval = defaults.object(forKey: "refreshInterval") as? Int ?? 300
        showPercentInMenuBar = defaults.object(forKey: "showPercentInMenuBar") as? Bool ?? true
        menuBarMetric = MenuBarMetric(rawValue: defaults.string(forKey: "menuBarMetric") ?? "") ?? .session
        clawdStyle = ClawdStyle(rawValue: defaults.string(forKey: "clawdStyle") ?? "") ?? .monochrome
        fillClawd = defaults.object(forKey: "fillClawd") as? Bool ?? true
        animateClawd = defaults.object(forKey: "animateClawd") as? Bool ?? true
        autoRenew = defaults.object(forKey: "autoRenew") as? Bool ?? true
        showLocalStats = defaults.object(forKey: "showLocalStats") as? Bool ?? true
        showSessions = defaults.object(forKey: "showSessions") as? Bool ?? true
        showEnergy = defaults.object(forKey: "showEnergy") as? Bool ?? true
        showSessionActivity = defaults.object(forKey: "showSessionActivity") as? Bool ?? true
        cliPathOverride = defaults.string(forKey: "cliPathOverride") ?? ""
        notifyOnUsage = defaults.object(forKey: "notifyOnUsage") as? Bool ?? true
        alertThresholds = defaults.array(forKey: "alertThresholds") as? [Int] ?? [75, 90, 100]
        notifyOnPace = defaults.object(forKey: "notifyOnPace") as? Bool ?? true
        notifyOnReset = defaults.object(forKey: "notifyOnReset") as? Bool ?? false
        notifyOnIncident = defaults.object(forKey: "notifyOnIncident") as? Bool ?? true
        notified = defaults.dictionary(forKey: "notifiedAlerts") as? [String: Double] ?? [:]
        launchAtLogin = SMAppService.mainApp.status == .enabled
        guard startPolling else { return }
        Notifier.shared.onOpen = { NSApp.activate(ignoringOtherApps: true) }
        Task { await checkNotificationPermission(request: notifyOnUsage) }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { NotchbarBridge.remove() }
        }
        self.startPolling()
    }

    // MARK: Derived

    var session: UsageLimit? { limits.first { $0.kind == .session } }
    var weekly: UsageLimit? { limits.first { $0.kind == .weekly } }
    var modelLimits: [UsageLimit] { limits.filter { $0.kind == .weeklyModel } }

    var hasUsage: Bool { usage != nil }

    /// The usage is from an earlier refresh because the latest one couldn't get through.
    var isStale: Bool {
        guard let usageFetchedAt else { return false }
        return Date().timeIntervalSince(usageFetchedAt) > Double(refreshInterval) * 2 + 60
    }

    /// The limit the menu bar number follows.
    var menuBarLimit: UsageLimit? {
        switch menuBarMetric {
        case .session: return session ?? weekly
        case .weekly: return weekly ?? session
        case .highest: return limits.max { $0.fraction < $1.fraction }
        }
    }

    /// Accent for the menu's glow and the hero gauge.
    var accentFraction: Double? { limits.map(\.fraction).max() }

    func pace(for limit: UsageLimit) -> Pace? {
        _ = historyVersion
        let lookback: TimeInterval = limit.kind == .session ? 3 * 3_600 : 3 * 86_400
        return Pace.estimate(limit, history: history.series(limit.id, since: Date().addingTimeInterval(-lookback)))
    }

    var planLabel: String? {
        if let label = profile?.planLabel { return label }
        // Before the profile loads, the credential knows the plan too.
        guard let credential else { return nil }
        var parts: [String] = []
        if let type = credential.subscriptionType, ["team", "enterprise"].contains(type) { parts.append(type.capitalized) }
        if let tier = credential.rateLimitTier, let match = tier.firstMatch(of: /max_(\d+)x/) { parts.append("Max \(match.1)x") }
        else if credential.subscriptionType == "pro" { parts.append("Pro") }
        else if credential.subscriptionType == "max" { parts.append("Max") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var accountLabel: String? {
        guard let profile else { return nil }
        if profile.organization?.organizationType == "claude_team" || profile.organization?.organizationType == "claude_enterprise" {
            return profile.organization?.name
        }
        return profile.account?.displayName ?? profile.account?.email
    }

    var messages: [StatusMessage] {
        var result: [StatusMessage] = []
        let now = Date()

        // Without any usage to show, the menu's own panel explains sign-in problems.
        switch usage == nil ? .unknown : authState {
        case .missing:
            result.append(StatusMessage(id: "auth.missing", kind: .auth, title: "Sign in to Claude Code",
                                        detail: "Run `claude` in Terminal and sign in with your Claude account. This app reads that sign-in.", action: nil))
        case .expired:
            let detail = renewError.map { "Renewing didn't work: \($0)" }
                ?? (cliPath == nil ? "Couldn't find the `claude` command. Run `claude` in Terminal once, or set its path in Settings."
                    : "Run any `claude` command, or click to renew now (sends a tiny Haiku request).")
            result.append(StatusMessage(id: "auth.expired", kind: .auth, title: "Claude Code sign-in needs renewing",
                                        detail: detail, action: cliPath == nil ? nil : .renew))
        default: break
        }

        if let ends = credential?.refreshTokenExpiresAt, ends.timeIntervalSince(now) < 5 * 86_400 {
            let ended = ends <= now
            result.append(StatusMessage(id: "signin.ends", kind: .signIn,
                                        title: ended ? "Claude Code sign-in has ended" : "Claude Code sign-in ends \(Formatting.resetTime(ends))",
                                        detail: "Run `claude auth login` in Terminal\(ended ? "" : " before then") to keep usage updating.",
                                        date: nil, action: nil))
        }

        for incident in status?.openIncidents ?? [] {
            result.append(StatusMessage(id: "incident.\(incident.id)", kind: .incident, title: incident.name,
                                        detail: incident.latestUpdate?.body,
                                        date: Formatting.parseISO(incident.updatedAt ?? incident.createdAt),
                                        action: incident.link.map { .open($0) }))
        }
        for maintenance in status?.scheduledMaintenances ?? [] where maintenance.status != "completed" {
            let start = Formatting.parseISO(maintenance.scheduledFor)
            guard maintenance.status == "in_progress" || (start.map { $0.timeIntervalSince(now) < 86_400 } ?? false) else { continue }
            let when = maintenance.status == "in_progress" ? "In progress" : start.map { "Starts \(Formatting.resetTime($0))" }
            result.append(StatusMessage(id: "maintenance.\(maintenance.id)", kind: .maintenance, title: maintenance.name,
                                        detail: when, date: nil, action: maintenance.link.map { .open($0) }))
        }

        for limit in limits {
            let resets = limit.resetsAt.map { "Resets \(Formatting.resetTime($0)) (in \(Formatting.countdown(to: $0)))." } ?? ""
            if limit.fraction >= 1 {
                result.append(StatusMessage(id: "limit.\(limit.id)", kind: .limit, title: "\(limit.title) limit reached",
                                            detail: resets + (usage?.extraSpend != nil ? " Extra usage covers you until then." : ""), action: nil))
            } else if limit.fraction >= 0.9 || (limit.severity.map { $0 != "normal" } ?? false) {
                result.append(StatusMessage(id: "limit.\(limit.id)", kind: .limit,
                                            title: "\(limit.title) limit at \(Formatting.percent(limit.fraction))", detail: resets, action: nil))
            } else if let pace = pace(for: limit), let hits = pace.hitsLimitAt, limit.fraction >= 0.2 {
                result.append(StatusMessage(id: "pace.\(limit.id)", kind: .pace,
                                            title: "\(limit.title) on pace to run out \(Formatting.resetTime(hits))",
                                            detail: limit.resetsAt.map { "That's \(Formatting.countdown(to: $0, from: hits)) before it resets." }, action: nil))
            }
        }
        if let extra = usage?.extraSpend, let cap = extra.limit, extra.used >= cap {
            result.append(StatusMessage(id: "extra.cap", kind: .limit, title: "Extra usage limit reached",
                                        detail: "\(Formatting.currency(extra.used, code: extra.currency)) of \(Formatting.currency(cap, code: extra.currency)) this month.",
                                        action: .open(URL(string: "https://claude.ai/settings/usage")!)))
        }
        if let lastError, authState == .ok {
            result.append(StatusMessage(id: "error", kind: .error, title: "Last refresh failed", detail: lastError, date: lastRefresh, action: nil))
        }
        return result
    }

    // MARK: Refresh

    func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.refresh()
                NotchbarBridge.publish(self)
                try? await Task.sleep(for: .seconds(self.refreshInterval))
            }
        }
        // Session files are a handful of small local reads, so they're checked far more often than the API.
        sessionTask?.cancel()
        sessionTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.scanSessions()
                NotchbarBridge.publish(self)
                self.watchSessions()
                try? await Task.sleep(for: .seconds(10))
            }
        }
        animationTask?.cancel()
        animationTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.animateClawdStep()
            }
        }
    }

    /// With Notchbar installed, publishes the moment a session starts or stops instead of at the next scan, so
    /// its desktop pet reacts in time. Checked on every scan: Notchbar can come and go.
    private func watchSessions() {
        guard NotchbarBridge.folder != nil else { sessionWatcher = nil; return }
        guard sessionWatcher == nil else { return }
        sessionWatcher = FolderWatcher(SessionScanner.directories) { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                await self.scanSessions()
                NotchbarBridge.publish(self)
            }
        }
    }

    /// Ends a session's process: a normal quit (SIGTERM) first, then SIGKILL if it's still running after 5 s.
    /// The conversation stays on disk. Returns false if the process was already gone or couldn't be signalled.
    @discardableResult
    func endSession(_ session: ActiveSession) async -> Bool {
        guard SessionScanner.isRunning(pid: session.pid, startedAt: session.startedAt) else {
            await scanSessions()
            return false
        }
        guard kill(session.pid, SIGTERM) == 0 else { return false }
        sessions.removeAll { $0.id == session.id }
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(250))
            if !SessionScanner.isRunning(pid: session.pid, startedAt: session.startedAt) { break }
        }
        if SessionScanner.isRunning(pid: session.pid, startedAt: session.startedAt) {
            kill(session.pid, SIGKILL)
            try? await Task.sleep(for: .milliseconds(300))
        }
        await scanSessions()
        return true
    }

    /// Sessions are scanned even with the section hidden: Clawd's working pose depends on them.
    func scanSessions() async {
        guard isLive else { return }
        let found = await SessionScanner.scan(includeActivity: showSessions && showSessionActivity)
        if found != sessions { sessions = found }
    }

    /// One step of Clawd's animation: a typing frame every 0.45 s while a session works, otherwise a short
    /// blink every few seconds. Each step redraws only the menu bar image.
    private func animateClawdStep() async {
        guard animateClawd else {
            try? await Task.sleep(for: .seconds(2))
            return
        }
        let mood = Clawd.mood(for: self)
        if mood == .working {
            clawdFrame = (clawdFrame + 1) % 2
            try? await Task.sleep(for: .milliseconds(450))
            return
        }
        if clawdFrame != 0 { clawdFrame = 0 }
        try? await Task.sleep(for: .seconds(Double.random(in: 3.5...7)))
        guard animateClawd, Clawd.mood(for: self).blinks else { return }
        clawdBlink = true
        try? await Task.sleep(for: .milliseconds(150))
        clawdBlink = false
    }

    func refresh() async {
        guard isLive, !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false; lastRefresh = Date() }

        async let statusResult = try? StatusAPI.summary()
        if cliPath == nil { cliPath = await ClaudeCLI.locate(override: cliPathOverride) }
        await refreshUsage()
        if let summary = await statusResult { status = summary }
        notifyIncidents()
        Task { await scanLogs() }
    }

    private func refreshUsage() async {
        if let retryAfter, retryAfter > Date() { return }
        do {
            credential = try await ClaudeCredentials.read()
        } catch {
            credential = nil
            authState = .missing
            return
        }
        if credential?.isExpired == true {
            guard await renewIfAllowed() else { authState = .expired; return }
        }
        guard let token = credential?.accessToken else { return }

        do {
            try await fetch(token: token)
        } catch APIError.unauthorized {
            // Revoked, or expired early: renew once and retry.
            if await renewIfAllowed(), let token = credential?.accessToken {
                do { try await fetch(token: token) } catch { handle(error) }
            } else {
                authState = .expired
            }
        } catch {
            handle(error)
        }
    }

    private func fetch(token: String) async throws {
        let api = UsageAPI(token: token)
        let usage = try await api.usage()
        self.usage = usage
        usageFetchedAt = Date()
        authState = .ok
        lastError = nil
        renewError = nil
        history.record(usage.displayLimits)
        historyVersion += 1
        notifyUsage()
        if profile == nil || (lastProfileFetch.map { Date().timeIntervalSince($0) > 3_600 } ?? true) {
            if let profile = try? await api.profile() {
                self.profile = profile
                lastProfileFetch = Date()
            }
        }
    }

    private func handle(_ error: Error) {
        if case APIError.rateLimited(let retry) = error {
            retryAfter = Date().addingTimeInterval(retry ?? 120)
        }
        lastError = error.localizedDescription
    }

    /// Renews through the CLI if allowed and not tried in the last 15 minutes. Returns whether a fresh
    /// token is now in hand.
    private func renewIfAllowed() async -> Bool {
        guard autoRenew else { return false }
        if let last = lastRenewAttempt, Date().timeIntervalSince(last) < 15 * 60 { return false }
        return await renew()
    }

    /// Asks the CLI to renew its token, then re-reads it.
    @discardableResult
    func renew() async -> Bool {
        guard !isRenewing else { return false }
        if cliPath == nil { cliPath = await ClaudeCLI.locate(override: cliPathOverride) }
        guard let cliPath else {
            renewError = "Couldn't find the `claude` command."
            return false
        }
        isRenewing = true
        lastRenewAttempt = Date()
        defer { isRenewing = false }
        do {
            try await ClaudeCLI.renewToken(cliPath: cliPath)
            credential = try await ClaudeCredentials.read()
            guard credential?.isExpired == false else {
                renewError = "The sign-in is still expired. Run `claude auth login` in Terminal."
                return false
            }
            renewError = nil
            return true
        } catch {
            renewError = error.localizedDescription
            return false
        }
    }

    /// Renew button: renew, then refresh straight away.
    func renewNow() async {
        lastRenewAttempt = nil
        if await renew() { await refresh() }
    }

    func scanLogs(force: Bool = false) async {
        guard showLocalStats, !isScanning else { return }
        if !force, let lastScan, Date().timeIntervalSince(lastScan) < 60 { return }
        isScanning = true
        local = await LogScanner.shared.scan()
        lastScan = Date()
        isScanning = false
    }

    // MARK: Notifications

    private func notifyUsage() {
        guard notifyOnUsage, let usage else { return }
        for limit in usage.displayLimits {
            let window = "\(limit.id)|\(Int(limit.resetsAt?.timeIntervalSince1970 ?? 0))"
            let resets = limit.resetsAt.map { "Resets \(Formatting.resetTime($0)) (in \(Formatting.countdown(to: $0)))." } ?? ""
            let name = limit.kind == .weeklyModel ? "\(limit.title) weekly" : limit.title

            // The highest threshold crossed, once per window; a lower one never follows a higher one.
            let percent = limit.fraction * 100
            if let level = alertThresholds.sorted(by: >).first(where: { percent >= Double($0) }) {
                let key = "level|\(window)"
                let sent = Int(notified[key] ?? 0)
                if level > sent {
                    let title = level >= 100 ? "\(name) limit reached" : "\(name) limit at \(Formatting.percent(limit.fraction))"
                    Notifier.shared.post(id: limit.id, title: title, body: resets)
                    notified[key] = Double(level)
                }
            }

            if notifyOnPace, limit.fraction >= 0.25, limit.fraction < 0.9, let pace = pace(for: limit), let hits = pace.hitsLimitAt {
                let key = "pace|\(window)"
                if notified[key] == nil {
                    Notifier.shared.post(id: "pace.\(limit.id)", title: "\(name) limit on pace to run out",
                                         body: "At this rate you'll reach it \(Formatting.resetTime(hits)), \(limit.resetsAt.map { "\(Formatting.countdown(to: $0, from: hits)) before it resets." } ?? "before it resets.")")
                    notified[key] = Date().timeIntervalSince1970
                }
            }
        }

        if notifyOnReset {
            let samples = history.samples
            if samples.count >= 2 {
                let previous = samples[samples.count - 2], latest = samples[samples.count - 1]
                for limit in usage.displayLimits {
                    guard let before = previous.values[limit.id], before >= 0.5,
                          let oldReset = previous.resets[limit.id], let newReset = latest.resets[limit.id],
                          newReset.timeIntervalSince(oldReset) > 60 else { continue }
                    Notifier.shared.post(id: "reset.\(limit.id)", title: "\(limit.title) limit reset",
                                         body: "You're back to \(Formatting.percent(limit.fraction)).")
                }
            }
        }
        pruneNotified()
    }

    private func notifyIncidents() {
        guard notifyOnUsage, notifyOnIncident, let status else { return }
        for incident in status.openIncidents where notified["incident|\(incident.id)"] == nil {
            Notifier.shared.post(id: "incident.\(incident.id)", title: "Claude incident: \(incident.name)",
                                 body: incident.latestUpdate?.body ?? incident.status.capitalized)
            notified["incident|\(incident.id)"] = Date().timeIntervalSince1970
        }
        pruneNotified()
    }

    private func pruneNotified() {
        // Window keys end in their reset time; drop ones more than a week past it, and old incidents.
        let cutoff = Date().addingTimeInterval(-8 * 86_400).timeIntervalSince1970
        notified = notified.filter { key, value in
            if key.hasPrefix("incident|") { return value > cutoff }
            guard let reset = key.split(separator: "|").last.flatMap({ Double($0) }) else { return true }
            return reset == 0 || reset > cutoff
        }
        defaults.set(notified, forKey: "notifiedAlerts")
    }

    func sendTestNotification() {
        Task {
            guard await Notifier.shared.requestAuthorization() else {
                notificationsDenied = true
                return
            }
            let limit = session ?? UsageLimit(id: "test", kind: .session, title: "Session", fraction: 0.9,
                                              resetsAt: Date().addingTimeInterval(4_800), severity: nil, isActive: true)
            Notifier.shared.post(id: "test", title: "\(limit.title) limit at \(Formatting.percent(limit.fraction))",
                                 body: limit.resetsAt.map { "Resets \(Formatting.resetTime($0)) (in \(Formatting.countdown(to: $0)))." } ?? "This is a test.")
        }
    }

    private func checkNotificationPermission(request: Bool) async {
        if request { _ = await Notifier.shared.requestAuthorization() }
        notificationsDenied = await Notifier.shared.isDenied()
    }

    // MARK: Settings actions

    func clearHistory() {
        history.clear()
        historyVersion += 1
    }

    private func applyLaunchAtLogin() {
        guard isLive else { return }
        do {
            if launchAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            launchAtLoginError = nil
        } catch {
            launchAtLoginError = error.localizedDescription
        }
    }

    // MARK: Sample data (snapshots)

    /// A model filled with made-up data, for `--snapshot`.
    static func sample() -> AppModel {
        let model = AppModel(startPolling: false)
        let now = Date()
        let sessionReset = now.addingTimeInterval(1.6 * 3_600)
        let weeklyReset = now.addingTimeInterval(4.3 * 86_400)
        let iso: (Date) -> String = { Formatting.isoNoFraction.string(from: $0) }
        model.usage = OAuthUsage(
            fiveHour: nil, sevenDay: nil, sevenDayOpus: nil, sevenDaySonnet: nil,
            extraUsage: nil,
            spend: .init(used: .init(amountMinor: 1240, currency: "USD", exponent: 2),
                         limit: .init(amountMinor: 5000, currency: "USD", exponent: 2), percent: 25, severity: "normal", enabled: true),
            limits: [
                .init(kind: "session", group: "session", percent: 64, percentPrecise: 63.8, severity: "normal", resetsAt: iso(sessionReset), isActive: true, scope: nil),
                .init(kind: "weekly_all", group: "weekly", percent: 41, percentPrecise: 41.2, severity: "normal", resetsAt: iso(weeklyReset), isActive: false, scope: nil),
                .init(kind: "weekly_scoped", group: "weekly", percent: 18, percentPrecise: 18, severity: "normal", resetsAt: iso(weeklyReset), isActive: false,
                      scope: .init(model: .init(id: nil, displayName: "Fable"), surface: nil)),
            ],
            sevenDayBreakdown: .init(asOf: nil, windowStartedAt: nil, rows: [
                .init(key: "claude_code", displayName: "Claude Code", percent: 71, percentOfLimit: 29),
                .init(key: "chat", displayName: "Chats", percent: 17, percentOfLimit: 7),
                .init(key: "cowork", displayName: "Cowork", percent: 12, percentOfLimit: 5),
                .init(key: "other", displayName: "Other", percent: 0, percentOfLimit: 0),
            ]))
        model.profile = OAuthProfile(account: .init(email: nil, displayName: "Sample", fullName: nil, hasClaudeMax: false, hasClaudePro: false),
                                     organization: .init(name: "Acme Studio", organizationType: "claude_team", rateLimitTier: "default_claude_max_5x",
                                                         seatTier: nil, subscriptionStatus: "active"))
        model.authState = .ok
        model.usageFetchedAt = now
        model.lastRefresh = now
        model.status = try? UsageAPI.decoder.decode(StatusPageSummary.self, from: Data("""
        {"status":{"indicator":"none","description":"All Systems Operational"},"components":[],"incidents":[],"scheduled_maintenances":[]}
        """.utf8))

        // Two weeks of history: weekly climbing with a reset, sessions filling and resetting.
        var samples: [UsageSample] = []
        let start = now.addingTimeInterval(-14 * 86_400)
        var time = start
        var weeklyEnd = weeklyReset.addingTimeInterval(-14 * 86_400)
        while weeklyEnd < start { weeklyEnd += 7 * 86_400 }
        while time <= now {
            if time > weeklyEnd { weeklyEnd += 7 * 86_400 }
            let weekProgress = 1 - weeklyEnd.timeIntervalSince(time) / (7 * 86_400)
            let hour = Calendar.current.component(.hour, from: time)
            let sessionPhase = Double(Int(time.timeIntervalSince1970) % (5 * 3_600)) / (5 * 3_600)
            let working = (9...18).contains(hour)
            let weeklyValue = weekProgress * 0.75 * (time > now.addingTimeInterval(-86_400 * 4) ? 0.95 : 1)
            let sessionValue = working ? min(0.95, sessionPhase * 0.9) : 0.02
            let sessionEnd = time.addingTimeInterval((1 - sessionPhase) * 5 * 3_600)
            samples.append(UsageSample(date: time,
                                       values: ["session:Session": sessionValue, "weekly_all:Weekly": weeklyValue, "weekly_scoped:Fable": weeklyValue * 0.4],
                                       resets: ["session:Session": sessionEnd, "weekly_all:Weekly": weeklyEnd, "weekly_scoped:Fable": weeklyEnd]))
            time += 20 * 60
        }
        samples.append(UsageSample(date: now, values: ["session:Session": 0.638, "weekly_all:Weekly": 0.412, "weekly_scoped:Fable": 0.18],
                                   resets: ["session:Session": sessionReset, "weekly_all:Weekly": weeklyReset, "weekly_scoped:Fable": weeklyReset]))
        model.history.replace(with: samples)

        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let days = (0..<30).map { offset -> LocalStats.Day in
            let date = calendar.date(byAdding: .day, value: offset - 29, to: today)!
            let weekday = calendar.component(.weekday, from: date)
            let scale = (weekday == 1 || weekday == 7) ? 0.15 : (0.5 + 0.5 * sin(Double(offset) / 3).magnitude)
            let output = Int(scale * 380_000)
            var totals = TokenTotals(input: Int(scale * 9_000), output: output, cacheWrite5m: 0, cacheWrite1h: Int(scale * 2_400_000),
                                     cacheRead: Int(scale * 48_000_000), requests: Int(scale * 900))
            totals.cost = Double(totals.input) * 4e-6 + Double(output) * 20e-6 + Double(totals.cacheWrite1h) * 8e-6 + Double(totals.cacheRead) * 0.2e-6
            totals.energy = Energy.joules(input: totals.input, output: output, cacheWrite: totals.cacheWrite1h,
                                          cacheRead: totals.cacheRead, model: "claude-opus-5-5")
            return LocalStats.Day(date: date, totals: totals)
        }
        let total = days.reduce(TokenTotals(), { $0 + $1.totals })
        func share(_ name: String, _ part: Double) -> LocalStats.Share {
            var totals = total
            totals.cost *= part; totals.energy *= part; totals.output = Int(Double(totals.output) * part); totals.input = Int(Double(totals.input) * part)
            totals.cacheWrite1h = Int(Double(totals.cacheWrite1h) * part); totals.cacheRead = Int(Double(totals.cacheRead) * part)
            return LocalStats.Share(name: name, totals: totals)
        }
        model.local = LocalStats(days: days,
                                 byModel: [share("Opus 5.5", 0.82), share("Fable 5.2", 0.15), share("Haiku 5.5", 0.03)],
                                 byProject: [share("storefront", 0.46), share("claude-usage-app", 0.31), share("design-system", 0.15), share("Other", 0.08)],
                                 lastActivity: now.addingTimeInterval(-300), filesScanned: 128)
        model.sessions = [
            ActiveSession(id: "s1", pid: 1, hostSessionId: "local_sample-1", name: "Checkout redesign", cwd: "/Users/me/Sites/storefront", entrypoint: "claude-desktop",
                          isBusy: true, statusSince: now.addingTimeInterval(-185), startedAt: now.addingTimeInterval(-5_400),
                          model: "claude-opus-5-5", usage: share("", 0.012).totals,
                          subagents: [.init(id: "a1", type: "Explore", description: "Find every caller of the cart API", model: "claude-haiku-5-5"),
                                      .init(id: "a2", type: "general-purpose", description: "Run the checkout test suite", model: "claude-sonnet-5-5")]),
            ActiveSession(id: "s2", pid: 2, name: "Token renewal edge cases", cwd: "/Users/me/Sites/claude-usage-app", entrypoint: "cli",
                          isBusy: true, statusSince: now.addingTimeInterval(-40), startedAt: now.addingTimeInterval(-1_800),
                          model: "claude-fable-5-2", usage: share("", 0.004).totals),
            ActiveSession(id: "s3", pid: 3, hostSessionId: "local_sample-3", name: "Button component audit", cwd: "/Users/me/Sites/design-system", entrypoint: "claude-desktop",
                          isBusy: false, statusSince: now.addingTimeInterval(-1_500), startedAt: now.addingTimeInterval(-9_000),
                          model: "claude-opus-5-5", usage: share("", 0.006).totals),
        ]
        model.sessions[0].activity = SessionActivity(prompt: "Redesign the checkout flow to match the new Figma frames and keep the tests green",
                                                     step: "Waiting on an agent: Run the checkout test suite", parallelSteps: 1,
                                                     planStep: "Update the cart summary component", planProgress: (3, 6))
        model.sessions[1].activity = SessionActivity(prompt: "Why does renewal fail when the CLI is installed with nvm?",
                                                     step: "Run the renewal command with a stripped PATH", parallelSteps: 1)
        model.sessions[2].activity = SessionActivity(prompt: "Audit every Button variant against the accessibility checklist and list what fails")
        model.historyVersion += 1
        return model
    }
}

extension HistoryStore {
    /// Snapshots only.
    func replace(with samples: [UsageSample]) {
        clear()
        for sample in samples { appendRaw(sample) }
    }
}
