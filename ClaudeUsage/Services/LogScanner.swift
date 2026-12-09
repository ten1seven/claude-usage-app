import Foundation

/// Token counts for some set of Claude Code requests, priced at API rates.
struct TokenTotals: Equatable, Codable {
    var input = 0
    var output = 0
    var cacheWrite5m = 0
    var cacheWrite1h = 0
    var cacheRead = 0
    var cost = 0.0
    /// Estimated joules of electricity (see `Energy`).
    var energy = 0.0
    /// Tokens from models with no known price (left out of `cost`).
    var unpriced = 0
    var requests = 0

    /// Everything but cache reads, which dwarf the rest in a long session.
    var fresh: Int { input + output + cacheWrite5m + cacheWrite1h }
    var all: Int { fresh + cacheRead }

    static func + (a: Self, b: Self) -> Self {
        var sum = a
        sum += b
        return sum
    }

    static func += (a: inout Self, b: Self) {
        a.input += b.input; a.output += b.output
        a.cacheWrite5m += b.cacheWrite5m; a.cacheWrite1h += b.cacheWrite1h; a.cacheRead += b.cacheRead
        a.cost += b.cost; a.energy += b.energy; a.unpriced += b.unpriced; a.requests += b.requests
    }
}

/// Claude Code activity on this Mac, from its session logs.
struct LocalStats: Equatable {
    struct Day: Equatable {
        var date: Date
        var totals: TokenTotals
    }

    struct Share: Equatable, Identifiable {
        var name: String
        var totals: TokenTotals
        var id: String { name }
    }

    /// The last 30 local days, oldest first, today last.
    var days: [Day]
    var byModel: [Share]
    var byProject: [Share]
    var lastActivity: Date?
    var filesScanned: Int

    var today: TokenTotals { days.last?.totals ?? TokenTotals() }
    var last7: TokenTotals { days.suffix(7).reduce(TokenTotals(), { $0 + $1.totals }) }
    var last30: TokenTotals { days.reduce(TokenTotals(), { $0 + $1.totals }) }
}

