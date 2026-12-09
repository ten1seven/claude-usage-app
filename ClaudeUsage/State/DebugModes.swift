import AppKit
import SwiftUI

/// Command-line debug aids, run before the UI starts:
/// - `--snapshot <dir>` renders the menu, menu bar label and settings with sample data to PNGs, then exits.
/// - `--dump <dir>` writes the raw usage and profile responses for the Claude Code sign-in, with personal
///   fields redacted, then exits. Useful because the endpoints are undocumented.
/// - `--live-snapshot <dir>` renders the menu from real data after the first refresh, then exits.
@MainActor
enum DebugModes {
    static func runIfRequested() {
        let args = CommandLine.arguments
        func path(after flag: String) -> URL? {
            guard let index = args.firstIndex(of: flag), index + 1 < args.count else { return nil }
            return URL(fileURLWithPath: args[index + 1], isDirectory: true)
        }
        if let directory = path(after: "--snapshot") { snapshot(to: directory) }
        if let directory = path(after: "--dump") { dump(to: directory) }
        if let directory = path(after: "--live-snapshot") { liveSnapshot(to: directory) }
    }

    private static func snapshot(to directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        MenuView.maxContentHeight = 4000
        let model = AppModel.sample()
        render(MenuView().environment(model), name: "menu", width: MenuView.width, directory: directory)
        UserDefaults.standard.set("weekly", forKey: "historyRange")
        render(MenuView().environment(model), name: "menu-weekly", width: MenuView.width, directory: directory)
        UserDefaults.standard.set("session", forKey: "historyRange")
        render(HistorySection(previewHover: 0.62).padding(16).frame(width: MenuView.width).environment(model)
                .background(CardBackground(accent: .orange)).environment(\.colorScheme, .dark).foregroundStyle(.white),
               name: "history-hover", width: MenuView.width, directory: directory)

        // Sign-in states.
        let expired = AppModel.sample()
        expired.usage = nil
        expired.local = nil
        expired.authState = .expired
        expired.cliPath = "/usr/local/bin/claude"
        render(MenuView().environment(expired), name: "menu-expired", width: MenuView.width, directory: directory)
        let missing = AppModel(startPolling: false)
        missing.authState = .missing
        render(MenuView().environment(missing), name: "menu-missing", width: MenuView.width, directory: directory)

        // Every mood in every style, on a light and a dark menu bar.
        let levels: [ClawdMood: Double] = [.content: 0.34, .busy: 0.68, .strained: 0.93, .resting: 1, .worried: 0.5, .away: 0.4]
        for appearance in ["light", "dark"] {
            let text = appearance == "dark" ? Color.white : Color.black
            let sheet = VStack(alignment: .leading, spacing: 6) {
                ForEach(ClawdStyle.allCases) { style in
                    HStack(spacing: 18) {
                        ForEach(ClawdMood.allCases, id: \.self) { mood in
                            let fraction = levels[mood] ?? 0.5
                            let marks = mood == .resting || mood == .worried
                            let image: NSImage = {
                                switch style {
                                case .monochrome: return Clawd.image(mood: mood, fill: fraction, color: nil, includeMarks: marks)
                                case .orange: return Clawd.image(mood: mood, fill: fraction, color: Clawd.orange, includeMarks: marks)
                                case .status: return Clawd.image(mood: mood, fill: fraction, color: NSColor(GaugeStyle.color(for: fraction)), includeMarks: marks)
                                }
                            }()
                            HStack(spacing: 5) {
                                Image(nsImage: image).renderingMode(style == .monochrome ? .template : .original)
                                Text(Formatting.percent(fraction)).font(.system(size: 12, weight: .medium)).monospacedDigit()
                            }
                            .frame(height: 22)
                        }
                    }
                }
            }
            .padding(10)
            .foregroundStyle(text)
            .background(appearance == "dark" ? Color(white: 0.16) : Color(white: 0.93))
            render(sheet, name: "menubar-\(appearance)", width: nil, directory: directory, background: false)
        }
        render(HStack(spacing: 24) { ForEach(ClawdMood.allCases, id: \.self) { ClawdView(mood: $0, pixel: 6) } }
                .padding(20).background(Color(white: 0.08)),
               name: "clawd-moods", width: nil, directory: directory, background: false)
        render(SettingsView().environment(model), name: "settings", width: 520, directory: directory)
        exit(0)
    }

