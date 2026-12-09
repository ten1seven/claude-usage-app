import SwiftUI

@main
struct ClaudeUsageApp: App {
    @State private var model: AppModel
    @State private var updater: Updater

    init() {
        DebugModes.runIfRequested()
        _model = State(initialValue: AppModel())
        _updater = State(initialValue: Updater())
    }

    var body: some Scene {
        MenuBarExtra {
            MenuView()
                .environment(model)
                .environment(updater)
        } label: {
            MenuBarLabel(model: model)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environment(model)
                .environment(updater)
        }
    }
}

struct MenuBarLabel: View {
    let model: AppModel

    var body: some View {
        // The menu bar label only reliably renders one Image plus Text, so Clawd and his gauge are one image.
        HStack(spacing: 5) {
            Image(nsImage: Clawd.menuBarImage(for: model))
            if model.showPercentInMenuBar, let limit = model.menuBarLimit {
                Text(Formatting.percent(limit.fraction))
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
            }
        }
        .opacity(model.isStale ? 0.6 : 1)
        .help(tooltip)
    }

    private var sessionLine: [String] {
        let working = model.sessions.filter(\.isBusy).count
        guard !model.sessions.isEmpty else { return [] }
        return ["Claude Code: \(working) working, \(model.sessions.count - working) idle"]
    }

    private var tooltip: String {
        let mood = "Clawd: \(Clawd.mood(for: model).label)"
        return ([mood] + model.limits.map { limit in
            "\(limit.title) \(Formatting.percent(limit.fraction))" + (limit.resetsAt.map { " · resets \(Formatting.resetTime($0))" } ?? "")
        } + sessionLine).joined(separator: "\n")
    }
}