/// Reads `~/.claude/projects/**/*.jsonl` incrementally. Each assistant line carries the request's `usage`;
/// a streamed reply writes one line per content block with the same message id, so lines are de-duplicated
/// by message id + request id. Parsed entries are cached on disk with each file's read offset, so a refresh
/// only reads what was appended since the last one.
actor LogScanner {
    static let shared = LogScanner()

    /// Keep a little more than the 30 days shown so the oldest day is complete in every time zone.
    private static let retention: TimeInterval = 32 * 86_400
    private static let cacheVersion = 2

    struct Entry: Codable {
        var key: String
        var time: Double
        var model: String
        var input: Int
        var output: Int
        var cacheWrite5m: Int
        var cacheWrite1h: Int
        var cacheRead: Int
    }

    private struct FileState: Codable {
        var size: Int64
        var mtime: Double
        var offset: Int64
        var project: String?
        var entries: [Entry]
    }

    private struct Cache: Codable {
        var version: Int
        var files: [String: FileState]
    }

    private var cache: Cache?

    private var cacheURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ClaudeUsage", isDirectory: true)
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        return support.appendingPathComponent("log-cache.plist")
    }

    static var roots: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var roots = [home.appendingPathComponent(".claude/projects"), home.appendingPathComponent(".config/claude/projects")]
        if let custom = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"] {
            roots.insert(URL(fileURLWithPath: custom).appendingPathComponent("projects"), at: 0)
        }
        return roots.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    func scan(now: Date = Date()) -> LocalStats {
        var cache = loadCache()
        let cutoff = now.timeIntervalSince1970 - Self.retention
        var seenPaths = Set<String>()

        for root in Self.roots {
            guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]) else { continue }
            for case let url as URL in enumerator where url.pathExtension == "jsonl" {
                guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]),
                      values.isRegularFile == true,
                      let mtime = values.contentModificationDate?.timeIntervalSince1970, mtime >= cutoff else { continue }
                seenPaths.insert(url.path)
                update(url, size: Int64(values.fileSize ?? 0), mtime: mtime, cutoff: cutoff, in: &cache)
            }
        }
        // Forget files that were deleted or have aged out.
        cache.files = cache.files.filter { seenPaths.contains($0.key) }
        self.cache = cache
        saveCache(cache)
        return aggregate(cache, now: now)
    }

    /// Reads whatever was appended to one file since the last pass.
    private func update(_ url: URL, size: Int64, mtime: Double, cutoff: Double, in cache: inout Cache) {
        let path = url.path
        var state = cache.files[path] ?? FileState(size: 0, mtime: 0, offset: 0, project: nil, entries: [])
        if state.size == size && state.mtime == mtime { return }
        if size < state.offset {
            // Rewritten or truncated: start over.
            state = FileState(size: 0, mtime: 0, offset: 0, project: nil, entries: [])
        }
        read(url, into: &state)
        state.size = size
        state.mtime = mtime
        state.entries.removeAll { $0.time < cutoff }
        cache.files[path] = state
    }

    // MARK: Active sessions

    struct SessionUsage {
        var totals: TokenTotals
        /// The model of the latest reply in the session's own log (not its subagents').
        var model: String?
        /// `<project>/<session id>/subagents`, when it exists.
        var subagentDirectory: URL?
        /// The session's own log.
        var log: URL
    }

    /// Where each session's log lives, so it's only searched for once.
    private var sessionLogs: [String: URL] = [:]

    /// Usage for running sessions since each started, from their own logs and their subagents' logs. Only
    /// these files are brought up to date, reading just what was appended, so it's cheap to call often; the
    /// cache is saved with the next full scan.
    func sessionUsage(_ sessions: [(id: String, since: Date)]) -> [String: SessionUsage] {
        var cache = loadCache()
        let cutoff = Date().timeIntervalSince1970 - Self.retention
        var result: [String: SessionUsage] = [:]

        for session in sessions {
            guard let log = locateLog(session.id) else { continue }
            let subagents = log.deletingPathExtension().appendingPathComponent("subagents", isDirectory: true)
            var files = [log]
            if let children = try? FileManager.default.contentsOfDirectory(at: subagents, includingPropertiesForKeys: nil) {
                files += children.filter { $0.pathExtension == "jsonl" }
            }
            for url in files {
                guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                      let mtime = values.contentModificationDate?.timeIntervalSince1970 else { continue }
                update(url, size: Int64(values.fileSize ?? 0), mtime: mtime, cutoff: cutoff, in: &cache)
            }

            // Count each message once, and only what happened since this process started: a resumed
            // session's log begins with copies of the earlier conversation.
            let since = session.since.timeIntervalSince1970 - 5
            var seen = Set<String>()
            var totals = TokenTotals()
            var latest: (time: Double, model: String)?
            for url in files {
                for entry in cache.files[url.path]?.entries ?? [] where entry.time >= since {
                    guard seen.insert(entry.key).inserted else { continue }
                    totals += Pricing.totals(for: entry)
                    if url == log, !entry.model.hasPrefix("<"), entry.time > (latest?.time ?? 0) {
                        latest = (entry.time, entry.model)
                    }
                }
            }
            if latest == nil {
                // Nothing since it started (a resumed session that hasn't replied yet): the log's last model.
                latest = cache.files[log.path]?.entries.filter { !$0.model.hasPrefix("<") }.max { $0.time < $1.time }.map { ($0.time, $0.model) }
            }
            let hasSubagents = FileManager.default.fileExists(atPath: subagents.path)
            result[session.id] = SessionUsage(totals: totals, model: latest?.model, subagentDirectory: hasSubagents ? subagents : nil, log: log)
        }
        self.cache = cache
        return result
    }

    private func locateLog(_ id: String) -> URL? {
        if let known = sessionLogs[id], FileManager.default.fileExists(atPath: known.path) { return known }
        let name = "\(id).jsonl"
        if let cached = cache?.files.keys.first(where: { $0.hasSuffix("/" + name) }) {
            sessionLogs[id] = URL(fileURLWithPath: cached)
            return sessionLogs[id]
        }
        for root in Self.roots {
            let projects = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
            for project in projects {
                let candidate = project.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: candidate.path) {
                    sessionLogs[id] = candidate
                    return candidate
                }
            }
        }
        return nil
    }

    // MARK: Reading

    private func read(_ url: URL, into state: inout FileState) {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close() }
        do { try handle.seek(toOffset: UInt64(state.offset)) } catch { return }

        let newline = UInt8(ascii: "\n")
        var carry = Data()
        var offset = state.offset
        while true {
            guard let chunk = try? handle.read(upToCount: 4 << 20), !chunk.isEmpty else { break }
            var buffer = carry
            buffer.append(chunk)
            // Only complete lines: the session may be mid-write.
            guard let lastNewline = buffer.lastIndex(of: newline) else {
                carry = buffer
                continue
            }
            let complete = buffer[buffer.startIndex...lastNewline]
            carry = Data(buffer[buffer.index(after: lastNewline)...])
            for line in complete.split(separator: newline, omittingEmptySubsequences: true) {
                parse(Data(line), into: &state)
            }
            offset += Int64(complete.count)
        }
        state.offset = offset
    }

    private static let usageMarker = Data("\"usage\"".utf8)
    private static let cwdMarker = Data("\"cwd\"".utf8)

    private func parse(_ line: Data, into state: inout FileState) {
        let hasUsage = line.range(of: Self.usageMarker) != nil
        guard hasUsage || (state.project == nil && line.range(of: Self.cwdMarker) != nil) else { return }
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
        if state.project == nil, let cwd = object["cwd"] as? String, !cwd.isEmpty {
            state.project = (cwd as NSString).lastPathComponent
        }
        guard hasUsage, object["type"] as? String == "assistant",
              let message = object["message"] as? [String: Any],
              let usage = message["usage"] as? [String: Any],
              let model = message["model"] as? String, !model.hasPrefix("<"),
              let stamp = object["timestamp"] as? String, let time = Formatting.parseISO(stamp) else { return }

        func int(_ dict: [String: Any]?, _ key: String) -> Int { (dict?[key] as? NSNumber)?.intValue ?? 0 }
        let creation = usage["cache_creation"] as? [String: Any]
        var write5m = int(creation, "ephemeral_5m_input_tokens")
        let write1h = int(creation, "ephemeral_1h_input_tokens")
        if creation == nil { write5m = int(usage, "cache_creation_input_tokens") }

        let id = message["id"] as? String ?? ""
        let request = object["requestId"] as? String ?? ""
        let key = id.isEmpty && request.isEmpty ? (object["uuid"] as? String ?? UUID().uuidString) : "\(id):\(request)"
        state.entries.append(Entry(key: key, time: time.timeIntervalSince1970, model: model,
                                   input: int(usage, "input_tokens"), output: int(usage, "output_tokens"),
                                   cacheWrite5m: write5m, cacheWrite1h: write1h,
                                   cacheRead: int(usage, "cache_read_input_tokens")))
    }

    // MARK: Aggregating

    private func aggregate(_ cache: Cache, now: Date) -> LocalStats {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let first = calendar.date(byAdding: .day, value: -29, to: today)!
        var days = (0..<30).map { LocalStats.Day(date: calendar.date(byAdding: .day, value: $0, to: first)!, totals: TokenTotals()) }
        var models: [String: TokenTotals] = [:]
        var projects: [String: TokenTotals] = [:]
        var last: Double = 0

        // Streamed replies repeat the same usage on every content block, and resumed or forked sessions copy
        // earlier messages into a new file with new timestamps. Count each message once, at its earliest
        // timestamp, so the result doesn't depend on which file happens to be read first.
        var unique: [String: (entry: Entry, project: String)] = [:]
        for state in cache.files.values {
            let project = state.project ?? "Other"
            for entry in state.entries {
                if let existing = unique[entry.key], existing.entry.time <= entry.time { continue }
                unique[entry.key] = (entry, project)
            }
        }

        for (entry, project) in unique.values {
            let date = Date(timeIntervalSince1970: entry.time)
            guard date >= first else { continue }
            let totals = Pricing.totals(for: entry)
            let index = calendar.dateComponents([.day], from: first, to: calendar.startOfDay(for: date)).day ?? -1
            if days.indices.contains(index) { days[index].totals += totals }
            models[Pricing.displayName(entry.model), default: TokenTotals()] += totals
            projects[project, default: TokenTotals()] += totals
            last = max(last, entry.time)
        }

        func shares(_ dict: [String: TokenTotals]) -> [LocalStats.Share] {
            dict.map { LocalStats.Share(name: $0.key, totals: $0.value) }
                .sorted { ($0.totals.cost, $0.totals.fresh) > ($1.totals.cost, $1.totals.fresh) }
        }
        return LocalStats(days: days, byModel: shares(models), byProject: shares(projects),
                          lastActivity: last > 0 ? Date(timeIntervalSince1970: last) : nil,
                          filesScanned: cache.files.count)
    }

    // MARK: Cache

    private func loadCache() -> Cache {
        if let cache { return cache }
        if let data = try? Data(contentsOf: cacheURL),
           let decoded = try? PropertyListDecoder().decode(Cache.self, from: data),
           decoded.version == Self.cacheVersion {
            return decoded
        }
        return Cache(version: Self.cacheVersion, files: [:])
    }

    private func saveCache(_ cache: Cache) {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        if let data = try? encoder.encode(cache) { try? data.write(to: cacheURL, options: .atomic) }
    }
}

