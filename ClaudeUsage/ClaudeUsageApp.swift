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

        // With only a MenuBarExtra and Settings, SwiftUI never delivers the URL to onOpenURL; a Window
        // scene is what makes it arrive. The borderless, launch-suppressed kind only exists from macOS 15.
        if #available(macOS 15.0, *) {
            Window("Claude Usage", id: MenuPopup.windowID) {
                MenuPopup()
                    .environment(model)
                    .environment(updater)
            }
            .windowStyle(.plain)
            .windowResizability(.contentSize)
            .defaultLaunchBehavior(.suppressed)
            .restorationBehavior(.disabled)
            // Top centre of the display, just under the menu bar: where the dropdown would hang beside a notch.
            .defaultWindowPlacement { content, context in
                let size = content.sizeThatFits(.unspecified)
                let visible = context.defaultDisplay.visibleRect
                return WindowPlacement(CGPoint(x: visible.midX - size.width / 2, y: visible.minY + 6))
            }
        }
    }
}

struct MenuBarLabel: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        // Some of this depends on the time (staleness, reset times), so check again after every refresh.
        let _ = model.lastRefresh
        // The menu bar label only reliably renders one Image plus Text, so Clawd and his gauge are one image.
        HStack(spacing: 5) {
            MenuBarClawd(model: model)
            if model.showPercentInMenuBar, let limit = model.menuBarLimit {
                Text(Formatting.percent(limit.fraction))
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
            }
        }
        .opacity(model.isStale ? 0.6 : 1)
        .help(tooltip)
        // claudeusage://open, which Notchbar opens when its row is clicked. See MenuPopup.
        .onOpenURL { url in
            guard url.host() == "open" else { return }
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: MenuPopup.windowID)
        }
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

/// A view of its own so a typing frame or blink redraws only the image, not the label's text and tooltip.
private struct MenuBarClawd: View {
    let model: AppModel

    var body: some View {
        let _ = model.lastRefresh
        Image(nsImage: Clawd.menuBarImage(for: model))
    }
}