    private static func liveSnapshot(to directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        MenuView.maxContentHeight = 4000
        let model = AppModel()
        let deadline = Date().addingTimeInterval(60)
        while (model.lastRefresh == nil || model.isRefreshing || model.isScanning || (model.showLocalStats && model.local == nil && model.authState == .ok)), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        }
        // The session poll starts with the first refresh; give it a moment to report.
        let sessionDeadline = Date().addingTimeInterval(5)
        while model.showSessions, model.sessions.isEmpty, Date() < sessionDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        }
        for session in model.sessions {
            print("session: \(session.isBusy ? "busy" : "idle") \(session.name) [\(session.project) · \(session.source) · \(session.model ?? "-")] cost=\(Formatting.currency(session.usage?.cost ?? 0)) subagents=\(session.subagents.map(\.type))")
        }
        print("auth=\(model.authState) limits=\(model.limits.map { "\($0.id)=\(Formatting.percent($0.fraction))" }) error=\(model.lastError ?? "-") renewError=\(model.renewError ?? "-")")
        if let local = model.local {
            print("local: files=\(local.filesScanned) today=\(Formatting.currency(local.today.cost)) 30d=\(Formatting.currency(local.last30.cost)) models=\(local.byModel.map(\.name))")
        }
        render(MenuView().environment(model), name: "live-menu", width: MenuView.width, directory: directory)
        render(MenuBarLabel(model: model).padding(4), name: "live-menubar", width: nil, directory: directory)
        exit(0)
    }

    private static func dump(to directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached {
            do {
                let credential = try await ClaudeCredentials.read()
                print("token expires: \(credential.expiresAt.map { "\($0)" } ?? "unknown") expired=\(credential.isExpired)")
                let api = UsageAPI(token: credential.accessToken)
                for name in ["usage", "profile"] {
                    do {
                        let data = try await api.raw(name)
                        let redacted = redact(data)
                        try redacted.write(to: directory.appendingPathComponent("\(name).json"))
                        print("\(name): \(data.count) bytes")
                    } catch {
                        print("\(name): \(error.localizedDescription)")
                    }
                }
            } catch {
                print(error.localizedDescription)
            }
            semaphore.signal()
        }
        while semaphore.wait(timeout: .now()) == .timedOut { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        exit(0)
    }

    /// Replaces emails, names and ids so a dump is safe to share.
    nonisolated private static func redact(_ data: Data) -> Data {
        guard let object = try? JSONSerialization.jsonObject(with: data) else { return data }
        // Model and surface display names ("Fable", "Claude Code") stay; account and organization ones don't.
        func walk(_ value: Any, key: String?, parent: String?) -> Any {
            if let dict = value as? [String: Any] {
                return Dictionary(uniqueKeysWithValues: dict.map { ($0.key, walk($0.value, key: $0.key, parent: key)) })
            }
            if let array = value as? [Any] { return array.map { walk($0, key: key, parent: parent) } }
            guard let key, value is String else { return value }
            let personal = ["email", "uuid", "full_name", "phone"].contains { key.lowercased().contains($0) }
            let ownName = ["name", "display_name"].contains(key) && ["account", "organization", "application"].contains(parent ?? "")
            return personal || ownName ? "<redacted>" : value
        }
        let cleaned = walk(object, key: nil, parent: nil)
        return (try? JSONSerialization.data(withJSONObject: cleaned, options: [.prettyPrinted, .sortedKeys])) ?? data
    }

    private static func render<V: View>(_ view: V, name: String, width: CGFloat?, directory: URL, background: Bool = true) {
        let root = AnyView(background ? AnyView(view.background(Color(nsColor: .windowBackgroundColor))) : AnyView(view))
        let host = NSHostingView(rootView: root)
        host.sizingOptions = [.intrinsicContentSize]
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: width ?? 10, height: 10),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        for _ in 0..<3 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))
            var size = host.fittingSize
            if let width { size.width = width }
            window.setContentSize(size)
            host.frame = NSRect(origin: .zero, size: size)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        if let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: directory.appendingPathComponent("\(name).png"))
        }
        print("\(name): \(Int(host.bounds.width))x\(Int(host.bounds.height))")
        window.orderOut(nil)
    }
}