/// API list prices per million tokens, for an "if this were API usage" estimate. Subscription usage isn't
/// billed this way; the figure is only a sense of scale. Cache writes cost 1.25x input (5-minute) or 2x
/// (1-hour); cache reads are a per-model fraction of input.
enum Pricing {
    struct Rate {
        var input: Double
        var output: Double
        var cacheRead: Double
    }

    /// Most specific first: matched by substring of the model id.
    static let rates: [(match: String, rate: Rate)] = [
        ("fable-5-2", Rate(input: 8, output: 40, cacheRead: 0.20)),
        ("mythos-5-2", Rate(input: 8, output: 40, cacheRead: 0.20)),
        ("fable-5-1", Rate(input: 10, output: 50, cacheRead: 0.25)),
        ("mythos-5-1", Rate(input: 10, output: 50, cacheRead: 0.25)),
        ("fable-5", Rate(input: 10, output: 50, cacheRead: 1.0)),
        ("mythos-5", Rate(input: 10, output: 50, cacheRead: 1.0)),
        ("opus-5-5", Rate(input: 4, output: 20, cacheRead: 0.20)),
        ("opus-5", Rate(input: 5, output: 25, cacheRead: 0.50)),
        ("opus-4-8", Rate(input: 5, output: 25, cacheRead: 0.50)),
        ("opus-4-7", Rate(input: 5, output: 25, cacheRead: 0.50)),
        ("opus-4-6", Rate(input: 5, output: 25, cacheRead: 0.50)),
        ("opus-4-5", Rate(input: 5, output: 25, cacheRead: 0.50)),
        ("opus-4", Rate(input: 15, output: 75, cacheRead: 1.50)),
        ("sonnet-5-5", Rate(input: 2, output: 10, cacheRead: 0.10)),
        ("sonnet-5", Rate(input: 2, output: 10, cacheRead: 0.20)),
        ("sonnet-4", Rate(input: 3, output: 15, cacheRead: 0.30)),
        ("haiku-5-5", Rate(input: 0.10, output: 0.50, cacheRead: 0.01)),
        ("haiku-4-5", Rate(input: 1, output: 5, cacheRead: 0.10)),
    ]

