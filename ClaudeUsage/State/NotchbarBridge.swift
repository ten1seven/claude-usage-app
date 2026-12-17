import AppKit

/// Publishes the menu bar readout to Notchbar, a separate app that shows menu bar items hidden behind the
/// notch. Notchbar reads one small JSON file per app from a folder it creates itself.
@MainActor
enum NotchbarBridge {
    private static let fileName = "claude-usage.json"
    /// Notchbar ignores the file this long after its last write, so a crash doesn't leave old data on show.
    private static let ttl: TimeInterval = 300

    private static var lastWritten: Data?
    private static var lastWriteDate = Date.distantPast

    private struct Payload: Encodable {
        var bundleId: String?
        var title = "Claude Usage"
        var text: String
        var detail: String
        /// Opened when the Notchbar row is clicked; handled by `MenuBarLabel`.
        var action = "claudeusage://open"
        var ttl: TimeInterval
        /// The menu bar glyph as a base64 PNG; Notchbar draws it as a template in place of the app icon.
        var icon: String?
        /// 0...1, drawn as a bar on the Notchbar card.
        var progress: Double?
        /// The bar's colour, as a system colour name.
        var tint: String?
        /// Asks for the spot beside the notch while Notchbar's panel is closed, and says what it
        /// should read there. Absent when nothing is under way.
        var live: Live?

        struct Live: Encodable {
            /// A short text, or empty for the glyph alone.
            var text: String?
            /// Unix seconds; Notchbar shows the time elapsed since, counting it itself.
            var startedAt: Double?
        }
        /// Something worth interrupting for. Notchbar opens by itself to show each `id` once.
        var alert: Alert?

        struct Alert: Encodable {
            var id: String
            var text: String
            var detail: String?
            var actions: [Button] = [.init(title: "Got it")]

            struct Button: Encodable {
                var title: String
                /// Absent on a button that only closes the moment.
                var url: String?
            }
        }
        /// What's going on, piece by piece, for Ohm, Notchbar's desktop pet. Not shown in the notch.
        var activity: [Activity]?

        struct Activity: Encodable {
            /// Stays the same from `working` to how it ended.
            var id: String
            /// working, waiting, succeeded, failed, blocked or news.
            var state: String
            /// What sort of work or news: write, read or run.
            var kind: String?
            var title: String?
            /// Subagents at work.
            var helpers: Int?
            var url: String?
        }
    }

    private static var lastAlert: Payload.Alert?
    private static var lastLevel: (key: String, fraction: Double)?

    /// Raises an alert the first time a gauge is seen at or past 90% or 100%, having been seen below
    /// it. Nothing is raised on the first reading, or when the gauge switches to another limit.
    private static func noteLevel(_ fraction: Double, of key: String, detail: String?) {
        defer { lastLevel = (key, fraction) }
        guard let last = lastLevel, last.key == key,
              let crossed = [1.0, 0.9].first(where: { last.fraction < $0 && fraction >= $0 }) else { return }
        lastAlert = .init(id: "\(key)-\(Int(crossed * 100))-\(Int(Date().timeIntervalSince1970))",
                          text: crossed >= 1 ? "\(key) limit reached" : "\(key) at 90%", detail: detail)
    }

    /// The gauges' own thresholds, as a colour name Notchbar understands.
    private static func tint(for fraction: Double) -> String {
        fraction < 0.6 ? "green" : fraction < 0.9 ? "orange" : "red"
    }

    private static func png(_ image: NSImage) -> String? {
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        return bitmap.representation(using: .png, properties: [:])?.base64EncodedString()
    }

    /// Whether Notchbar is still installed. Its folder outlives it, so the folder alone would keep
    /// this app writing files for nobody after Notchbar has been removed.
    private static var notchbarInstalled: Bool {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.jeremyfields.Notchbar") else { return false }
        return !app.path.contains("/.Trash/")
    }

