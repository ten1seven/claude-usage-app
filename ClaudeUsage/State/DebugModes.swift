import AppKit
import SwiftUI

/// Command-line debug aids, run before the UI starts:
/// - `--snapshot <dir>` renders the menu, menu bar label and settings with sample data to PNGs, then exits.
/// - `--dump <dir>` writes the raw usage and profile responses for the Claude Code sign-in, with personal
///   fields redacted, then exits. Useful because the endpoints are undocumented.
/// - `--pet` runs only Ohm, the desktop pet, following real sessions, next to an installed copy of the app.
/// - `--pet-snapshot <dir>` renders every one of Ohm's moods to a PNG, and the website's animated
///   sprite sheet (docs/img/ohm.png), then exits.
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
        if let directory = path(after: "--pet-snapshot") { petSnapshot(to: directory) }
        if args.contains("--pet") { runPet() }
        if CommandLine.arguments.contains("--show-settings") {
            // Opens Settings in a window at a too-tall frame like the one macOS had saved, prints the frame it settles
            // at, then quits: checks that the window fits the screen even when the saved frame doesn't.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                let model = AppModel(startPolling: false)
                let window = NSWindow(contentViewController: NSHostingController(
                    rootView: SettingsView().environment(model).environment(Updater(enabled: false))))
                window.styleMask = [.titled, .closable]
                // The frame macOS had saved for Settings: 852 tall, starting below the Dock.
                window.setFrame(NSRect(x: 992, y: 62, width: 520, height: 852), display: false)
                print("restored: \(window.frame)")
                window.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    print("settled: \(window.frame) visible: \(window.screen?.visibleFrame ?? .zero)")
                    exit(0)
                }
            }
        }
        if let index = CommandLine.arguments.firstIndex(of: "--end-session"), CommandLine.arguments.count > index + 1,
           let pid = Int32(CommandLine.arguments[index + 1]) { endSession(pid: pid) }
    }

    private static func runPet() -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let model = AppModel(startPolling: false)
        model.scansSessionsOnly = true
        PetController.shared.setVisible(true, model: model)
        let poll = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
            Task { @MainActor in await model.scanSessions() }
        }
        poll.fire()
        app.run()
        exit(0)
    }

    private static func petSnapshot(to directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var poses = PetMood.allCases.map { OhmPose(mood: $0, helpers: 4, sessions: 1, age: 0.6) }
        poses.append(OhmPose(mood: .working, sessions: 2, tool: .lens))
        poses.append(OhmPose(mood: .working, sessions: 5, tool: .gear))
        poses.append(OhmPose(mood: .celebrating, big: true, age: 1.3))
        poses.append(OhmPose(mood: .idle, walking: 1))
        poses.append(OhmPose(mood: .idle, sincePoke: 0.25))
        let sheet = VStack(spacing: 0) {
            ForEach([false, true], id: \.self) { dark in
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(Ohm.size.width)), count: 4), spacing: 12) {
                    ForEach(poses.indices, id: \.self) { index in
                        VStack(spacing: 2) {
                            Canvas { context, _ in Ohm.draw(poses[index], at: 0.4, in: context) }
                                .frame(width: Ohm.size.width, height: Ohm.size.height)
                            Text(poses[index].mood.label).font(.system(size: 11)).foregroundStyle(dark ? .white : .black)
                        }
                    }
                }
                .padding(16)
                .background(dark ? Color(white: 0.13) : Color(white: 0.93))
            }
        }
        render(sheet, name: "ohm-moods", width: nil, directory: directory, background: false)

        // One row per mood, 24 frames (3 seconds) each. Starts at frame 1: frame 0 is a blink.
        let loops: [OhmPose] = [OhmPose(mood: .working), OhmPose(mood: .helpers, helpers: 4, tool: .gear), OhmPose(mood: .asking),
                                OhmPose(mood: .celebrating, big: true), OhmPose(mood: .spent), OhmPose(mood: .asleep)]
        let columns = 24, width = Int(Ohm.size.width / Ohm.pixel), height = Int(Ohm.size.height / Ohm.pixel)
        if let context = CGContext(data: nil, width: columns * width, height: loops.count * height, bitsPerComponent: 8, bytesPerRow: 0,
                                   space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            for (row, loop) in loops.enumerated() {
                for column in 0..<columns {
                    var pose = loop
                    pose.age = Double(column) / Ohm.framesPerSecond
                    guard let image = Ohm.image(pose, frame: column + 1) else { continue }
                    context.draw(image, in: CGRect(x: column * width, y: (loops.count - 1 - row) * height, width: width, height: height))
                }
            }
            if let image = context.makeImage(), let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) {
                try? data.write(to: directory.appendingPathComponent("ohm.png"))
            }
        }
        exit(0)
    }

    private static func snapshot(to directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        MenuView.maxContentHeight = 4000
        let model = AppModel.sample()
        render(MenuView().environment(model).environment(Updater(enabled: false)), name: "menu", width: MenuView.width, directory: directory)
        UserDefaults.standard.set("weekly", forKey: "historyRange")
        render(MenuView().environment(model).environment(Updater(enabled: false)), name: "menu-weekly", width: MenuView.width, directory: directory)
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
        render(MenuView().environment(expired).environment(Updater(enabled: false)), name: "menu-expired", width: MenuView.width, directory: directory)
        let missing = AppModel(startPolling: false)
        missing.authState = .missing
        render(MenuView().environment(missing).environment(Updater(enabled: false)), name: "menu-missing", width: MenuView.width, directory: directory)

        // Every mood in every style, on a light and a dark menu bar, labeled, as one sheet.
        let levels: [ClawdMood: Double] = [.content: 0.34, .happy: 0.03, .working: 0.45, .busy: 0.68, .strained: 0.93,
                                           .resting: 1, .worried: 0.5, .dizzy: 0.4, .away: 0.4]
        func clawd(_ mood: ClawdMood, _ style: ClawdStyle) -> some View {
            let fraction = levels[mood] ?? 0.5
            let pixel = Clawd.menuBarPixel
            let image: NSImage = {
                switch style {
                case .monochrome: return Clawd.image(mood: mood, fill: fraction, color: nil, pixel: pixel)
                case .orange: return Clawd.image(mood: mood, fill: fraction, color: Clawd.orange, pixel: pixel)
                case .status: return Clawd.image(mood: mood, fill: fraction, color: NSColor(GaugeStyle.color(for: fraction)), pixel: pixel)
                }
            }()
            return HStack(spacing: 5) {
                Image(nsImage: image).renderingMode(style == .monochrome ? .template : .original)
                Text(Formatting.percent(fraction)).font(.system(size: 13, weight: .medium)).monospacedDigit().fixedSize()
            }
            .frame(width: 96, height: 24, alignment: .leading)
        }
        func bar(_ appearance: String) -> some View {
            let dark = appearance == "dark"
            return VStack(alignment: .leading, spacing: 8) {
                Text(dark ? "Dark menu bar" : "Light menu bar")
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                Grid(alignment: .leading, horizontalSpacing: 26, verticalSpacing: 4) {
                    ForEach(ClawdStyle.allCases) { style in
                        GridRow {
                            Text(style.label + (style == .monochrome ? " (default)" : ""))
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                                .frame(width: 96, alignment: .leading)
                            ForEach(ClawdMood.allCases, id: \.self) { clawd($0, style) }
                        }
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .foregroundStyle(dark ? Color.white : Color.black)
                .environment(\.colorScheme, dark ? .dark : .light)
                .background(dark ? Color(white: 0.16) : Color(white: 0.93), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        let sheet = VStack(alignment: .leading, spacing: 18) {
            Text("Clawd in the menu bar").font(.system(size: 18, weight: .semibold))
            Grid(alignment: .topLeading, horizontalSpacing: 26, verticalSpacing: 4) {
                GridRow {
                    Color.clear.frame(width: 96, height: 1)
                    ForEach(ClawdMood.allCases, id: \.self) { mood in
                        VStack(alignment: .leading, spacing: 2) {
                            ClawdView(mood: mood, pixel: 2.5)
                                .frame(height: 28, alignment: .bottomLeading)
                            Text(mood.label).font(.system(size: 12, weight: .semibold))
                            Text(mood.trigger).font(.system(size: 10)).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(width: 96, alignment: .leading)
                    }
                }
            }
            .padding(.horizontal, 12)
            bar("dark")
            bar("light")
            Text("His body fills left to right with the limit he follows; the rest is drawn faint. While a session works he types (two frames, swapping every 0.45 s), with a sweat drop past 90%; when calm he blinks now and then. The more urgent pose wins: incident, limit reached, signed out, refresh failed, working, then usage.")
                .font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 980, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(24)
        .foregroundStyle(Color.white)
        .background(Color(white: 0.09))
        .environment(\.colorScheme, .dark)
        render(sheet, name: "menubar-states", width: nil, directory: directory, background: false)
        render(HStack(alignment: .bottom, spacing: 24) {
                   ForEach(ClawdMood.allCases, id: \.self) { ClawdView(mood: $0, pixel: 6) }
                   ClawdView(pose: ClawdPose(.working, frame: 1), pixel: 6)
                   ClawdView(pose: ClawdPose(.working, sweat: true), pixel: 6)
                   ClawdView(pose: ClawdPose(.content, blink: true), pixel: 6)
               }
                .padding(20).background(Color(white: 0.08)),
               name: "clawd-moods", width: nil, directory: directory, background: false)
        render(SettingsView().environment(model).environment(Updater(enabled: false)), name: "settings", width: 520, directory: directory)
        exit(0)
    }

    /// `--end-session <pid>`: ends that session through the same path as the menu's End Session, then exits.
    private static func endSession(pid: Int32) {
        let model = AppModel()
        let deadline = Date().addingTimeInterval(15)
        while !model.sessions.contains(where: { $0.pid == pid }), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        }
        guard let session = model.sessions.first(where: { $0.pid == pid }) else {
            print("no running session with pid \(pid)")
            exit(1)
        }
        print("ending \(session.name) [\(session.source)] pid=\(pid)")
        var done = false
        Task { @MainActor in
            let ended = await model.endSession(session)
            print("ended=\(ended) stillRunning=\(SessionScanner.isRunning(pid: pid, startedAt: session.startedAt)) listed=\(model.sessions.contains { $0.pid == pid })")
            done = true
        }
        while !done { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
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
            if let activity = session.activity {
                print("   step=\(activity.step ?? "-") (\(activity.parallelSteps)) plan=\(activity.planStep ?? "-") \(activity.planProgress.map { "\($0.0)/\($0.1)" } ?? "") prompt=\(activity.prompt.map { String($0.prefix(70)) } ?? "-")")
            }
        }
        print("auth=\(model.authState) limits=\(model.limits.map { "\($0.id)=\(Formatting.percent($0.fraction))" }) error=\(model.lastError ?? "-") renewError=\(model.renewError ?? "-")")
        if let local = model.local {
            print("local: files=\(local.filesScanned) today=\(Formatting.currency(local.today.cost)) 30d=\(Formatting.currency(local.last30.cost)) models=\(local.byModel.map(\.name))")
        }
        render(MenuView().environment(model).environment(Updater(enabled: false)), name: "live-menu", width: MenuView.width, directory: directory)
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
