import Foundation

/// The Claude Code CLI's claude.ai login, which it keeps in the login Keychain as a generic password
/// with service "Claude Code-credentials" (a JSON blob with a `claudeAiOauth` object).
struct ClaudeCredential: Equatable {
    var accessToken: String
    /// When the access token stops working (Claude Code renews it on its next request).
    var expiresAt: Date?
    /// When the sign-in itself ends and `claude auth login` is needed again.
    var refreshTokenExpiresAt: Date?
    var subscriptionType: String?
    var rateLimitTier: String?

    var isExpired: Bool { expiresAt.map { $0 <= Date().addingTimeInterval(30) } ?? false }
}

enum CredentialError: LocalizedError {
    case notFound
    case unreadable(String)

    var errorDescription: String? {
        switch self {
        case .notFound: return "No Claude Code sign-in found. Run `claude` in Terminal and sign in with your Claude account."
        case .unreadable(let detail): return "Couldn't read the Claude Code sign-in: \(detail)"
        }
    }
}

enum ClaudeCredentials {
    static let keychainService = "Claude Code-credentials"

    /// Reads the credential without changing it. Goes through `/usr/bin/security` rather than the Security
    /// framework: Claude Code writes the item with that tool, so it's already on the item's access list and
    /// macOS doesn't ask again every time Claude Code rewrites the item with a renewed token.
    static func read() async throws -> ClaudeCredential {
        if let data = try? await Shell.run("/usr/bin/security", ["find-generic-password", "-s", keychainService, "-w"]).stdout,
           !data.isEmpty {
            return try parse(data)
        }
        // Linux-style file store, used when the Keychain isn't available to the CLI.
        let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/.credentials.json")
        if let data = try? Data(contentsOf: file) { return try parse(data) }
        throw CredentialError.notFound
    }

    static func parse(_ data: Data) throws -> ClaudeCredential {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CredentialError.unreadable("not JSON")
        }
        guard let oauth = root["claudeAiOauth"] as? [String: Any], let token = oauth["accessToken"] as? String, !token.isEmpty else {
            throw CredentialError.notFound
        }
        func date(_ key: String) -> Date? {
            guard let millis = (oauth[key] as? NSNumber)?.doubleValue, millis > 0 else { return nil }
            return Date(timeIntervalSince1970: millis / 1000)
        }
        return ClaudeCredential(accessToken: token, expiresAt: date("expiresAt"),
                                refreshTokenExpiresAt: date("refreshTokenExpiresAt"),
                                subscriptionType: oauth["subscriptionType"] as? String,
                                rateLimitTier: oauth["rateLimitTier"] as? String)
    }
}

/// Finds and drives the `claude` CLI, which is the only thing that should write the credential.
enum ClaudeCLI {
    /// Where to look before asking a login shell, which is slow and may not load nvm.
    private static var candidates: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var paths = ["\(home)/.claude/local/claude", "\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
        // nvm installs: newest Node first.
        let nvm = "\(home)/.nvm/versions/node"
        if let versions = try? FileManager.default.contentsOfDirectory(atPath: nvm) {
            paths += versions.sorted { $0.compare($1, options: .numeric) == .orderedDescending }.map { "\(nvm)/\($0)/bin/claude" }
        }
        return paths
    }

    /// The CLI's path: a saved override, a known install location, or what an interactive login shell finds.
    static func locate(override: String?) async -> String? {
        if let override, !override.isEmpty, FileManager.default.isExecutableFile(atPath: override) { return override }
        if let found = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) { return found }
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        guard let result = try? await Shell.run(shell, ["-ilc", "command -v claude"], timeout: 10),
              let line = String(data: result.stdout, encoding: .utf8)?
                .split(separator: "\n").map({ $0.trimmingCharacters(in: .whitespaces) })
                .last(where: { $0.hasPrefix("/") }),
              FileManager.default.isExecutableFile(atPath: line) else { return nil }
        return line
    }

    /// Has the CLI renew its own access token by sending the smallest request it can: Haiku, a one-line
    /// system prompt, no tools, MCP servers, settings or saved session (about 850 tokens). The CLI writes the
    /// renewed token back to the Keychain itself, so this app never writes the credential.
    static func renewToken(cliPath: String) async throws {
        let directory = FileManager.default.temporaryDirectory
        let binDirectory = (cliPath as NSString).deletingLastPathComponent
        var environment = ProcessInfo.processInfo.environment
        // npm installs are `#!/usr/bin/env node` scripts, so node (next to claude under nvm) must be on PATH.
        environment["PATH"] = [binDirectory, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", environment["PATH"] ?? ""].joined(separator: ":")
        let result = try await Shell.run(cliPath, [
            "-p", "Reply with ok.",
            "--model", "haiku",
            "--tools", "",
            "--strict-mcp-config",
            "--system-prompt", "Reply with ok.",
            "--setting-sources", "",
            "--no-session-persistence",
            "--output-format", "json",
        ], environment: environment, directory: directory, timeout: 90)
        guard result.status == 0 else {
            let message = String(data: result.stderr.isEmpty ? result.stdout : result.stderr, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw CredentialError.unreadable(message.isEmpty ? "claude exited with status \(result.status)" : String(message.prefix(300)))
        }
    }
}

/// Runs a command off the main thread and collects its output.
enum Shell {
    struct Result {
        var status: Int32
        var stdout: Data
        var stderr: Data
    }

    struct Timeout: LocalizedError {
        var errorDescription: String? { "Timed out" }
    }

    static func run(_ path: String, _ arguments: [String], environment: [String: String]? = nil,
                    directory: URL? = nil, timeout: TimeInterval = 20) async throws -> Result {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = arguments
            if let environment { process.environment = environment }
            if let directory { process.currentDirectoryURL = directory }
            let out = Pipe(), err = Pipe()
            process.standardOutput = out
            process.standardError = err
            process.standardInput = FileHandle.nullDevice

            // Read the pipes as data arrives so a chatty process can't fill the buffer and stall.
            let lock = NSLock()
            var stdout = Data(), stderr = Data()
            out.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                lock.lock(); stdout.append(chunk); lock.unlock()
            }
            err.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                lock.lock(); stderr.append(chunk); lock.unlock()
            }

            var finished = false
            process.terminationHandler = { process in
                out.fileHandleForReading.readabilityHandler = nil
                err.fileHandleForReading.readabilityHandler = nil
                let restOut = out.fileHandleForReading.readDataToEndOfFile()
                let restErr = err.fileHandleForReading.readDataToEndOfFile()
                lock.lock()
                stdout.append(restOut); stderr.append(restErr)
                let alreadyFinished = finished
                finished = true
                let result = Result(status: process.terminationStatus, stdout: stdout, stderr: stderr)
                lock.unlock()
                if !alreadyFinished { continuation.resume(returning: result) }
            }
            do {
                try process.run()
            } catch {
                lock.lock(); finished = true; lock.unlock()
                continuation.resume(throwing: error)
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                lock.lock()
                let alreadyFinished = finished
                finished = true
                lock.unlock()
                guard !alreadyFinished else { return }
                process.terminate()
                continuation.resume(throwing: Timeout())
            }
        }
    }
}