    /// Notchbar's folder, or nil when Notchbar isn't installed. We never create it: without Notchbar this
    /// app should leave nothing behind. Checked on every publish, so installing Notchbar later just works.
    static var folder: URL? {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "Notchbar/items", directoryHint: .isDirectory)
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue && notchbarInstalled ? url : nil
    }

    /// Called after every refresh and on the 10-second session scan. Writes when the data changed, and often
    /// enough otherwise to stay inside `ttl`.
    static func publish(_ model: AppModel) {
        // Before the first refresh finishes there's nothing to say yet.
        guard model.lastRefresh != nil, let folder else { return }
        let mood = Clawd.mood(for: model).label

        // The menu bar's number with its limit's name, then Clawd's mood, the reset and the other limits.
        var text = mood
        var detail: [String] = []
        if let limit = model.menuBarLimit {
            text = "\(limit.title) \(Formatting.percent(limit.fraction))"
            detail.append(mood)
            if let resetsAt = limit.resetsAt { detail.append("resets \(Formatting.resetTime(resetsAt))") }
            detail += model.limits.filter { $0.id != limit.id }.map { "\($0.title) \(Formatting.percent($0.fraction))" }
        }
        if !model.sessions.isEmpty {
            let working = model.sessions.filter(\.isBusy).count
            detail.append("\(working) working, \(model.sessions.count - working) idle")
        }
        var payload = Payload(bundleId: Bundle.main.bundleIdentifier, text: text,
                              detail: detail.joined(separator: " · "), ttl: ttl)
        // Without the gauge: Notchbar draws its own bar.
        payload.icon = png(Clawd.image(mood: Clawd.mood(for: model), fill: nil, color: nil))
        if let fraction = model.menuBarLimit?.fraction {
            payload.progress = min(max(fraction, 0), 1)
            payload.tint = tint(for: fraction)
        }
        if let limit = model.menuBarLimit {
            noteLevel(limit.fraction, of: limit.title,
                      detail: limit.resetsAt.map { "resets \(Formatting.resetTime($0))" })
        }
        // Sessions at work: Clawd and how many, beside the notch.
        let busy = model.sessions.filter(\.isBusy).count
        if busy > 0 { payload.live = .init(text: "\(busy)") }
        payload.alert = lastAlert
        payload.activity = activity(for: model)
        guard let data = try? JSONEncoder().encode(payload) else { return }
        guard data != lastWritten || lastWriteDate < .now.addingTimeInterval(-ttl / 3) else { return }
        do {
            try data.write(to: folder.appending(path: fileName), options: .atomic)
            lastWritten = data
            lastWriteDate = .now
        } catch {
            NSLog("Claude Usage: couldn't publish to Notchbar: \(error.localizedDescription)")
        }
    }

    /// Sessions seen working, so one that was already idle isn't taken for one that just finished.
    private static var workedSessions: Set<String> = []

    /// Each session that's working, waiting on you or done, and any limit that's used up. A session that quits
    /// mid-turn drops off the list, which Notchbar doesn't count as finishing.
    private static func activity(for model: AppModel) -> [Payload.Activity]? {
        var list: [Payload.Activity] = []
        for session in model.sessions {
            let url = session.openURL?.absoluteString
            if session.isBusy {
                workedSessions.insert(session.id)
                let step = session.activity?.step ?? ""
                let waiting = step.hasPrefix("Waiting for you")
                list.append(.init(id: session.id, state: waiting ? "waiting" : "working", kind: waiting ? nil : kind(of: step),
                                  title: session.project, helpers: session.subagents.isEmpty ? nil : session.subagents.count, url: url))
            } else if workedSessions.contains(session.id) {
                list.append(.init(id: session.id, state: "succeeded", title: session.project, url: url))
            }
        }
        workedSessions.formIntersection(model.sessions.map(\.id))
        for limit in [model.session, model.weekly].compactMap({ $0 }) where limit.fraction >= 1 {
            // Between a reset and the next refresh the old reading still says 100%.
            if let resetsAt = limit.resetsAt, resetsAt <= .now { continue }
            list.append(.init(id: "limit-\(limit.id)", state: "blocked", title: "\(limit.title) limit reached"))
        }
        return list.isEmpty ? nil : Array(list.prefix(50))
    }

    private static func kind(of step: String) -> String {
        if step.isEmpty || step.hasPrefix("Editing") || step.hasPrefix("Writing") { return "write" }
        if step.hasPrefix("Reading") || step.hasPrefix("Searching") { return "read" }
        return "run"
    }

    /// On quit, so Notchbar falls back to reading the menu bar item straight away.
    static func remove() {
        guard let folder else { return }
        try? FileManager.default.removeItem(at: folder.appending(path: fileName))
    }
}
