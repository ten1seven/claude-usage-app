import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(Updater.self) private var updater
    @Environment(\.openURL) private var openURL
    @State private var confirmClear = false

    private static let thresholdChoices = [50, 75, 80, 90, 95, 100]

    var body: some View {
        @Bindable var model = model
        Form {
            Section("Claude Code sign-in") {
                LabeledContent("Account") {
                    Text([model.accountLabel, model.planLabel].compactMap { $0 }.joined(separator: " · ").nonEmpty ?? signInSummary)
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Access token") {
                    Text(tokenSummary).foregroundStyle(model.authState == .ok ? Color.secondary : Color.orange)
                }
                if let ends = model.credential?.refreshTokenExpiresAt {
                    LabeledContent("Sign-in ends") {
                        Text("\(ends.formatted(date: .abbreviated, time: .shortened)) (in \(Formatting.countdown(to: ends)))")
                            .foregroundStyle(ends.timeIntervalSinceNow < 5 * 86_400 ? Color.orange : Color.secondary)
                    }
                }
                Toggle("Renew the token automatically when it lapses", isOn: $model.autoRenew)
                HStack {
                    Button(model.isRenewing ? "Renewing…" : "Renew Now") { Task { await model.renewNow() } }
                        .disabled(model.isRenewing || model.cliPath == nil)
                    if let error = model.renewError {
                        Text(error).font(.caption).foregroundStyle(.red).lineLimit(2)
                    }
                }
                TextField("claude command", text: $model.cliPathOverride,
                          prompt: Text(model.cliPath ?? "Not found: paste the path from `which claude`"))
                Text("Usage comes from the same endpoint Claude Code's `/usage` uses, with the sign-in the CLI keeps in your Keychain. The app only reads it. Access tokens last about 8 hours; when one lapses, renewing runs `claude -p` once with Haiku, no tools and a one-line prompt (about 850 tokens), and the CLI saves the new token itself. When the sign-in ends, run `claude auth login`.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }

            Section("Menu bar") {
                Picker("Clawd", selection: $model.clawdStyle) {
                    ForEach(ClawdStyle.allCases) { Text($0.label).tag($0) }
                }
                Toggle("Fill Clawd with usage", isOn: $model.fillClawd)
                Toggle("Animate Clawd (typing while a session works, blinking)", isOn: $model.animateClawd)
                Picker("Follow", selection: $model.menuBarMetric) {
                    ForEach(MenuBarMetric.allCases) { Text($0.label).tag($0) }
                }
                Toggle("Show percentage next to Clawd", isOn: $model.showPercentInMenuBar)
                ClawdMoodLegend()
                Text("Clawd's body fills left to right with the limit he follows, and his pose changes with it. Hover over him in the menu bar for every limit and session.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }

            Section("Notifications") {
                Toggle("Notify about usage", isOn: $model.notifyOnUsage)
                if model.notifyOnUsage {
                    LabeledContent("Alert at") {
                        HStack(spacing: 10) {
                            ForEach(Self.thresholdChoices, id: \.self) { value in
                                Toggle("\(value)%", isOn: Binding(
                                    get: { model.alertThresholds.contains(value) },
                                    set: { on in
                                        var set = Set(model.alertThresholds)
                                        if on { set.insert(value) } else { set.remove(value) }
                                        model.alertThresholds = set.sorted()
                                    }))
                                .toggleStyle(.checkbox)
                            }
                        }
                    }
                    Toggle("When a limit is on pace to run out before it resets", isOn: $model.notifyOnPace)
                    Toggle("When a limit that was half used resets", isOn: $model.notifyOnReset)
                    Toggle("When status.claude.com reports an incident", isOn: $model.notifyOnIncident)
                    Text("Each alert fires once per window for every limit: the session, the weekly limit, and model-specific weekly limits.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Send Test Notification") { model.sendTestNotification() }
                        if model.notificationsDenied {
                            Button("Open Notification Settings…") {
                                openURL(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
                            }
                        }
                    }
                    if model.notificationsDenied {
                        Text("Notifications are turned off for Claude Usage in System Settings.")
                            .font(.caption).foregroundStyle(.red)
                    }
                }
            }

            Section("Behavior") {
                Picker("Refresh every", selection: $model.refreshInterval) {
                    Text("1 minute").tag(60)
                    Text("2 minutes").tag(120)
                    Text("5 minutes").tag(300)
                    Text("15 minutes").tag(900)
                }
                .onChange(of: model.refreshInterval) { _, _ in model.startPolling() }
                Toggle("Show active Claude Code sessions", isOn: $model.showSessions)
                Toggle("Show what each session is doing (includes your latest prompt)", isOn: $model.showSessionActivity)
                    .disabled(!model.showSessions)
                Toggle("Show Claude Code activity from this Mac's logs", isOn: $model.showLocalStats)
                Text("Reads token counts from ~/.claude/projects to show daily activity, models and projects, priced at API rates. Nothing leaves your Mac.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Toggle("Estimate the energy behind those tokens", isOn: $model.showEnergy)
                    .disabled(!model.showLocalStats)
                Toggle("Launch at login", isOn: $model.launchAtLogin)
                if let error = model.launchAtLoginError {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
                HStack {
                    Text("Usage history: \(model.history.samples.count.formatted()) readings")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Clear History…", role: .destructive) { confirmClear = true }
                }
            }

            Section("Updates") {
                if updater.isAvailable {
                    Toggle("Check for updates automatically", isOn: Binding(
                        get: { updater.automaticallyChecks },
                        set: { updater.automaticallyChecks = $0 }))
                }
                HStack {
                    Text("Version \(Updater.currentVersion)").foregroundStyle(.secondary)
                    Spacer()
                    Button("Check for Updates…") { updater.checkForUpdates() }
                        .disabled(!updater.canCheckForUpdates)
                }
                if !updater.isAvailable {
                    Text("Updates are off in development builds.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            Section("About") {
                Text("The usage endpoint (api.anthropic.com/api/oauth/usage) isn't publicly documented and may change, so decoding is lenient. Limits, resets and the weekly split come from Anthropic; pace projections, history and the cost estimate are worked out on this Mac.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: min(820, (NSScreen.main?.visibleFrame.height ?? 900) - 60))
        .confirmationDialog("Clear usage history?", isPresented: $confirmClear) {
            Button("Clear History", role: .destructive) { model.clearHistory() }
        } message: {
            Text("Deletes every saved reading. The charts start over from the next refresh.")
        }
    }

    private var signInSummary: String {
        switch model.authState {
        case .missing: return "Not signed in"
        case .unknown: return "Checking…"
        default: return model.credential?.subscriptionType?.capitalized ?? "Signed in"
        }
    }

    private var tokenSummary: String {
        guard let credential = model.credential else { return model.authState == .missing ? "None" : "Checking…" }
        guard let expires = credential.expiresAt else { return "Valid" }
        if credential.isExpired { return "Expired \(Formatting.relativeString(expires))" }
        return "Valid for \(Formatting.countdown(to: expires))"
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

/// Every pose, so the menu bar icon is easy to read.
private struct ClawdMoodLegend: View {
    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], spacing: 10) {
            ForEach(ClawdMood.allCases, id: \.self) { mood in
                HStack(spacing: 10) {
                    ClawdView(mood: mood, pixel: 1.5, fill: mood == .content ? 0.4 : nil)
                        .frame(width: 40, alignment: .leading)
                    Text(mood.label).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
    }
}
