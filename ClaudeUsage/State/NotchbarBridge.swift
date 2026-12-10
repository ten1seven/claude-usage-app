import Foundation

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
        var ttl: TimeInterval
    }

    /// Notchbar's folder, or nil when Notchbar isn't installed. We never create it: without Notchbar this
    /// app should leave nothing behind. Checked on every publish, so installing Notchbar later just works.
    private static var folder: URL? {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "Notchbar/items", directoryHint: .isDirectory)
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue ? url : nil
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
        let payload = Payload(bundleId: Bundle.main.bundleIdentifier, text: text,
                              detail: detail.joined(separator: " · "), ttl: ttl)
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

    /// On quit, so Notchbar falls back to reading the menu bar item straight away.
    static func remove() {
        guard let folder else { return }
        try? FileManager.default.removeItem(at: folder.appending(path: fileName))
    }
}
