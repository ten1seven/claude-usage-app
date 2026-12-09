import Darwin
import Foundation

/// A Claude Code session running on this Mac right now.
struct ActiveSession: Identifiable, Equatable {
    struct Subagent: Identifiable, Equatable {
        var id: String
        var type: String
        var description: String
        var model: String?
    }

    var id: String
    var pid: Int32
    /// The desktop app's own id for a session it hosts (`local_…`); nil for terminal and SDK sessions.
    var hostSessionId: String? = nil
    var name: String
    var cwd: String
    var entrypoint: String
    var isBusy: Bool
    var statusSince: Date
    var startedAt: Date
    /// The model of the session's latest reply, from its log.
    var model: String?
    /// What the session has used since it started, priced at API rates.
    var usage: TokenTotals?
    /// Subagents that haven't finished yet.
    var subagents: [Subagent] = []
    /// What it's doing, from its log.
    var activity: SessionActivity? = nil

    var project: String { (cwd as NSString).lastPathComponent }

    /// Opens this session in the Claude desktop app: the same link its own Spotlight and Dock entries use.
    var openURL: URL? {
        guard let host = hostSessionId, host.range(of: #"^local_[A-Za-z0-9-]{1,64}$"#, options: .regularExpression) != nil else { return nil }
        return URL(string: "claude://code/continue?session=\(host)")
    }

    /// For a terminal session: the desktop app imports it and continues a copy, leaving the terminal running.
    var importURL: URL? {
        guard openURL == nil, entrypoint == "cli",
              id.range(of: #"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"#, options: .regularExpression) != nil
        else { return nil }
        return URL(string: "claude://resume?session=\(id)")
    }

    var source: String {
        switch entrypoint {
        case "claude-desktop": return "Desktop"
        case "cli": return "Terminal"
        case let value where value.hasPrefix("sdk"): return "SDK"
        case let value where value.contains("vscode"): return "VS Code"
        case let value where value.contains("jetbrains"): return "JetBrains"
        case "": return "Claude Code"
        default: return entrypoint
        }
    }
}

/// Reads `~/.claude/sessions/<pid>.json`, the file each running Claude Code process keeps up to date with
/// its name, working folder and busy or idle status. The format is internal to Claude Code, so it's decoded
/// leniently, and a file whose process has exited (or whose PID now belongs to something else) is skipped.
enum SessionScanner {
    static var directories: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var directories = [home.appendingPathComponent(".claude/sessions")]
        if let custom = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"] {
            directories.insert(URL(fileURLWithPath: custom).appendingPathComponent("sessions"), at: 0)
        }
        return directories.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    private struct SessionFile: Decodable {
        var pid: Int32?
        var sessionId: String?
        var cwd: String?
        var startedAt: Double?
        var entrypoint: String?
        var hostSessionId: String?
        var kind: String?
        var name: String?
        var status: String?
        var statusUpdatedAt: Double?
        var updatedAt: Double?
    }

    private struct SubagentMeta: Decodable {
        var agentType: String?
        var description: String?
        var model: String?
        var finished: Bool?
    }

    static func scan(now: Date = Date(), includeActivity: Bool = true) async -> [ActiveSession] {
        var sessions: [String: ActiveSession] = [:]
        for directory in directories {
            let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            for url in files where url.pathExtension == "json" {
                guard let data = try? Data(contentsOf: url),
                      let file = try? JSONDecoder().decode(SessionFile.self, from: data),
                      let id = file.sessionId, !id.isEmpty else { continue }
                let pid = file.pid ?? Int32(url.deletingPathExtension().lastPathComponent) ?? 0
                let started = Date(timeIntervalSince1970: (file.startedAt ?? 0) / 1000)
                guard pid > 0, isRunning(pid: pid, startedAt: started) else { continue }
                let since = file.statusUpdatedAt ?? file.updatedAt ?? file.startedAt ?? now.timeIntervalSince1970 * 1000
                let cwd = file.cwd ?? ""
                let session = ActiveSession(id: id, pid: pid, hostSessionId: file.hostSessionId,
                                            name: file.name.flatMap { $0.isEmpty ? nil : $0 } ?? (cwd as NSString).lastPathComponent,
                                            cwd: cwd, entrypoint: file.entrypoint ?? "",
                                            isBusy: file.status == "busy",
                                            statusSince: Date(timeIntervalSince1970: since / 1000),
                                            startedAt: started)
                // Two files for one session (a restart): keep the newer process.
                if let existing = sessions[id], existing.startedAt > session.startedAt { continue }
                sessions[id] = session
            }
        }

        let usage = await LogScanner.shared.sessionUsage(sessions.values.map { ($0.id, $0.startedAt) })
        for (id, found) in usage {
            sessions[id]?.usage = found.totals
            sessions[id]?.model = found.model
            if let directory = found.subagentDirectory {
                sessions[id]?.subagents = runningSubagents(in: directory, now: now)
            }
            if includeActivity {
                sessions[id]?.activity = await SessionActivityTracker.shared.activity(for: found.log)
            }
        }
        await SessionActivityTracker.shared.forget(except: Set(usage.values.map(\.log.path)))

        return sessions.values.sorted {
            if $0.isBusy != $1.isBusy { return $0.isBusy }
            return $0.statusSince > $1.statusSince
        }
    }

    /// Subagents whose metadata doesn't say they finished and whose log changed recently (a subagent killed
    /// mid-run never writes `finished`).
    private static func runningSubagents(in directory: URL, now: Date) -> [ActiveSession.Subagent] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.lastPathComponent.hasSuffix(".meta.json") }.compactMap { url in
            guard let data = try? Data(contentsOf: url),
                  let meta = try? JSONDecoder().decode(SubagentMeta.self, from: data),
                  meta.finished != true else { return nil }
            let id = url.lastPathComponent.replacingOccurrences(of: ".meta.json", with: "")
            let log = directory.appendingPathComponent("\(id).jsonl")
            let modified = (try? log.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                ?? (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            guard let modified, now.timeIntervalSince(modified) < 15 * 60 else { return nil }
            return ActiveSession.Subagent(id: id, type: meta.agentType ?? "agent", description: meta.description ?? "", model: meta.model)
        }
        .sorted { $0.id < $1.id }
    }

    /// The process exists and started around when the session says it did, so a reused PID isn't mistaken
    /// for the session.
    static func isRunning(pid: Int32, startedAt: Date) -> Bool {
        guard kill(pid, 0) == 0 || errno == EPERM else { return false }
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return true }
        let start = info.kp_proc.p_un.__p_starttime
        let processStart = Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000
        guard startedAt.timeIntervalSince1970 > 0, processStart > 0 else { return true }
        return abs(processStart - startedAt.timeIntervalSince1970) < 300
    }
}