    static func rate(for model: String) -> Rate? {
        rates.first { model.contains($0.match) }?.rate
    }

    static func totals(for entry: LogScanner.Entry) -> TokenTotals {
        var totals = TokenTotals(input: entry.input, output: entry.output, cacheWrite5m: entry.cacheWrite5m,
                                 cacheWrite1h: entry.cacheWrite1h, cacheRead: entry.cacheRead, requests: 1)
        totals.energy = Energy.joules(input: entry.input, output: entry.output, cacheWrite: entry.cacheWrite5m + entry.cacheWrite1h,
                                      cacheRead: entry.cacheRead, model: entry.model)
        if let rate = rate(for: entry.model) {
            let perToken = 1.0 / 1_000_000
            totals.cost = (Double(entry.input) * rate.input
                + Double(entry.output) * rate.output
                + Double(entry.cacheWrite5m) * rate.input * 1.25
                + Double(entry.cacheWrite1h) * rate.input * 2
                + Double(entry.cacheRead) * rate.cacheRead) * perToken
        } else {
            totals.unpriced = totals.all
        }
        return totals
    }

    /// "claude-opus-5-5" → "Opus 5.5", "claude-haiku-4-5-20251001" → "Haiku 4.5".
    static func displayName(_ model: String) -> String {
        var parts = model.split(separator: "-").map(String.init)
        if parts.first == "claude" { parts.removeFirst() }
        parts.removeAll { $0.count == 8 && Int($0) != nil }
        guard let family = parts.first else { return model }
        let version = parts.dropFirst().filter { Int($0) != nil }.joined(separator: ".")
        return version.isEmpty ? family.capitalized : "\(family.capitalized) \(version)"
    }
}
