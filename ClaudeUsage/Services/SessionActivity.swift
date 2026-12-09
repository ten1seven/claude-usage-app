import Foundation

/// What a session is doing, from the tail of its log.
struct SessionActivity: Equatable {
    /// Your latest message to it.
    var prompt: String?
    /// The tool step it's on right now, in words ("Running: Build and render snapshots"), while one is running.
    var step: String?
    /// How many tool steps are running at once (parallel calls).
    var parallelSteps = 0
    /// The task-list step in progress, from the desktop app's plan or the CLI's to-do list.
    var planStep: String?
    /// (position, total) of `planStep` in its list.
    var planProgress: (Int, Int)?

    static func == (a: Self, b: Self) -> Bool {
        a.prompt == b.prompt && a.step == b.step && a.parallelSteps == b.parallelSteps && a.planStep == b.planStep
            && a.planProgress?.0 == b.planProgress?.0 && a.planProgress?.1 == b.planProgress?.1
    }
}

/// Follows each running session's log, reading only what was appended since the last pass (the last 2 MB
/// the first time), and keeps its latest prompt, the tool steps still waiting for a result, and its plan.
/// Lines are filtered with cheap byte checks before any JSON parsing, because tool results (whole files,
/// command output) make up most of a log.
actor SessionActivityTracker {
    static let shared = SessionActivityTracker()

    private static let initialTail: Int64 = 2 << 20

    private struct PlanItem { var content: String; var status: String }

    private struct State {
        var offset: Int64 = -1
        var size: Int64 = 0
        var prompt: String?
        /// Tool calls without a result yet, oldest first: (id, description).
        var pending: [(id: String, label: String)] = []
        var plan: [PlanItem] = []
    }

    private var states: [String: State] = [:]

    func activity(for log: URL) -> SessionActivity? {
        let size = (try? log.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init) ?? 0
        var state = states[log.path] ?? State()
        if size < state.size { state = State() }  // Rewritten: start over.
        if state.offset < 0 || size != state.size {
            read(log, size: size, into: &state)
            state.size = size
        }
        states[log.path] = state

        var activity = SessionActivity(prompt: state.prompt)
        activity.step = state.pending.last?.label
        activity.parallelSteps = state.pending.count
        if let index = state.plan.firstIndex(where: { $0.status == "in_progress" }) {
            activity.planStep = state.plan[index].content
            activity.planProgress = (index + 1, state.plan.count)
        }
        return activity.prompt == nil && activity.step == nil && activity.planStep == nil ? nil : activity
    }

    func forget(except paths: Set<String>) {
        states = states.filter { paths.contains($0.key) }
    }

    // MARK: Reading

    private func read(_ url: URL, size: Int64, into state: inout State) {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close() }
        var start = state.offset
        var skipPartialLine = false
        if start < 0 {
            start = max(0, size - Self.initialTail)
            skipPartialLine = start > 0
        }
        do { try handle.seek(toOffset: UInt64(start)) } catch { return }
        guard var data = try? handle.read(upToCount: Int(max(0, size - start))), !data.isEmpty else {
            state.offset = start
            return
        }
        let newline = UInt8(ascii: "\n")
        var consumed = Int64(0)
        if skipPartialLine, let first = data.firstIndex(of: newline) {
            consumed = Int64(data.distance(from: data.startIndex, to: first) + 1)
            data = data[data.index(after: first)...]
        }
        // Only complete lines: the session may be mid-write.
        guard let last = data.lastIndex(of: newline) else {
            state.offset = start + consumed
            return
        }
        let complete = data[data.startIndex...last]
        for line in complete.split(separator: newline, omittingEmptySubsequences: true) {
            parse(Data(line), into: &state)
        }
        state.offset = start + consumed + Int64(complete.count)
    }

    private static let lastPromptMarker = Data(#""type":"last-prompt""#.utf8)
    private static let assistantMarker = Data(#""type":"assistant""#.utf8)
    private static let toolUseMarker = Data(#""tool_use""#.utf8)
    private static let toolResultMarker = Data(#""tool_result""#.utf8)
    private static let userMarker = Data(#""type":"user""#.utf8)

    private func parse(_ line: Data, into state: inout State) {
        if line.range(of: Self.lastPromptMarker) != nil {
            if let object = json(line), let prompt = object["lastPrompt"] as? String {
                state.prompt = Self.clean(prompt)
            }
            return
        }
        if line.range(of: Self.toolResultMarker) != nil, line.range(of: Self.userMarker) != nil {
            // Match results to pending calls by id without parsing what may be a whole file's contents.
            if !state.pending.isEmpty {
                state.pending.removeAll { line.range(of: Data("\"tool_use_id\":\"\($0.id)\"".utf8)) != nil }
            }
            return
        }
        if line.range(of: Self.assistantMarker) != nil, line.range(of: Self.toolUseMarker) != nil,
           let object = json(line), let message = object["message"] as? [String: Any],
           let content = message["content"] as? [[String: Any]] {
            for block in content where block["type"] as? String == "tool_use" {
                guard let name = block["name"] as? String, let id = block["id"] as? String else { continue }
                let input = block["input"] as? [String: Any] ?? [:]
                if updatePlan(name: name, input: input, state: &state) { continue }
                if let label = Self.describe(name: name, input: input) {
                    state.pending.append((id, label))
                    if state.pending.count > 20 { state.pending.removeFirst() }
                }
            }
            return
        }
        // A plain user message: the prompt, for logs without `last-prompt` entries. Skip big lines (pasted files).
        if line.count < 64_000, line.range(of: Self.userMarker) != nil,
           let object = json(line), object["type"] as? String == "user", object["isMeta"] as? Bool != true,
           let message = object["message"] as? [String: Any] {
            var text: String?
            if let string = message["content"] as? String { text = string }
            else if let blocks = message["content"] as? [[String: Any]] {
                text = blocks.first { $0["type"] as? String == "text" }?["text"] as? String
            }
            if let text, !text.hasPrefix("<"), !text.isEmpty {
                state.prompt = Self.clean(text)
                // A new prompt starts a new turn: anything left pending was interrupted.
                state.pending.removeAll()
            }
        }
    }

    private func json(_ line: Data) -> [String: Any]? {
        try? JSONSerialization.jsonObject(with: line) as? [String: Any]
    }

    /// Plan tools update the task list instead of counting as a step. Returns true for those.
    private func updatePlan(name: String, input: [String: Any], state: inout State) -> Bool {
        if name.hasSuffix("update_plan") {
            if let items = input["items"] as? [[String: Any]] {
                state.plan = items.compactMap { item in
                    (item["content"] as? String).map { PlanItem(content: $0, status: item["status"] as? String ?? "pending") }
                }
            } else if input["advance"] as? Bool == true {
                if let current = state.plan.firstIndex(where: { $0.status == "in_progress" }) {
                    state.plan[current].status = "completed"
                }
                if let next = state.plan.firstIndex(where: { $0.status == "pending" }) {
                    state.plan[next].status = "in_progress"
                }
            } else {
                for number in input["done"] as? [Int] ?? [] where state.plan.indices.contains(number - 1) {
                    state.plan[number - 1].status = "completed"
                }
                if let start = input["start"] as? Int, state.plan.indices.contains(start - 1) {
                    for index in state.plan.indices where state.plan[index].status == "in_progress" { state.plan[index].status = "pending" }
                    state.plan[start - 1].status = "in_progress"
                }
            }
            return true
        }
        if name.hasSuffix("wrap_up") {
            for index in state.plan.indices { state.plan[index].status = "completed" }
            return true
        }
        if name == "TodoWrite", let todos = input["todos"] as? [[String: Any]] {
            state.plan = todos.compactMap { todo in
                let text = todo["activeForm"] as? String ?? todo["content"] as? String
                return text.map { PlanItem(content: $0, status: todo["status"] as? String ?? "pending") }
            }
            return true
        }
        return false
    }

    /// A tool call in a few words. Nil for bookkeeping tools that aren't worth showing.
    static func describe(name: String, input: [String: Any]) -> String? {
        func string(_ key: String) -> String? {
            (input[key] as? String).flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : clean($0) }
        }
        func file(_ key: String) -> String? { string(key).map { ($0 as NSString).lastPathComponent } }

        switch name {
        case "Bash":
            if let description = string("description") { return description }
            return string("command").map { "Running \($0)" }
        case "Edit", "MultiEdit": return file("file_path").map { "Editing \($0)" } ?? "Editing a file"
        case "Write": return file("file_path").map { "Writing \($0)" } ?? "Writing a file"
        case "NotebookEdit": return file("notebook_path").map { "Editing \($0)" } ?? "Editing a notebook"
        case "Read": return file("file_path").map { "Reading \($0)" } ?? "Reading a file"
        case "Grep", "Glob": return string("pattern").map { "Searching for \($0)" } ?? "Searching files"
        case "Agent", "Task":
            let what = string("description") ?? string("subagent_type") ?? "a task"
            return "Waiting on an agent: \(what)"
        case "WebFetch": return string("url").flatMap { URL(string: $0)?.host }.map { "Reading \($0)" } ?? "Reading a web page"
        case "WebSearch": return string("query").map { "Searching the web for \($0)" } ?? "Searching the web"
        case "Skill": return string("skill").map { "Using the \($0) skill" } ?? "Using a skill"
        case "AskUserQuestion": return "Waiting for your answer"
        case "ExitPlanMode": return "Waiting for you to approve a plan"
        case "ToolSearch", "TodoRead": return nil
        default:
            if name.hasPrefix("mcp__") {
                let parts = name.split(separator: "_", omittingEmptySubsequences: true)
                let tool = parts.last.map(String.init) ?? name
                // ccd_* tools are the desktop app's own bookkeeping (chapters, panes, sessions).
                if name.contains("__ccd_") { return name.contains("start_session") ? "Starting a session" : nil }
                if name.contains("Browser") { return "Using the browser" }
                let words = name.components(separatedBy: "__").last?.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ") ?? tool
                return "Using \(words)"
            }
            return name
        }
    }

    /// One line, trimmed, at most 300 characters.
    static func clean(_ text: String) -> String {
        let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .trimmingCharacters(in: .whitespaces)
        return flat.count > 300 ? String(flat.prefix(299)) + "…" : flat
    }
}
